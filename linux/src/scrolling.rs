use super::{Desktop, Display, Rect, Target, Window};
use anyhow::{Context, Result, ensure};
use karuto_stitcher::CalibratedSession;
use std::fs;
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};
use wayland_client::globals::{GlobalListContents, registry_queue_init};
use wayland_client::protocol::{wl_pointer, wl_registry};
use wayland_client::{Connection, Dispatch, QueueHandle, delegate_noop};
use wayland_protocols_wlr::virtual_pointer::v1::client::zwlr_virtual_pointer_manager_v1::ZwlrVirtualPointerManagerV1;
use wayland_protocols_wlr::virtual_pointer::v1::client::zwlr_virtual_pointer_v1::ZwlrVirtualPointerV1;

const MAX_SCROLL_FRAME_BYTES: u64 = 32 * 1024 * 1024;

pub struct ScrollCapture {
    session: CalibratedSession,
    _scratch: ScratchDirectory,
    target: Target,
    missed_overlap: bool,
    reached_limit: bool,
    excluded_tail: bool,
    disposition: i32,
}

#[derive(Debug, serde::Serialize)]
pub struct ScrollResult {
    pub width: u32,
    pub height: u32,
    pub content_rect: Rect,
    pub partial: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub partial_reason: Option<&'static str>,
}

impl ScrollCapture {
    pub fn begin(display: Display, area: Rect) -> Result<Self> {
        ensure!(
            display.rect.contains(area),
            "Choose a nonempty scrolling area within one display"
        );
        let width = (f64::from(area.width) * display.scale).ceil() as u64;
        let height = (f64::from(area.height) * display.scale).ceil() as u64;
        ensure!(
            (16..=4096).contains(&width)
                && (32..=8192).contains(&height)
                && width * height * 4 <= MAX_SCROLL_FRAME_BYTES,
            "Choose a scrolling region between 16×32 and 4096×8192 pixels, with a maximum of 8 million pixels"
        );
        let scratch = ScratchDirectory::new()?;
        let session = CalibratedSession::new(&scratch.0).map_err(anyhow::Error::msg)?;
        let mut capture = Self {
            session,
            _scratch: scratch,
            target: Target::Area(display, area),
            missed_overlap: false,
            reached_limit: false,
            excluded_tail: false,
            disposition: 4,
        };
        capture.sample()?;
        Ok(capture)
    }

    /// Supply another newly presented frame. A return of zero indicates the
    /// stitcher is still verifying the moving viewport.
    pub fn sample(&mut self) -> Result<u32> {
        let mut image = self.target.screenshot(false)?;
        ensure!(
            image.as_raw().len() as u64 <= MAX_SCROLL_FRAME_BYTES,
            "The selected scrolling area exceeds the 32 MiB frame limit"
        );
        // The existing stitcher consumes BGRA and writes its rows without
        // multiple format conversions or a second retained frame.
        for pixel in image.as_mut().chunks_exact_mut(4) {
            pixel.swap(0, 2);
        }
        let width = image.width() as usize;
        let height = image.height() as usize;
        let progress = self
            .session
            .append(image.as_raw(), width, height, width * 4)
            .map_err(anyhow::Error::msg)?;
        self.disposition = progress.disposition;
        match progress.disposition {
            0 | 5 => self.missed_overlap = false,
            2 => {
                ensure!(
                    self.session.rect.is_some(),
                    "Could not verify one moving pane. Adjust the capture area and try again."
                );
                self.missed_overlap = true;
            }
            3 => self.reached_limit = true,
            _ => {}
        }
        if let Some(content) = self.session.rect {
            let full_width = content.width >= image.width().saturating_sub(4) && content.y <= 2;
            let bottom = image.height().saturating_sub(content.y + content.height);
            self.excluded_tail = self.session.excluded_bottom_overlay
                || (full_width && bottom > 4.max(image.height() / 32));
        }
        Ok(if self.session.rect.is_some() {
            progress.height
        } else {
            0
        })
    }

    pub fn partial_reason(&self) -> Option<&'static str> {
        if self.missed_overlap {
            Some("The overlap could not be verified. Only the verified portion was saved.")
        } else if self.reached_limit {
            Some("The capture reached its limit. Only the verified portion was saved.")
        } else if self.excluded_tail {
            Some("A fixed bottom band was excluded and may cover the end of the content.")
        } else {
            None
        }
    }

    pub fn finish(mut self, destination: &Path) -> Result<ScrollResult> {
        let partial_reason = self.partial_reason();
        let progress = self
            .session
            .finish(destination)
            .map_err(anyhow::Error::msg)?;
        let content = self
            .session
            .rect
            .context("No scrolling content was verified")?;
        let content_rect = Rect {
            x: content.x as i32,
            y: content.y as i32,
            width: content.width,
            height: content.height,
        };
        Ok(ScrollResult {
            width: progress.width,
            height: progress.height,
            content_rect,
            partial: partial_reason.is_some(),
            partial_reason,
        })
    }
}

/// Checks whether the compositor advertises the input protocol. The capture
/// still validates pointer position and window identity before sending input.
pub fn automatic_scroll_available() -> bool {
    if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_none() {
        return false;
    }
    let Ok(connection) = Connection::connect_to_env() else {
        return false;
    };
    let Ok((globals, _)) = registry_queue_init::<PointerDispatch>(&connection) else {
        return false;
    };
    globals.contents().with_list(|list| {
        list.iter()
            .any(|global| global.interface == "zwlr_virtual_pointer_manager_v1")
    })
}

pub struct AutomaticScroll {
    capture: ScrollCapture,
    input: ScrollPointer,
    area: Rect,
    window: Window,
    height: u32,
    stable_probes: u8,
    reached_bottom: bool,
}

impl AutomaticScroll {
    pub fn start(display: Display, area: Rect) -> Result<Self> {
        ensure!(
            std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some(),
            "Automatic scrolling requires a compositor with a Hyprland window catalog. Use manual scrolling."
        );
        let window = scroll_window(area)?;
        let input = ScrollPointer::connect()?;
        let capture = ScrollCapture::begin(display, area)?;
        Ok(Self {
            capture,
            input,
            area,
            window,
            height: 0,
            stable_probes: 0,
            reached_bottom: false,
        })
    }

    /// One small wheel step followed by a paced sample. Returns `None` once
    /// verified content stops moving after three probes.
    pub fn advance(&mut self) -> Result<Option<u32>> {
        if self.reached_bottom {
            return Ok(None);
        }
        let target = scroll_window(self.area)?;
        ensure!(
            target.id == self.window.id && target.rect == self.window.rect,
            "The scrolling window moved, closed or lost the pointer. Return to the original pane and use manual scrolling."
        );

        self.input.scroll_down()?;
        thread::sleep(Duration::from_millis(300));
        let height = self.capture.sample()?;
        ensure!(
            self.capture.disposition != 2 && self.capture.disposition != 3,
            "Automatic scrolling could not preserve overlap. Retry with manual scrolling."
        );
        if height > self.height {
            self.stable_probes = 0;
            self.height = height;
        } else if self.capture.disposition == 1 || self.capture.disposition == 4 {
            self.stable_probes += 1;
        } else {
            self.stable_probes = 0;
        }

        if self.stable_probes >= if self.height > 0 { 3 } else { 6 } {
            ensure!(
                self.height > 0,
                "No scrolling movement could be verified. Place the pointer inside the pane or use manual scrolling."
            );
            ensure!(
                self.capture.partial_reason().is_none(),
                "The final scrolling content could not be verified. Use manual scrolling to save the verified portion."
            );
            self.reached_bottom = true;
            return Ok(None);
        }
        Ok(Some(self.height))
    }

    pub fn finish(self, destination: &Path) -> Result<ScrollResult> {
        ensure!(
            self.reached_bottom,
            "Automatic scrolling has not reached a verified stopping point"
        );
        self.capture.finish(destination)
    }
}

fn scroll_window(area: Rect) -> Result<Window> {
    let desktop = Desktop::discover()?;
    let (x, y) = desktop.pointer;
    ensure!(
        area.contains_point(x, y),
        "Keep the pointer over the selected scrolling pane"
    );
    desktop
        .windows
        .into_iter()
        .find(|window| window.rect.contains_point(x, y))
        .context("No capturable window is under the pointer; use manual scrolling")
}

struct ScrollPointer {
    connection: Connection,
    pointer: ZwlrVirtualPointerV1,
    started: Instant,
}

impl ScrollPointer {
    fn connect() -> Result<Self> {
        let connection =
            Connection::connect_to_env().context("Could not connect to the Wayland compositor")?;
        let (globals, mut queue) = registry_queue_init::<PointerDispatch>(&connection)?;
        let handle = queue.handle();
        let manager: ZwlrVirtualPointerManagerV1 = globals.bind(&handle, 1..=2, ()).context(
            "The compositor did not grant virtual pointer access. Retry with manual scrolling.",
        )?;
        let pointer = manager.create_virtual_pointer(None, &handle, ());
        queue.roundtrip(&mut PointerDispatch)?;
        Ok(Self {
            connection,
            pointer,
            started: Instant::now(),
        })
    }

    fn scroll_down(&self) -> Result<()> {
        let time = self.started.elapsed().as_millis() as u32;
        self.pointer.axis_source(wl_pointer::AxisSource::Wheel);
        self.pointer
            .axis_discrete(time, wl_pointer::Axis::VerticalScroll, 15.0, 1);
        self.pointer.frame();
        self.connection
            .flush()
            .context("Could not send a scroll step")
    }
}

impl Drop for ScrollPointer {
    fn drop(&mut self) {
        self.pointer.destroy();
        let _ = self.connection.flush();
    }
}

struct PointerDispatch;

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for PointerDispatch {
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

delegate_noop!(PointerDispatch: ignore ZwlrVirtualPointerManagerV1);
delegate_noop!(PointerDispatch: ignore ZwlrVirtualPointerV1);

struct ScratchDirectory(PathBuf);

impl ScratchDirectory {
    fn new() -> Result<Self> {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir();
        for _ in 0..64 {
            let number = NEXT_ID.fetch_add(1, Ordering::Relaxed);
            let path = root.join(format!("karuto-scroll-{}-{number}", std::process::id()));
            match fs::DirBuilder::new().mode(0o700).create(&path) {
                Ok(()) => return Ok(Self(path)),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(error) => {
                    return Err(error)
                        .context("Could not create a private scrolling scratch directory");
                }
            }
        }
        anyhow::bail!("Could not create a private scrolling scratch directory")
    }
}

impl Drop for ScratchDirectory {
    fn drop(&mut self) {
        let _ = fs::remove_dir(&self.0);
    }
}
