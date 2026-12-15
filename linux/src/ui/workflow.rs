use super::{Action, HiddenPickers, Point, Rect, Session, Surface, target_rect};
use crate::backend::{self, Display, RecordingControls, Target};
use crate::model::{Mark, Mode, Preferences, Region};
use anyhow::{Context, Result, bail};
use image::RgbaImage;
use rune::Pixels;
use serde::{Deserialize, Serialize};
use std::env;
use std::fs::{self, File, OpenOptions, TryLockError};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::os::unix::net::UnixDatagram;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicU8, Ordering};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Destination {
    Default,
    Copy,
    Save,
}

pub(super) struct Request {
    pub target: Target,
    pub mode: Mode,
    pub region: Region,
    pub delay: u32,
    pub destination: Destination,
    pub frozen: Option<Arc<backend::FrozenDesktop>>,
    pub preferences: Preferences,
    pub marks: Vec<Mark>,
    pub recording: backend::RecordingOptions,
}

#[derive(PartialEq, Eq)]
pub(super) enum ScrollStatus {
    Automatic,
    Paused {
        reason: String,
        can_resume: bool,
        has_controls: bool,
    },
    Manual,
    Reconnect,
}

pub(super) struct Active {
    pub area: Rect,
    pub time: Instant,
    pub height: u32,
    pub scroll: ScrollStatus,
    pub recording: Option<Arc<RecordingControls>>,
    isolated_window: bool,
    stop: Arc<AtomicU8>,
}

impl Active {
    pub fn can_resume(&self) -> bool {
        matches!(
            self.scroll,
            ScrollStatus::Paused {
                can_resume: true,
                ..
            }
        )
    }

    pub fn can_finish(&self) -> bool {
        self.recording.is_some() || self.height > 0
    }

    pub fn resume_manually(&mut self) {
        if self.can_resume() {
            self.scroll = ScrollStatus::Manual;
        }
    }

    pub fn stop(&self, discard: bool) {
        self.stop
            .store(if discard { 2 } else { 1 }, Ordering::Release);
    }
}

pub(super) struct Artifact {
    pub meta: ArtifactMeta,
    pub thumbnail: Option<Pixels>,
    pub expires: Option<Instant>,
    pub error: Option<String>,
    pub busy: bool,
    dismiss_delay: Option<Duration>,
    hovering: bool,
    lease: Option<File>,
}

impl Artifact {
    fn new(meta: ArtifactMeta, thumbnail: Option<Pixels>) -> Self {
        Self {
            meta,
            thumbnail,
            expires: None,
            error: None,
            busy: false,
            dismiss_delay: None,
            hovering: false,
            lease: None,
        }
    }

    pub fn hover(&mut self, hovering: bool) {
        self.hovering = hovering;
        self.refresh_expiry();
    }

    pub fn file_bytes(&self) -> Option<u64> {
        let metadata = self.meta.path.metadata().ok()?;
        metadata.is_file().then(|| metadata.len())
    }

    fn refresh_expiry(&mut self) {
        self.expires = self
            .dismiss_delay
            .filter(|_| !self.hovering && !self.busy && self.error.is_none())
            .map(|delay| Instant::now() + delay);
    }
}

impl Drop for Artifact {
    fn drop(&mut self) {
        if self.lease.take().is_some() {
            let _ = expire_temp_file(&self.meta);
        }
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub(super) struct ArtifactMeta {
    pub path: PathBuf,
    pub width: u32,
    pub height: u32,
    pub kind: String,
    pub duration: Option<f64>,
    pub saved: bool,
}

pub(super) struct Ocr {
    pub area: Rect,
    pub target_area: Rect,
    pub pixels: Pixels,
    pub size: (u32, u32),
    pub words: Vec<backend::TextWord>,
    pub selection: Option<(usize, usize)>,
}

impl Ocr {
    pub fn text(&self) -> String {
        let selected = self.selection.map_or(self.words.as_slice(), |(a, b)| {
            &self.words[a.min(b)..=a.max(b)]
        });
        let mut text = String::new();
        let mut line = None;
        for word in selected {
            if let Some(last) = line {
                text.push(if last == word.line { ' ' } else { '\n' });
            }
            text.push_str(&word.text);
            line = Some(word.line);
        }
        text
    }

    pub fn local_rect(&self, pixel: backend::Rect) -> Rect {
        let sx = self.area.width / self.size.0 as f32;
        let sy = self.area.height / self.size.1 as f32;
        Rect::new(
            self.area.x + pixel.x as f32 * sx,
            self.area.y + pixel.y as f32 * sy,
            pixel.width as f32 * sx,
            pixel.height as f32 * sy,
        )
    }

    pub fn word_at(&self, point: Point) -> Option<usize> {
        self.words
            .iter()
            .position(|word| self.local_rect(word.rect).contains(point))
    }
}

pub(super) fn copy_text(surface: Surface, text: String) {
    if text.is_empty() {
        return;
    }
    thread::spawn(move || {
        let notice = match backend::copy_text(&text) {
            Ok(()) => "Text copied".to_owned(),
            Err(error) => format!("Could not copy text: {error:#}"),
        };
        surface.session.lock().unwrap().notice = Some(notice);
        surface.redraw();
    });
}

pub(super) fn has_command(command: &str) -> bool {
    env::var_os("PATH")
        .is_some_and(|paths| env::split_paths(&paths).any(|path| path.join(command).is_file()))
}

pub(super) fn refresh_freeze(surface: Surface) {
    let desktop = {
        let mut session = surface.session.lock().unwrap();
        if session.working || session.desktop.is_none() {
            return;
        }
        session.working = true;
        session.desktop.clone().unwrap()
    };
    let hidden = surface.hide_pickers();
    thread::spawn(move || {
        let result = after_unmap(hidden, || desktop.freeze());
        let mut session = surface.session.lock().unwrap();
        session.working = false;
        if session.selection.freeze_display() {
            match result {
                Ok(frozen) => {
                    session.set_frozen(frozen);
                    session.notice = None;
                }
                Err(error) => session.notice = Some(format!("Freeze unavailable: {error:#}")),
            }
        }
        drop(session);
        surface.redraw();
        surface.show_pickers();
    });
}

pub(super) fn start_ocr(surface: Surface) {
    let request = {
        let mut session = surface.session.lock().unwrap();
        if session.working {
            return;
        }
        let mut request = session.make_request(Destination::Copy);
        if request.is_none()
            && session.selection.region == Region::Area
            && let Some(desktop) = &session.desktop
            && let Some(display) = desktop
                .display_at(session.pointer.x as i32, session.pointer.y as i32)
                .or_else(|| desktop.displays.first())
        {
            request = Some(Request {
                target: Target::Display(display.clone()),
                mode: Mode::Snapshot,
                region: Region::Area,
                delay: 0,
                destination: Destination::Copy,
                frozen: session.alive_frozen(),
                preferences: session.selection.preferences.clone(),
                marks: Vec::new(),
                recording: session.recording.clone(),
            });
        }
        let Some(request) = request else {
            session.notice = Some("Select a target for text recognition".into());
            return;
        };
        session.working = true;
        session.notice = Some("Recognizing text…".into());
        request
    };
    let hidden = request.frozen.is_none().then(|| surface.hide_pickers());
    thread::spawn(move || {
        let sampled = if let Some(hidden) = hidden {
            let sampled = after_unmap(hidden, || frame(&request));
            surface.show_pickers();
            sampled
        } else {
            frame(&request)
        };
        let result = sampled.and_then(|(image, area)| {
            let words = backend::recognize_text(&image)?;
            let size = image.dimensions();
            let pixels = Pixels::from_rgba(size.0, size.1, image.into_raw());
            Ok(Ocr {
                area,
                target_area: target_rect(&request.target),
                pixels,
                size,
                words,
                selection: None,
            })
        });
        let mut session = surface.session.lock().unwrap();
        session.working = false;
        if !session.selection.captures_text() {
            return;
        }
        match result {
            Ok(ocr) => {
                session.notice = ocr.words.is_empty().then(|| "No text found".into());
                session.ocr = Some(ocr);
            }
            Err(error) => session.notice = Some(format!("Text recognition failed: {error:#}")),
        }
        drop(session);
        surface.redraw();
    });
}

pub(super) fn start_capture(surface: Surface, request: Request) {
    {
        let mut session = surface.session.lock().unwrap();
        if session.working {
            return;
        }
        session.working = true;
    }
    let hidden = surface.hide_pickers();
    thread::spawn(move || {
        let result = if request.mode == Mode::Record || request.region == Region::Scrolling {
            after_unmap(hidden, || run_active(&surface, &request))
        } else if request.frozen.is_some() {
            hidden.wait().and_then(|()| make_snapshot(&request))
        } else {
            after_unmap(hidden, || make_snapshot(&request))
        };
        let mut session = surface.session.lock().unwrap();
        let had_status = session.status.take().is_some();
        session.working = false;
        if result.is_ok() || had_status {
            session.picker_claim = None;
            session.backdrops.clear();
            session.frozen = None;
        }
        match result {
            Ok(Some(mut artifact)) => {
                if request.preferences.preview_auto_dismiss {
                    artifact.dismiss_delay = Some(Duration::from_secs(u64::from(
                        request.preferences.preview_dismiss_delay,
                    )));
                    artifact.refresh_expiry();
                }
                let show = request.preferences.preview || artifact.error.is_some();
                session.artifact = Some(artifact);
                drop(session);
                if show {
                    surface.show_status();
                } else {
                    surface.quit();
                }
            }
            Ok(None) => {
                drop(session);
                surface.quit();
            }
            Err(error) if !had_status => {
                session.notice = Some(format!("{error:#}"));
                drop(session);
                surface.show_pickers();
                surface.redraw();
            }
            Err(error) => {
                let mut artifact = Artifact::new(
                    ArtifactMeta {
                        path: PathBuf::new(),
                        width: 0,
                        height: 0,
                        kind: "Capture failed".into(),
                        duration: None,
                        saved: false,
                    },
                    None,
                );
                artifact.error = Some(format!("{error:#}"));
                session.artifact = Some(artifact);
                drop(session);
                surface.show_status();
            }
        }
    });
}

fn after_unmap<T>(hidden: HiddenPickers, f: impl FnOnce() -> Result<T>) -> Result<T> {
    hidden.wait()?;
    // Allow a compositor that animates layer exit to present the unobstructed scene.
    thread::sleep(Duration::from_millis(190));
    f()
}

fn frame(request: &Request) -> Result<(RgbaImage, Rect)> {
    let area = target_rect(&request.target);
    match (&request.frozen, &request.target) {
        (Some(frozen), Target::Window(window)) => {
            let area = frozen.window_rect(window)?;
            Ok((frozen.capture_window(window)?, super::rect(area)))
        }
        (Some(frozen), _) => Ok((frozen.capture(super::capture_rect(area))?, area)),
        (None, _) => Ok((request.target.screenshot(false)?, area)),
    }
}

fn make_snapshot(request: &Request) -> Result<Option<Artifact>> {
    let (mut image, area) = frame(request)?;
    crate::artwork::flatten(&mut image, area, &request.marks)?;
    if request.destination == Destination::Copy {
        backend::copy_png(&image)?;
        remember_area(&request.target);
        return Ok(None);
    }
    let mut failures = Vec::new();
    let save = request.destination == Destination::Save || request.preferences.auto_save;
    let destination = if save {
        match destination_path(&request.preferences.save_folder, "png").and_then(|path| {
            backend::save_png(&image, &path)?;
            Ok(path)
        }) {
            Ok(path) => Some(path),
            Err(error) if request.destination == Destination::Save => return Err(error),
            Err(error) => {
                failures.push(format!("Could not save: {error:#}"));
                None
            }
        }
    } else {
        None
    };
    if request.destination == Destination::Default
        && request.preferences.auto_copy
        && let Err(error) = backend::copy_png(&image)
    {
        failures.push(format!("Could not copy: {error:#}"));
    }
    let saved = destination.is_some();
    let path = match destination {
        Some(path) => path,
        None => {
            let path = destination_path(&runtime_dir()?, "png")?;
            backend::save_png(&image, &path)?;
            path
        }
    };
    let meta = ArtifactMeta {
        path,
        width: image.width(),
        height: image.height(),
        kind: "Screenshot".into(),
        duration: None,
        saved,
    };
    remember_area(&request.target);
    let mut artifact = Artifact::new(meta, Some(thumbnail(image)));
    artifact.lease = lease_temp_file(&artifact.meta)?;
    if let Err(error) = publish_last(&artifact.meta) {
        failures.push(format!("Could not remember the capture: {error:#}"));
    }
    artifact.error = (!failures.is_empty()).then(|| failures.join("\n"));
    Ok(Some(artifact))
}

fn remember_area(target: &Target) {
    if let Target::Area(display, area) = target
        && let Err(error) = save_previous_area(display, *area)
    {
        eprintln!("karuto: Could not remember the capture area: {error:#}");
    }
}

fn run_active(surface: &Surface, request: &Request) -> Result<Option<Artifact>> {
    let control = ControlSocket::bind()?;
    let stop = Arc::new(AtomicU8::new(0));
    let area = target_rect(&request.target);
    let extension = if request.mode == Mode::Record {
        "mp4"
    } else {
        "png"
    };
    let path = destination_path(&request.preferences.save_folder, extension)?;
    let recording = if request.mode == Mode::Record {
        Some(backend::Recording::start_interactive(
            &request.target,
            &request.recording,
            &path,
        )?)
    } else {
        None
    };
    surface.session.lock().unwrap().status = Some(Active {
        area,
        time: Instant::now(),
        height: 0,
        scroll: ScrollStatus::Automatic,
        recording: recording.as_ref().map(|(_, controls)| controls.clone()),
        isolated_window: matches!(&request.target, Target::Window(_)),
        stop: stop.clone(),
    });
    if control_space(&surface.session.lock().unwrap()).is_some() {
        surface.show_status();
    } else {
        eprintln!("karuto: run `karuto stop` to finish the active capture");
    }
    let meta = if let Some((mut recording, _)) = recording {
        while stop.load(Ordering::Acquire) == 0 && recording.is_running()? {
            control.receive(&stop);
        }
        if stop.load(Ordering::Acquire) == 2 {
            return Ok(None);
        }
        let result = recording.finish()?;
        ArtifactMeta {
            path,
            width: result.width,
            height: result.height,
            kind: "Screen recording".into(),
            duration: Some(result.duration),
            saved: true,
        }
    } else {
        let Target::Area(display, area) = &request.target else {
            bail!("Select a scrolling region");
        };
        let Some(capture) = run_scroll(surface, display, *area, &control, &stop)? else {
            return Ok(None);
        };
        let result = capture.finish(&path)?;
        if request.preferences.auto_copy
            && let Ok(image) = read_png(&path)
        {
            let _ = backend::copy_png(&image);
        }
        ArtifactMeta {
            path,
            width: result.width,
            height: result.height,
            kind: if result.partial {
                "Partial scrolling capture"
            } else {
                "Scrolling capture"
            }
            .into(),
            duration: None,
            saved: true,
        }
    };
    let mut artifact = load_artifact(meta, request.preferences.preview)?;
    if let Err(error) = publish_last(&artifact.meta) {
        artifact.error = Some(format!("Could not remember the capture: {error:#}"));
    }
    Ok(Some(artifact))
}

fn run_scroll(
    surface: &Surface,
    display: &Display,
    area: backend::Rect,
    control: &ControlSocket,
    stop: &AtomicU8,
) -> Result<Option<backend::ScrollCapture>> {
    let started = Instant::now();
    let mut capture = backend::ScrollCapture::begin(display.clone(), area)?;
    // The wheel driver paces itself. Do not add the socket's 100 ms read
    // timeout to every step. Poll it before each new input instead.
    control.socket.set_nonblocking(true)?;
    let automatic = (|| -> Result<()> {
        let mut driver = backend::AutomaticScroll::start(area)?;
        while stop.load(Ordering::Acquire) == 0 {
            control.receive(stop);
            if stop.load(Ordering::Acquire) != 0 {
                break;
            }
            if started.elapsed() >= Duration::from_secs(110) {
                bail!("Automatic scrolling reached its time limit.");
            }
            let done = driver.advance(&mut capture)?;
            update_scroll(surface, capture.height, ScrollStatus::Automatic);
            if done {
                break;
            }
        }
        Ok(())
    })();

    if let Err(error) = automatic
        && stop.load(Ordering::Acquire) == 0
    {
        // The driver and virtual pointer are gone. Pause frame collection so
        // the recovery panel can safely overlap even a full-screen selection.
        control.socket.set_nonblocking(false)?;
        capture.interrupted = true;
        let has_controls = control_space(&surface.session.lock().unwrap()).is_some();
        update_scroll(
            surface,
            capture.height,
            ScrollStatus::Paused {
                reason: error.to_string(),
                can_resume: !capture.reached_limit,
                has_controls,
            },
        );
        surface.show_status();
        while stop.load(Ordering::Acquire) == 0 && started.elapsed() < Duration::from_secs(120) {
            control.receive(stop);
            if surface
                .session
                .lock()
                .unwrap()
                .status
                .as_ref()
                .is_some_and(|active| active.scroll == ScrollStatus::Manual)
            {
                break;
            }
        }
        if stop.load(Ordering::Acquire) == 0 && started.elapsed() < Duration::from_secs(120) {
            after_unmap(surface.hide_status(), || Ok(()))?;
            if has_controls {
                surface.show_status();
            }
            // A failed calibration is terminal inside the stitcher. Start
            // fresh only if there are no verified rows to preserve.
            if capture.height == 0 {
                capture = backend::ScrollCapture::begin(display.clone(), area)?;
            }
            let mut last_growth = Instant::now();
            while stop.load(Ordering::Acquire) == 0 && started.elapsed() < Duration::from_secs(120)
            {
                control.receive(stop);
                if stop.load(Ordering::Acquire) != 0 {
                    break;
                }
                let before = capture.height;
                capture.sample()?;
                if capture.reached_limit {
                    break;
                }
                if capture.height > before {
                    last_growth = Instant::now();
                } else if !has_controls
                    && capture.height > 0
                    && last_growth.elapsed() >= Duration::from_secs(4)
                {
                    break;
                }
                let status = if capture.missed_overlap {
                    ScrollStatus::Reconnect
                } else {
                    ScrollStatus::Manual
                };
                update_scroll(surface, capture.height, status);
            }
        }
    }
    Ok((stop.load(Ordering::Acquire) != 2).then_some(capture))
}

fn update_scroll(surface: &Surface, height: u32, scroll: ScrollStatus) {
    let mut session = surface.session.lock().unwrap();
    if let Some(active) = &mut session.status
        && (active.height != height || active.scroll != scroll)
    {
        active.height = height;
        active.scroll = scroll;
        drop(session);
        surface.redraw();
    }
}

fn control_space(session: &Session) -> Option<(String, Rect)> {
    let active = session.status.as_ref()?;
    if active.recording.is_some() {
        return recording_control_space(session, active);
    }
    let (width, height) = super::view::CONTROL_SIZE;
    for display in &session.desktop.as_ref()?.displays {
        let bounds = super::rect(display.rect);
        if bounds.width < width + 40.0
            || bounds.height < height + 40.0
            || !session
                .output_targets
                .iter()
                .any(|(name, _)| name == &display.name)
        {
            continue;
        }
        let candidates = [
            Rect::new(
                bounds.right() - width - 20.0,
                bounds.bottom() - height - 20.0,
                width,
                height,
            ),
            Rect::new(
                bounds.right() - width - 20.0,
                bounds.y + 20.0,
                width,
                height,
            ),
            Rect::new(
                bounds.x + 20.0,
                bounds.bottom() - height - 20.0,
                width,
                height,
            ),
            Rect::new(bounds.x + 20.0, bounds.y + 20.0, width, height),
        ];
        if let Some(found) = candidates
            .into_iter()
            .find(|candidate| candidate.intersection(active.area).is_none())
        {
            return Some((
                display.name.clone(),
                Rect::new(found.x - bounds.x, found.y - bounds.y, width, height),
            ));
        }
    }
    None
}

fn recording_control_space(session: &Session, active: &Active) -> Option<(String, Rect)> {
    let (width, height) = super::view::RECORDING_CONTROL_SIZE;
    let margin = 12.0;
    let gap = 2.0;
    let available = session.desktop.as_ref()?.displays.iter().filter(|display| {
        display.rect.width as f32 >= width + 2.0 * margin
            && display.rect.height as f32 >= height + 2.0 * margin
            && session
                .output_targets
                .iter()
                .any(|(name, _)| name == &display.name)
    });
    let display = available.clone().max_by(|a, b| {
        let overlap = |display: &Display| {
            super::rect(display.rect)
                .intersection(active.area)
                .map_or(0.0, |overlap| overlap.width * overlap.height)
        };
        overlap(a).total_cmp(&overlap(b))
    })?;
    let bounds = super::rect(display.rect);
    let safe_bounds = Rect::new(
        bounds.x + margin,
        bounds.y + margin,
        bounds.width - 2.0 * margin,
        bounds.height - 2.0 * margin,
    );
    let area = active.area.intersection(bounds).unwrap_or(active.area);
    let x = area.center().x - width / 2.0;
    let above = Rect::new(x, area.y - height - gap, width, height);
    let local = |display: &Display, position: Rect| {
        (
            display.name.clone(),
            Rect::new(
                position.x - display.rect.x as f32,
                position.y - display.rect.y as f32,
                width,
                height,
            ),
        )
    };
    let fallback =
        Rect::new(x, area.y + margin, width, height).moved(Point::default(), safe_bounds);
    if active.isolated_window {
        return Some(local(display, above.moved(Point::default(), safe_bounds)));
    }
    let nearby = [
        above,
        Rect::new(x, area.bottom() + gap, width, height),
        Rect::new(area.x - width - gap, area.y, width, height),
        Rect::new(area.right() + gap, area.y, width, height),
    ];
    let distance = |position: Rect| (position.x - above.x).hypot(position.y - above.y);
    if let Some(position) = nearby
        .into_iter()
        .map(|position| position.moved(Point::default(), safe_bounds))
        .filter(|position| position.intersection(active.area).is_none())
        .min_by(|a, b| distance(*a).total_cmp(&distance(*b)))
    {
        return Some(local(display, position));
    }
    for other in available.filter(|other| other.name != display.name) {
        let bounds = super::rect(other.rect);
        let position = Rect::new(
            bounds.center().x - width / 2.0,
            bounds.y + margin,
            width,
            height,
        );
        if position.intersection(active.area).is_none() {
            return Some(local(other, position));
        }
    }
    Some(local(display, fallback))
}

pub(super) fn status_placement(session: &Session) -> (String, f32, f32, f32, f32) {
    let paused = session
        .status
        .as_ref()
        .is_some_and(|active| matches!(active.scroll, ScrollStatus::Paused { .. }));
    if !paused && let Some((name, pos)) = control_space(session) {
        return (name, pos.x, pos.y, pos.width, pos.height);
    }
    let (width, height) = if paused {
        (376.0, 204.0)
    } else {
        super::view::preview_size(session.artifact.as_ref())
    };
    let name = session.toolbar_display.clone();
    let screen = session
        .desktop
        .as_ref()
        .and_then(|desktop| desktop.displays.iter().find(|display| display.name == name));
    screen.map_or((name.clone(), 0.0, 0.0, width, height), |display| {
        (
            name,
            (display.rect.width as f32 - width - 18.0).max(0.0),
            (display.rect.height as f32 - height - 18.0).max(0.0),
            width,
            height,
        )
    })
}

fn runtime_dir() -> Result<PathBuf> {
    let path = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .context("XDG_RUNTIME_DIR is unavailable")?
        .join("karuto");
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&path)?;
    Ok(path)
}

pub(super) fn claim_picker() -> Result<Option<File>> {
    let lock = lock_file("picker.lock")?;
    match lock.try_lock() {
        Ok(()) => Ok(Some(lock)),
        Err(TryLockError::WouldBlock) => Ok(None),
        Err(error) => Err(error).context("Could not claim the Karuto picker"),
    }
}

fn lock_file(name: &str) -> Result<File> {
    Ok(OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(runtime_dir()?.join(name))?)
}

fn destination_path(folder: &Path, extension: &str) -> Result<PathBuf> {
    fs::create_dir_all(folder).with_context(|| format!("Could not create {}", folder.display()))?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?;
    Ok(folder.join(format!(
        "Karuto-{}-{}.{extension}",
        now.as_secs(),
        now.subsec_micros()
    )))
}

fn read_png(path: &Path) -> Result<RgbaImage> {
    let mut reader = image::ImageReader::open(path)?;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(128 * 1024 * 1024);
    reader.limits(limits);
    Ok(reader.decode()?.into_rgba8())
}

fn thumbnail(image: RgbaImage) -> Pixels {
    let thumb = image::DynamicImage::ImageRgba8(image)
        .thumbnail(512, 288)
        .into_rgba8();
    thumbnail_pixels(thumb)
}

fn thumbnail_pixels(image: RgbaImage) -> Pixels {
    Pixels::from_rgba(image.width(), image.height(), image.into_raw())
}

fn load_artifact(meta: ArtifactMeta, with_preview: bool) -> Result<Artifact> {
    if !meta.path.is_file() {
        bail!("The capture file is no longer available");
    }
    let thumbnail = if !with_preview {
        None
    } else if meta.duration.is_none() {
        read_png(&meta.path).ok().map(thumbnail)
    } else {
        backend::recording_thumbnail(&meta.path)
            .ok()
            .map(thumbnail_pixels)
    };
    let lease = lease_temp_file(&meta)?;
    let mut artifact = Artifact::new(meta, thumbnail);
    artifact.lease = lease;
    Ok(artifact)
}

fn publish_last(meta: &ArtifactMeta) -> Result<()> {
    write_last(meta, None)
}

fn write_last(meta: &ArtifactMeta, replaced: Option<&Path>) -> Result<()> {
    let dir = runtime_dir()?;
    let lock = lock_file("latest.lock")?;
    lock.lock()?;
    let prior = read_last(&dir).ok();
    if let Some(replaced) = replaced
        && prior.as_ref().is_none_or(|item| item.path != replaced)
    {
        return Ok(());
    }
    atomic_json(&dir, "latest.json", meta)?;
    if let Some(prior) = prior
        && prior.path != meta.path
    {
        remove_unleased_temp_file(&dir, &prior);
    }
    Ok(())
}

pub(super) fn restore_last() -> Result<Artifact> {
    let dir = runtime_dir()?;
    let lock = lock_file("latest.lock")?;
    lock.lock()?;
    load_artifact(read_last(&dir)?, true)
}

fn trash_artifact(meta: &ArtifactMeta) -> Result<()> {
    let dir = runtime_dir()?;
    let lock = lock_file("latest.lock")?;
    lock.lock()?;
    if !meta.saved && meta.path.parent() == Some(dir.as_path()) {
        fs::remove_file(&meta.path).context("Could not discard the unsaved capture")?;
    } else {
        let status = Command::new("gio")
            .args(["trash", "--"])
            .arg(&meta.path)
            .status()
            .context("Could not open the system Trash")?;
        if !status.success() {
            bail!("Could not move the capture to Trash");
        }
    }
    if read_last(&dir).is_ok_and(|latest| latest.path == meta.path) {
        fs::remove_file(dir.join("latest.json"))
            .context("The capture was removed, but its preview could not be cleared")?;
    }
    Ok(())
}

fn read_last(dir: &Path) -> Result<ArtifactMeta> {
    let bytes = fs::read(dir.join("latest.json")).context("No capture to restore")?;
    Ok(serde_json::from_slice(&bytes)?)
}

fn lease_temp_file(meta: &ArtifactMeta) -> Result<Option<File>> {
    if meta.saved {
        return Ok(None);
    }
    let image = File::open(&meta.path)?;
    image.lock_shared()?;
    Ok(Some(image))
}

fn expire_temp_file(meta: &ArtifactMeta) -> Result<()> {
    let dir = runtime_dir()?;
    let lock = lock_file("latest.lock")?;
    lock.lock()?;
    if read_last(&dir).is_ok_and(|latest| latest.path == meta.path) {
        return Ok(());
    }
    remove_unleased_temp_file(&dir, meta);
    Ok(())
}

fn remove_unleased_temp_file(dir: &Path, meta: &ArtifactMeta) {
    if !meta.saved
        && meta.path.parent() == Some(dir)
        && let Ok(file) = File::open(&meta.path)
        && file.try_lock().is_ok()
    {
        let _ = fs::remove_file(&meta.path);
    }
}

#[derive(Serialize, Deserialize)]
struct PreviousArea {
    display: String,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
}

fn save_previous_area(display: &Display, area: backend::Rect) -> Result<()> {
    let previous = PreviousArea {
        display: display.name.clone(),
        x: area.x,
        y: area.y,
        width: area.width,
        height: area.height,
    };
    atomic_json(&runtime_dir()?, "previous-area.json", &previous)
}

pub(super) fn previous_area() -> Option<(String, backend::Rect)> {
    let path = runtime_dir().ok()?.join("previous-area.json");
    let entry: PreviousArea = serde_json::from_slice(&fs::read(path).ok()?).ok()?;
    Some((
        entry.display,
        backend::Rect {
            x: entry.x,
            y: entry.y,
            width: entry.width,
            height: entry.height,
        },
    ))
}

fn atomic_json(path: &Path, name: &str, data: &impl Serialize) -> Result<()> {
    let temporary = path.join(format!(".{name}.{}", std::process::id()));
    fs::write(&temporary, serde_json::to_vec(data)?)?;
    fs::rename(temporary, path.join(name))?;
    Ok(())
}

pub(super) fn artifact_action(surface: Surface, action: Action) {
    let exclusive = matches!(
        action,
        Action::CopyResult | Action::SaveResult | Action::TrashResult
    );
    let (meta, folder) = {
        let mut session = surface.session.lock().unwrap();
        let folder = session.selection.preferences.save_folder.clone();
        let Some(artifact) = &mut session.artifact else {
            return;
        };
        if artifact.busy || artifact.meta.path.as_os_str().is_empty() {
            return;
        }
        if matches!(action, Action::CopyResult | Action::SaveResult)
            && (artifact.meta.duration.is_some()
                || (matches!(action, Action::SaveResult) && artifact.meta.saved))
        {
            return;
        }
        artifact.busy = exclusive;
        artifact.refresh_expiry();
        (artifact.meta.clone(), folder)
    };
    surface.redraw();
    thread::spawn(move || {
        let result = (|| -> Result<()> {
            match action {
                Action::CopyResult => backend::copy_png(&read_png(&meta.path)?)?,
                Action::SaveResult => {
                    let destination = destination_path(&folder, "png")?;
                    backend::copy_file(&meta.path, &destination)?;
                    let mut updated = meta.clone();
                    updated.path = destination;
                    updated.saved = true;
                    let result = write_last(&updated, Some(&meta.path));
                    let mut session = surface.session.lock().unwrap();
                    if let Some(artifact) = &mut session.artifact {
                        artifact.meta = updated;
                        artifact.lease = None;
                    }
                    drop(session);
                    result?;
                    expire_temp_file(&meta)?;
                }
                Action::OpenResult | Action::RevealResult => {
                    let path = if matches!(action, Action::RevealResult) {
                        meta.path.parent().unwrap_or(&meta.path)
                    } else {
                        &meta.path
                    };
                    let status = Command::new("xdg-open")
                        .arg(path)
                        .stdin(Stdio::null())
                        .spawn()?
                        .wait()?;
                    if !status.success() {
                        bail!("Could not open {}", path.display());
                    }
                }
                Action::TrashResult => {
                    trash_artifact(&meta)?;
                }
                _ => (),
            }
            Ok(())
        })();
        if matches!(action, Action::TrashResult) && result.is_ok() {
            surface.quit();
            return;
        }
        let failed = result.is_err();
        let resized = {
            let mut session = surface.session.lock().unwrap();
            if let Some(artifact) = &mut session.artifact
                && (exclusive || (!artifact.busy && artifact.meta.path == meta.path && failed))
            {
                let resized = artifact.error.is_some() != failed;
                artifact.busy = false;
                artifact.error = result.err().map(|error| format!("{error:#}"));
                artifact.refresh_expiry();
                resized
            } else {
                false
            }
        };
        if resized {
            surface.show_status();
        } else {
            surface.redraw();
        }
    });
}

struct ControlSocket {
    socket: UnixDatagram,
    path: PathBuf,
    _lock: File,
}

impl ControlSocket {
    fn bind() -> Result<Self> {
        let lock = lock_file("capture-control.lock")?;
        match lock.try_lock() {
            Ok(()) => {}
            Err(TryLockError::WouldBlock) => bail!("Another Karuto capture is running"),
            Err(error) => return Err(error).context("Could not claim capture controls"),
        }
        let path = runtime_dir()?.join("capture-control.sock");
        let socket = match UnixDatagram::bind(&path) {
            Ok(socket) => socket,
            Err(error) if error.kind() == std::io::ErrorKind::AddrInUse => {
                if UnixDatagram::unbound()?.connect(&path).is_ok() {
                    bail!("Another Karuto capture is running");
                }
                fs::remove_file(&path)?;
                UnixDatagram::bind(&path)?
            }
            Err(error) => return Err(error.into()),
        };
        socket.set_read_timeout(Some(Duration::from_millis(100)))?;
        Ok(Self {
            socket,
            path,
            _lock: lock,
        })
    }

    fn receive(&self, stop: &AtomicU8) {
        let mut command = [0_u8; 8];
        if let Ok(len) = self.socket.recv(&mut command)
            && &command[..len] == b"stop"
        {
            let _ = stop.compare_exchange(0, 1, Ordering::AcqRel, Ordering::Acquire);
        }
    }
}

impl Drop for ControlSocket {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

pub fn stop_session() -> Result<()> {
    let socket = UnixDatagram::unbound()?;
    socket.set_write_timeout(Some(Duration::from_millis(250)))?;
    socket
        .send_to(b"stop", runtime_dir()?.join("capture-control.sock"))
        .context("No active Karuto recording or scrolling capture")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn manual_input_only_follows_a_recoverable_pause() {
        let mut active = Active {
            area: Rect::new(0.0, 0.0, 320.0, 240.0),
            time: Instant::now(),
            height: 0,
            scroll: ScrollStatus::Automatic,
            recording: None,
            isolated_window: false,
            stop: Arc::new(AtomicU8::new(0)),
        };
        active.resume_manually();
        assert!(active.scroll == ScrollStatus::Automatic);
        assert!(!active.can_finish());
        active.height = 360;
        assert!(active.can_finish());
        for can_resume in [false, true] {
            active.scroll = ScrollStatus::Paused {
                reason: "Stopped".into(),
                can_resume,
                has_controls: false,
            };
            active.resume_manually();
            assert_eq!(active.scroll == ScrollStatus::Manual, can_resume);
            assert!(active.can_finish());
            assert_eq!(active.height, 360);
        }
    }
}
