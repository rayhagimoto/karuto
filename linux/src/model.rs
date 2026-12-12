use serde::{Deserialize, Serialize};
use std::env;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

pub const TIMER_DELAYS: [u32; 5] = [0, 1, 3, 5, 10];
pub const SHADE_OPACITY: f32 = 0.34;
pub const HANDLE_SIZE: f32 = 6.0;

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Point {
    pub x: f32,
    pub y: f32,
}

impl Point {
    pub const fn new(x: f32, y: f32) -> Self {
        Self { x, y }
    }

    fn delta(self, origin: Self) -> Self {
        Self::new(self.x - origin.x, self.y - origin.y)
    }

    fn clamped(self, rect: Rect) -> Self {
        Self::new(
            self.x.clamp(rect.x, rect.right()),
            self.y.clamp(rect.y, rect.bottom()),
        )
    }
}

/// Logical coordinates, with the origin at the top left.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

impl Rect {
    pub const fn new(x: f32, y: f32, width: f32, height: f32) -> Self {
        Self {
            x,
            y,
            width,
            height,
        }
    }

    pub fn from_points(start: Point, end: Point) -> Self {
        Self::new(
            start.x.min(end.x),
            start.y.min(end.y),
            (start.x - end.x).abs(),
            (start.y - end.y).abs(),
        )
    }

    pub fn right(self) -> f32 {
        self.x + self.width
    }

    pub fn bottom(self) -> f32 {
        self.y + self.height
    }

    pub fn center(self) -> Point {
        Point::new(self.x + self.width / 2.0, self.y + self.height / 2.0)
    }

    pub fn contains(self, point: Point) -> bool {
        point.x >= self.x && point.x < self.right() && point.y >= self.y && point.y < self.bottom()
    }

    pub fn intersection(self, other: Self) -> Option<Self> {
        let x = self.x.max(other.x);
        let y = self.y.max(other.y);
        let width = self.right().min(other.right()) - x;
        let height = self.bottom().min(other.bottom()) - y;
        (width > 0.0 && height > 0.0).then_some(Self::new(x, y, width, height))
    }

    pub fn moved(self, delta: Point, within: Self) -> Self {
        let width = self.width.min(within.width);
        let height = self.height.min(within.height);
        Self::new(
            (self.x + delta.x).clamp(within.x, within.right() - width),
            (self.y + delta.y).clamp(within.y, within.bottom() - height),
            width,
            height,
        )
    }

    pub fn integral(self) -> Self {
        let x = self.x.floor();
        let y = self.y.floor();
        Self::new(x, y, self.right().ceil() - x, self.bottom().ceil() - y)
    }

    pub fn handles(self) -> [Point; 8] {
        let center = self.center();
        let right = self.right();
        let bottom = self.bottom();
        [
            Point::new(self.x, self.y),
            Point::new(center.x, self.y),
            Point::new(right, self.y),
            Point::new(right, center.y),
            Point::new(right, bottom),
            Point::new(center.x, bottom),
            Point::new(self.x, bottom),
            Point::new(self.x, center.y),
        ]
    }

    pub fn handle_at(self, point: Point) -> Option<Handle> {
        self.handle_with_slop(point, 8.0).or_else(|| {
            let outside = Self::new(
                self.x - 5.0,
                self.y - 5.0,
                self.width + 10.0,
                self.height + 10.0,
            );
            if !outside.contains(point) {
                return None;
            }
            if (self.x - point.x).abs() <= 5.0 {
                Some(Handle::Left)
            } else if (self.right() - point.x).abs() <= 5.0 {
                Some(Handle::Right)
            } else if (self.y - point.y).abs() <= 5.0 {
                Some(Handle::Top)
            } else if (self.bottom() - point.y).abs() <= 5.0 {
                Some(Handle::Bottom)
            } else {
                None
            }
        })
    }

    fn handle_with_slop(self, point: Point, slop: f32) -> Option<Handle> {
        self.handles()
            .into_iter()
            .zip(Handle::ALL)
            .filter_map(|(handle_point, handle)| {
                let delta = point.delta(handle_point);
                (delta.x.abs() <= slop && delta.y.abs() <= slop)
                    .then_some((handle, delta.x * delta.x + delta.y * delta.y))
            })
            .min_by(|a, b| a.1.total_cmp(&b.1))
            .map(|(handle, _)| handle)
    }

    fn valid_area(self) -> bool {
        self.width >= 2.0 && self.height >= 2.0
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Handle {
    TopLeft,
    Top,
    TopRight,
    Right,
    BottomRight,
    Bottom,
    BottomLeft,
    Left,
}

impl Handle {
    const ALL: [Self; 8] = [
        Self::TopLeft,
        Self::Top,
        Self::TopRight,
        Self::Right,
        Self::BottomRight,
        Self::Bottom,
        Self::BottomLeft,
        Self::Left,
    ];

    fn left(self) -> bool {
        matches!(self, Self::TopLeft | Self::Left | Self::BottomLeft)
    }

    fn right(self) -> bool {
        matches!(self, Self::TopRight | Self::Right | Self::BottomRight)
    }

    fn top(self) -> bool {
        matches!(self, Self::TopLeft | Self::Top | Self::TopRight)
    }

    fn bottom(self) -> bool {
        matches!(self, Self::BottomLeft | Self::Bottom | Self::BottomRight)
    }

    fn resize(self, rect: Rect, point: Point) -> Rect {
        let left = if self.left() { point.x } else { rect.x };
        let top = if self.top() { point.y } else { rect.y };
        let right = if self.right() { point.x } else { rect.right() };
        let bottom = if self.bottom() {
            point.y
        } else {
            rect.bottom()
        };
        Rect::from_points(Point::new(left, top), Point::new(right, bottom))
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Mode {
    #[default]
    Snapshot,
    Record,
}

impl Mode {
    pub fn supports(self, region: Region) -> bool {
        self == Self::Snapshot || region != Region::Scrolling
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Region {
    #[default]
    Area,
    Fullscreen,
    Window,
    Scrolling,
}

impl Region {
    pub fn shortcut(key: &str) -> Option<Self> {
        match key {
            "1" => Some(Self::Area),
            "2" => Some(Self::Fullscreen),
            "3" => Some(Self::Window),
            "4" => Some(Self::Scrolling),
            _ => None,
        }
    }

    pub fn uses_area(self) -> bool {
        matches!(self, Self::Area | Self::Scrolling)
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct CapturePreferences {
    pub region: Region,
    pub delay_seconds: u32,
    pub instant_capture: bool,
}

impl CapturePreferences {
    fn normalize(&mut self) {
        if self.region == Region::Scrolling {
            self.region = Region::Area;
        }
        if !TIMER_DELAYS.contains(&self.delay_seconds) {
            self.delay_seconds = 0;
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Appearance {
    #[default]
    System,
    Light,
    Dark,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct RecordingPreferences {
    pub fps: u32,
    pub quality: RecordingQuality,
    pub cursor: bool,
    pub microphone: bool,
    pub system_audio: bool,
}

impl Default for RecordingPreferences {
    fn default() -> Self {
        Self {
            fps: 30,
            quality: RecordingQuality::default(),
            cursor: true,
            microphone: false,
            system_audio: false,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RecordingQuality {
    #[default]
    Balanced,
    LargerFile,
    Native,
    SmallerFile,
}

impl RecordingQuality {
    pub fn label(self) -> &'static str {
        match self {
            Self::Balanced => "Balanced",
            Self::LargerFile => "Larger file",
            Self::Native => "Native",
            Self::SmallerFile => "Smaller file",
        }
    }

    pub fn next(self) -> Self {
        match self {
            Self::Balanced => Self::LargerFile,
            Self::LargerFile => Self::Native,
            Self::Native => Self::SmallerFile,
            Self::SmallerFile => Self::Balanced,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Preferences {
    pub snapshot: CapturePreferences,
    pub record: CapturePreferences,
    pub recording: RecordingPreferences,
    pub appearance: Appearance,
    pub save_folder: PathBuf,
    pub auto_save: bool,
    pub auto_copy: bool,
    pub preview: bool,
    pub preview_auto_dismiss: bool,
    pub preview_dismiss_delay: u32,
    pub freeze_display: bool,
    pub toolbar_scale: f32,
    pub palette_scale: f32,
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            snapshot: CapturePreferences::default(),
            record: CapturePreferences::default(),
            recording: RecordingPreferences::default(),
            appearance: Appearance::System,
            save_folder: default_save_folder(),
            auto_save: false,
            auto_copy: true,
            preview: true,
            preview_auto_dismiss: false,
            preview_dismiss_delay: 5,
            freeze_display: false,
            toolbar_scale: 1.0,
            palette_scale: 1.0,
        }
    }
}

impl Preferences {
    pub fn load() -> Self {
        Self::read_from(&config_dir().join("karuto/preferences.json"))
    }

    fn read_from(path: &Path) -> Self {
        let mut preferences: Self = fs::read(path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        preferences.normalize();
        preferences
    }

    pub fn save_changes(&self, previous: &Self) -> io::Result<()> {
        self.save_changes_to(previous, &config_dir().join("karuto/preferences.json"))
    }

    fn save_changes_to(&self, previous: &Self, path: &Path) -> io::Result<()> {
        if self == previous {
            return Ok(());
        }
        let parent = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
        fs::create_dir_all(parent)?;
        let lock = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(path.with_extension("lock"))?;
        lock.lock()?;
        let saved = Self::read_from(path);
        let mut merged = saved.clone();
        macro_rules! merge_fields {
            ($($($field:ident).+),+ $(,)?) => {
                $(
                    merge_field(&mut merged.$($field).+, &previous.$($field).+, &self.$($field).+);
                )+
            };
        }
        merge_fields!(
            snapshot.region,
            snapshot.delay_seconds,
            snapshot.instant_capture,
            record.region,
            record.delay_seconds,
            record.instant_capture,
            recording.fps,
            recording.quality,
            recording.cursor,
            recording.microphone,
            recording.system_audio,
            appearance,
            save_folder,
            auto_save,
            auto_copy,
            preview,
            preview_auto_dismiss,
            preview_dismiss_delay,
            freeze_display,
            toolbar_scale,
            palette_scale,
        );
        if merged != saved {
            merged.save_to(path)?;
        }
        Ok(())
    }

    fn save_to(&self, path: &Path) -> io::Result<()> {
        static WRITE_ID: AtomicU64 = AtomicU64::new(0);
        let parent = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
        fs::create_dir_all(parent)?;
        let mut preferences = self.clone();
        preferences.normalize();
        let formatted = serde_json::to_vec_pretty(&preferences)?;
        let id = WRITE_ID.fetch_add(1, Ordering::Relaxed);
        let pending = parent.join(format!(".preferences-{}-{id}.tmp", std::process::id()));
        let mut file = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&pending)?;
        let result = (|| {
            file.write_all(&formatted)?;
            file.write_all(b"\n")?;
            file.sync_all()?;
            fs::rename(&pending, path)
        })();
        if result.is_err() {
            let _ = fs::remove_file(pending);
        }
        result
    }

    fn normalize(&mut self) {
        self.snapshot.normalize();
        self.record.normalize();
        if ![30, 60, 120].contains(&self.recording.fps) {
            self.recording.fps = RecordingPreferences::default().fps;
        }
        self.toolbar_scale = snap_scale(self.toolbar_scale);
        self.palette_scale = snap_scale(self.palette_scale);
        self.preview_dismiss_delay = self.preview_dismiss_delay.clamp(1, 300);
        if self.save_folder.as_os_str().is_empty() {
            self.save_folder = default_save_folder();
        }
    }

    pub fn capture(&self, mode: Mode) -> &CapturePreferences {
        match mode {
            Mode::Snapshot => &self.snapshot,
            Mode::Record => &self.record,
        }
    }

    fn capture_mut(&mut self, mode: Mode) -> &mut CapturePreferences {
        match mode {
            Mode::Snapshot => &mut self.snapshot,
            Mode::Record => &mut self.record,
        }
    }
}

fn merge_field<T: Clone + PartialEq>(stored: &mut T, previous: &T, current: &T) {
    if current != previous {
        stored.clone_from(current);
    }
}

pub fn snap_scale(value: f32) -> f32 {
    if !value.is_finite() {
        return 1.0;
    }
    ((2.0 * value.clamp(0.25, 4.0).log2()).round() / 2.0).exp2()
}

fn home_dir() -> PathBuf {
    env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
}

fn config_dir() -> PathBuf {
    env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home_dir().join(".config"))
}

fn state_dir() -> PathBuf {
    env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home_dir().join(".local/state"))
}

fn default_save_folder() -> PathBuf {
    let home = home_dir();
    let configured = fs::read_to_string(config_dir().join("user-dirs.dirs"))
        .ok()
        .and_then(|file| {
            let value = file
                .lines()
                .find_map(|line| line.trim().strip_prefix("XDG_PICTURES_DIR="))?;
            let value = value.trim().strip_prefix('"')?.strip_suffix('"')?;
            if value == "$HOME" || value == "${HOME}" {
                return Some(home.clone());
            }
            if let Some(relative) = value
                .strip_prefix("$HOME/")
                .or_else(|| value.strip_prefix("${HOME}/"))
            {
                return Some(home.join(relative));
            }
            let path = PathBuf::from(value);
            path.is_absolute().then_some(path)
        });
    configured
        .unwrap_or_else(|| home.join("Pictures"))
        .join("Karuto")
}

pub type Color = [u8; 3];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Theme {
    pub panel: Color,
    pub foreground: Color,
    pub muted: Color,
    pub accent: Color,
    pub border: Color,
    pub selected: Color,
    pub accent_text: Color,
}

impl Theme {
    pub fn load(appearance: Appearance) -> Self {
        Self::reload(appearance, None)
    }

    /// Keep the current system colors while Omarchy replaces the active theme directory.
    pub fn reload(appearance: Appearance, previous: Option<Self>) -> Self {
        match appearance {
            Appearance::Light => Self::new([245, 245, 247], [28, 29, 34], [34, 101, 192]),
            Appearance::Dark => Self::dark(),
            Appearance::System => Self::omarchy(&state_dir(), &config_dir())
                .or(previous)
                .unwrap_or_else(Self::dark),
        }
    }

    fn omarchy(state: &Path, config: &Path) -> Option<Self> {
        [state, config].into_iter().find_map(|directory| {
            let source =
                fs::read_to_string(directory.join("omarchy/current/theme/colors.toml")).ok()?;
            Self::parse(&source)
        })
    }

    fn dark() -> Self {
        Self::new([26, 27, 38], [192, 202, 245], [122, 162, 247])
    }

    fn parse(source: &str) -> Option<Self> {
        let mut background = None;
        let mut foreground = None;
        let mut accent = None;
        let mut blue = None;
        let mut color4 = None;
        for line in source.lines() {
            let line = line.trim();
            if line.starts_with('[') {
                break;
            }
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            let value = value.trim_start();
            let Some(quote @ ('\'' | '"')) = value.chars().next() else {
                continue;
            };
            let Some((rgb, _)) = value[1..].split_once(quote) else {
                continue;
            };
            let color = parse_color(rgb);
            match key.trim() {
                "background" => background = color,
                "foreground" => foreground = color,
                "accent" => accent = color,
                "blue" => blue = color,
                "color4" => color4 = color,
                _ => {}
            }
        }
        Some(Self::new(
            background?,
            foreground?,
            accent.or(blue).or(color4)?,
        ))
    }

    fn new(panel: Color, foreground: Color, accent: Color) -> Self {
        let accent_text = if luminance(accent) >= 0.179 {
            [0; 3]
        } else {
            [255; 3]
        };
        Self {
            panel,
            foreground,
            muted: mix(panel, foreground, 0.72),
            accent,
            border: mix(panel, foreground, 0.26),
            selected: mix(panel, accent, 0.25),
            accent_text,
        }
    }
}

fn parse_color(hex: &str) -> Option<Color> {
    let hex = hex.strip_prefix('#')?;
    if hex.len() != 6 || !hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return None;
    }
    Some([
        u8::from_str_radix(&hex[0..2], 16).ok()?,
        u8::from_str_radix(&hex[2..4], 16).ok()?,
        u8::from_str_radix(&hex[4..6], 16).ok()?,
    ])
}

fn mix(background: Color, foreground: Color, foreground_weight: f32) -> Color {
    std::array::from_fn(|i| {
        let a = f32::from(background[i]);
        let b = f32::from(foreground[i]);
        (a + (b - a) * foreground_weight).round() as u8
    })
}

fn luminance(rgb: Color) -> f32 {
    let [r, g, b] = rgb.map(|channel| {
        let value = f32::from(channel) / 255.0;
        if value <= 0.04045 {
            value / 12.92
        } else {
            ((value + 0.055) / 1.055).powf(2.4)
        }
    });
    r * 0.2126 + g * 0.7152 + b * 0.0722
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum DragKind {
    New,
    Move,
    Resize(Handle),
}

#[derive(Debug, Clone, Copy)]
struct Drag {
    kind: DragKind,
    start: Point,
    original: Option<Rect>,
    suggestion: Option<Rect>,
    moved: bool,
}

#[derive(Debug)]
pub struct Selection {
    pub bounds: Rect,
    pub rect: Option<Rect>,
    pub suggestion: Option<Rect>,
    pub region: Region,
    pub mode: Mode,
    pub toolbar_visible: bool,
    pub stage_area: bool,
    pub ocr_enabled: bool,
    pub preferences: Preferences,
    pub editor: Editor,
    drag: Option<Drag>,
    automatic_toolbar_visibility: bool,
}

impl Selection {
    pub fn new(bounds: Rect, mut preferences: Preferences) -> Self {
        preferences.normalize();
        Self {
            bounds,
            region: preferences.snapshot.region,
            preferences,
            rect: None,
            suggestion: None,
            mode: Mode::Snapshot,
            toolbar_visible: true,
            stage_area: false,
            ocr_enabled: false,
            editor: Editor::default(),
            drag: None,
            automatic_toolbar_visibility: true,
        }
    }

    pub fn set_region(&mut self, region: Region) {
        if !self.mode.supports(region) || (self.region == region && self.drag.is_none()) {
            return;
        }
        self.cancel_drag();
        let old_region = self.region;
        self.region = region;
        if region != Region::Scrolling {
            self.preferences.capture_mut(self.mode).region = region;
        }
        let keep_rect = region == Region::Scrolling
            || (old_region == Region::Scrolling && region == Region::Area);
        self.reset_target(keep_rect);
    }

    pub fn set_mode(&mut self, mode: Mode) {
        if mode == self.mode {
            return;
        }
        self.cancel_drag();
        let preserve = self.rect.is_some();
        self.mode = mode;
        self.region = if mode.supports(self.region) {
            self.region
        } else {
            Region::Area
        };
        self.reset_target(preserve);
    }

    fn reset_target(&mut self, preserve: bool) {
        if !preserve {
            self.rect = None;
        }
        self.suggestion = None;
        self.stage_area = preserve && self.region == Region::Area;
        self.editor.clear();
        self.update_toolbar_visibility();
    }

    pub fn timer(&self) -> u32 {
        self.preferences.capture(self.mode).delay_seconds
    }

    pub fn set_timer(&mut self, seconds: u32) {
        if TIMER_DELAYS.contains(&seconds) {
            self.preferences.capture_mut(self.mode).delay_seconds = seconds;
        }
    }

    pub fn instant_capture(&self) -> bool {
        self.preferences.capture(self.mode).instant_capture
    }

    pub fn toggle_instant_capture(&mut self) {
        let capture = self.preferences.capture_mut(self.mode);
        capture.instant_capture = !capture.instant_capture;
        self.stage_area = false;
    }

    pub fn freeze_display(&self) -> bool {
        self.mode == Mode::Snapshot
            && self.region != Region::Scrolling
            && self.timer() == 0
            && self.preferences.freeze_display
    }

    pub fn captures_text(&self) -> bool {
        self.ocr_enabled && self.mode == Mode::Snapshot && self.region != Region::Scrolling
    }

    pub fn toggle_ocr(&mut self) {
        if self.mode != Mode::Snapshot || self.region == Region::Scrolling {
            return;
        }
        self.ocr_enabled = !self.ocr_enabled;
        if self.ocr_enabled {
            self.suggestion = None;
            self.select_tool(Tool::Select);
        }
    }

    pub fn can_annotate(&self) -> bool {
        self.mode == Mode::Snapshot
            && self.region == Region::Area
            && self.rect.is_some()
            && (!self.instant_capture() || self.stage_area || self.captures_text())
    }

    pub fn toggle_toolbar(&mut self) {
        self.automatic_toolbar_visibility = false;
        self.toolbar_visible = !self.toolbar_visible;
    }

    pub fn select_tool(&mut self, tool: Tool) {
        if tool == Tool::Select || (self.can_annotate() && !self.captures_text()) {
            self.editor.select_tool(tool);
            self.update_toolbar_visibility();
        }
    }

    fn update_toolbar_visibility(&mut self) {
        if self.automatic_toolbar_visibility {
            self.toolbar_visible = self.editor.tool == Tool::Select;
        }
    }

    pub fn is_dragging(&self) -> bool {
        self.drag.is_some()
    }

    pub fn set_suggestion(&mut self, suggestion: Option<Rect>) {
        if self.rect.is_none()
            && self.drag.is_none()
            && !(self.captures_text() && self.region == Region::Area)
        {
            self.suggestion = suggestion.and_then(|rect| rect.intersection(self.bounds));
        }
    }

    pub fn begin_drag(&mut self, point: Point) {
        if !self.region.uses_area() || !self.bounds.contains(point) {
            return;
        }
        let kind = self.rect.map_or(DragKind::New, |rect| {
            if let Some(handle) = rect.handle_at(point) {
                DragKind::Resize(handle)
            } else if rect.contains(point) {
                DragKind::Move
            } else {
                DragKind::New
            }
        });
        self.drag = Some(Drag {
            kind,
            start: point,
            original: self.rect,
            suggestion: self.suggestion.filter(|rect| rect.contains(point)),
            moved: false,
        });
    }

    pub fn update_drag(&mut self, point: Point) {
        let Some(drag) = self.drag.as_mut() else {
            return;
        };
        let delta = point.delta(drag.start);
        if !drag.moved && delta.x.abs() < 2.0 && delta.y.abs() < 2.0 {
            return;
        }
        drag.moved = true;
        self.suggestion = None;
        let rect = match (drag.kind, drag.original) {
            (DragKind::Move, Some(rect)) => rect.moved(delta, self.bounds),
            (DragKind::Resize(handle), Some(rect)) => handle.resize(rect, point),
            _ => Rect::from_points(drag.start, point),
        };
        self.rect = rect
            .integral()
            .intersection(self.bounds)
            .filter(|rect| rect.valid_area());
    }

    /// Commit the final pointer position. Returns whether the area should capture immediately.
    pub fn release_drag(&mut self, point: Point) -> bool {
        self.update_drag(point);
        let Some(drag) = self.drag.take() else {
            return false;
        };
        if !drag.moved {
            if self.captures_text() {
                return false;
            }
            self.rect = match drag.kind {
                DragKind::New => drag.suggestion.filter(|rect| rect.valid_area()),
                _ => drag.original,
            };
        }
        if drag.kind == DragKind::New || self.rect.is_none() {
            self.editor.clear();
            self.update_toolbar_visibility();
        } else if let (DragKind::Resize(_), Some(original), Some(next)) =
            (drag.kind, drag.original, self.rect)
        {
            self.editor
                .offset(Point::new(original.x - next.x, original.y - next.y));
        }
        if self.rect.is_some() {
            self.suggestion = None;
        }
        (drag.moved || drag.suggestion.is_some())
            && self.rect.is_some()
            && self.region == Region::Area
            && self.instant_capture()
            && !self.stage_area
            && !self.captures_text()
    }

    pub fn cancel_drag(&mut self) {
        if let Some(drag) = self.drag.take() {
            self.rect = drag.original;
            self.suggestion = drag.suggestion;
        }
    }

    pub fn apply_dimensions(&mut self, width: f32, height: f32) {
        if !self.region.uses_area()
            || !width.is_finite()
            || !height.is_finite()
            || !self.bounds.valid_area()
        {
            return;
        }
        let Some(rect) = self.rect else { return };
        let width = width.round().clamp(2.0, self.bounds.width);
        let height = height.round().clamp(2.0, self.bounds.height);
        let next = Rect::new(rect.x, rect.y, width, height).moved(Point::default(), self.bounds);
        self.editor
            .offset(Point::new(rect.x - next.x, rect.y - next.y));
        self.rect = Some(next);
    }

    pub fn recall(&mut self, rect: Rect) -> bool {
        if self.mode != Mode::Snapshot {
            return false;
        }
        let Some(rect) = rect
            .intersection(self.bounds)
            .filter(|rect| rect.valid_area())
        else {
            return false;
        };
        self.set_region(Region::Area);
        self.cancel_drag();
        self.reset_target(false);
        self.stage_area = true;
        self.rect = Some(rect);
        true
    }

    /// Escape gives the innermost interaction the first chance to finish. Returns whether to close.
    pub fn cancel(&mut self) -> bool {
        if self.editor.is_typing() {
            self.editor.finish_text();
        } else if self.editor.deselect_text() {
            return false;
        } else if self.editor.is_drawing() {
            self.editor.cancel_draft();
        } else if self.drag.take().is_some() || self.rect.is_some() {
            self.reset_target(false);
        } else {
            return true;
        }
        false
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Tool {
    #[default]
    Select,
    Pen,
    Highlight,
    Arrow,
    Rectangle,
    Ellipse,
    Counter,
    Mosaic,
    Text,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Ink {
    #[default]
    Red,
    Blue,
    Yellow,
    White,
    Black,
}

impl Ink {
    pub const fn rgb(self) -> Color {
        match self {
            Self::Red => [235, 41, 51],
            Self::Blue => [31, 117, 250],
            Self::Yellow => [255, 209, 26],
            Self::White => [255; 3],
            Self::Black => [0; 3],
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum TextAlignment {
    #[default]
    Left,
    Center,
    Right,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TextStyle {
    pub size: f32,
    pub alignment: TextAlignment,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
}

impl Default for TextStyle {
    fn default() -> Self {
        Self {
            size: 20.0,
            alignment: TextAlignment::Left,
            bold: false,
            italic: false,
            underline: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Mark {
    pub tool: Tool,
    pub ink: Ink,
    pub start: Point,
    pub end: Point,
    pub stroke: Vec<Point>,
    pub label: String,
    pub text_style: TextStyle,
}

impl Mark {
    pub fn rect(&self) -> Rect {
        Rect::from_points(self.start, self.end)
    }

    fn set_rect(&mut self, rect: Rect) {
        self.start = Point::new(rect.x, rect.y);
        self.end = Point::new(rect.right(), rect.bottom());
    }

    fn offset(&mut self, delta: Point) {
        for point in [&mut self.start, &mut self.end]
            .into_iter()
            .chain(&mut self.stroke)
        {
            point.x += delta.x;
            point.y += delta.y;
        }
    }
}

#[derive(Debug)]
struct Change {
    index: usize,
    before: Option<Mark>,
    after: Option<Mark>,
}

impl Change {
    fn apply(&self, marks: &mut Vec<Mark>, forward: bool) {
        let (remove, insert) = if forward {
            (&self.before, &self.after)
        } else {
            (&self.after, &self.before)
        };
        if remove.is_some() {
            marks.remove(self.index);
        }
        if let Some(mark) = insert {
            marks.insert(self.index, mark.clone());
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct TextDrag {
    start: Point,
    original: Rect,
    handle: Option<Handle>,
}

impl TextDrag {
    fn updated(self, point: Point, bounds: Rect) -> Rect {
        let delta = point.delta(self.start);
        let Some(handle) = self.handle else {
            return self.original.moved(delta, bounds);
        };
        let rect = self.original;
        let min_width = rect.width.min(24.0);
        let min_height = rect.height.min(12.0);
        let left = if handle.left() {
            (rect.x + delta.x)
                .min(rect.right() - min_width)
                .max(bounds.x)
        } else {
            rect.x
        };
        let right = if handle.right() {
            (rect.right() + delta.x)
                .max(rect.x + min_width)
                .min(bounds.right())
        } else {
            rect.right()
        };
        let top = if handle.top() {
            (rect.y + delta.y)
                .min(rect.bottom() - min_height)
                .max(bounds.y)
        } else {
            rect.y
        };
        let bottom = if handle.bottom() {
            (rect.bottom() + delta.y)
                .max(rect.y + min_height)
                .min(bounds.bottom())
        } else {
            rect.bottom()
        };
        Rect::from_points(Point::new(left, top), Point::new(right, bottom))
    }
}

#[derive(Debug, Default)]
pub struct Editor {
    pub tool: Tool,
    pub ink: Ink,
    pub marks: Vec<Mark>,
    pub draft: Option<Mark>,
    pub selected_text: Option<usize>,
    history: Vec<Change>,
    undone: Vec<Change>,
    replacing: Option<usize>,
    text_drag: Option<TextDrag>,
    text_background_pressed: bool,
    text_deselect_at: Option<Instant>,
    text_style: TextStyle,
    typing_frame: Option<Rect>,
}

impl Editor {
    pub fn clear(&mut self) {
        *self = Self {
            ink: self.ink,
            ..Self::default()
        };
    }

    pub fn select_tool(&mut self, tool: Tool) {
        self.finish_text();
        self.cancel_draft();
        self.selected_text = None;
        self.tool = tool;
    }

    fn offset(&mut self, delta: Point) {
        if delta == Point::default() {
            return;
        }
        for mark in self.marks.iter_mut().chain(self.draft.iter_mut()) {
            mark.offset(delta);
        }
        if let Some(frame) = &mut self.typing_frame {
            frame.x += delta.x;
            frame.y += delta.y;
        }
        for change in self.history.iter_mut().chain(&mut self.undone) {
            for mark in change.before.iter_mut().chain(&mut change.after) {
                mark.offset(delta);
            }
        }
    }

    pub fn is_typing(&self) -> bool {
        self.typing_frame.is_some()
    }

    pub fn is_drawing(&self) -> bool {
        self.draft.is_some()
    }

    pub fn selected_text_box(&self) -> Option<Rect> {
        if self.tool != Tool::Text || self.is_typing() {
            return None;
        }
        let index = self.selected_text?;
        if self.replacing == Some(index) {
            self.draft.as_ref().map(Mark::rect)
        } else {
            self.marks.get(index).map(Mark::rect)
        }
    }

    pub fn handles_pointer_release(&self) -> bool {
        self.is_drawing() || self.text_background_pressed
    }

    pub fn text_deselect_at(&self) -> Option<Instant> {
        self.text_deselect_at
    }

    pub fn expire_text_deselect(&mut self, now: Instant) -> bool {
        self.text_deselect_at
            .is_some_and(|deadline| now >= deadline)
            && self.deselect_text()
    }

    fn clear_text_click(&mut self) {
        self.text_background_pressed = false;
        self.text_deselect_at = None;
    }

    fn deselect_text(&mut self) -> bool {
        if self.tool != Tool::Text || self.is_typing() || self.selected_text.take().is_none() {
            return false;
        }
        self.cancel_draft();
        true
    }

    pub fn can_undo(&self) -> bool {
        !self.history.is_empty() || self.is_drawing()
    }

    pub fn can_redo(&self) -> bool {
        !self.undone.is_empty() && !self.is_drawing()
    }

    pub fn visible_marks(&self) -> impl Iterator<Item = &Mark> {
        self.marks
            .iter()
            .enumerate()
            .map(|(index, mark)| {
                if Some(index) == self.replacing {
                    self.draft.as_ref().unwrap_or(mark)
                } else {
                    mark
                }
            })
            .chain(self.draft.iter().filter(|_| self.replacing.is_none()))
    }

    pub fn begin(&mut self, point: Point, selection: Rect, click_count: u32) -> bool {
        if self.tool == Tool::Select {
            return false;
        }
        self.clear_text_click();
        let was_typing = self.is_typing();
        self.finish_text();
        if was_typing {
            // A click away from the text input commits it and selects the box for movement.
            return true;
        }
        if !selection.contains(point) {
            self.text_background_pressed = self.selected_text_box().is_some();
            return true;
        }
        let point = point.delta(Point::new(selection.x, selection.y));
        if self.tool == Tool::Text {
            let handle = self
                .selected_text
                .and_then(|index| self.marks[index].rect().handle_with_slop(point, 5.0));
            let hit = if handle.is_some() {
                self.selected_text
            } else {
                self.marks
                    .iter()
                    .rposition(|mark| mark.tool == Tool::Text && mark.rect().contains(point))
            };
            if hit.is_none() && self.selected_text.is_some() && click_count < 2 {
                self.text_background_pressed = true;
                return true;
            }
            self.selected_text = hit;
            if let Some(index) = hit {
                let draft = self.marks[index].clone();
                if click_count >= 2 {
                    self.typing_frame = Some(draft.rect());
                } else {
                    self.text_drag = Some(TextDrag {
                        start: point,
                        original: draft.rect(),
                        handle,
                    });
                }
                self.replacing = Some(index);
                self.draft = Some(draft);
                return true;
            }
        }
        let label = if self.tool == Tool::Counter {
            (self
                .marks
                .iter()
                .filter(|mark| mark.tool == Tool::Counter)
                .count()
                + 1)
            .to_string()
        } else {
            String::new()
        };
        self.draft = Some(Mark {
            tool: self.tool,
            ink: self.ink,
            start: point,
            end: point,
            stroke: Vec::new(),
            label,
            text_style: self.text_style,
        });
        true
    }

    pub fn update(&mut self, point: Point, selection: Rect) {
        if self.is_typing() {
            return;
        }
        let Some(draft) = self.draft.as_mut() else {
            return;
        };
        let bounds = Rect::new(0.0, 0.0, selection.width, selection.height);
        let point = point
            .delta(Point::new(selection.x, selection.y))
            .clamped(bounds);
        if let Some(drag) = self.text_drag {
            draft.set_rect(drag.updated(point, bounds));
        } else if draft.end != point {
            if matches!(draft.tool, Tool::Pen | Tool::Highlight) {
                draft.stroke.push(point);
            }
            draft.end = point;
        }
    }

    pub fn release(&mut self, point: Point, selection: Rect) {
        if self.text_background_pressed {
            self.text_background_pressed = false;
            self.text_deselect_at = Some(Instant::now() + Duration::from_millis(50));
            return;
        }
        if self.is_typing() {
            return;
        }
        self.update(point, selection);
        let Some(draft) = self.draft.as_mut() else {
            return;
        };
        if draft.tool == Tool::Text && self.replacing.is_none() {
            let rect = draft.rect();
            let width = if rect.width >= 2.0 || rect.height >= 2.0 {
                rect.width.max(24.0).min(selection.width)
            } else {
                (selection.width - rect.x)
                    .clamp(56.0, 200.0)
                    .min(selection.width)
            };
            let height = rect.height.max(draft.text_style.size.ceil() + 9.0);
            let bounds = Rect::new(0.0, 0.0, selection.width, selection.height);
            draft
                .set_rect(Rect::new(rect.x, rect.y, width, height).moved(Point::default(), bounds));
            self.typing_frame = Some(draft.rect());
            return;
        }
        self.finish_gesture();
    }

    pub fn set_text(&mut self, text: String) {
        if let Some(draft) = self.draft.as_mut().filter(|_| self.typing_frame.is_some()) {
            draft.label = text;
        }
    }

    pub fn set_text_style(&mut self, mut style: TextStyle) {
        if let Some(draft) = self.draft.as_mut().filter(|_| self.typing_frame.is_some()) {
            style.size = if style.size.is_finite() {
                style.size.clamp(6.0, 256.0)
            } else {
                draft.text_style.size
            };
            draft.text_style = style;
        }
    }

    pub fn fit_text_height(&mut self, height: f32, selection: Rect) {
        if height.is_finite()
            && let (Some(draft), Some(mut frame)) = (&mut self.draft, self.typing_frame)
        {
            frame.height = frame.height.max(height);
            let bounds = Rect::new(0.0, 0.0, selection.width, selection.height);
            draft.set_rect(frame.moved(Point::default(), bounds));
        }
    }

    pub fn finish_text(&mut self) {
        if self.typing_frame.take().is_some() {
            if let Some(draft) = &self.draft {
                self.text_style = draft.text_style;
            }
            self.commit_draft();
        }
    }

    pub fn finish_gesture(&mut self) {
        if self.is_typing() {
            self.finish_text();
            return;
        }
        let valid = self.draft.as_ref().is_some_and(|draft| match draft.tool {
            Tool::Select => false,
            Tool::Text | Tool::Counter | Tool::Pen | Tool::Highlight => true,
            Tool::Arrow => draft.start != draft.end,
            _ => {
                let rect = draft.rect();
                rect.width > 0.0 && rect.height > 0.0
            }
        });
        if valid {
            self.commit_draft();
        } else {
            self.cancel_draft();
        }
    }

    fn commit_draft(&mut self) {
        let Some(draft) = self.draft.take() else {
            return;
        };
        let index = self.replacing.take().unwrap_or(self.marks.len());
        let before = self.marks.get(index).cloned();
        let after = (draft.tool != Tool::Text || !draft.label.is_empty()).then_some(draft);
        self.text_drag = None;
        self.selected_text = after
            .as_ref()
            .filter(|mark| mark.tool == Tool::Text)
            .map(|_| index);
        if before != after {
            let change = Change {
                index,
                before,
                after,
            };
            change.apply(&mut self.marks, true);
            self.history.push(change);
            self.undone.clear();
        }
    }

    pub fn cancel_draft(&mut self) {
        self.clear_text_click();
        self.typing_frame = None;
        self.text_drag = None;
        self.replacing = None;
        self.draft = None;
    }

    pub fn undo(&mut self) -> bool {
        if self.is_drawing() {
            self.cancel_draft();
            return true;
        }
        let Some(change) = self.history.pop() else {
            return false;
        };
        self.clear_text_click();
        change.apply(&mut self.marks, false);
        self.selected_text = change
            .before
            .as_ref()
            .filter(|mark| mark.tool == Tool::Text)
            .map(|_| change.index);
        self.undone.push(change);
        true
    }

    pub fn redo(&mut self) -> bool {
        if self.is_drawing() {
            return false;
        }
        let Some(change) = self.undone.pop() else {
            return false;
        };
        self.clear_text_click();
        change.apply(&mut self.marks, true);
        self.selected_text = change
            .after
            .as_ref()
            .filter(|mark| mark.tool == Tool::Text)
            .map(|_| change.index);
        self.history.push(change);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const OUTPUT: Rect = Rect::new(-400.0, 0.0, 400.0, 300.0);

    #[test]
    fn area_drag_move_resize_and_dimensions_stay_on_the_origin_output() {
        let mut selection = Selection::new(OUTPUT, Preferences::default());
        selection.begin_drag(Point::new(-100.0, 100.0));
        selection.update_drag(Point::new(-210.5, 29.5));
        assert_eq!(selection.rect, Some(Rect::new(-211.0, 29.0, 111.0, 71.0)));
        assert!(!selection.release_drag(Point::new(-220.0, 20.0)));
        assert_eq!(selection.rect, Some(Rect::new(-220.0, 20.0, 120.0, 80.0)));

        selection.begin_drag(Point::new(-180.0, 60.0));
        selection.release_drag(Point::new(50.0, -50.0));
        assert_eq!(selection.rect, Some(Rect::new(-120.0, 0.0, 120.0, 80.0)));

        selection.begin_drag(Point::new(-120.0, 40.0));
        selection.release_drag(Point::new(-190.0, 40.0));
        assert_eq!(selection.rect, Some(Rect::new(-190.0, 0.0, 190.0, 80.0)));
        selection.apply_dimensions(1000.0, 120.0);
        assert_eq!(selection.rect, Some(Rect::new(-400.0, 0.0, 400.0, 120.0)));
    }

    #[test]
    fn click_suggestion_and_previous_area_follow_instant_capture_rules() {
        let mut selection = Selection::new(OUTPUT, Preferences::default());
        selection.toggle_instant_capture();
        let suggestion = Rect::new(-100.0, 10.0, 170.0, 150.0);
        selection.set_suggestion(Some(suggestion));
        selection.begin_drag(Point::new(-80.0, 60.0));
        assert!(selection.release_drag(Point::new(-79.0, 60.0)));
        let previous = selection.rect.unwrap();
        assert_eq!(previous, Rect::new(-100.0, 10.0, 100.0, 150.0));
        assert!(selection.recall(previous));
        selection.begin_drag(Point::new(-60.0, 80.0));
        assert!(!selection.release_drag(Point::new(-210.0, 100.0)));
        assert!(selection.can_annotate());
        assert!(!selection.cancel());
        assert!(selection.cancel());
    }

    #[test]
    fn toolbar_visibility_does_not_change_target_and_cancelled_pointer_drag_restores_it() {
        let mut selection = Selection::new(OUTPUT, Preferences::default());
        let previous = Rect::new(-300.0, 80.0, 100.0, 100.0);
        assert!(selection.recall(previous));
        selection.toggle_toolbar();
        assert!(!selection.toolbar_visible);
        selection.select_tool(Tool::Arrow);
        selection.toggle_toolbar();
        assert!(selection.toolbar_visible);
        selection.select_tool(Tool::Select);
        selection.begin_drag(Point::new(-300.0, 80.0));
        selection.update_drag(Point::new(-370.0, 5.0));
        assert_ne!(selection.rect, Some(previous));
        selection.cancel_drag();
        assert_eq!(selection.rect, Some(previous));
    }

    #[test]
    fn switching_capture_mode_preserves_region_and_scrolling_is_transient() {
        let mut selection = Selection::new(OUTPUT, Preferences::default());
        selection.preferences.freeze_display = true;
        assert!(selection.freeze_display());
        selection.set_region(Region::Fullscreen);
        selection.set_timer(3);
        selection.toggle_instant_capture();
        assert!(!selection.freeze_display());
        selection.set_region(Region::Scrolling);
        assert_eq!(selection.preferences.snapshot.region, Region::Fullscreen);
        selection.set_mode(Mode::Record);
        assert_eq!(selection.region, Region::Area);
        assert_eq!(selection.timer(), 0);
        assert!(!selection.instant_capture());
        selection.set_region(Region::Window);
        selection.set_timer(5);
        selection.set_mode(Mode::Snapshot);
        assert_eq!(selection.region, Region::Window);
        assert_eq!(selection.timer(), 3);
        assert!(selection.instant_capture());
        selection.set_mode(Mode::Record);
        assert_eq!(selection.region, Region::Window);
        assert_eq!(selection.timer(), 5);
    }

    #[test]
    fn capture_region_shortcuts_match_toolbar_order() {
        assert_eq!(
            ["1", "2", "3", "4", "5"].map(Region::shortcut),
            [
                Some(Region::Area),
                Some(Region::Fullscreen),
                Some(Region::Window),
                Some(Region::Scrolling),
                None
            ]
        );
    }

    #[test]
    fn resizing_keeps_annotation_at_the_same_screen_point_through_undo_and_redo() {
        let mut selection = Selection::new(OUTPUT, Preferences::default());
        assert!(selection.recall(Rect::new(-300.0, 80.0, 100.0, 100.0)));
        selection.select_tool(Tool::Arrow);
        let area = selection.rect.unwrap();
        assert!(selection.editor.begin(Point::new(-285.0, 95.0), area, 1));
        selection.editor.release(Point::new(-235.0, 125.0), area);
        assert!(selection.editor.undo());
        selection.select_tool(Tool::Select);
        selection.begin_drag(Point::new(-300.0, 80.0));
        selection.release_drag(Point::new(-315.0, 75.0));
        assert!(selection.editor.redo());
        assert_eq!(selection.editor.marks[0].start, Point::new(30.0, 20.0));
        assert_eq!(selection.editor.marks[0].end, Point::new(80.0, 50.0));
    }

    #[test]
    fn text_can_be_committed_repositioned_edited_and_restored() {
        let area = Rect::new(20.0, 30.0, 300.0, 300.0);
        let mut editor = Editor::default();
        let point = Point::new(50.0, 50.0);
        editor.select_tool(Tool::Text);
        assert!(editor.begin(point, area, 1));
        editor.release(point, area);
        assert!(editor.is_typing());
        editor.set_text("Title\nSubtitle".into());
        editor.set_text_style(TextStyle {
            size: 240.0,
            bold: true,
            ..TextStyle::default()
        });
        editor.finish_text();
        assert_eq!(editor.marks[0].label, "Title\nSubtitle");
        assert!(editor.marks[0].text_style.bold);
        let inside = Point::new(75.0, 65.0);
        assert!(editor.begin(inside, area, 1));
        editor.release(Point::new(85.0, 90.0), area);
        assert_eq!(editor.marks[0].start, Point::new(40.0, 45.0));
        assert!(editor.begin(Point::new(85.0, 90.0), area, 2));
        assert!(editor.is_typing());
        editor.set_text(String::new());
        editor.finish_text();
        assert!(editor.marks.is_empty());
        assert!(editor.undo());
        assert_eq!(editor.marks[0].label, "Title\nSubtitle");
    }

    #[test]
    fn text_background_clicks_and_escape_unwind_editing_and_movement() {
        let area = Rect::new(-350.0, 20.0, 300.0, 260.0);
        let first = Point::new(-330.0, 40.0);
        let blank = Point::new(-310.0, 130.0);
        let second_blank = Point::new(-240.0, 205.0);
        let mut selection = Selection::new(OUTPUT, Preferences::default());
        assert!(selection.recall(area));
        selection.select_tool(Tool::Text);
        let editor = &mut selection.editor;

        assert!(editor.begin(first, area, 1));
        editor.release(first, area);
        assert!(editor.is_typing());
        editor.set_text("First caption".into());

        assert!(editor.begin(blank, area, 1));
        assert!(!editor.handles_pointer_release());
        assert!(!editor.is_typing());
        let mark = editor.marks[0].clone();
        assert_eq!(mark.label, "First caption");
        assert_eq!(editor.selected_text_box(), Some(mark.rect()));
        assert_eq!(editor.text_deselect_at(), None);

        assert!(editor.begin(blank, area, 1));
        assert!(editor.handles_pointer_release());
        assert_eq!(editor.text_deselect_at(), None);
        editor.release(blank, area);
        let deadline = editor.text_deselect_at().unwrap();
        assert!(!editor.expire_text_deselect(deadline - Duration::from_millis(1)));
        assert_eq!(editor.selected_text_box(), Some(mark.rect()));
        assert!(editor.expire_text_deselect(deadline));
        assert_eq!(editor.selected_text_box(), None);
        assert_eq!(editor.marks, [mark.clone()]);

        assert!(editor.begin(blank, area, 1));
        editor.release(blank, area);
        editor.set_text("Second caption".into());
        assert!(!selection.cancel());
        assert!(selection.editor.selected_text_box().is_some());
        assert!(!selection.cancel());
        assert_eq!(selection.editor.selected_text_box(), None);
        assert_eq!(selection.rect, Some(area));

        let editor = &mut selection.editor;
        let inside = Point::new(
            area.x + mark.rect().center().x,
            area.y + mark.rect().center().y,
        );
        assert!(editor.begin(inside, area, 1));
        editor.release(inside, area);
        assert_eq!(editor.selected_text_box(), Some(mark.rect()));
        assert!(editor.begin(second_blank, area, 1));
        editor.release(second_blank, area);
        let cancelled_deadline = editor.text_deselect_at().unwrap();
        assert!(editor.begin(second_blank, area, 2));
        editor.release(second_blank, area);
        assert!(!editor.expire_text_deselect(cancelled_deadline));
        assert!(editor.is_typing());
        assert_eq!(editor.draft.as_ref().unwrap().label, "");
        assert_eq!(editor.marks.len(), 2);
    }

    #[test]
    fn palette_accepts_user_values_for_dark_and_light_themes() {
        let mocha = Theme::parse(
            "accent = '#89b4fa' # comment\nforeground = \"#cdd6f4\"\nbackground = \"#1e1e2e\"",
        )
        .unwrap();
        assert_eq!(mocha.panel, [30, 30, 46]);
        assert_eq!(mocha.accent, [137, 180, 250]);
        assert_eq!(mocha.accent_text, [0; 3]);
        let light =
            Theme::parse("background = '#fcfcfa'\nforeground = '#000111'\naccent = '#002e50'")
                .unwrap();
        assert_eq!(light.accent_text, [255; 3]);
        assert!(Theme::parse("background = '#1e1e2e'\n[example]\naccent = '#ffffff'").is_none());
    }

    #[test]
    fn omarchy_prefers_the_current_state_palette_and_falls_back_to_legacy_config() {
        let directory = env::temp_dir().join(format!("karuto-theme-test-{}", std::process::id()));
        let state = directory.join("state");
        let config = directory.join("config");
        let palette_path = |root: &Path| root.join("omarchy/current/theme/colors.toml");
        let current = palette_path(&state);
        let legacy = palette_path(&config);
        fs::create_dir_all(current.parent().unwrap()).unwrap();
        fs::create_dir_all(legacy.parent().unwrap()).unwrap();
        fs::write(
            &legacy,
            "background = '#181c28'\nforeground = '#e5e6ea'\ncolor4 = '#6589ad'",
        )
        .unwrap();
        fs::write(
            &current,
            "mode = 'light'\nbackground = '#fcfcfa'\nforeground = '#000111'\nblue = '#516a97'\naccent = '#002e50'",
        )
        .unwrap();
        let preferred = Theme::omarchy(&state, &config).unwrap();
        assert_eq!(preferred.panel, [252, 252, 250]);
        assert_eq!(preferred.foreground, [0, 1, 17]);
        assert_eq!(preferred.accent, [0, 46, 80]);
        assert_eq!(preferred.accent_text, [255; 3]);
        fs::write(&current, "background = '#ffffff'").unwrap();
        let fallback = Theme::omarchy(&state, &config).unwrap();
        assert_eq!(fallback.panel, [24, 28, 40]);
        assert_eq!(fallback.accent, [101, 137, 173]);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn recording_quality_cycles_in_picker_order() {
        use RecordingQuality::{Balanced, LargerFile, Native, SmallerFile};

        let choices: Vec<_> = std::iter::successors(Some(RecordingQuality::default()), |quality| {
            Some(quality.next())
        })
        .take(5)
        .collect();
        assert_eq!(
            choices,
            [Balanced, LargerFile, Native, SmallerFile, Balanced]
        );
    }

    #[test]
    fn older_preferences_inherit_defaults_and_saved_values_are_normalized() {
        let directory = env::temp_dir().join(format!("karuto-prefs-test-{}", std::process::id()));
        fs::create_dir_all(&directory).unwrap();
        let file = directory.join("preferences.json");
        fs::write(&file, r#"{"toolbar_scale": 9, "snapshot": {"region": "window", "delay_seconds": 2}, "record": {"region": "scrolling"}, "recording": {"native": false, "fps": 60, "system_audio": true}}"#).unwrap();
        let mut preferences = Preferences::read_from(&file);
        assert!(preferences.auto_copy);
        assert_eq!(preferences.toolbar_scale, 4.0);
        assert_eq!(preferences.snapshot.region, Region::Window);
        assert_eq!(preferences.snapshot.delay_seconds, 0);
        assert_eq!(preferences.record.region, Region::Area);
        assert_eq!(preferences.recording.quality, RecordingQuality::Balanced);
        assert_eq!(preferences.recording.fps, 60);
        assert!(preferences.recording.system_audio);
        preferences.palette_scale = 0.72;
        preferences.save_to(&file).unwrap();
        assert!(
            (Preferences::read_from(&file).palette_scale - 2_f32.sqrt().recip()).abs() < 0.00001
        );
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn overlapping_preference_edits_preserve_independent_nested_fields() {
        use std::sync::Barrier;
        use std::thread;

        let directory = env::temp_dir().join(format!("karuto-prefs-merge-{}", std::process::id()));
        let file = directory.join("preferences.json");
        Preferences::default().save_to(&file).unwrap();
        let first_reader = Preferences::read_from(&file);
        let second_reader = Preferences::read_from(&file);
        let mut first_edit = first_reader.clone();
        first_edit.recording.fps = 60;
        first_edit.snapshot.instant_capture = true;
        first_edit.auto_save = true;
        let mut second_edit = second_reader.clone();
        second_edit.recording.quality = RecordingQuality::Native;
        second_edit.recording.microphone = true;
        second_edit.snapshot.delay_seconds = 3;
        second_edit.toolbar_scale = 2.0;

        let start = Barrier::new(2);
        thread::scope(|scope| {
            scope.spawn(|| {
                start.wait();
                first_edit.save_changes_to(&first_reader, &file).unwrap();
            });
            start.wait();
            second_edit.save_changes_to(&second_reader, &file).unwrap();
        });

        let merged = Preferences::read_from(&file);
        assert_eq!(merged.recording.fps, 60);
        assert_eq!(merged.recording.quality, RecordingQuality::Native);
        assert!(merged.recording.microphone);
        assert_eq!(merged.snapshot.delay_seconds, 3);
        assert!(merged.snapshot.instant_capture);
        assert!(merged.auto_save);
        assert!(merged.auto_copy);
        assert_eq!(merged.toolbar_scale, 2.0);
        fs::remove_dir_all(directory).unwrap();
    }
}
