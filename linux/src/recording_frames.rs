use super::super::{MAX_FRAME_BYTES, Rect, Target};
use anyhow::{Context, Result, bail, ensure};
use image::RgbImage;
use memmap2::Mmap;
use std::collections::HashMap;
use std::fs::File;
use std::io;
use std::os::fd::{AsFd, AsRawFd, FromRawFd};
use std::time::{Duration, Instant};
use wayland_client::globals::{GlobalListContents, registry_queue_init};
use wayland_client::protocol::{wl_buffer, wl_output, wl_registry, wl_shm, wl_shm_pool};
use wayland_client::{Connection, Dispatch, EventQueue, Proxy, QueueHandle, WEnum, delegate_noop};
use wayland_protocols_wlr::screencopy::v1::client::{
    zwlr_screencopy_frame_v1 as frame, zwlr_screencopy_manager_v1::ZwlrScreencopyManagerV1,
};

pub(super) struct WaylandFrames {
    queue: EventQueue<State>,
    state: State,
    manager: ZwlrScreencopyManagerV1,
    output: wl_output::WlOutput,
    shm: wl_shm::WlShm,
    region: Rect,
    scale: u32,
    buffer: Option<Buffer>,
}

impl WaylandFrames {
    pub(super) fn new(target: &Target) -> Result<Self> {
        let (display, area) = match target {
            Target::Display(display) => (display, display.rect),
            Target::Area(display, area) => (display, *area),
            Target::Window(_) => bail!("Output screencopy does not capture isolated windows"),
        };
        ensure!(
            display.scale.is_finite()
                && display.scale >= 1.0
                && display.scale.fract() == 0.0
                && display.rect.contains(area),
            "Screencopy needs a region with whole-pixel edges"
        );
        let connection = Connection::connect_to_env()?;
        let (globals, mut queue) = registry_queue_init::<State>(&connection)?;
        let qh = queue.handle();
        let manager = globals.bind(&qh, 3..=3, ())?;
        let shm = globals.bind(&qh, 1..=1, ())?;
        let outputs: Vec<wl_output::WlOutput> = globals.contents().with_list(|globals_list| {
            globals_list
                .iter()
                .filter(|global| global.interface == "wl_output" && global.version >= 4)
                .map(|global| globals.registry().bind(global.name, 4, &qh, global.name))
                .collect()
        });
        let mut state = State::default();
        queue.roundtrip(&mut state)?;
        let output = outputs
            .into_iter()
            .find(|output| {
                output
                    .data::<u32>()
                    .and_then(|id| state.outputs.get(id))
                    .is_some_and(|info| info.name == display.name && info.normal)
            })
            .context("Could not find an untransformed Wayland output")?;
        Ok(Self {
            queue,
            state,
            manager,
            output,
            shm,
            region: Rect {
                x: area.x - display.rect.x,
                y: area.y - display.rect.y,
                ..area
            },
            scale: display.scale as u32,
            buffer: None,
        })
    }

    pub(super) fn next(&mut self, cursor: bool) -> Result<RgbImage> {
        self.state.offer = None;
        self.state.offered = false;
        self.state.result = None;
        self.state.inverted = false;
        let qh = self.queue.handle();
        let area = self.region;
        let frame = self.manager.capture_output_region(
            cursor.into(),
            &self.output,
            area.x,
            area.y,
            area.width.try_into()?,
            area.height.try_into()?,
            &qh,
            (),
        );
        let image = self.copy(&frame, &qh);
        frame.destroy();
        image
    }

    fn copy(
        &mut self,
        frame: &frame::ZwlrScreencopyFrameV1,
        qh: &QueueHandle<State>,
    ) -> Result<RgbImage> {
        self.until(|state| state.offered || state.result.is_some())?;
        let offer = self
            .state
            .offer
            .context("The compositor did not offer a shared-memory frame")?;
        ensure!(
            (Some(offer.width), Some(offer.height))
                == (
                    self.region.width.checked_mul(self.scale),
                    self.region.height.checked_mul(self.scale)
                ),
            "The output scale or transform changed during screencopy"
        );
        if self
            .buffer
            .as_ref()
            .is_none_or(|buffer| buffer.offer != offer)
        {
            self.buffer = Some(Buffer::new(&self.shm, offer, qh)?);
        }
        frame.copy(&self.buffer.as_ref().unwrap().proxy);
        self.until(|state| state.result.is_some())?;
        ensure!(
            self.state.result == Some(true),
            "The compositor rejected the recording frame"
        );
        self.buffer.as_ref().unwrap().pixels(self.state.inverted)
    }

    fn until(&mut self, ready: impl Fn(&State) -> bool) -> Result<()> {
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            self.queue.dispatch_pending(&mut self.state)?;
            if ready(&self.state) {
                return Ok(());
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            ensure!(
                !remaining.is_zero(),
                "Timed out waiting for a Wayland recording frame"
            );
            self.queue.flush()?;
            let Some(read) = self.queue.prepare_read() else {
                continue;
            };
            let mut fd = libc::pollfd {
                fd: read.connection_fd().as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            let millis = remaining.as_millis().max(1) as i32;
            // poll waits on libwayland's borrowed connection descriptor.
            match unsafe { libc::poll(&mut fd, 1, millis) } {
                0 => bail!("Timed out waiting for a Wayland recording frame"),
                -1 => {
                    let error = io::Error::last_os_error();
                    if error.kind() != io::ErrorKind::Interrupted {
                        return Err(error.into());
                    }
                }
                _ => {
                    read.read()?;
                }
            }
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Offer {
    format: wl_shm::Format,
    width: u32,
    height: u32,
    stride: u32,
}

struct Buffer {
    offer: Offer,
    proxy: wl_buffer::WlBuffer,
    map: Mmap,
    swap_red_blue: bool,
}

impl Buffer {
    fn new(shm: &wl_shm::WlShm, offer: Offer, qh: &QueueHandle<State>) -> Result<Self> {
        let bytes = u64::from(offer.stride) * u64::from(offer.height);
        ensure!(
            offer.width > 0
                && offer.height > 0
                && u64::from(offer.stride) >= u64::from(offer.width) * 4
                && bytes <= MAX_FRAME_BYTES,
            "Invalid recording buffer dimensions"
        );
        ensure!(
            cfg!(target_endian = "little"),
            "Unsupported screencopy byte order"
        );
        let swap_red_blue = match offer.format {
            wl_shm::Format::Xrgb8888 | wl_shm::Format::Argb8888 => true,
            wl_shm::Format::Xbgr8888 | wl_shm::Format::Abgr8888 => false,
            _ => bail!("Unsupported recording buffer format"),
        };
        // A private, anonymous descriptor is shared with the compositor through wl_shm.
        let fd = unsafe { libc::memfd_create(c"karuto-recording".as_ptr(), libc::MFD_CLOEXEC) };
        if fd < 0 {
            return Err(io::Error::last_os_error().into());
        }
        let file = unsafe { File::from_raw_fd(fd) };
        file.set_len(bytes)?;
        let pool = shm.create_pool(file.as_fd(), bytes.try_into()?, qh, ());
        let proxy = pool.create_buffer(
            0,
            offer.width.try_into()?,
            offer.height.try_into()?,
            offer.stride.try_into()?,
            offer.format,
            qh,
            (),
        );
        pool.destroy();
        // The compositor writes before ready, and we read before sending another copy.
        let map = unsafe { Mmap::map(&file)? };
        Ok(Self {
            offer,
            proxy,
            map,
            swap_red_blue,
        })
    }

    fn pixels(&self, inverted: bool) -> Result<RgbImage> {
        let Offer {
            width,
            height,
            stride,
            ..
        } = self.offer;
        let mut rgb = Vec::with_capacity(width as usize * height as usize * 3);
        for y in 0..height {
            let row = if inverted { height - y - 1 } else { y } as usize * stride as usize;
            for pixel in self.map[row..row + width as usize * 4].chunks_exact(4) {
                let [r, g, b, _] = <[u8; 4]>::try_from(pixel).unwrap();
                rgb.extend_from_slice(&if self.swap_red_blue {
                    [b, g, r]
                } else {
                    [r, g, b]
                });
            }
        }
        RgbImage::from_raw(width, height, rgb).context("Invalid recording pixels")
    }
}

impl Drop for Buffer {
    fn drop(&mut self) {
        self.proxy.destroy();
    }
}

#[derive(Default)]
struct OutputInfo {
    name: String,
    normal: bool,
}

#[derive(Default)]
struct State {
    outputs: HashMap<u32, OutputInfo>,
    offer: Option<Offer>,
    offered: bool,
    result: Option<bool>,
    inverted: bool,
}

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(
        _: &mut Self,
        _: &wl_registry::WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<wl_output::WlOutput, u32> for State {
    fn event(
        state: &mut Self,
        _: &wl_output::WlOutput,
        event: wl_output::Event,
        id: &u32,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        let info = state.outputs.entry(*id).or_default();
        match event {
            wl_output::Event::Name { name } => info.name = name,
            wl_output::Event::Geometry { transform, .. } => {
                info.normal = transform == WEnum::Value(wl_output::Transform::Normal)
            }
            _ => {}
        }
    }
}

impl Dispatch<frame::ZwlrScreencopyFrameV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &frame::ZwlrScreencopyFrameV1,
        event: frame::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        match event {
            frame::Event::Buffer {
                format: WEnum::Value(format),
                width,
                height,
                stride,
            } => {
                state.offer = Some(Offer {
                    format,
                    width,
                    height,
                    stride,
                });
            }
            frame::Event::BufferDone => state.offered = true,
            frame::Event::Ready { .. } => state.result = Some(true),
            frame::Event::Failed => state.result = Some(false),
            frame::Event::Flags {
                flags: WEnum::Value(flags),
            } => {
                state.inverted = flags.contains(frame::Flags::YInvert);
            }
            _ => {}
        }
    }
}

delegate_noop!(State: ignore ZwlrScreencopyManagerV1);
delegate_noop!(State: ignore wl_shm::WlShm);
delegate_noop!(State: ignore wl_shm_pool::WlShmPool);
delegate_noop!(State: ignore wl_buffer::WlBuffer);
