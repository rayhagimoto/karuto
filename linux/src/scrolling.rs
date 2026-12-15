use super::{Desktop, Display, Rect, Target, Window, capture::WaylandFrames};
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
    native: Option<WaylandFrames>,
    pub height: u32,
    pub missed_overlap: bool,
    pub reached_limit: bool,
    pub interrupted: bool,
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
        let mut capture = Self::new(Target::Area(display, area))?;
        capture.native = WaylandFrames::new(&capture.target).ok();
        capture.sample()?;
        Ok(capture)
    }

    fn new(target: Target) -> Result<Self> {
        let scratch = ScratchDirectory::new()?;
        let mut session = CalibratedSession::new(&scratch.0).map_err(anyhow::Error::msg)?;
        session.preserve_aligned_width();
        Ok(Self {
            session,
            _scratch: scratch,
            target,
            native: None,
            height: 0,
            missed_overlap: false,
            reached_limit: false,
            interrupted: false,
        })
    }

    /// Supply another newly presented frame. A return of zero indicates the
    /// stitcher is still verifying the moving viewport.
    pub fn sample(&mut self) -> Result<u32> {
        let image = self.frame()?;
        self.append(image)
    }

    fn frame(&mut self) -> Result<image::RgbaImage> {
        // Reuse a region-sized screencopy buffer. Fractional scales, transforms
        // and unsupported formats still use the normal screenshot path.
        if let Some(frames) = &mut self.native
            && let Ok(rgb) = frames.next(false)
        {
            Ok(image::DynamicImage::ImageRgb8(rgb).into_rgba8())
        } else {
            self.native = None;
            self.target.screenshot(false)
        }
    }

    fn append(&mut self, mut image: image::RgbaImage) -> Result<u32> {
        ensure!(
            image.as_raw().len() as u64 <= MAX_SCROLL_FRAME_BYTES,
            "The selected scrolling area exceeds the 32 MiB frame limit"
        );
        // The existing stitcher consumes BGRA and writes its rows without
        // multiple format conversions or a second retained frame.
        for pixel in image.as_mut().as_chunks_mut::<4>().0 {
            pixel.swap(0, 2);
        }
        let width = image.width() as usize;
        let height = image.height() as usize;
        let progress = self
            .session
            .append(image.as_raw(), width, height, width * 4)
            .map_err(anyhow::Error::msg)?;
        match progress.disposition {
            0 | 5 => {
                self.missed_overlap = false;
                self.interrupted = false;
            }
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
        self.height = if self.session.rect.is_some() {
            progress.height
        } else {
            0
        };
        Ok(self.height)
    }

    pub fn partial_reason(&self) -> Option<&'static str> {
        if self.missed_overlap {
            Some("The overlap could not be verified. Only the verified portion was saved.")
        } else if self.reached_limit {
            Some("The capture reached its limit. Only the verified portion was saved.")
        } else if self.session.excluded_bottom_overlay {
            Some("A floating control may cover the end of the scrolling content.")
        } else if self.interrupted {
            Some("Automatic scrolling paused. Only the verified portion was saved.")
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

/// Input has a separate lifetime from the verified rows. Dropping this
/// driver stops all wheel events without ending a recoverable capture.
pub struct AutomaticScroll {
    input: ScrollPointer,
    area: Rect,
    window: Window,
    pacing: ScrollPacing,
}

impl AutomaticScroll {
    pub fn start(area: Rect) -> Result<Self> {
        ensure!(
            std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some(),
            "Automatic scrolling requires Hyprland."
        );
        let window = scroll_window(area)?;
        Ok(Self {
            input: ScrollPointer::connect()?,
            area,
            window,
            pacing: ScrollPacing::default(),
        })
    }

    /// Send one checked wheel event. While waiting for a late render or a
    /// rejected overlap, sample again *without* moving the pane any further.
    /// Returns true only after repeated quiet probes on an extended capture.
    pub fn advance(&mut self, capture: &mut ScrollCapture) -> Result<bool> {
        let target = scroll_window(self.area)?;
        ensure!(
            target.id == self.window.id && target.rect == self.window.rect,
            "The scrolling window moved, closed or lost the pointer."
        );
        let before = capture.height;
        let steps = self.pacing.steps();
        self.input.scroll_down(steps)?;
        let sent = Instant::now();
        thread::sleep(Duration::from_millis(if before == 0 { 120 } else { 60 }));
        loop {
            let frame = capture.frame()?;
            // A compositor can present a flat fill during a redraw. It has
            // no alignment evidence and must not consume a calibration slot.
            if waiting_for_redraw(&frame) {
                ensure!(
                    sent.elapsed() < Duration::from_millis(600),
                    "The pane is blank."
                );
            } else {
                capture.append(frame)?;
                if self
                    .pacing
                    .observe(capture, before, steps, sent.elapsed())?
                {
                    return Ok(self.pacing.at_bottom());
                }
            }
            thread::sleep(Duration::from_millis(40));
        }
    }
}

/// A software cursor can remain visible over an otherwise empty frame.
/// Require detail in more than one small patch before using it as evidence.
fn waiting_for_redraw(frame: &image::RgbaImage) -> bool {
    let (width, height) = frame.dimensions();
    let background = frame.get_pixel(width / 8, height / 8);
    (0..height)
        .step_by((height / 128).max(1) as usize)
        .filter(|&y| {
            (0..width)
                .step_by((width / 128).max(1) as usize)
                .any(|x| frame.get_pixel(x, y) != background)
        })
        .nth(4)
        .is_none()
}

#[derive(Default)]
struct ScrollPacing {
    // Wheel notches have application-specific pixel sizes. Learn a conservative
    // bound only from verified movement, never from a duplicate or a short tail.
    max_per_step: u32,
    viewport: u32,
    quiet_probes: u8,
}

impl ScrollPacing {
    fn steps(&self) -> u32 {
        if self.max_per_step == 0 || self.quiet_probes > 0 {
            return 1;
        }
        (self.viewport / 3 / self.max_per_step).clamp(1, 3)
    }

    fn at_bottom(&self) -> bool {
        self.viewport > 0 && self.quiet_probes >= 3
    }

    /// True when this wheel event is resolved. A transient duplicate after
    /// a rejection is not a recovery. Only the stitcher can confirm one.
    fn observe(
        &mut self,
        capture: &ScrollCapture,
        before: u32,
        steps: u32,
        elapsed: Duration,
    ) -> Result<bool> {
        ensure!(
            !capture.reached_limit,
            "The scrolling capture reached its limit."
        );
        if capture.missed_overlap {
            ensure!(
                elapsed < Duration::from_millis(600),
                "Could not verify overlap with the last captured rows."
            );
            return Ok(false);
        }
        if let Some(rect) = capture.session.rect {
            if capture.height > before {
                self.viewport = rect.height;
                if before > 0 {
                    self.max_per_step = self
                        .max_per_step
                        .max((capture.height - before).div_ceil(steps));
                }
                self.quiet_probes = 0;
                return Ok(true);
            }
            // At least 900 ms without growth across three independent events.
            if elapsed < Duration::from_millis(300) {
                return Ok(false);
            }
            self.quiet_probes += 1;
            if self.at_bottom() {
                // A footer outside the calibrated pane is expected. A floating
                // overlay inside it may still conceal the final moving rows.
                ensure!(
                    !capture.session.excluded_bottom_overlay,
                    "A floating control may cover the end of the scrolling content."
                );
            }
        } else {
            // Calibration needs three distinct movements. Duplicate frames
            // are ignored by the stitcher and cannot prove the end.
            self.quiet_probes += 1;
            ensure!(
                self.quiet_probes < 6,
                "Could not verify scrolling in the selected pane."
            );
        }
        Ok(true)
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
        .context("No capturable window is under the pointer.")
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
        let manager: ZwlrVirtualPointerManagerV1 = globals
            .bind(&handle, 1..=2, ())
            .context("The compositor did not grant virtual pointer access.")?;
        let pointer = manager.create_virtual_pointer(None, &handle, ());
        queue.roundtrip(&mut PointerDispatch)?;
        Ok(Self {
            connection,
            pointer,
            started: Instant::now(),
        })
    }

    fn scroll_down(&self, steps: u32) -> Result<()> {
        let time = self.started.elapsed().as_millis() as u32;
        self.pointer.axis_source(wl_pointer::AxisSource::Wheel);
        self.pointer.axis_discrete(
            time,
            wl_pointer::Axis::VerticalScroll,
            15.0 * f64::from(steps),
            steps as i32,
        );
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

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgba, RgbaImage};

    // Fixed cells and line spacing, distinct glyphs per line, a wide empty
    // right margin. No compositor, fonts or real terminal contents required.
    fn terminal(offset: u32, height: u32) -> RgbaImage {
        RgbaImage::from_fn(320, height, |x, y| {
            let y = y + offset;
            let cell = (y / 12 * 37 + x / 8).wrapping_mul(0x9e3779b9);
            let bit = (y % 12 * 5 + x % 8) % 32;
            let ink = x < 208 && x % 8 < 6 && y % 12 < 9 && cell & (1 << bit) != 0;
            if ink {
                Rgba([210, 220, 235, 255])
            } else {
                Rgba([25, 24, 27, 255])
            }
        })
    }

    fn session() -> ScrollCapture {
        let rect = Rect {
            x: 0,
            y: 0,
            width: 320,
            height: 240,
        };
        let display = Display {
            name: "test".into(),
            rect,
            scale: 1.0,
        };
        let mut capture = ScrollCapture::new(Target::Area(display, rect)).unwrap();
        for start in [0, 24, 48, 72] {
            capture.append(terminal(start, 240)).unwrap();
        }
        assert_eq!(capture.height, 312);
        capture
    }

    fn check_output(capture: ScrollCapture, expected_height: u32, partial: bool) {
        let dir = ScratchDirectory::new().unwrap();
        let path = dir.0.join("test.png");
        let result = capture.finish(&path).unwrap();
        assert_eq!((result.height, result.partial), (expected_height, partial));
        let image = image::open(&path).unwrap().into_rgba8();
        assert!(image == terminal(0, expected_height));
        fs::remove_file(path).unwrap();
    }

    #[test]
    fn late_render_reconnects_before_sending_another_wheel_event() {
        let mut capture = session();
        let mut pacing = ScrollPacing::default();
        let before = capture.height;
        capture.append(terminal(900, 240)).unwrap();
        assert!(capture.missed_overlap);
        assert!(
            !pacing
                .observe(&capture, before, 1, Duration::from_millis(120))
                .unwrap()
        );
        capture.append(terminal(96, 240)).unwrap();
        assert!(
            pacing
                .observe(&capture, before, 1, Duration::from_millis(190))
                .unwrap()
        );
        assert_eq!(pacing.steps(), 3);
        check_output(capture, 336, false);
    }

    #[test]
    fn unresolved_gap_preserves_a_partial_or_resumes_at_last_verified_rows() {
        for resume in [false, true] {
            let mut capture = session();
            let mut pacing = ScrollPacing::default();
            capture.append(terminal(900, 240)).unwrap();
            assert!(
                pacing
                    .observe(&capture, 312, 1, Duration::from_millis(650))
                    .is_err()
            );
            capture.interrupted = true;
            if resume {
                capture.append(terminal(72, 240)).unwrap();
                assert!(capture.partial_reason().is_none());
                capture.append(terminal(108, 240)).unwrap();
                check_output(capture, 348, false);
            } else {
                check_output(capture, 312, true);
            }
        }
    }

    #[test]
    fn bottom_needs_multiple_quiet_probes_after_verified_growth() {
        let mut capture = session();
        let mut pacing = ScrollPacing::default();
        let wait = Duration::from_millis(300);
        capture.append(terminal(96, 240)).unwrap();
        assert!(pacing.observe(&capture, 312, 1, wait).unwrap());
        assert_eq!(pacing.steps(), 3);
        for probe in 1..=3 {
            capture.append(terminal(96, 240)).unwrap();
            assert!(
                !pacing
                    .observe(&capture, 336, pacing.steps(), Duration::from_millis(100))
                    .unwrap()
            );
            assert!(pacing.observe(&capture, 336, pacing.steps(), wait).unwrap());
            assert_eq!(pacing.steps(), 1);
            assert_eq!(pacing.at_bottom(), probe == 3);
        }
        check_output(capture, 336, false);
    }

    #[test]
    fn fixed_footer_outside_the_moving_pane_does_not_prevent_completion() {
        let mut capture = ScrollCapture::new(session().target).unwrap();
        let frame = |offset| {
            let content = terminal(offset, 192);
            RgbaImage::from_fn(320, 240, |x, y| {
                if y < 192 {
                    *content.get_pixel(x, y)
                } else if y == 192 || (y > 211 && y < 221 && (16..130).contains(&x)) {
                    Rgba([190, 180, 200, 255])
                } else {
                    Rgba([43, 48, 58, 255])
                }
            })
        };
        let mut pacing = ScrollPacing::default();
        let wait = Duration::from_millis(300);
        for offset in [0, 24, 48, 72, 96] {
            let before = capture.height;
            capture.append(frame(offset)).unwrap();
            pacing.observe(&capture, before, 1, wait).unwrap();
        }
        let rect = capture.session.rect.unwrap();
        assert_eq!((rect.width, rect.height), (320, 192));
        assert!(!capture.session.excluded_bottom_overlay);
        for _ in 0..3 {
            let before = capture.height;
            capture.append(frame(96)).unwrap();
            assert!(pacing.observe(&capture, before, 1, wait).unwrap());
        }
        assert!(pacing.at_bottom());
        check_output(capture, 288, false);
    }

    #[test]
    fn calibration_stalls_and_capture_limits_are_not_a_verified_bottom() {
        let mut capture = session();
        let mut pacing = ScrollPacing::default();
        capture.reached_limit = true;
        let wait = Duration::from_millis(300);
        assert!(pacing.observe(&capture, 312, 1, wait).is_err());
        check_output(capture, 312, true);

        let mut capture = ScrollCapture::new(session().target).unwrap();
        for probe in 1..=6 {
            capture.append(terminal(0, 240)).unwrap();
            assert_eq!(pacing.observe(&capture, 0, 1, wait).is_err(), probe == 6);
            assert!(!pacing.at_bottom());
        }
    }
}
