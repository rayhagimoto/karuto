use std::fs::{self, File, OpenOptions};
use std::io::{BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, ensure};
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use image::{ImageEncoder, ImageFormat, ImageReader, Limits, RgbaImage};
use serde::Deserialize;

#[path = "recording_frames.rs"]
mod capture;
#[path = "ocr.rs"]
mod ocr;
#[path = "recording.rs"]
mod recording;
#[path = "scrolling.rs"]
mod scrolling;

pub use ocr::{TextWord, copy_text, recognize_text};
pub use recording::{
    Recording, RecordingControls, RecordingOptions, recording_size_hint, recording_thumbnail,
};
pub use scrolling::{AutomaticScroll, ScrollCapture, automatic_scroll_available};

const MAX_FRAME_BYTES: u64 = 256 * 1024 * 1024;
const MAX_CLIPBOARD_BYTES: u64 = 128 * 1024 * 1024;
const MAX_DIMENSION: u32 = 32_768;
const COMMAND_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_HYPR_REPLY_BYTES: u64 = 8 * 1024 * 1024;

/// Global logical coordinates with the origin in the upper left.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
}

impl Rect {
    pub fn contains(self, other: Rect) -> bool {
        other.width > 0
            && other.height > 0
            && other.x >= self.x
            && other.y >= self.y
            && other.right() <= self.right()
            && other.bottom() <= self.bottom()
    }

    pub fn contains_point(self, x: i32, y: i32) -> bool {
        self.contains(Self {
            x,
            y,
            width: 1,
            height: 1,
        })
    }

    pub fn intersection(self, other: Rect) -> Option<Self> {
        let x = self.x.max(other.x);
        let y = self.y.max(other.y);
        let width = self.right().min(other.right()) - i64::from(x);
        let height = self.bottom().min(other.bottom()) - i64::from(y);
        (width > 0 && height > 0).then(|| Self {
            x,
            y,
            width: width as u32,
            height: height as u32,
        })
    }

    fn right(self) -> i64 {
        i64::from(self.x) + i64::from(self.width)
    }

    fn bottom(self) -> i64 {
        i64::from(self.y) + i64::from(self.height)
    }
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct Display {
    pub name: String,
    pub rect: Rect,
    pub scale: f64,
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct Window {
    pub id: String,
    pub title: String,
    pub app: String,
    pub rect: Rect,
}

#[derive(Debug, Clone)]
pub struct Desktop {
    pub displays: Vec<Display>,
    /// Candidates ordered with the most likely frontmost window first.
    pub windows: Vec<Window>,
    pub pointer: (i32, i32),
}

#[derive(Debug, Clone)]
pub enum Target {
    Area(Display, Rect),
    Display(Display),
    Window(Window),
}

impl Target {
    pub fn screenshot(&self, cursor: bool) -> Result<RgbaImage> {
        match self {
            Self::Area(display, rect) => capture_area_with_cursor(display, *rect, cursor),
            Self::Display(display) => capture_display_with_cursor(display, cursor, MAX_FRAME_BYTES),
            Self::Window(window) => capture_window_with_cursor(window, cursor),
        }
    }

    fn recording_frame(&self, cursor: bool) -> Result<image::RgbImage> {
        let mut command = Command::new("grim");
        command.args(["-t", "ppm"]);
        if cursor {
            command.arg("-c");
        }
        let crop_after_capture = match self {
            Self::Area(display, area) => {
                ensure!(
                    display.rect.contains(*area),
                    "Choose a nonempty area within one display"
                );
                let scale = display.scale.to_string();
                ensure!(
                    display.estimated_bytes()? <= MAX_FRAME_BYTES,
                    "Capture exceeds the available frame budget"
                );
                command.args(["-o", &display.name, "-s", &scale]);
                Some((display, *area))
            }
            Self::Display(display) => {
                ensure!(
                    display.estimated_bytes()? <= MAX_FRAME_BYTES,
                    "Capture exceeds the available frame budget"
                );
                command.args(["-o", &display.name, "-s", &display.scale.to_string()]);
                None
            }
            Self::Window(window) => {
                ensure!(
                    !window.id.is_empty() && window.id.bytes().all(|byte| byte.is_ascii_hexdigit()),
                    "Isolated window capture requires a Hyprland foreign-toplevel identifier"
                );
                command.args(["-T", &window.id]);
                None
            }
        };
        command.arg("-");
        let data = bounded_output(command, MAX_FRAME_BYTES + 4096)?;
        let mut reader = ImageReader::with_format(std::io::Cursor::new(data), ImageFormat::Pnm);
        let mut limits = Limits::default();
        limits.max_image_width = Some(MAX_DIMENSION);
        limits.max_image_height = Some(MAX_DIMENSION);
        limits.max_alloc = Some(MAX_FRAME_BYTES);
        reader.limits(limits);
        let frame = reader
            .decode()
            .context("Invalid recording frame returned by grim")?
            .into_rgb8();
        if let Some((display, area)) = crop_after_capture {
            crop(&frame, display.rect, area)
        } else {
            Ok(frame)
        }
    }
}

impl Desktop {
    pub fn discover() -> Result<Self> {
        if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some() {
            return discover_hyprland();
        }
        if std::env::var_os("SWAYSOCK").is_some() {
            return discover_sway();
        }
        anyhow::bail!("Karuto could not find a Hyprland or Sway session")
    }

    pub fn display_at(&self, x: i32, y: i32) -> Option<&Display> {
        self.displays
            .iter()
            .find(|display| display.rect.contains_point(x, y))
    }

    pub fn freeze(&self) -> Result<FrozenDesktop> {
        let expected_bytes = self.displays.iter().try_fold(0, |total, display| {
            Ok::<u64, anyhow::Error>(total + display.estimated_bytes()?)
        })?;
        ensure!(
            expected_bytes <= MAX_FRAME_BYTES,
            "The displays exceed the 256 MiB freeze limit. Turn off Freeze Display or reduce the display resolution."
        );

        let mut remaining = MAX_FRAME_BYTES;
        let mut frames = Vec::with_capacity(self.displays.len());
        for display in &self.displays {
            let image = capture_display_with_cursor(display, false, remaining)?;
            remaining -= image.as_raw().len() as u64;
            frames.push(FrozenDisplay {
                display: display.clone(),
                image,
            });
        }
        Ok(FrozenDesktop { frames })
    }
}

impl Display {
    fn estimated_bytes(&self) -> Result<u64> {
        ensure!(
            self.scale.is_finite() && self.scale > 0.0,
            "Invalid scale for {}",
            self.name
        );
        let width = (f64::from(self.rect.width) * self.scale).ceil();
        let height = (f64::from(self.rect.height) * self.scale).ceil();
        ensure!(
            (1.0..=f64::from(MAX_DIMENSION)).contains(&width)
                && (1.0..=f64::from(MAX_DIMENSION)).contains(&height),
            "Invalid display dimensions for {}",
            self.name
        );
        Ok(width as u64 * height as u64 * 4)
    }
}

#[derive(Debug)]
pub struct FrozenDesktop {
    pub frames: Vec<FrozenDisplay>,
}

#[derive(Debug)]
pub struct FrozenDisplay {
    pub display: Display,
    pub image: RgbaImage,
}

impl FrozenDesktop {
    pub fn capture(&self, rect: Rect) -> Result<RgbaImage> {
        let frame = self
            .frames
            .iter()
            .find(|frame| frame.display.rect.contains(rect))
            .context("Choose a nonempty area within one display")?;
        crop(&frame.image, frame.display.rect, rect)
    }

    pub fn capture_window(&self, window: &Window) -> Result<RgbaImage> {
        self.capture(self.window_rect(window)?)
    }

    pub fn window_rect(&self, window: &Window) -> Result<Rect> {
        let mut displays = self
            .frames
            .iter()
            .filter_map(|frame| frame.display.rect.intersection(window.rect));
        let rect = displays
            .next()
            .context("The window is outside the frozen displays")?;
        ensure!(
            displays.next().is_none(),
            "Choose a window on one display or turn off Freeze Display"
        );
        Ok(rect)
    }
}

fn crop<P: image::Pixel<Subpixel = u8> + 'static>(
    image: &image::ImageBuffer<P, Vec<u8>>,
    display: Rect,
    rect: Rect,
) -> Result<image::ImageBuffer<P, Vec<u8>>> {
    ensure!(
        display.contains(rect),
        "Choose a nonempty area within one display"
    );
    let (left, right) = pixel_edges(rect.x, rect.width, display.x, display.width, image.width());
    let (top, bottom) = pixel_edges(
        rect.y,
        rect.height,
        display.y,
        display.height,
        image.height(),
    );
    Ok(image::imageops::crop_imm(image, left, top, right - left, bottom - top).to_image())
}

fn pixel_edges(
    origin: i32,
    length: u32,
    display_origin: i32,
    display_length: u32,
    pixels: u32,
) -> (u32, u32) {
    let start = (i64::from(origin) - i64::from(display_origin)) as u64;
    let pixels = u64::from(pixels);
    let display_length = u64::from(display_length);
    let leading = start * pixels / display_length;
    let trailing = ((start + u64::from(length)) * pixels).div_ceil(display_length);
    (leading as u32, trailing as u32)
}

fn capture_area_with_cursor(display: &Display, rect: Rect, cursor: bool) -> Result<RgbaImage> {
    ensure!(
        display.rect.contains(rect),
        "Choose a nonempty area within one display"
    );
    let image = capture_display_with_cursor(display, cursor, MAX_FRAME_BYTES)?;
    if display.rect == rect {
        return Ok(image);
    }
    crop(&image, display.rect, rect)
}

fn capture_display_with_cursor(display: &Display, cursor: bool, limit: u64) -> Result<RgbaImage> {
    ensure!(
        display.estimated_bytes()? <= limit,
        "Capture exceeds the available frame budget"
    );
    let scale = display.scale.to_string();
    grab(&["-o", &display.name, "-s", &scale], cursor, limit)
        .with_context(|| format!("Capture of {} failed", display.name))
}

fn capture_window_with_cursor(window: &Window, cursor: bool) -> Result<RgbaImage> {
    ensure!(
        !window.id.is_empty() && window.id.bytes().all(|byte| byte.is_ascii_hexdigit()),
        "Isolated window capture requires a Hyprland foreign-toplevel identifier"
    );
    grab(&["-T", &window.id], cursor, MAX_FRAME_BYTES)
        .with_context(|| format!("Isolated capture of {} failed", window.app))
}

fn grab(args: &[&str], cursor: bool, limit: u64) -> Result<RgbaImage> {
    let mut command = Command::new("grim");
    command.args(["-t", "png", "-l", "0"]);
    if cursor {
        command.arg("-c");
    }
    command.args(args).arg("-");
    let data = bounded_output(command, limit + 2 * 1024 * 1024)?;
    let mut reader = ImageReader::with_format(std::io::Cursor::new(data), ImageFormat::Png);
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_DIMENSION);
    limits.max_image_height = Some(MAX_DIMENSION);
    limits.max_alloc = Some(limit);
    reader.limits(limits);
    let image = reader
        .decode()
        .context("Invalid screenshot returned by grim")?;
    ensure!(
        u64::from(image.width()) * u64::from(image.height()) * 4 <= limit,
        "Capture exceeds the available frame budget"
    );
    Ok(image.into_rgba8())
}

#[derive(Deserialize)]
struct HyprDisplay {
    name: String,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    scale: f64,
    transform: u8,
    #[serde(default)]
    focused: bool,
    #[serde(default)]
    disabled: bool,
    #[serde(default)]
    #[serde(rename = "mirrorOf")]
    mirror_of: String,
}

impl HyprDisplay {
    fn bounds(&self) -> Option<Rect> {
        if self.disabled
            || !(self.mirror_of.is_empty() || self.mirror_of == "none")
            || !self.scale.is_finite()
            || self.scale <= 0.0
        {
            return None;
        }
        let (width, height) = if self.transform % 2 == 1 {
            (self.height, self.width)
        } else {
            (self.width, self.height)
        };
        let rect = Rect {
            x: self.x,
            y: self.y,
            width: (f64::from(width) / self.scale).round() as u32,
            height: (f64::from(height) / self.scale).round() as u32,
        };
        (rect.width > 0 && rect.height > 0).then_some(rect)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct HyprWindow {
    stable_id: Option<String>,
    address: String,
    mapped: bool,
    hidden: bool,
    visible: Option<bool>,
    at: (i32, i32),
    size: (i32, i32),
    class: String,
    title: String,
    pid: i32,
    floating: bool,
    #[serde(default, rename = "focusHistoryID")]
    focus_index: Option<i32>,
    #[serde(default)]
    fullscreen: u8,
    #[serde(default)]
    allowed_over_fullscreen: bool,
}

#[derive(Deserialize)]
struct CursorPosition {
    x: f64,
    y: f64,
}

fn discover_hyprland() -> Result<Desktop> {
    let (displays, mut clients, pointer) = match hypr_batch() {
        Ok((displays, clients, pointer)) => (displays, clients, Some(pointer)),
        Err(_) => (
            hypr_json("monitors")?,
            hypr_json("clients")?,
            hypr_json("cursorpos").ok(),
        ),
    };
    let mut displays: Vec<_> = displays
        .into_iter()
        .filter_map(|entry| {
            let rect = entry.bounds()?;
            Some((
                entry.focused,
                Display {
                    name: entry.name,
                    rect,
                    scale: entry.scale,
                },
            ))
        })
        .collect();
    displays.sort_by_key(|(focused, _)| !focused);
    let displays: Vec<_> = displays.into_iter().map(|(_, display)| display).collect();
    ensure!(
        !displays.is_empty(),
        "Hyprland reported no enabled displays"
    );

    clients.sort_by_key(|entry| {
        (
            !entry.allowed_over_fullscreen,
            entry.fullscreen == 0,
            !entry.floating,
            entry
                .focus_index
                .filter(|index| *index >= 0)
                .unwrap_or(i32::MAX),
        )
    });
    let windows = clients
        .into_iter()
        .filter_map(|entry| {
            if !entry.mapped
                || entry.hidden
                || entry.visible == Some(false)
                || entry.pid == std::process::id() as i32
                || entry.size.0 < 1
                || entry.size.1 < 1
            {
                return None;
            }
            let rect = Rect {
                x: entry.at.0,
                y: entry.at.1,
                width: entry.size.0 as u32,
                height: entry.size.1 as u32,
            };
            if !displays
                .iter()
                .any(|display| display.rect.intersection(rect).is_some())
            {
                return None;
            }
            // 0.57 exposes the exact identifier emitted by ext_foreign_toplevel_list.
            // An older compositor address can still name a visible frozen selection.
            let id = entry.stable_id.unwrap_or(entry.address);
            Some(Window {
                id,
                app: entry.class,
                title: entry.title,
                rect,
            })
        })
        .collect();
    let pointer = pointer.map_or_else(
        || center(displays[0].rect),
        |position| (position.x.floor() as i32, position.y.floor() as i32),
    );
    Ok(Desktop {
        displays,
        windows,
        pointer,
    })
}

fn hypr_batch() -> Result<(Vec<HyprDisplay>, Vec<HyprWindow>, CursorPosition)> {
    let mut command = Command::new("hyprctl");
    command.args(["--batch", "j/monitors ; j/clients ; j/cursorpos"]);
    let data = bounded_output(command, 3 * MAX_HYPR_REPLY_BYTES)?;
    parse_hypr_batch(&data)
}

fn parse_hypr_batch(data: &[u8]) -> Result<(Vec<HyprDisplay>, Vec<HyprWindow>, CursorPosition)> {
    // hyprctl writes one complete JSON document per subcommand.
    let mut json = serde_json::Deserializer::from_slice(data);
    let displays = Vec::deserialize(&mut json).context("Invalid Hyprland batched monitors")?;
    let windows = Vec::deserialize(&mut json).context("Invalid Hyprland batched clients")?;
    let pointer =
        CursorPosition::deserialize(&mut json).context("Invalid Hyprland batched cursor")?;
    json.end()
        .context("Unexpected remaining Hyprland batch data")?;
    Ok((displays, windows, pointer))
}

fn hypr_json<T: for<'de> Deserialize<'de>>(operation: &str) -> Result<T> {
    let mut command = Command::new("hyprctl");
    command.args(["-j", operation]);
    let data = bounded_output(command, MAX_HYPR_REPLY_BYTES)?;
    serde_json::from_slice(&data).with_context(|| format!("Invalid Hyprland {operation} response"))
}

#[derive(Deserialize)]
struct SwayDisplay {
    name: String,
    active: bool,
    focused: bool,
    scale: f64,
    rect: SwayRect,
}

#[derive(Deserialize)]
struct SwayRect {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
}

fn discover_sway() -> Result<Desktop> {
    let mut command = Command::new("swaymsg");
    command.args(["-r", "-t", "get_outputs"]);
    let data = bounded_output(command, 1024 * 1024)?;
    let mut displays: Vec<SwayDisplay> =
        serde_json::from_slice(&data).context("Invalid Sway output response")?;
    displays.retain(|entry| entry.active && entry.rect.width > 0 && entry.rect.height > 0);
    displays.sort_by_key(|entry| !entry.focused);
    let displays: Vec<_> = displays
        .into_iter()
        .map(|entry| Display {
            name: entry.name,
            rect: Rect {
                x: entry.rect.x,
                y: entry.rect.y,
                width: entry.rect.width,
                height: entry.rect.height,
            },
            scale: entry.scale,
        })
        .collect();
    ensure!(!displays.is_empty(), "Sway reported no enabled displays");
    let pointer = center(displays[0].rect);
    Ok(Desktop {
        displays,
        windows: Vec::new(),
        pointer,
    })
}

fn center(rect: Rect) -> (i32, i32) {
    (
        (i64::from(rect.x) + i64::from(rect.width / 2)) as i32,
        (i64::from(rect.y) + i64::from(rect.height / 2)) as i32,
    )
}

fn bounded_output(mut command: Command, limit: u64) -> Result<Vec<u8>> {
    bounded_output_with_input(&mut command, limit, None, COMMAND_TIMEOUT)
}

fn bounded_output_with_input(
    command: &mut Command,
    limit: u64,
    input: Option<Vec<u8>>,
    timeout: Duration,
) -> Result<Vec<u8>> {
    let program = command.get_program().to_string_lossy().into_owned();
    let stdin = if input.is_some() {
        Stdio::piped()
    } else {
        Stdio::null()
    };
    let mut child = command
        .stdin(stdin)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .with_context(|| format!("Could not start {program}"))?;
    let input_writer = input.map(|bytes| {
        let mut stdin = child.stdin.take().expect("piped stdin");
        thread::spawn(move || stdin.write_all(&bytes))
    });
    let stdout = child.stdout.take().expect("piped stdout");
    let stderr = child.stderr.take().expect("piped stderr");
    let stderr_reader = thread::spawn(move || read_bounded(stderr, 64 * 1024));
    let stdout_reader = thread::spawn(move || read_bounded(stdout, limit));
    let start = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if start.elapsed() < timeout => thread::sleep(Duration::from_millis(2)),
            result => {
                let _ = child.kill();
                let _ = child.wait();
                result?;
                anyhow::bail!("{program} did not respond within {timeout:?}");
            }
        }
    };
    let error = stderr_reader
        .join()
        .map_err(|_| anyhow::anyhow!("Could not read {program} diagnostics"))??;
    let output = stdout_reader
        .join()
        .map_err(|_| anyhow::anyhow!("Could not read {program} output"))?;
    ensure!(
        status.success(),
        "{program} failed ({status}): {}",
        String::from_utf8_lossy(&error).trim()
    );
    if let Some(writer) = input_writer {
        writer
            .join()
            .map_err(|_| anyhow::anyhow!("Could not write {program} input"))??;
    }
    output.with_context(|| format!("Could not read {program} output"))
}

fn read_bounded(reader: impl Read, limit: u64) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    reader.take(limit + 1).read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() as u64 <= limit,
        "Output exceeded its byte limit"
    );
    Ok(bytes)
}

fn encode_png(image: &RgbaImage, writer: impl Write) -> Result<()> {
    PngEncoder::new_with_quality(writer, CompressionType::Fast, FilterType::Adaptive)
        .write_image(
            image.as_raw(),
            image.width(),
            image.height(),
            image::ExtendedColorType::Rgba8,
        )
        .context("Could not encode PNG")
}

pub fn save_png(image: &RgbaImage, destination: &Path) -> Result<()> {
    let temporary = PendingOutput::new(destination)?;
    {
        let mut writer = BufWriter::new(OpenOptions::new().write(true).open(temporary.path())?);
        encode_png(image, &mut writer)?;
        writer.flush()?;
    }
    temporary.publish(destination)
}

pub fn copy_file(source: &Path, destination: &Path) -> Result<()> {
    let temporary = PendingOutput::new(destination)?;
    let mut input = File::open(source)
        .with_context(|| format!("Could not open capture at {}", source.display()))?;
    let mut output = OpenOptions::new().write(true).open(temporary.path())?;
    std::io::copy(&mut input, &mut output)?;
    temporary.publish(destination)
}

pub fn copy_png(image: &RgbaImage) -> Result<()> {
    ensure!(
        image.as_raw().len() as u64 <= MAX_CLIPBOARD_BYTES,
        "This image is too large for the clipboard. Save it to a file instead."
    );
    let mut bytes = Vec::new();
    encode_png(image, &mut bytes)?;
    ensure!(
        bytes.len() as u64 <= MAX_CLIPBOARD_BYTES,
        "This image is too large for the clipboard. Save it to a file instead."
    );
    copy_to_clipboard("image/png", &bytes)
}

fn copy_to_clipboard(mime_type: &str, bytes: &[u8]) -> Result<()> {
    let mut child = Command::new("wl-copy")
        .args(["--type", mime_type])
        .stdin(Stdio::piped())
        .spawn()
        .context("Could not start wl-copy")?;
    let write = child.stdin.take().expect("piped stdin").write_all(bytes);
    let status = child.wait().context("Could not complete clipboard copy")?;
    ensure!(
        status.success(),
        "wl-copy could not write to the Wayland clipboard ({status})"
    );
    write.context("Could not pass capture data to wl-copy")
}

/// A private same-directory file makes publishing atomic and keeps concurrent
/// captures from overwriting a destination chosen by another process.
struct PendingOutput(PathBuf);

impl PendingOutput {
    fn new(destination: &Path) -> Result<Self> {
        use std::os::unix::fs::OpenOptionsExt;
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let parent = destination
            .parent()
            .context("The destination has no parent directory")?;
        for _ in 0..64 {
            let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
            let path = parent.join(format!(".karuto-{}-{id}.partial", std::process::id()));
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&path)
            {
                Ok(_) => return Ok(Self(path)),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(error) => {
                    return Err(error)
                        .with_context(|| format!("Could not open output in {}", parent.display()));
                }
            }
        }
        anyhow::bail!(
            "Could not create a temporary capture file in {}",
            parent.display()
        )
    }

    fn path(&self) -> &Path {
        &self.0
    }

    fn publish(self, destination: &Path) -> Result<()> {
        fs::hard_link(&self.0, destination)
            .with_context(|| format!("Could not save {}", destination.display()))
    }
}

impl Drop for PendingOutput {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::Rgba;

    fn rect(x: i32, y: i32, width: u32, height: u32) -> Rect {
        Rect {
            x,
            y,
            width,
            height,
        }
    }

    #[test]
    fn hypr_batch_parses_complete_documents_and_rejects_incomplete_replies() {
        let (displays, windows, cursor) =
            parse_hypr_batch(b"[] \n[] {\"x\":-20.5,\"y\":100.25}\n").unwrap();
        assert!(displays.is_empty());
        assert!(windows.is_empty());
        assert_eq!((cursor.x, cursor.y), (-20.5, 100.25));
        assert!(parse_hypr_batch(b"[] []").is_err());
        assert!(parse_hypr_batch(b"[] [] {\"x\":0,\"y\":0} ok").is_err());
    }

    #[test]
    fn fractional_crop_uses_frame_pixels_and_display_origin() {
        let desktop = FrozenDesktop {
            frames: vec![FrozenDisplay {
                display: Display {
                    name: "left".into(),
                    rect: rect(-20, 100, 20, 10),
                    scale: 1.5,
                },
                image: RgbaImage::from_fn(30, 15, |x, y| Rgba([x as u8, y as u8, 42, 255])),
            }],
        };
        let image = desktop.capture(rect(-19, 101, 2, 3)).unwrap();
        assert_eq!(image.dimensions(), (4, 5));
        assert_eq!(*image.get_pixel(0, 0), Rgba([1, 1, 42, 255]));
        assert_eq!(*image.get_pixel(3, 4), Rgba([4, 5, 42, 255]));
        assert!(desktop.capture(rect(-1, 105, 2, 1)).is_err());
    }

    #[test]
    fn frozen_windows_clip_offscreen_pixels_and_reject_spanning_displays() {
        let desktop = FrozenDesktop {
            frames: vec![
                FrozenDisplay {
                    display: Display {
                        name: "left".into(),
                        rect: rect(-5, 0, 5, 5),
                        scale: 1.0,
                    },
                    image: RgbaImage::from_pixel(5, 5, Rgba([6, 8, 20, 255])),
                },
                FrozenDisplay {
                    display: Display {
                        name: "right".into(),
                        rect: rect(0, 0, 5, 5),
                        scale: 2.0,
                    },
                    image: RgbaImage::from_pixel(10, 10, Rgba([0, 80, 180, 255])),
                },
            ],
        };
        let mut window = Window {
            id: "1a".into(),
            title: "Fixture".into(),
            app: "fixture".into(),
            rect: rect(2, 3, 5, 4),
        };
        let image = desktop.capture_window(&window).unwrap();
        assert_eq!(image.dimensions(), (6, 4));
        assert_eq!(*image.get_pixel(0, 0), Rgba([0, 80, 180, 255]));
        window.rect = rect(-1, 1, 2, 3);
        assert!(desktop.capture_window(&window).is_err());
    }

    #[test]
    fn publication_refuses_to_replace_a_competing_capture() {
        let destination = std::env::temp_dir().join(format!(
            "karuto-publication-test-{}.png",
            std::process::id()
        ));
        let first_image = RgbaImage::from_pixel(1, 1, Rgba([6, 8, 20, 255]));
        let second_image = RgbaImage::from_pixel(1, 1, Rgba([0, 80, 180, 255]));
        save_png(&first_image, &destination).unwrap();
        assert!(save_png(&second_image, &destination).is_err());
        let stored = image::open(&destination).unwrap().into_rgba8();
        fs::remove_file(&destination).unwrap();
        assert_eq!(stored, first_image);
    }
}
