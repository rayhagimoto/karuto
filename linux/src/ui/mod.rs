mod icons;
mod settings;
mod view;
mod workflow;

use anyhow::{Result, anyhow, bail};
use rune::{
    App, AppHandle, AppSpec, DisplayTarget, Key, KeyEvent, KeyPolicy, OverlayHandle, OverlayInput,
    OverlayLevel, OverlayOptions, OverlayPlacement, OverlaySpec, Phase, Pixels, RunOptions, Tx,
    WindowSpec,
};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};

use crate::backend::{self, Desktop, Display, FrozenDesktop, Target};
use crate::model::{
    self, Appearance, Ink, Mode, Point, Preferences, Rect, Region, Selection, Theme, Tool,
};
pub use workflow::stop_session;
use workflow::{Active, Artifact, Destination, Request};

#[derive(Clone, Copy, Default)]
pub enum Launch {
    #[default]
    Picker,
    Region(Region),
    Record,
    Previous,
    Restore,
    Settings,
    Shortcuts,
    About,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Menu {
    Timer,
    Options,
    ToolbarSize,
    PaletteSize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Dialog {
    Settings,
    Shortcuts,
    Recording,
    Scrolling,
    About,
}

#[derive(Clone, Copy)]
enum Action {
    Mode(Mode),
    Region(Region),
    Menu(Menu),
    Timer(u32),
    Instant,
    Freeze,
    Stage,
    Recall,
    Scale(i8, bool),
    Tool(Tool),
    Ink(Ink),
    Undo,
    Redo,
    Ocr,
    Confirm(Destination),
    Dialog(Dialog),
    CloseDialog,
    Cancel,
    Appearance(Appearance),
    AutoSave,
    AutoCopy,
    Preview,
    AutoDismiss,
    DismissDelay(i32),
    Stop,
    Discard,
    Dismiss,
    CopyResult,
    SaveResult,
    OpenResult,
    RevealResult,
    TrashResult,
    RecordFps(u32),
    RecordQuality,
    RecordCursor,
    RecordMic,
    RecordAudio,
    StartRecording,
    StartScrolling(bool),
    Dimensions(usize),
    CopyOcrSelection,
    FormatText(TextFormat),
    FinishText,
}

#[derive(Clone, Copy)]
enum TextFormat {
    Bold,
    Italic,
    Underline,
    Size(f32),
    Align(model::TextAlignment),
}

#[derive(Clone)]
struct Surface {
    display: Option<Display>,
    role: Role,
    settings_folder: rune::TextEdit,
    settings_search: rune::TextEdit,
    annotation_text: rune::TextEdit,
    session: Arc<Mutex<Session>>,
    handles: Arc<Mutex<Handles>>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Role {
    Picker,
    Status,
    Settings,
}

#[derive(Default)]
struct Handles {
    pickers: Vec<(String, OverlayHandle<Surface>)>,
    status: Option<OverlayHandle<Surface>>,
    app: Option<AppHandle<Surface>>,
}

struct HiddenPickers {
    expected: usize,
    acknowledgements: mpsc::Receiver<()>,
}

impl HiddenPickers {
    fn wait(self) -> Result<()> {
        let deadline = Instant::now() + Duration::from_secs(3);
        for _ in 0..self.expected {
            self.acknowledgements
                .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                .map_err(|_| anyhow!("The compositor did not acknowledge hiding the picker"))?;
        }
        Ok(())
    }
}

struct Session {
    selection: Selection,
    persisted_preferences: Preferences,
    desktop: Option<Desktop>,
    theme: Theme,
    toolbar_display: String,
    keyboard_display: String,
    toolbar_offset: Point,
    toolbar_drag_origin: Option<Point>,
    target: Option<Target>,
    locked: bool,
    pointer: Point,
    focus: Option<(usize, usize)>,
    menu: Option<Menu>,
    menu_focus: usize,
    dialog: Option<Dialog>,
    dimensions: Option<DimensionEdit>,
    frozen: Option<Arc<FrozenDesktop>>,
    backdrops: Vec<(String, Pixels)>,
    notice: Option<String>,
    countdown: Option<(Instant, Request)>,
    working: bool,
    status: Option<Active>,
    artifact: Option<Artifact>,
    recording: backend::RecordingOptions,
    automatic_scroll_available: bool,
    ocr: Option<workflow::Ocr>,
    record_available: bool,
    ocr_available: bool,
    output_targets: Vec<(String, DisplayTarget)>,
    exit_error: Option<String>,
    picker_claim: Option<std::fs::File>,
}

struct DimensionEdit {
    field: usize,
    value: [String; 2],
    replace: bool,
}

fn spec() -> AppSpec<Surface> {
    AppSpec {
        title: "Karuto",
        size: (680.0, 560.0),
        min_size: Some((460.0, 420.0)),
        init: demo,
        view: view::render,
        scenes: &[],
        fonts: &[],
        families: ("sans-serif", "monospace"),
        setup: None,
        poll: Some(poll),
        on_key: Some(key),
    }
}

pub fn run(launch: Launch) -> Result<()> {
    rune::set_app_id("local.karuto.app");
    if matches!(launch, Launch::Settings | Launch::Shortcuts | Launch::About) {
        let session = Session::new(None, Preferences::load(), launch);
        let surface = Surface::new(session, Role::Settings);
        let mut window = spec();
        if matches!(launch, Launch::About) {
            window.size = (420.0, 230.0);
            window.min_size = Some((360.0, 180.0));
        }
        return App::new(window)
            .init(move || surface)
            .args([])
            .try_run()
            .map_err(|err| anyhow!(err));
    }

    let picker_claim = if matches!(launch, Launch::Restore) {
        None
    } else {
        let Some(claim) = workflow::claim_picker()? else {
            return Ok(());
        };
        Some(claim)
    };
    if matches!(launch, Launch::Picker | Launch::Region(_) | Launch::Record)
        && std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some()
    {
        rune::warm_gpu(Default::default());
    }
    let desktop = Desktop::discover()?;
    let prefs = Preferences::load();
    let mut session = Session::new(Some(desktop), prefs, launch);
    if let Some(error) = session.exit_error.take() {
        bail!(error);
    }
    session.picker_claim = picker_claim;
    let host = Surface::new(session, Role::Picker);
    let result = host.session.clone();
    rune::try_run_windows_with_args(RunOptions::default(), [], move |native| {
        let mut app = App::new(spec()).windowless().init({
            let host = host.clone();
            move || host
        });
        host.handles.lock().unwrap().app = Some(app.handle());
        let displays = {
            let session = host.session.lock().unwrap();
            session.desktop.as_ref().unwrap().displays.clone()
        };
        if native.is_empty() {
            host.session.lock().unwrap().exit_error =
                Some("Rune could not find a Wayland output".into());
            app.handle().quit();
            return vec![WindowSpec::from_app("karuto", app)];
        }
        for display in displays {
            let geometry = rect(display.rect);
            let Some(native_display) = native
                .iter()
                .find(|candidate| candidate.name.as_deref() == Some(display.name.as_str()))
                .or_else(|| {
                    native.iter().find(|candidate| {
                        let [x, y, width, height] = candidate.native_bounds();
                        (x as f32 - geometry.x).abs() < 2.0
                            && (y as f32 - geometry.y).abs() < 2.0
                            && (width as f32 - geometry.width).abs() < 2.0
                            && (height as f32 - geometry.height).abs() < 2.0
                    })
                })
                .or_else(|| (native.len() == 1).then(|| &native[0]))
            else {
                continue;
            };
            let target = native_display
                .id
                .clone()
                .map_or(DisplayTarget::Primary, DisplayTarget::Id);
            let surface = Surface {
                display: Some(display.clone()),
                ..host.clone()
            };
            host.session
                .lock()
                .unwrap()
                .output_targets
                .push((display.name.clone(), target.clone()));
            let configured = OverlaySpec::new(
                "karuto-selection",
                (geometry.width, geometry.height),
                view::render,
            )
            .options(OverlayOptions {
                display: target,
                placement: Some(OverlayPlacement::FullScreen),
                level: OverlayLevel::AboveOverlays,
                input: OverlayInput::All,
                keys: KeyPolicy::Exclusive,
                ..Default::default()
            })
            .on_key(key)
            .poll(poll)
            .on_availability(|surface, availability, _| {
                if availability == rune::Availability::Unavailable {
                    let mut session = surface.session.lock().unwrap();
                    if surface
                        .display
                        .as_ref()
                        .is_some_and(|display| display.name == session.toolbar_display)
                    {
                        session.exit_error =
                            Some("Could not show the Wayland capture overlay".into());
                        drop(session);
                        surface.quit();
                    }
                }
            });
            let handle = app.overlay(configured, surface);
            host.handles
                .lock()
                .unwrap()
                .pickers
                .push((display.name, handle));
        }
        if host.handles.lock().unwrap().pickers.is_empty() {
            host.session.lock().unwrap().exit_error =
                Some("Karuto could not match capture outputs to Rune outputs".into());
            app.handle().quit();
            return vec![WindowSpec::from_app("karuto", app)];
        }
        let status = app.overlay(
            OverlaySpec::new("karuto-status", view::STATUS_SIZE, view::render)
                .options(OverlayOptions {
                    level: OverlayLevel::AboveOverlays,
                    input: OverlayInput::Regions,
                    keys: KeyPolicy::OnDemand,
                    ..Default::default()
                })
                .exclusive_zone(rune::ExclusiveZone::Ignore)
                .on_key(key)
                .poll(poll)
                .on_availability(|surface, availability, _| {
                    if availability != rune::Availability::Unavailable {
                        return;
                    }
                    let mut session = surface.session.lock().unwrap();
                    if session.status.is_some() {
                        eprintln!("karuto: run `karuto stop` to finish the active capture");
                    } else if let Some(result) = &session.artifact {
                        if let Some(error) = &result.error {
                            session.exit_error = Some(error.clone());
                        }
                        drop(session);
                        surface.quit();
                    }
                }),
            Surface {
                role: Role::Status,
                ..host.clone()
            },
        );
        host.handles.lock().unwrap().status = Some(status);
        match launch {
            Launch::Restore => match workflow::restore_last() {
                Ok(artifact) => {
                    host.session.lock().unwrap().artifact = Some(artifact);
                    host.show_status();
                }
                Err(error) => {
                    host.session.lock().unwrap().exit_error = Some(error.to_string());
                    app.handle().quit();
                }
            },
            Launch::Previous => {
                let previous = host
                    .session
                    .lock()
                    .unwrap()
                    .make_request(Destination::Default);
                match previous {
                    Some(mut request) => {
                        request.delay = 0;
                        workflow::start_capture(host.clone(), request);
                    }
                    None => {
                        host.session.lock().unwrap().exit_error =
                            Some("No previous capture region on a connected display".into());
                        app.handle().quit();
                    }
                }
            }
            _ => host.show_pickers(),
        }
        vec![WindowSpec::from_app("karuto", app)]
    })
    .map_err(|err| anyhow!(err))?;
    if let Some(error) = result.lock().unwrap().exit_error.take() {
        bail!(error);
    }
    Ok(())
}

pub fn render_demo(args: Vec<String>) -> Result<()> {
    App::new(spec())
        .args(args)
        .try_run()
        .map_err(|err| anyhow!(err))
}

fn demo() -> Surface {
    let prefs = Preferences::default();
    let mut session = Session::new(None, prefs, Launch::Picker);
    let display = Display {
        name: "Demo".into(),
        rect: backend::Rect {
            x: 0,
            y: 0,
            width: 1120,
            height: 720,
        },
        scale: 1.0,
    };
    session.toolbar_display = display.name.clone();
    session.selection.bounds = rect(display.rect);
    session.selection.rect = Some(Rect::new(236.0, 174.0, 632.0, 362.0));
    session.record_available = true;
    session.ocr_available = true;
    let image = image::RgbaImage::from_fn(1120, 720, |x, y| {
        let grid = u8::from(x % 32 == 0 || y % 32 == 0) * 7;
        let glow = (u32::min(x, 1120 - x) * u32::min(y, 720 - y) / 5500) as u8;
        image::Rgba([
            26 + glow / 2 + grid,
            33 + glow + grid,
            49 + glow + grid,
            255,
        ])
    });
    session.backdrops = vec![(
        display.name.clone(),
        Pixels::from_rgba(1120, 720, image.into_raw()),
    )];
    let mut surface = Surface::new(session, Role::Picker);
    surface.display = Some(display);
    surface
}

impl Surface {
    fn new(session: Session, role: Role) -> Self {
        let folder = session.selection.preferences.save_folder.to_string_lossy();
        Self {
            display: None,
            role,
            settings_folder: rune::TextEdit::new(folder.as_ref()),
            settings_search: rune::TextEdit::default(),
            annotation_text: rune::TextEdit::default(),
            session: Arc::new(Mutex::new(session)),
            handles: Arc::default(),
        }
    }

    fn redraw(&self) {
        let handles = self.handles.lock().unwrap();
        for (_, picker) in &handles.pickers {
            picker.update(|_, tx| tx.instant());
        }
        if let Some(status) = &handles.status {
            status.update(|_, tx| tx.instant());
        }
    }

    fn show_pickers(&self) {
        let current = self.session.lock().unwrap().keyboard_display.clone();
        let handles = self.handles.lock().unwrap();
        for (_, picker) in &handles.pickers {
            picker.show();
        }
        Self::request_picker_keys(&handles, &current);
    }

    fn request_picker_keys(handles: &Handles, output: &str) {
        for (name, picker) in &handles.pickers {
            if name == output {
                picker.request_keys();
            } else {
                picker.release_keys();
            }
        }
    }

    fn hide_pickers(&self) -> HiddenPickers {
        let handles = self.handles.lock().unwrap();
        let (acknowledge, acknowledgements) = mpsc::channel();
        for (_, picker) in &handles.pickers {
            let acknowledge = acknowledge.clone();
            picker.after_hidden(move |_, _| {
                let _ = acknowledge.send(());
            });
            picker.hide();
        }
        HiddenPickers {
            expected: handles.pickers.len(),
            acknowledgements,
        }
    }

    fn show_status(&self) {
        let (name, x, y, width, height) = workflow::status_placement(&self.session.lock().unwrap());
        let target = self
            .session
            .lock()
            .unwrap()
            .output_targets
            .iter()
            .find_map(|(output, target)| (output == &name).then(|| target.clone()))
            .unwrap_or_default();
        if let Some(status) = &self.handles.lock().unwrap().status {
            status.set_display(target);
            status.set_placement(Some(OverlayPlacement::Rect {
                x,
                y,
                width,
                height,
            }));
            status.update(|_, tx| tx.instant());
            status.show();
        }
    }

    fn quit(&self) {
        if let Some(app) = &self.handles.lock().unwrap().app {
            app.quit();
        }
    }
}

impl Session {
    fn new(desktop: Option<Desktop>, preferences: Preferences, launch: Launch) -> Self {
        let display = desktop.as_ref().and_then(|desktop| {
            desktop
                .display_at(desktop.pointer.0, desktop.pointer.1)
                .or_else(|| desktop.displays.first())
        });
        let fallback = Rect::new(0.0, 0.0, 1120.0, 720.0);
        let bounds = display.map_or(fallback, |display| rect(display.rect));
        let toolbar_display = display.map_or(String::new(), |display| display.name.clone());
        let pointer = desktop.as_ref().map_or(bounds.center(), |desktop| {
            Point::new(desktop.pointer.0 as f32, desktop.pointer.1 as f32)
        });
        let theme = Theme::load(preferences.appearance);
        let persisted_preferences = preferences.clone();
        let mut selection = Selection::new(bounds, preferences);
        match launch {
            Launch::Region(region) => selection.set_region(region),
            Launch::Record => {
                let region = selection.preferences.record.region;
                selection.set_mode(Mode::Record);
                selection.set_region(region);
            }
            _ => (),
        }
        let saved_recording = selection.preferences.recording;
        let automatic_scroll_available = desktop.is_some() && backend::automatic_scroll_available();
        let mut session = Self {
            selection,
            persisted_preferences,
            desktop,
            theme,
            keyboard_display: toolbar_display.clone(),
            toolbar_display,
            toolbar_offset: Point::default(),
            toolbar_drag_origin: None,
            target: None,
            locked: false,
            pointer,
            focus: None,
            menu: None,
            menu_focus: 0,
            dialog: match launch {
                Launch::Settings => Some(Dialog::Settings),
                Launch::Shortcuts => Some(Dialog::Shortcuts),
                Launch::About => Some(Dialog::About),
                _ => None,
            },
            dimensions: None,
            frozen: None,
            backdrops: Vec::new(),
            notice: None,
            countdown: None,
            working: false,
            status: None,
            artifact: None,
            recording: backend::RecordingOptions {
                fps: saved_recording.fps,
                quality: saved_recording.quality,
                cursor: saved_recording.cursor,
                microphone: saved_recording.microphone,
                system_audio: saved_recording.system_audio,
                ..Default::default()
            },
            automatic_scroll_available,
            ocr: None,
            record_available: workflow::has_command("ffmpeg"),
            ocr_available: workflow::has_command("tesseract"),
            output_targets: Vec::new(),
            exit_error: None,
            picker_claim: None,
        };
        if matches!(launch, Launch::Previous) {
            session.recall();
        }
        if matches!(launch, Launch::Picker | Launch::Region(_) | Launch::Record) {
            if session.selection.mode == Mode::Record && !session.record_available {
                let message = "Recording requires FFmpeg";
                if matches!(launch, Launch::Record) {
                    session.exit_error = Some(message.into());
                } else {
                    session.notice = Some(message.into());
                    session.selection.set_mode(Mode::Snapshot);
                }
            }
            if session.selection.region == Region::Window && !session.window_available() {
                let message = "No capturable windows are available";
                if matches!(launch, Launch::Region(Region::Window)) {
                    session.exit_error = Some(message.into());
                } else {
                    session.notice = Some(message.into());
                    session.selection.set_region(Region::Area);
                }
            }
        }
        if session.selection.freeze_display()
            && !matches!(launch, Launch::Restore | Launch::Settings)
            && (!matches!(launch, Launch::Previous) || session.selection.rect.is_some())
            && session.exit_error.is_none()
            && let Some(desktop) = &session.desktop
        {
            match desktop.freeze() {
                Ok(frozen) => session.set_frozen(frozen),
                Err(error) => session.notice = Some(format!("Freeze unavailable: {error}")),
            }
        }
        if let Some(display) = session
            .desktop
            .as_ref()
            .and_then(|desktop| {
                desktop
                    .displays
                    .iter()
                    .find(|display| display.name == session.toolbar_display)
            })
            .cloned()
        {
            session.hover(&display, pointer);
        }
        session
    }

    fn window_available(&self) -> bool {
        self.desktop
            .as_ref()
            .is_none_or(|desktop| !desktop.windows.is_empty())
    }

    fn set_frozen(&mut self, frozen: FrozenDesktop) {
        self.backdrops = frozen
            .frames
            .iter()
            .map(|frame| {
                let image = &frame.image;
                (
                    frame.display.name.clone(),
                    Pixels::from_rgba(image.width(), image.height(), image.as_raw().clone()),
                )
            })
            .collect();
        self.frozen = Some(Arc::new(frozen));
    }

    fn selection_rect(&self) -> Option<Rect> {
        if self.selection.region.uses_area() {
            self.selection.rect.or(self.selection.suggestion)
        } else {
            self.target.as_ref().map(target_rect)
        }
    }

    fn hover(&mut self, display: &Display, point: Point) {
        self.pointer = point;
        if self.selection.is_dragging()
            || self.locked
            || self.menu.is_some()
            || self.dialog.is_some()
            || (!self.selection.region.uses_area() && self.ocr.is_some())
        {
            return;
        }
        self.update_hover_target(display, point);
    }

    fn update_hover_target(&mut self, display: &Display, point: Point) {
        if self.selection.region == Region::Fullscreen {
            self.target = Some(Target::Display(display.clone()));
            return;
        }
        let hit = self
            .desktop
            .as_ref()
            .and_then(|desktop| {
                desktop
                    .windows
                    .iter()
                    .find(|window| rect(window.rect).contains(point))
            })
            .cloned();
        if self.selection.region == Region::Window {
            self.target = hit.map(Target::Window);
        } else if self.selection.rect.is_none() {
            let suggestion =
                hit.and_then(|window| rect(window.rect).intersection(rect(display.rect)));
            self.selection.set_suggestion(suggestion);
        }
    }

    fn recall(&mut self) {
        let Some((previous_display, previous_rect)) = workflow::previous_area() else {
            self.notice = Some("No previous capture region".into());
            return;
        };
        let Some(display) = self.desktop.as_ref().and_then(|desktop| {
            desktop
                .displays
                .iter()
                .find(|display| display.name == previous_display)
        }) else {
            self.notice = Some("The previous capture display is disconnected".into());
            return;
        };
        self.selection.bounds = rect(display.rect);
        self.selection.set_mode(Mode::Snapshot);
        self.selection.set_region(Region::Area);
        self.selection.recall(rect(previous_rect));
        self.selection.ocr_enabled = false;
        self.ocr = None;
        self.toolbar_display = display.name.clone();
        self.keyboard_display = display.name.clone();
        self.toolbar_offset = Point::default();
    }

    fn capture_target(&self) -> Option<Target> {
        if self.selection.region.uses_area() {
            let area = self.selection.rect?.integral();
            let desktop = self.desktop.as_ref()?;
            let display = desktop
                .displays
                .iter()
                .find(|display| rect(display.rect) == self.selection.bounds)?;
            Some(Target::Area(display.clone(), capture_rect(area)))
        } else {
            self.target.clone()
        }
    }

    fn make_request(&self, destination: Destination) -> Option<Request> {
        Some(Request {
            target: self.capture_target()?,
            mode: self.selection.mode,
            region: self.selection.region,
            delay: self.selection.timer(),
            destination,
            frozen: self.alive_frozen(),
            preferences: self.selection.preferences.clone(),
            marks: self.selection.editor.marks.clone(),
            recording: self.recording.clone(),
            automatic_scroll: false,
        })
    }

    fn alive_frozen(&self) -> Option<Arc<FrozenDesktop>> {
        if self.selection.freeze_display() {
            self.frozen.clone()
        } else {
            None
        }
    }

    fn save_prefs(&mut self) {
        let current = &self.selection.preferences;
        match current.save_changes(&self.persisted_preferences) {
            Ok(()) => self.persisted_preferences.clone_from(current),
            Err(error) => self.notice = Some(format!("Settings could not be saved: {error}")),
        }
    }
}

fn rect(rect: backend::Rect) -> Rect {
    Rect::new(
        rect.x as f32,
        rect.y as f32,
        rect.width as f32,
        rect.height as f32,
    )
}

fn capture_rect(rect: Rect) -> backend::Rect {
    backend::Rect {
        x: rect.x as i32,
        y: rect.y as i32,
        width: rect.width as u32,
        height: rect.height as u32,
    }
}

fn target_rect(target: &Target) -> Rect {
    match target {
        Target::Area(_, area) => rect(*area),
        Target::Display(display) => rect(display.rect),
        Target::Window(window) => rect(window.rect),
    }
}

fn global(display: &Display, x: f32, y: f32) -> Point {
    Point::new(display.rect.x as f32 + x, display.rect.y as f32 + y)
}

fn hover(surface: &mut Surface, event: rune::PointerEvent, tx: &mut Tx) {
    let Some(display) = &surface.display else {
        return;
    };
    let mut session = surface.session.lock().unwrap();
    let before = (session.selection_rect(), session.pointer);
    session.hover(display, global(display, event.window_x, event.window_y));
    let after = (session.selection_rect(), session.pointer);
    if before.0 != after.0 {
        surface.redraw();
    }
    tx.instant();
}

fn drag(surface: &mut Surface, event: &mut rune::Drag, tx: &mut Tx) {
    let Some(display) = &surface.display else {
        return;
    };
    let [x, y] = event.window_point();
    let point = global(display, x, y);
    let mut session = surface.session.lock().unwrap();
    if session.working || session.countdown.is_some() || session.dialog.is_some() {
        return;
    }
    if session.menu.take().is_some() {
        tx.instant();
        return;
    }
    if event.phase == Phase::Down {
        session.pointer = point;
        session.notice = None;
        session.focus = None;
        session.dimensions = None;
        if session.keyboard_display != display.name {
            Surface::request_picker_keys(&surface.handles.lock().unwrap(), &display.name);
            session.keyboard_display.clone_from(&display.name);
        }
        let editor = &session.selection.editor;
        let text_box_active = editor.is_typing() || editor.selected_text_box().is_some();
        if session.selection.region.uses_area()
            && session.selection.bounds != rect(display.rect)
            && !text_box_active
        {
            session.selection.rect = None;
            session.selection.editor = Default::default();
            session.selection.bounds = rect(display.rect);
            session.selection.set_suggestion(None);
        }
        if session.selection.region.uses_area() && session.selection.rect.is_none() {
            session.hover(display, point);
        }
    }
    let mut confirm = false;
    let was_typing = session.selection.editor.is_typing();
    if event.cancelled() {
        session.selection.cancel_drag();
        session.selection.editor.cancel_draft();
    } else if session.selection.region.uses_area() {
        match event.phase {
            Phase::Down => {
                if let Some(area) = session.selection.rect
                    && session.selection.editor.begin(point, area, event.clicks)
                {
                } else {
                    session.selection.begin_drag(point);
                }
            }
            Phase::Move => {
                if session.selection.editor.is_drawing() {
                    if let Some(area) = session.selection.rect {
                        session.selection.editor.update(point, area);
                    }
                } else {
                    session.selection.update_drag(point);
                }
            }
            Phase::Up => {
                if session.selection.editor.handles_pointer_release() {
                    if let Some(area) = session.selection.rect {
                        session.selection.editor.release(point, area);
                        if let Some(deadline) = session.selection.editor.text_deselect_at() {
                            tx.wake_after(deadline.saturating_duration_since(Instant::now()));
                        }
                    }
                } else {
                    confirm = session.selection.release_drag(point);
                }
            }
        }
    } else if event.phase == Phase::Up {
        session.pointer = point;
        session.update_hover_target(display, point);
        session.locked = session.target.is_some();
        confirm = session.locked && session.selection.instant_capture();
    }
    if !was_typing
        && session.selection.editor.is_typing()
        && let Some(mark) = &session.selection.editor.draft
    {
        surface.annotation_text = rune::TextEdit::new(mark.label.clone());
        surface.annotation_text.anchor = mark.label.len();
        surface.annotation_text.focus = mark.label.len();
        tx.focus("annotation-editor", false);
    }
    let recognize = event.phase == Phase::Up
        && !event.cancelled()
        && session.selection.captures_text()
        && session.selection_rect().is_some_and(|target| {
            session
                .ocr
                .as_ref()
                .is_none_or(|ocr| target != ocr.target_area)
        });
    if recognize {
        session.ocr = None;
    } else if event.phase == Phase::Up && session.selection_rect().is_none() {
        session.ocr = None;
    }
    drop(session);
    if confirm {
        act(surface, Action::Confirm(Destination::Default), tx);
    }
    if recognize {
        workflow::start_ocr(surface.clone());
    }
    surface.redraw();
    tx.instant();
}

fn poll(surface: &mut Surface, _: f64, tx: &mut Tx) -> bool {
    let mut session = surface.session.lock().unwrap();
    if let Some((deadline, _)) = session.countdown.as_ref() {
        if *deadline <= Instant::now() {
            let (_, request) = session.countdown.take().unwrap();
            drop(session);
            workflow::start_capture(surface.clone(), request);
            return true;
        }
        tx.wake_after(Duration::from_millis(80));
        return true;
    }
    if surface.role == Role::Status {
        if let Some(active) = &session.status {
            tx.wake_after(if active.recording.is_some() {
                Duration::from_millis(50)
            } else {
                Duration::from_secs(1)
            });
            return true;
        }
        if let Some(expires) = session
            .artifact
            .as_ref()
            .and_then(|artifact| artifact.expires)
        {
            let remaining = expires.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                drop(session);
                surface.quit();
                return false;
            }
            tx.wake_after(remaining);
        }
        return false;
    }
    if let Some(deadline) = session.selection.editor.text_deselect_at() {
        let now = Instant::now();
        if session.selection.editor.expire_text_deselect(now) {
            drop(session);
            surface.redraw();
            return true;
        }
        tx.wake_after(deadline.saturating_duration_since(now));
        return false;
    }
    if !session.working {
        let previous = session.theme;
        session.theme = Theme::reload(session.selection.preferences.appearance, Some(previous));
        tx.wake_after(Duration::from_secs(2));
        if previous != session.theme {
            drop(session);
            surface.redraw();
            return true;
        }
    }
    false
}

fn act(surface: &mut Surface, action: Action, tx: &mut Tx) {
    let mut session = surface.session.lock().unwrap();
    if let Some(controls) = session
        .status
        .as_ref()
        .and_then(|active| active.recording.as_ref())
    {
        let toggle = match action {
            Action::RecordCursor => Some(&controls.cursor),
            Action::RecordMic if controls.has_microphone() => Some(&controls.microphone),
            Action::RecordAudio if controls.has_system_audio() => Some(&controls.system_audio),
            _ => None,
        };
        if let Some(toggle) = toggle {
            toggle.fetch_xor(true, Ordering::AcqRel);
            tx.instant();
            return;
        }
    }
    let was_frozen = session.selection.freeze_display();
    let mut prefs_changed = false;
    match action {
        Action::Mode(mode) => {
            if mode == Mode::Record && !session.record_available {
                session.notice = Some("Recording requires FFmpeg".into());
                tx.instant();
                return;
            }
            session.selection.set_mode(mode);
            if session.selection.region == Region::Window && !session.window_available() {
                session.selection.set_region(Region::Area);
            }
            session.target = None;
            session.locked = false;
            session.ocr = None;
            session.selection.ocr_enabled = false;
            session.focus = None;
            prefs_changed = true;
        }
        Action::Region(region) => {
            if region == Region::Window && !session.window_available() {
                return;
            }
            let current = session.target.as_ref().map(target_rect);
            session.selection.set_region(region);
            if region == Region::Scrolling
                && let Some(current) = current
            {
                session.selection.rect = current.intersection(session.selection.bounds);
            }
            session.target = None;
            session.locked = false;
            session.ocr = None;
            session.selection.ocr_enabled = false;
            prefs_changed = true;
        }
        Action::Menu(menu) => {
            session.menu = if session.menu == Some(menu) {
                None
            } else {
                Some(menu)
            };
            session.menu_focus = 0;
        }
        Action::Timer(seconds) => {
            session.selection.set_timer(seconds);
            session.menu = None;
            prefs_changed = true;
        }
        Action::Instant => {
            session.selection.toggle_instant_capture();
            session.menu = None;
            prefs_changed = true;
        }
        Action::Freeze => {
            session.selection.preferences.freeze_display =
                !session.selection.preferences.freeze_display;
            session.menu = None;
            prefs_changed = true;
        }
        Action::Stage => {
            session.selection.stage_area = !session.selection.stage_area;
            session.menu = None;
        }
        Action::Recall => {
            session.recall();
            Surface::request_picker_keys(
                &surface.handles.lock().unwrap(),
                &session.keyboard_display,
            );
            session.menu = None;
            prefs_changed = true;
        }
        Action::Scale(step, palette) => {
            let scale = (step.clamp(-4, 4) as f32 / 2.0).exp2();
            if palette {
                session.selection.preferences.palette_scale = scale;
            } else {
                session.selection.preferences.toolbar_scale = scale;
            }
            session.menu = None;
            prefs_changed = true;
        }
        Action::Tool(tool) => {
            session.selection.select_tool(tool);
        }
        Action::Ink(ink) => {
            session.selection.editor.ink = ink;
        }
        Action::Undo => {
            session.selection.editor.undo();
        }
        Action::Redo => {
            session.selection.editor.redo();
        }
        Action::Ocr => {
            if session.working
                || !session.ocr_available
                || session.selection.mode == Mode::Record
                || session.selection.region == Region::Scrolling
            {
                return;
            }
            session.selection.toggle_ocr();
            session.menu = None;
            session.ocr = None;
            if session.selection.captures_text() {
                drop(session);
                workflow::start_ocr(surface.clone());
                surface.redraw();
                tx.instant();
                return;
            }
        }
        Action::Confirm(destination) => {
            if session.working || session.countdown.is_some() || session.selection.is_dragging() {
                return;
            }
            session.menu = None;
            if session.selection.captures_text() {
                if let Some(ocr) = &mut session.ocr {
                    ocr.selection = None;
                    let text = ocr.text();
                    drop(session);
                    workflow::copy_text(surface.clone(), text);
                    return;
                }
            } else {
                session.selection.editor.finish_text();
                if let Some(request) = session.make_request(destination) {
                    if request.mode == Mode::Record {
                        if !session.record_available {
                            session.notice = Some("Recording requires FFmpeg".into());
                            tx.instant();
                            return;
                        }
                        session.dialog = Some(Dialog::Recording);
                    } else if request.region == Region::Scrolling {
                        session.dialog = Some(Dialog::Scrolling);
                    } else {
                        drop(session);
                        begin_capture(surface, request, tx);
                        return;
                    }
                } else {
                    session.notice = Some("Select something to capture".into());
                }
            }
        }
        Action::StartRecording => {
            session.dialog = None;
            if let Some(request) = session.make_request(Destination::Default) {
                drop(session);
                begin_capture(surface, request, tx);
                return;
            }
        }
        Action::StartScrolling(automatic) => {
            session.dialog = None;
            if let Some(mut request) = session.make_request(Destination::Default) {
                request.automatic_scroll = automatic;
                if automatic {
                    request.delay = request.delay.max(3);
                }
                drop(session);
                begin_capture(surface, request, tx);
                return;
            }
        }
        Action::CopyOcrSelection => {
            if let Some(ocr) = &session.ocr {
                let text = ocr.text();
                drop(session);
                workflow::copy_text(surface.clone(), text);
                return;
            }
        }
        Action::Dialog(dialog) => {
            session.dialog = Some(dialog);
            session.menu = None;
            session.dimensions = None;
            session.selection.editor.finish_text();
            if session.keyboard_display != session.toolbar_display {
                let output = session.toolbar_display.clone();
                Surface::request_picker_keys(&surface.handles.lock().unwrap(), &output);
                session.keyboard_display = output;
            }
        }
        Action::CloseDialog => {
            if surface.role == Role::Settings && session.dialog == Some(Dialog::Shortcuts) {
                session.dialog = Some(Dialog::Settings);
            } else {
                session.dialog = None;
                if surface.role == Role::Settings {
                    tx.close_window();
                }
            }
        }
        Action::Cancel | Action::Dismiss => {
            drop(session);
            if surface.role == Role::Settings {
                tx.close_window();
            } else {
                surface.quit();
            }
            return;
        }
        Action::Appearance(appearance) => {
            session.selection.preferences.appearance = appearance;
            session.theme = Theme::load(appearance);
            prefs_changed = true;
        }
        Action::AutoSave => {
            session.selection.preferences.auto_save = !session.selection.preferences.auto_save;
            prefs_changed = true;
        }
        Action::AutoCopy => {
            session.selection.preferences.auto_copy = !session.selection.preferences.auto_copy;
            prefs_changed = true;
        }
        Action::Preview => {
            session.selection.preferences.preview = !session.selection.preferences.preview;
            prefs_changed = true;
        }
        Action::AutoDismiss => {
            session.selection.preferences.preview_auto_dismiss =
                !session.selection.preferences.preview_auto_dismiss;
            prefs_changed = true;
        }
        Action::DismissDelay(change) => {
            let delay = session.selection.preferences.preview_dismiss_delay;
            session.selection.preferences.preview_dismiss_delay =
                (delay as i32 + change).clamp(1, 300) as u32;
            prefs_changed = true;
        }
        Action::RecordFps(fps) => session.recording.fps = fps,
        Action::RecordQuality => session.recording.quality = session.recording.quality.next(),
        Action::RecordCursor => session.recording.cursor = !session.recording.cursor,
        Action::RecordMic => session.recording.microphone = !session.recording.microphone,
        Action::RecordAudio => session.recording.system_audio = !session.recording.system_audio,
        Action::Stop | Action::Discard => {
            if let Some(active) = &session.status {
                active.stop(matches!(action, Action::Discard));
            }
        }
        Action::CopyResult
        | Action::SaveResult
        | Action::OpenResult
        | Action::RevealResult
        | Action::TrashResult => {
            drop(session);
            workflow::artifact_action(surface.clone(), action);
            return;
        }
        Action::FormatText(format) => {
            if let Some(mark) = &session.selection.editor.draft {
                let mut style = mark.text_style;
                match format {
                    TextFormat::Bold => style.bold = !style.bold,
                    TextFormat::Italic => style.italic = !style.italic,
                    TextFormat::Underline => style.underline = !style.underline,
                    TextFormat::Size(step) => style.size += step,
                    TextFormat::Align(alignment) => style.alignment = alignment,
                }
                session.selection.editor.set_text_style(style);
                fit_text(&mut session);
                tx.focus("annotation-editor", false);
            }
        }
        Action::FinishText => session.selection.editor.finish_text(),
        Action::Dimensions(index) => {
            if let Some(area) = session.selection.rect {
                session.dimensions = Some(DimensionEdit {
                    field: index,
                    value: [format!("{:.0}", area.width), format!("{:.0}", area.height)],
                    replace: true,
                });
            }
        }
    }
    if matches!(action, Action::Mode(_) | Action::Region(_)) {
        if let Some(display) = session
            .desktop
            .as_ref()
            .and_then(|desktop| {
                desktop.display_at(session.pointer.x as i32, session.pointer.y as i32)
            })
            .or(surface.display.as_ref())
            .cloned()
        {
            let pointer = session.pointer;
            session.hover(&display, pointer);
        }
    }
    if matches!(
        action,
        Action::RecordFps(_)
            | Action::RecordQuality
            | Action::RecordCursor
            | Action::RecordMic
            | Action::RecordAudio
    ) {
        session.selection.preferences.recording = model::RecordingPreferences {
            fps: session.recording.fps,
            quality: session.recording.quality,
            cursor: session.recording.cursor,
            microphone: session.recording.microphone,
            system_audio: session.recording.system_audio,
        };
        prefs_changed = true;
    }
    if prefs_changed {
        session.save_prefs();
    }
    let should_freeze = session.selection.freeze_display();
    if was_frozen && !should_freeze {
        session.backdrops.clear();
        session.frozen = None;
    }
    drop(session);
    if surface.role == Role::Picker && !was_frozen && should_freeze {
        workflow::refresh_freeze(surface.clone());
    }
    surface.redraw();
    tx.instant();
}

fn begin_capture(surface: &Surface, request: Request, tx: &mut Tx) {
    if request.delay > 0 {
        let deadline = Instant::now() + Duration::from_secs(u64::from(request.delay));
        surface.session.lock().unwrap().countdown = Some((deadline, request));
        tx.wake_after(Duration::from_millis(80));
        surface.redraw();
    } else {
        workflow::start_capture(surface.clone(), request);
    }
}

fn key(surface: &mut Surface, event: &KeyEvent, tx: &mut Tx) -> bool {
    let mut session = surface.session.lock().unwrap();
    if tx.key_repeat() {
        return if session.dimensions.is_some()
            && matches!(event.key, Key::Backspace | Key::Delete | Key::Text(_))
        {
            let handled = handle_dimensions(&mut session, event);
            if handled {
                tx.instant();
            }
            handled
        } else {
            false
        };
    }
    if surface.role == Role::Status {
        let command = match event.key {
            Key::Enter if session.status.is_some() => Action::Stop,
            Key::Escape if session.status.is_some() => Action::Discard,
            Key::Escape => Action::Dismiss,
            _ if event.is_command('c') => Action::CopyResult,
            _ if event.is_command('s') => Action::SaveResult,
            _ => return false,
        };
        drop(session);
        act(surface, command, tx);
        return true;
    }
    if session.dimensions.is_some() {
        let before = session.selection.rect;
        if handle_dimensions(&mut session, event) {
            if session.selection.captures_text() && session.selection.rect != before {
                session.ocr = None;
                drop(session);
                workflow::start_ocr(surface.clone());
                surface.redraw();
            }
            tx.instant();
            return true;
        }
    }
    if session.selection.editor.is_typing() {
        drop(session);
        return text_key(surface, event, tx);
    }
    if session.dialog.is_some() {
        let action = match event.key {
            Key::Escape => Action::CloseDialog,
            Key::Enter if session.dialog == Some(Dialog::Recording) => Action::StartRecording,
            Key::Enter if session.dialog == Some(Dialog::Scrolling) => {
                Action::StartScrolling(false)
            }
            _ if is_shortcuts_key(event, tx) => Action::Dialog(Dialog::Shortcuts),
            _ if event.is_command(',') => Action::Dialog(Dialog::Settings),
            _ => return false,
        };
        drop(session);
        act(surface, action, tx);
        return true;
    }
    if session.countdown.is_some() {
        if event.key != Key::Escape {
            return false;
        }
        session.countdown = None;
        surface.redraw();
        tx.instant();
        return true;
    }
    let action = if let Some(menu) = session.menu {
        let entries = view::menu_actions(&session, menu);
        match &event.key {
            Key::Escape => Action::Menu(menu),
            Key::Up | Key::Down => {
                if !entries.is_empty() {
                    let next = if event.key == Key::Up {
                        entries.len() - 1
                    } else {
                        1
                    };
                    session.menu_focus = (session.menu_focus + next) % entries.len();
                }
                tx.instant();
                return true;
            }
            Key::Enter => match entries.get(session.menu_focus) {
                Some(action) => *action,
                None => return true,
            },
            Key::Text(value) if value == " " => match entries.get(session.menu_focus) {
                Some(action) => *action,
                None => return true,
            },
            _ => return false,
        }
    } else {
        match &event.key {
            Key::Escape => {
                if session.selection.captures_text() {
                    session.selection.toggle_ocr();
                    session.ocr = None;
                } else if session.locked {
                    session.locked = false;
                    session.target = None;
                } else if session.selection.cancel() {
                    drop(session);
                    act(surface, Action::Cancel, tx);
                    return true;
                }
                surface.redraw();
                tx.instant();
                return true;
            }
            Key::Enter => Action::Confirm(Destination::Default),
            Key::Tab if !event.mods.shift => {
                session.selection.toggle_toolbar();
                session.focus = None;
                surface.redraw();
                tx.instant();
                return true;
            }
            Key::Up | Key::Down | Key::Left | Key::Right | Key::Tab
                if session.selection.toolbar_visible =>
            {
                let groups = view::toolbar_actions(&session);
                let (group, index) = session.focus.unwrap_or((1, 0));
                session.focus = Some(match event.key {
                    Key::Up | Key::Tab => ((group + 2) % 3, 0),
                    Key::Down => ((group + 1) % 3, 0),
                    Key::Left => (
                        group,
                        (index + groups[group].len() - 1) % groups[group].len(),
                    ),
                    _ => (group, (index + 1) % groups[group].len()),
                });
                surface.redraw();
                tx.instant();
                return true;
            }
            Key::Text(value) if value == " " => {
                if let Some((group, index)) = session.focus {
                    view::toolbar_actions(&session)[group][index]
                } else {
                    Action::Confirm(Destination::Default)
                }
            }
            Key::Text(value) if value == "`" => {
                Action::Mode(if session.selection.mode == Mode::Snapshot {
                    Mode::Record
                } else {
                    Mode::Snapshot
                })
            }
            Key::Text(value)
                if !event.mods.ctrl
                    && !event.mods.cmd
                    && !event.mods.alt
                    && !event.mods.logo
                    && !event.mods.shift
                    && Region::shortcut(value)
                        .is_some_and(|region| session.selection.mode.supports(region)) =>
            {
                Action::Region(Region::shortcut(value).unwrap())
            }
            Key::Text(value) if value.eq_ignore_ascii_case("o") => Action::Ocr,
            _ if is_shortcuts_key(event, tx) => Action::Dialog(Dialog::Shortcuts),
            _ if event.is_command(',') => Action::Dialog(Dialog::Settings),
            _ if event.is_command('r') => Action::Recall,
            _ if event.is_command('z') && event.mods.shift => Action::Redo,
            _ if event.is_command('z') => Action::Undo,
            _ if event.is_command('a') && session.selection.captures_text() => {
                if let Some(ocr) = &mut session.ocr
                    && !ocr.words.is_empty()
                {
                    ocr.selection = Some((0, ocr.words.len() - 1));
                }
                surface.redraw();
                tx.instant();
                return true;
            }
            _ if event.is_command('c') && session.selection.captures_text() => {
                Action::CopyOcrSelection
            }
            _ if event.is_command('c')
                && session.selection.mode == Mode::Snapshot
                && session.selection.region != Region::Scrolling =>
            {
                Action::Confirm(Destination::Copy)
            }
            _ if event.is_command('s')
                && session.selection.mode == Mode::Snapshot
                && session.selection.region != Region::Scrolling =>
            {
                Action::Confirm(Destination::Save)
            }
            _ => return false,
        }
    };
    drop(session);
    act(surface, action, tx);
    true
}

fn is_shortcuts_key(event: &KeyEvent, tx: &Tx) -> bool {
    event.mods.alt
        && (event.is_command(',')
            || (event.mods.ctrl
                && (tx.key_base() == Some(',')
                    || matches!(&event.key, Key::Text(text) if text == ","))))
}

fn handle_dimensions(session: &mut Session, event: &KeyEvent) -> bool {
    let edit = session.dimensions.as_mut().unwrap();
    match &event.key {
        Key::Escape => {
            session.dimensions = None;
        }
        Key::Enter => {
            if let (Ok(width), Ok(height)) = (edit.value[0].parse(), edit.value[1].parse()) {
                session.selection.apply_dimensions(width, height);
            }
            session.dimensions = None;
        }
        Key::Tab => {
            edit.field = 1 - edit.field;
            edit.replace = true;
        }
        Key::Backspace | Key::Delete => {
            if edit.replace {
                edit.value[edit.field].clear();
            } else {
                edit.value[edit.field].pop();
            }
            edit.replace = false;
        }
        Key::Text(value) if value.bytes().all(|byte| byte.is_ascii_digit()) => {
            if edit.replace {
                edit.value[edit.field].clear();
            }
            edit.replace = false;
            if edit.value[edit.field].len() < 6 {
                edit.value[edit.field].push_str(value);
            }
        }
        _ if event.is_command('a') => edit.replace = true,
        _ => return false,
    }
    true
}

fn text_key(surface: &mut Surface, event: &KeyEvent, tx: &mut Tx) -> bool {
    let action = match &event.key {
        Key::Escape => Action::FinishText,
        _ if event.is_command('b') => Action::FormatText(TextFormat::Bold),
        _ if event.is_command('i') => Action::FormatText(TextFormat::Italic),
        _ if event.is_command('u') => Action::FormatText(TextFormat::Underline),
        _ if event.mods.shift && event.is_command('l') => {
            Action::FormatText(TextFormat::Align(model::TextAlignment::Left))
        }
        _ if event.mods.shift && event.is_command('e') => {
            Action::FormatText(TextFormat::Align(model::TextAlignment::Center))
        }
        _ if event.mods.shift && event.is_command('r') => {
            Action::FormatText(TextFormat::Align(model::TextAlignment::Right))
        }
        _ => return false,
    };
    act(surface, action, tx);
    true
}

fn fit_text(session: &mut Session) {
    if let Some(area) = session.selection.rect
        && let Some(mark) = &session.selection.editor.draft
        && let Some(height) = crate::artwork::measure_text(mark)
    {
        session.selection.editor.fit_text_height(height, area);
    }
}

fn text_change(surface: &mut Surface, tx: &mut Tx) {
    let mut session = surface.session.lock().unwrap();
    session
        .selection
        .editor
        .set_text(surface.annotation_text.text.clone());
    fit_text(&mut session);
    tx.instant();
}
