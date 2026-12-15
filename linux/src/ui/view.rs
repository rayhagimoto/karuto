use super::{
    Action, Dialog, Menu, Role, Session, Surface, TextFormat, act, drag, global, hover, icons,
    rect, settings, text_change, text_key, workflow,
};
use crate::artwork;
use crate::model::{
    HANDLE_SIZE, Handle, Ink, Mode, Point, Rect, Region, SHADE_OPACITY, TIMER_DELAYS,
    TextAlignment, Theme, Tool,
};
use rune::{Color, Cursor, Cx, El, Icon, Phase, SurfaceFit, TextStyle, col, el, icon, row, text};
use std::time::Instant;
use workflow::{Artifact, Destination, ScrollStatus};

pub(super) const STATUS_SIZE: (f32, f32) = (352.0, 280.0);
const PREVIEW_PADDING: f32 = 16.0;
pub(super) const CONTROL_SIZE: (f32, f32) = (302.0, 104.0);
const RECORDING_CONTROL_PADDING: f32 = 16.0;
pub(super) const RECORDING_CONTROL_SIZE: (f32, f32) = (
    252.0 + RECORDING_CONTROL_PADDING * 2.0,
    52.0 + RECORDING_CONTROL_PADDING * 2.0,
);

pub(super) fn render(surface: &Surface, _: &mut Cx<Surface>) -> El {
    let session = surface.session.lock().unwrap();
    if surface.role == Role::Status {
        return status(&session);
    }
    if surface.role == Role::Settings {
        return match session.dialog {
            Some(Dialog::Shortcuts) => settings::shortcuts(&session, &surface.settings_search),
            Some(Dialog::About) => settings::about(&session),
            _ => settings::render(&session, true, &surface.settings_folder),
        };
    }
    let Some(display) = &surface.display else {
        return el().w_full().h_full();
    };
    let screen = rect(display.rect);
    let host = session.toolbar_display == display.name;
    let mut root = el().key("karuto-picker").w_full().h_full();
    if let Some((_, backdrop)) = session.backdrops.iter().find(|(id, _)| id == &display.name) {
        root = root.child(at(el().pixels(backdrop), screen, screen));
    }
    if let Some(ocr) = &session.ocr
        && ocr.area.intersection(screen).is_some()
    {
        root = root.child(at(el().pixels(&ocr.pixels), ocr.area, screen));
    }
    let aperture = session
        .selection_rect()
        .filter(|area| area.intersection(screen).is_some());
    let mut canvas = el()
        .key("capture-canvas")
        .w_full()
        .h_full()
        .hit()
        .cursor(canvas_cursor(&session))
        .label("Capture selection")
        .on_pointer_move_local(hover)
        .on_drag(drag);
    if session.countdown.is_none() {
        canvas = canvas.children(shade(screen, aperture));
    }
    if let Some(area) = aperture {
        let adjust = session.selection.region.uses_area() && session.selection.rect.is_some();
        let suggestion = if session.selection.region.uses_area() {
            session.selection.rect.is_none()
        } else {
            !session.locked
        };
        canvas = canvas.child(at(
            el().key("selection-shadow")
                .border(3.0, Color::BLACK.alpha(0.38)),
            area,
            screen,
        ));
        let outline = el()
            .key("selection-outline")
            .border(1.0, Color::WHITE.alpha(0.97));
        canvas = canvas.child(at(
            if suggestion {
                outline.border_dash(6.0, 4.0)
            } else {
                outline
            },
            area,
            screen,
        ));
        if adjust {
            let editor = &session.selection.editor;
            let draft = editor.is_typing().then(|| editor.draft.as_ref()).flatten();
            let marks: Vec<_> = editor
                .visible_marks()
                .filter(|mark| draft.is_none_or(|draft| !std::ptr::eq(draft, *mark)))
                .cloned()
                .collect();
            let layer = if marks.is_empty() {
                None
            } else {
                let mosaic = marks.iter().any(|mark| mark.tool == Tool::Mosaic);
                let sampled = if mosaic {
                    session
                        .alive_frozen()
                        .and_then(|frozen| frozen.capture(super::capture_rect(area)).ok())
                } else {
                    None
                };
                artwork::preview(area, &marks, sampled.as_ref())
            };
            if let Some(layer) = layer {
                let pixels =
                    rune::Pixels::from_rgba(layer.width(), layer.height(), layer.into_raw());
                canvas = canvas.child(at(el().pixels(&pixels), area, screen));
            }
            let selected_text = editor.selected_text_box();
            let text_box = editor
                .draft
                .as_ref()
                .filter(|mark| mark.tool == Tool::Text)
                .map(crate::model::Mark::rect)
                .or(selected_text);
            if session.countdown.is_none()
                && !editor.is_typing()
                && let Some(box_rect) =
                    text_box.filter(|rect| rect.width > 1.0 && rect.height > 1.0)
            {
                let frame = Rect::new(
                    area.x + box_rect.x,
                    area.y + box_rect.y,
                    box_rect.width,
                    box_rect.height,
                );
                let outline = el().key("text-box-outline").border(1.0, Color::WHITE);
                let outline = if selected_text.is_some() {
                    outline
                } else {
                    outline.shadow(0.0, 2.0, Color::BLACK.alpha(0.86))
                };
                canvas = canvas.child(at(outline, frame, screen));
                if selected_text.is_some() {
                    for (index, point) in frame.handles().into_iter().enumerate() {
                        let size = HANDLE_SIZE - 2.0;
                        let handle =
                            Rect::new(point.x - size / 2.0, point.y - size / 2.0, size, size);
                        canvas = canvas.child(at(
                            el().key(format!("text-handle-{index}"))
                                .fill(Color::WHITE)
                                .border(1.0, Color::BLACK.alpha(0.65)),
                            handle,
                            screen,
                        ));
                    }
                }
            }
            if session.countdown.is_none() {
                for (index, point) in area.handles().into_iter().enumerate() {
                    let size = HANDLE_SIZE;
                    let handle = Rect::new(point.x - size / 2.0, point.y - size / 2.0, size, size);
                    canvas = canvas.child(at(
                        el().key(format!("handle-{index}"))
                            .radius(1.5)
                            .fill(Color::WHITE)
                            .shadow(0.0, 2.0, Color::BLACK.alpha(0.86)),
                        handle,
                        screen,
                    ));
                }
            }
        }
    }
    root = root.child(at(canvas, screen, screen));
    if let Some(ocr) = &session.ocr {
        for (index, word) in ocr.words.iter().enumerate() {
            let place = ocr.local_rect(word.rect);
            if place.intersection(screen).is_none() {
                continue;
            }
            let selected = ocr
                .selection
                .is_some_and(|(a, b)| (a.min(b)..=a.max(b)).contains(&index));
            let paint = if selected {
                rgb(session.theme.accent).alpha(0.50)
            } else {
                rgb(session.theme.accent).alpha(0.13)
            };
            let word = el()
                .key(format!("word-{index}"))
                .hit()
                .label(&word.text)
                .cursor(Cursor::Text)
                .radius(2.0)
                .fill(paint)
                .hover_fill(rgb(session.theme.accent).alpha(0.43))
                .on_drag(move |s: &mut Surface, event, tx| {
                    let Some(display) = &s.display else {
                        return;
                    };
                    let mut session = s.session.lock().unwrap();
                    let Some(ocr) = &mut session.ocr else {
                        return;
                    };
                    match event.phase {
                        Phase::Down => ocr.selection = Some((index, index)),
                        Phase::Move | Phase::Up => {
                            let [x, y] = event.window_point();
                            if let Some(next) = ocr.word_at(global(display, x, y)) {
                                ocr.selection = Some((index, next));
                            }
                            if event.phase == Phase::Up && !event.cancelled() && event.clicks == 2 {
                                let text = ocr.text();
                                drop(session);
                                workflow::copy_text(s.clone(), text);
                                return;
                            }
                        }
                    }
                    tx.instant();
                });
            root = root.child(at(word, place, screen));
        }
    }
    if let Some((deadline, _)) = &session.countdown {
        if host {
            let remaining = deadline
                .saturating_duration_since(Instant::now())
                .as_secs_f32()
                .ceil()
                .max(1.0);
            let bubble = Rect::new(
                screen.center().x - 47.0,
                screen.center().y - 47.0,
                94.0,
                94.0,
            );
            root = root.child(at(
                panel(el().center(), session.theme, 27.0).child(label(
                    format!("{remaining:.0}"),
                    42.0,
                    550.0,
                    rgb(session.theme.foreground),
                )),
                bubble,
                screen,
            ));
        }
        return root;
    }
    let toolbar_rect = toolbar_rect(&session, screen);
    if let Some(area) = aperture
        && session.dialog.is_none()
    {
        let owns_area = session.selection.region.uses_area() && session.selection.bounds == screen;
        if let Some(visible) = area.intersection(screen) {
            if owns_area && session.selection.rect.is_some() {
                if session.selection.is_dragging() {
                    root = root.child(badge(
                        format!("{:.0} × {:.0}", area.width, area.height),
                        visible,
                        screen,
                    ));
                } else {
                    let use_palette = session.selection.can_annotate();
                    let palette = if use_palette {
                        Some(palette_rect(&session, area, screen, toolbar_rect))
                    } else {
                        None
                    };
                    root = root.child(dimensions(&session, area, screen, toolbar_rect, palette));
                    if let Some(position) = palette {
                        root = root.child(at(palette_view(&session, position), position, screen));
                    }
                    if let Some(mark) = session
                        .selection
                        .editor
                        .draft
                        .as_ref()
                        .filter(|_| session.selection.editor.is_typing())
                    {
                        let box_ = mark.rect();
                        let position =
                            Rect::new(area.x + box_.x, area.y + box_.y, box_.width, box_.height);
                        root = root
                            .child(annotation_editor(surface, &session, mark, position, screen));
                        root = root.child(text_formatter(
                            &session,
                            mark.text_style,
                            position,
                            screen,
                            palette,
                        ));
                    }
                }
            } else if session.selection.region == Region::Window {
                if let Some(crate::backend::Target::Window(window)) = &session.target {
                    let title = if window.title.is_empty() {
                        &window.app
                    } else {
                        &window.title
                    };
                    root = root.child(badge(title.clone(), visible, screen));
                }
            } else if session.selection.region == Region::Fullscreen {
                root = root.child(badge(display.name.clone(), visible, screen));
            }
        }
    }
    if host && session.selection.toolbar_visible && session.dialog.is_none() {
        root = root.child(at(toolbar(&session, toolbar_rect), toolbar_rect, screen));
    }
    if host && session.dialog.is_none() {
        let information = session.notice.clone().or_else(|| {
            if session.selection.toolbar_visible
                && !session.selection.is_dragging()
                && session.menu.is_none()
            {
                hint(&session)
            } else {
                None
            }
        });
        if let Some(message) = information {
            let height = if session.notice.is_some() { 36.0 } else { 20.0 };
            let top = (toolbar_rect.bottom() + 6.0).min(screen.bottom() - height - 4.0);
            let width = (screen.width - 24.0).min(680.0);
            let at_rect = Rect::new(toolbar_rect.center().x - width / 2.0, top, width, height)
                .moved(Point::default(), screen);
            let notice = el()
                .center()
                .child(label(message, 11.0, 550.0, Color::WHITE).wrap());
            let notice = if session.notice.is_some() {
                notice
                    .fill(Color::BLACK.alpha(0.80))
                    .radius(8.0)
                    .padding(4.0)
            } else {
                notice
            };
            root = root.child(at(notice, at_rect, screen));
        }
    }
    if let Some(menu) = session.menu
        && if menu == Menu::PaletteSize {
            session.selection.bounds == screen
        } else {
            host
        }
    {
        root = root.child(menu_view(&session, menu, toolbar_rect, screen));
    }
    if let Some(dialog) = session.dialog
        && host
    {
        let dim = el().fill(Color::BLACK.alpha(0.38)).hit();
        root = root.child(at(dim, screen, screen));
        let size: (f32, f32) = match dialog {
            Dialog::Recording => (498.0, 370.0),
            Dialog::About => (380.0, 220.0),
            Dialog::Settings => (692.0, 760.0),
            _ => (692.0, 560.0),
        };
        let width = size.0.min(screen.width - 20.0);
        let height = size.1.min(screen.height - 20.0);
        let center = screen.center();
        let area = Rect::new(
            center.x - width / 2.0,
            center.y - height / 2.0,
            width,
            height,
        );
        let content = match dialog {
            Dialog::Settings => settings::render(&session, false, &surface.settings_folder),
            Dialog::Shortcuts => settings::shortcuts(&session, &surface.settings_search),
            Dialog::Recording => recording_dialog(&session),
            Dialog::About => settings::about(&session),
        };
        let dialog_panel = if dialog == Dialog::Settings {
            content
                .hit()
                .radius(18.0)
                .fill(rgb(session.theme.panel))
                .shadow(4.0, 18.0, Color::BLACK.alpha(0.46))
        } else {
            panel(content.hit(), session.theme, 18.0)
        };
        root = root.child(at(dialog_panel.clip_rounded(18.0), area, screen));
    }
    root
}

fn at(element: El, area: Rect, screen: Rect) -> El {
    element.size(area.width.max(0.0), area.height.max(0.0)).pin(
        Some(area.x - screen.x),
        Some(area.y - screen.y),
        None,
        None,
    )
}

fn shade(screen: Rect, aperture: Option<Rect>) -> Vec<El> {
    let Some(clear) = aperture.and_then(|area| area.intersection(screen)) else {
        return vec![at(
            el().fill(Color::BLACK.alpha(SHADE_OPACITY)),
            screen,
            screen,
        )];
    };
    [
        Rect::new(screen.x, screen.y, screen.width, clear.y - screen.y),
        Rect::new(
            screen.x,
            clear.bottom(),
            screen.width,
            screen.bottom() - clear.bottom(),
        ),
        Rect::new(screen.x, clear.y, clear.x - screen.x, clear.height),
        Rect::new(
            clear.right(),
            clear.y,
            screen.right() - clear.right(),
            clear.height,
        ),
    ]
    .into_iter()
    .filter(|segment| segment.width > 0.0 && segment.height > 0.0)
    .map(|segment| {
        at(
            el().fill(Color::BLACK.alpha(SHADE_OPACITY)),
            segment,
            screen,
        )
    })
    .collect()
}

fn canvas_cursor(session: &Session) -> Cursor {
    if session.selection.editor.tool == Tool::Text {
        return Cursor::Text;
    }
    if session.selection.editor.tool != Tool::Select {
        return Cursor::Crosshair;
    }
    if let Some(area) = session.selection.rect {
        if let Some(handle) = area.handle_at(session.pointer) {
            return match handle {
                Handle::TopLeft | Handle::BottomRight => Cursor::ResizeNwse,
                Handle::TopRight | Handle::BottomLeft => Cursor::ResizeNesw,
                Handle::Top | Handle::Bottom => Cursor::ResizeNs,
                Handle::Left | Handle::Right => Cursor::ResizeEw,
            };
        }
        if area.contains(session.pointer) {
            return Cursor::Move;
        }
    }
    Cursor::Crosshair
}

pub(super) fn rgb([r, g, b]: [u8; 3]) -> Color {
    // Omarchy palettes are sRGB; Rune's Color channels are linear sRGB.
    let linear = |channel: u8| {
        let value = f32::from(channel) / 255.0;
        if value <= 0.04045 {
            value / 12.92
        } else {
            ((value + 0.055) / 1.055).powf(2.4)
        }
    };
    Color {
        r: linear(r),
        g: linear(g),
        b: linear(b),
        a: 1.0,
    }
}

#[cfg(test)]
mod color_tests {
    #[test]
    fn omarchy_srgb_colors_round_trip_through_rune() {
        assert_eq!(super::rgb([0x1e, 0x1e, 0x2e]).hex(), "#1e1e2eff");
        assert_eq!(super::rgb([0x89, 0xb4, 0xfa]).hex(), "#89b4faff");
    }
}

fn label(value: impl Into<String>, size: f32, weight: f32, color: Color) -> El {
    text(value).font(TextStyle::new(size, weight)).color(color)
}

fn panel(content: El, theme: Theme, radius: f32) -> El {
    content
        .radius(radius)
        .fill(rgb(theme.panel).alpha(0.96))
        .border(1.0, rgb(theme.border))
        .shadow(4.0, 18.0, Color::BLACK.alpha(0.46))
}

fn toolbar_rect(session: &Session, screen: Rect) -> Rect {
    let scale = toolbar_scale(session, screen);
    let width = 430.0 * scale;
    let height = 58.0 * scale;
    Rect::new(
        screen.center().x - width / 2.0 + session.toolbar_offset.x,
        screen.bottom() - height - 54.0 + session.toolbar_offset.y,
        width,
        height,
    )
    .moved(Point::default(), screen)
}

fn toolbar_scale(session: &Session, screen: Rect) -> f32 {
    session
        .selection
        .preferences
        .toolbar_scale
        .min((screen.width - 16.0) / 430.0)
        .max(0.20)
}

#[derive(Clone, Copy)]
struct Control {
    title: &'static str,
    glyph: &'static Icon,
    action: Action,
    selected: bool,
    enabled: bool,
}

fn controls(session: &Session) -> [Vec<Control>; 3] {
    let selection = &session.selection;
    [
        vec![
            Control {
                title: "Snapshot",
                glyph: &icons::CAMERA,
                action: Action::Mode(Mode::Snapshot),
                selected: selection.mode == Mode::Snapshot,
                enabled: true,
            },
            Control {
                title: if session.record_available {
                    "Record"
                } else {
                    "Record requires FFmpeg"
                },
                glyph: &icons::RECORD,
                action: Action::Mode(Mode::Record),
                selected: selection.mode == Mode::Record,
                enabled: session.record_available,
            },
        ],
        [
            (Region::Area, "Area", &icons::AREA),
            (Region::Fullscreen, "Fullscreen", &icons::DISPLAY),
            (Region::Window, "Window", &icons::WINDOW),
            (Region::Scrolling, "Scrolling", &icons::SCROLL),
        ]
        .into_iter()
        .map(|(region, title, glyph)| {
            let enabled = selection.mode.supports(region)
                && (region != Region::Window
                    || session
                        .desktop
                        .as_ref()
                        .is_none_or(|desktop| !desktop.windows.is_empty()));
            let title = if enabled {
                title
            } else if region == Region::Window {
                "No windows available"
            } else {
                "Scrolling is available for snapshots"
            };
            Control {
                title,
                glyph,
                action: Action::Region(region),
                selected: selection.region == region,
                enabled,
            }
        })
        .collect(),
        vec![
            Control {
                title: "Capture timer",
                glyph: &icons::TIMER,
                action: Action::Menu(Menu::Timer),
                selected: selection.timer() != 0 || session.menu == Some(Menu::Timer),
                enabled: true,
            },
            Control {
                title: "Capture options",
                glyph: &icons::OPTIONS,
                action: Action::Menu(Menu::Options),
                selected: session.menu == Some(Menu::Options),
                enabled: true,
            },
            Control {
                title: "Cancel",
                glyph: &icons::CLOSE,
                action: Action::Cancel,
                selected: false,
                enabled: true,
            },
        ],
    ]
}

pub(super) fn toolbar_actions(session: &Session) -> [Vec<Action>; 3] {
    controls(session).map(|group| {
        group
            .into_iter()
            .filter(|control| control.enabled)
            .map(|control| control.action)
            .collect()
    })
}

fn toolbar(session: &Session, place: Rect) -> El {
    let theme = session.theme;
    let scale = place.width / 430.0;
    let groups = controls(session);
    let mut bar = row()
        .key("capture-toolbar")
        .hit()
        .role("toolbar")
        .label("Karuto capture toolbar")
        .center()
        .gap(9.0 * scale)
        .px(10.0 * scale);
    let grip = icon(&icons::GRIP, 16.0 * scale).color(rgb(theme.muted));
    bar = bar.child(
        el().key("toolbar-grip")
            .size(18.0 * scale, 40.0 * scale)
            .center()
            .hit()
            .label("Move capture toolbar")
            .cursor(Cursor::Grab)
            .child(grip)
            .on_drag(|s: &mut Surface, drag, tx| {
                let mut session = s.session.lock().unwrap();
                if drag.phase == Phase::Down {
                    session.toolbar_drag_origin = Some(session.toolbar_offset);
                    session.menu = None;
                }
                if let Some(origin) = session.toolbar_drag_origin {
                    session.toolbar_offset = if drag.cancelled() {
                        origin
                    } else {
                        Point::new(origin.x + drag.dx, origin.y + drag.dy)
                    };
                }
                if drag.phase == Phase::Up {
                    if let Some(display) = &s.display {
                        let screen = rect(display.rect);
                        let place = toolbar_rect(&session, screen);
                        session.toolbar_offset = Point::new(
                            place.center().x - screen.center().x,
                            place.bottom() - (screen.bottom() - 54.0),
                        );
                    }
                    session.toolbar_drag_origin = None;
                }
                tx.instant();
            }),
    );
    for (index, group) in groups.into_iter().enumerate() {
        if index != 0 {
            bar = bar.child(
                el().size(scale.max(1.0), 28.0 * scale)
                    .fill(rgb(theme.border)),
            );
        }
        let mut grid = row()
            .gap((if index == 2 { 3.0 } else { 2.0 }) * scale)
            .items_center();
        if index == 0 {
            grid = grid
                .padding(3.0 * scale)
                .radius(14.0 * scale)
                .fill(rgb(theme.foreground).alpha(0.05));
        }
        let mut live_index = 0;
        for control in group {
            let focused = control.enabled && session.focus == Some((index, live_index));
            if control.enabled {
                live_index += 1;
            }
            let width = if index == 2 {
                32.0
            } else if index == 0 {
                41.0
            } else {
                43.0
            };
            let height = if index == 2 { 36.0 } else { 38.0 };
            let mut button = icon_control(
                control,
                theme,
                width * scale,
                height * scale,
                19.5 * scale,
                focused,
            );
            if matches!(control.action, Action::Menu(Menu::Timer)) && session.selection.timer() > 0
            {
                button = button.child(
                    label(
                        format!("{}", session.selection.timer()),
                        9.0 * scale,
                        650.0,
                        rgb(theme.accent),
                    )
                    .pin(None, Some(0.0), Some(1.0), None),
                );
            }
            grid = grid.child(button);
        }
        bar = bar.child(grid);
    }
    panel(bar, theme, 19.0 * scale)
}

fn icon_control(
    control: Control,
    theme: Theme,
    width: f32,
    height: f32,
    size: f32,
    focused: bool,
) -> El {
    let fg = if !control.enabled {
        rgb(theme.muted).alpha(0.4)
    } else if control.selected {
        rgb(theme.accent)
    } else {
        rgb(theme.foreground)
    };
    let mut button = el()
        .key(control.title)
        .size(width, height)
        .shrink_by(0.0)
        .center()
        .radius(height * 0.26)
        .role("button")
        .label(control.title)
        .disabled(!control.enabled)
        .child(icon(control.glyph, size).color(fg));
    let shortcut = match control.action {
        Action::Region(Region::Area) => Some("1"),
        Action::Region(Region::Fullscreen) => Some("2"),
        Action::Region(Region::Window) => Some("3"),
        Action::Region(Region::Scrolling) => Some("4"),
        Action::Cancel => Some("esc"),
        _ => None,
    };
    if let Some(shortcut) = shortcut {
        button = button.child(
            label(
                shortcut,
                height * 0.20,
                550.0,
                rgb(theme.foreground).alpha(if control.enabled { 0.55 } else { 0.25 }),
            )
            .pin(Some(width * 0.10), Some(height * 0.04), None, None),
        );
    }
    if control.selected {
        button = button.fill(rgb(theme.selected));
    }
    if focused {
        button = button.border(1.0, rgb(theme.accent));
    }
    if control.enabled {
        let action = control.action;
        button = button
            .hit()
            .cursor(Cursor::Pointer)
            .hover_fill(rgb(theme.selected))
            .help(control.title)
            .help_above()
            .on_press_tx(move |s: &mut Surface, tx| act(s, action, tx));
    }
    button
}

fn hint(session: &Session) -> Option<String> {
    if let Some((group, index)) = session.focus {
        return controls(session)[group]
            .iter()
            .filter(|control| control.enabled)
            .nth(index)
            .map(|control| control.title.to_owned());
    }
    let guide = if session.selection.captures_text() {
        "Drag over words to select · Ctrl+C copies text"
    } else if session.selection_rect().is_some()
        && (session.locked || session.selection.rect.is_some())
    {
        if session.selection.region == Region::Scrolling {
            "Keep pointer in pane · Enter to auto-scroll"
        } else {
            "Enter to capture · Esc to clear"
        }
    } else {
        match session.selection.region {
            Region::Area
                if session.selection.instant_capture() && !session.selection.stage_area =>
            {
                "Drag an area to capture"
            }
            Region::Area => "Drag an area or click a window",
            Region::Fullscreen => "Choose a display",
            Region::Window => "Choose a window",
            Region::Scrolling => "Select the scrolling pane",
        }
    };
    Some(guide.into())
}

fn badge(content: String, target: Rect, screen: Rect) -> El {
    let width = (content.chars().count() as f32 * 7.0 + 18.0).clamp(54.0, screen.width.min(340.0));
    let y = if target.bottom() + 31.0 <= screen.bottom() {
        target.bottom() + 6.0
    } else {
        target.y + 8.0
    };
    let frame =
        Rect::new(target.center().x - width / 2.0, y, width, 24.0).moved(Point::default(), screen);
    let body = el()
        .center()
        .px(6.0)
        .radius(6.0)
        .fill(Color::BLACK.alpha(0.78))
        .child(
            label(content, 12.0, 500.0, Color::WHITE)
                .w_full()
                .truncate()
                .align(rune::Align::Center),
        );
    at(body, frame, screen)
}

fn dimensions(
    session: &Session,
    area: Rect,
    screen: Rect,
    toolbar: Rect,
    palette: Option<Rect>,
) -> El {
    let (width, height) = (148.0, 29.0);
    let x = area.center().x - width / 2.0;
    let candidates = [
        Rect::new(x, area.bottom() + 8.0, width, height),
        Rect::new(x, area.y - height - 8.0, width, height),
        Rect::new(area.right() + 10.0, area.center().y, width, height),
        Rect::new(area.x - width - 10.0, area.center().y, width, height),
    ];
    let frame = candidates
        .into_iter()
        .map(|rect| rect.moved(Point::default(), screen))
        .find(|rect| {
            rect.intersection(area).is_none()
                && rect.intersection(toolbar).is_none()
                && palette.is_none_or(|palette| rect.intersection(palette).is_none())
        })
        .unwrap_or_else(|| candidates[0].moved(Point::default(), screen));
    let theme = session.theme;
    let mut controls = row()
        .key("selection-dimensions")
        .center()
        .gap(4.0)
        .hit()
        .padding(3.0);
    for (index, size) in [area.width, area.height].into_iter().enumerate() {
        if index != 0 {
            controls = controls.child(label("×", 12.0, 450.0, rgb(theme.muted)));
        }
        let current = session
            .dimensions
            .as_ref()
            .map_or_else(|| format!("{size:.0}"), |edit| edit.value[index].clone());
        let active = session
            .dimensions
            .as_ref()
            .is_some_and(|edit| edit.field == index);
        let button = el()
            .key(format!("dimension-{index}"))
            .size(48.0, 22.0)
            .center()
            .radius(4.0)
            .hit()
            .cursor(Cursor::Text)
            .label(if index == 0 {
                "Selection width"
            } else {
                "Selection height"
            })
            .fill(if active {
                rgb(theme.selected)
            } else {
                rgb(theme.foreground).alpha(0.05)
            })
            .child(label(current, 12.0, 550.0, rgb(theme.foreground)))
            .on_press_tx(move |s: &mut Surface, tx| act(s, Action::Dimensions(index), tx));
        controls = controls.child(button);
    }
    controls = controls.child(label("pt", 10.0, 500.0, rgb(theme.muted)));
    at(panel(controls, theme, 7.0), frame, screen)
}

fn palette_rect(session: &Session, area: Rect, screen: Rect, toolbar: Rect) -> Rect {
    let scale = session
        .selection
        .preferences
        .palette_scale
        .min((screen.width - 16.0) / 568.0);
    let width = 568.0 * scale;
    let height = 43.0 * scale;
    let x = area.center().x - width / 2.0;
    let positions = [
        Rect::new(x, area.y - height - 9.0, width, height),
        Rect::new(x, area.bottom() + 9.0, width, height),
        Rect::new(x, screen.y + 10.0, width, height),
        Rect::new(x, screen.bottom() - height - 10.0, width, height),
    ];
    positions
        .into_iter()
        .map(|position| position.moved(Point::default(), screen))
        .find(|position| {
            position.intersection(toolbar).is_none() && position.intersection(area).is_none()
        })
        .unwrap_or_else(|| positions[0].moved(Point::default(), screen))
}

fn palette_view(session: &Session, position: Rect) -> El {
    let scale = position.width / 568.0;
    let theme = session.theme;
    let editor = &session.selection.editor;
    let tools = [
        (Tool::Select, "Adjust selection", &icons::CURSOR),
        (Tool::Pen, "Pen", &icons::PEN),
        (Tool::Highlight, "Highlighter", &icons::HIGHLIGHT),
        (Tool::Arrow, "Arrow", &icons::ARROW),
        (Tool::Rectangle, "Rectangle", &icons::RECTANGLE),
        (Tool::Ellipse, "Ellipse", &icons::ELLIPSE),
        (Tool::Counter, "Numbered marker", &icons::COUNTER),
        (Tool::Mosaic, "Mosaic", &icons::MOSAIC),
        (Tool::Text, "Text", &icons::TEXT),
    ];
    let control = |title, glyph, action, selected, enabled| {
        icon_control(
            Control {
                title,
                glyph,
                action,
                selected,
                enabled,
            },
            theme,
            27.0 * scale,
            31.0 * scale,
            16.0 * scale,
            false,
        )
    };
    let mut bar = row()
        .key("annotation-palette")
        .hit()
        .role("toolbar")
        .label("Annotation palette")
        .center()
        .gap(3.0 * scale)
        .px(7.0 * scale);
    for (tool, title, glyph) in tools {
        bar = bar.child(control(
            title,
            glyph,
            Action::Tool(tool),
            editor.tool == tool,
            !session.selection.captures_text() || tool == Tool::Select,
        ));
    }
    let divider = || el().size(1.0, 22.0 * scale).fill(rgb(theme.border));
    bar = bar.child(divider());
    for (ink, name) in [
        (Ink::Red, "Red"),
        (Ink::Blue, "Blue"),
        (Ink::Yellow, "Yellow"),
        (Ink::White, "White"),
        (Ink::Black, "Black"),
    ] {
        let outer = el()
            .key(name)
            .size(19.0 * scale, 23.0 * scale)
            .center()
            .hit()
            .cursor(Cursor::Pointer)
            .label(name)
            .help(name)
            .radius(5.0 * scale)
            .hover_fill(rgb(theme.selected))
            .child(
                el().size(12.0 * scale, 12.0 * scale)
                    .radius(8.0 * scale)
                    .fill(rgb(ink.rgb()))
                    .border(1.0, rgb(theme.muted)),
            )
            .on_press_tx(move |s: &mut Surface, tx| act(s, Action::Ink(ink), tx));
        bar = bar.child(if editor.ink == ink {
            outer.border(1.0, rgb(theme.accent))
        } else {
            outer
        });
    }
    bar = bar
        .child(divider())
        .child(control(
            "Undo annotation",
            &icons::UNDO,
            Action::Undo,
            false,
            editor.can_undo(),
        ))
        .child(control(
            "Redo annotation",
            &icons::REDO,
            Action::Redo,
            false,
            editor.can_redo(),
        ))
        .child(control(
            if session.ocr_available {
                "Recognize text"
            } else {
                "Text recognition requires Tesseract"
            },
            &icons::OCR,
            Action::Ocr,
            session.selection.captures_text(),
            session.ocr_available,
        ))
        .child(control(
            "Annotation palette size",
            &icons::OPTIONS,
            Action::Menu(Menu::PaletteSize),
            false,
            true,
        ))
        .child(divider())
        .child(control(
            "Capture",
            &icons::CHECK,
            Action::Confirm(Destination::Default),
            true,
            true,
        ));
    panel(bar, theme, 13.0 * scale)
}

fn annotation_editor(
    surface: &Surface,
    session: &Session,
    mark: &crate::model::Mark,
    position: Rect,
    screen: Rect,
) -> El {
    let theme = session.theme;
    let style = mark.text_style;
    let ink = rgb(mark.ink.rgb());
    let mut span = rune::Span::new(0, surface.annotation_text.text.len());
    if style.italic {
        span = span.italic();
    }
    if style.underline {
        span = span.underline(ink);
    }
    let view = rune::text_input(
        &surface.annotation_text,
        TextStyle::new(style.size, if style.bold { 700.0 } else { 400.0 }),
    )
    .key("annotation-editor")
    .label("Annotation text")
    .wrap()
    .color(ink)
    .spans(vec![span])
    .padding(4.0)
    .radius(4.0)
    .align(match style.alignment {
        TextAlignment::Left => rune::Align::Start,
        TextAlignment::Center => rune::Align::Center,
        TextAlignment::Right => rune::Align::End,
    })
    .border(1.0, rgb(theme.accent))
    .selection_color(rgb(theme.accent).alpha(0.42))
    .on_edit(|s: &mut Surface| &mut s.annotation_text)
    .on_input_change(text_change)
    .on_input_key(text_key)
    .on_submit(|s, tx| act(s, Action::FinishText, tx));
    at(view, position, screen)
}

fn text_formatter(
    session: &Session,
    style: crate::model::TextStyle,
    position: Rect,
    screen: Rect,
    palette: Option<Rect>,
) -> El {
    let theme = session.theme;
    let width = 306.0;
    let height = 36.0;
    let candidates = [
        Rect::new(position.x, position.bottom() + 7.0, width, height),
        Rect::new(position.x, position.y - height - 7.0, width, height),
    ];
    let frame = candidates
        .into_iter()
        .map(|candidate| candidate.moved(Point::default(), screen))
        .find(|candidate| {
            candidate.intersection(position).is_none()
                && palette.is_none_or(|palette| palette.intersection(*candidate).is_none())
        })
        .unwrap_or(candidates[0].moved(Point::default(), screen));
    let mut controls = row()
        .key("annotation-text-format")
        .hit()
        .center()
        .gap(2.0)
        .padding(3.0);
    for (title, state, action) in [
        ("−", false, TextFormat::Size(-2.0)),
        ("+", false, TextFormat::Size(2.0)),
        ("B", style.bold, TextFormat::Bold),
        ("I", style.italic, TextFormat::Italic),
        ("U", style.underline, TextFormat::Underline),
        (
            "Left",
            style.alignment == TextAlignment::Left,
            TextFormat::Align(TextAlignment::Left),
        ),
        (
            "Center",
            style.alignment == TextAlignment::Center,
            TextFormat::Align(TextAlignment::Center),
        ),
        (
            "Right",
            style.alignment == TextAlignment::Right,
            TextFormat::Align(TextAlignment::Right),
        ),
    ] {
        controls = controls.child(
            text_button(title, theme, Action::FormatText(action), state)
                .px(6.0)
                .h(25.0),
        );
        if title == "−" {
            controls = controls.child(label(
                format!("{:.0}", style.size),
                11.0,
                550.0,
                rgb(theme.foreground),
            ));
        }
    }
    controls = controls.child(icon_control(
        Control {
            title: "Finish text",
            glyph: &icons::CHECK,
            action: Action::FinishText,
            selected: true,
            enabled: true,
        },
        theme,
        24.0,
        25.0,
        14.0,
        false,
    ));
    at(panel(controls, theme, 8.0), frame, screen)
}

#[derive(Clone)]
struct MenuEntry {
    title: String,
    detail: String,
    action: Action,
    enabled: bool,
}

fn menu_entries(session: &Session, menu: Menu) -> Vec<MenuEntry> {
    let row = |title: &str, detail: &str, action, enabled| MenuEntry {
        title: title.into(),
        detail: detail.into(),
        action,
        enabled,
    };
    let mark = |on| if on { "✓" } else { "" };
    match menu {
        Menu::Timer => TIMER_DELAYS
            .into_iter()
            .map(|seconds| {
                let title = match seconds {
                    0 => "Off".into(),
                    1 => "1 second".into(),
                    _ => format!("{seconds} seconds"),
                };
                row(
                    &title,
                    mark(session.selection.timer() == seconds),
                    Action::Timer(seconds),
                    true,
                )
            })
            .collect(),
        Menu::ToolbarSize | Menu::PaletteSize => {
            let palette = menu == Menu::PaletteSize;
            let current = if palette {
                session.selection.preferences.palette_scale
            } else {
                session.selection.preferences.toolbar_scale
            };
            (-4_i8..=4)
                .map(|step| {
                    let value = (f32::from(step) / 2.0).exp2();
                    row(
                        &format_scale(value),
                        mark((current - value).abs() < 0.01),
                        Action::Scale(step, palette),
                        true,
                    )
                })
                .collect()
        }
        Menu::Options => {
            let selection = &session.selection;
            let still = selection.mode == Mode::Snapshot;
            let target = session.selection.rect.is_some() || session.target.is_some();
            let confirm = if selection.captures_text() {
                "Copy all text"
            } else if still && selection.region != Region::Scrolling {
                "Capture"
            } else {
                "Continue"
            };
            vec![
                row(
                    "Instant Capture",
                    mark(selection.instant_capture()),
                    Action::Instant,
                    true,
                ),
                row(
                    "Annotate after selection",
                    mark(selection.stage_area),
                    Action::Stage,
                    still && selection.region == Region::Area,
                ),
                row(
                    "Freeze Display",
                    mark(selection.preferences.freeze_display),
                    Action::Freeze,
                    still,
                ),
                row(
                    "Recognize Text",
                    if session.ocr_available {
                        "O"
                    } else {
                        "Requires Tesseract"
                    },
                    Action::Ocr,
                    still && session.ocr_available && selection.region != Region::Scrolling,
                ),
                row("Toolbar size", "›", Action::Menu(Menu::ToolbarSize), true),
                row(
                    "Select Last Capture Region",
                    "Ctrl+R",
                    Action::Recall,
                    still && workflow::previous_area().is_some(),
                ),
                row(
                    "Keyboard Shortcuts…",
                    "Ctrl+Alt+,",
                    Action::Dialog(Dialog::Shortcuts),
                    true,
                ),
                row(
                    "Settings…",
                    "Ctrl+,",
                    Action::Dialog(Dialog::Settings),
                    true,
                ),
                row(
                    confirm,
                    "Enter",
                    Action::Confirm(Destination::Default),
                    target || session.ocr.is_some(),
                ),
            ]
        }
    }
}

fn format_scale(value: f32) -> String {
    format!(
        "{}×",
        format!("{value:.2}")
            .trim_end_matches('0')
            .trim_end_matches('.')
    )
}

pub(super) fn menu_actions(session: &Session, menu: Menu) -> Vec<Action> {
    menu_entries(session, menu)
        .into_iter()
        .filter(|item| item.enabled)
        .map(|item| item.action)
        .collect()
}

fn menu_view(session: &Session, menu: Menu, toolbar: Rect, screen: Rect) -> El {
    let entries = menu_entries(session, menu);
    let width = if menu == Menu::Options { 302.0 } else { 186.0 };
    let height = 42.0 + entries.len() as f32 * 31.0;
    let title = match menu {
        Menu::Timer => "Capture timer",
        Menu::Options => "Capture options",
        Menu::ToolbarSize => "Toolbar size",
        Menu::PaletteSize => "Annotation palette size",
    };
    let anchor = if menu == Menu::PaletteSize {
        session
            .selection
            .rect
            .map(|area| palette_rect(session, area, screen, toolbar))
            .unwrap_or(toolbar)
    } else {
        toolbar
    };
    let y = if anchor.y - screen.y > height + 8.0 {
        anchor.y - height - 8.0
    } else {
        anchor.bottom() + 8.0
    };
    let area = Rect::new(anchor.right() - width, y, width, height).moved(Point::default(), screen);
    let theme = session.theme;
    let mut body = col()
        .key("capture-menu")
        .role("menu")
        .label(title)
        .hit()
        .padding(7.0)
        .child(row().h(26.0).items_center().px(8.0).child(label(
            title,
            11.0,
            650.0,
            rgb(theme.muted),
        )));
    let mut next = 0;
    for entry in entries {
        let ink = rgb(if entry.enabled {
            theme.foreground
        } else {
            theme.muted
        });
        let mut item = row()
            .key(entry.title.clone())
            .role("menuitem")
            .h(31.0)
            .w_full()
            .items_center()
            .justify_between()
            .radius(6.0)
            .px(8.0)
            .child(label(
                entry.title,
                12.5,
                500.0,
                if entry.enabled { ink } else { ink.alpha(0.50) },
            ))
            .child(label(entry.detail, 11.5, 550.0, rgb(theme.muted)));
        if entry.enabled {
            let action = entry.action;
            if session.menu_focus == next {
                item = item.fill(rgb(theme.selected).alpha(0.75));
            }
            next += 1;
            item = item
                .hit()
                .hover_fill(rgb(theme.selected))
                .cursor(Cursor::Pointer)
                .on_press_tx(move |s: &mut Surface, tx| act(s, action, tx));
        } else {
            item = item.disabled(true);
        }
        body = body.child(item);
    }
    at(panel(body, theme, 12.0), area, screen)
}

fn text_button(title: &'static str, theme: Theme, action: Action, primary: bool) -> El {
    let background = if primary {
        rgb(theme.accent)
    } else {
        rgb(theme.selected)
    };
    let ink = if primary {
        rgb(theme.accent_text)
    } else {
        rgb(theme.foreground)
    };
    el().key(title)
        .role("button")
        .label(title)
        .hit()
        .center()
        .h(30.0)
        .px(12.0)
        .radius(7.0)
        .fill(background)
        .hover_fill(background.alpha(0.85))
        .cursor(Cursor::Pointer)
        .child(label(title, 12.0, 600.0, ink))
        .on_press_tx(move |s: &mut Surface, tx| act(s, action, tx))
}

fn recording_dialog(session: &Session) -> El {
    let theme = session.theme;
    let foreground = rgb(theme.foreground);
    let muted = rgb(theme.muted);
    let options = &session.recording;
    let capture_size = session
        .capture_target()
        .and_then(|target| crate::backend::recording_size_hint(&target))
        .map_or_else(
            || "Native capture size".into(),
            |(width, height)| format!("{width} × {height} px"),
        );
    let setting = |name: &'static str, value: bool, action| {
        row()
            .w_full()
            .items_center()
            .justify_between()
            .child(label(name, 13.0, 500.0, foreground))
            .child(text_button(if value { "On" } else { "Off" }, theme, action, value).key(name))
    };
    col()
        .w_full()
        .h_full()
        .padding(23.0)
        .gap(12.0)
        .child(label("Screen Recording", 23.0, 650.0, foreground))
        .child(
            row()
                .w_full()
                .items_center()
                .justify_between()
                .child(label("Frame rate", 13.0, 500.0, foreground))
                .child(
                    row().gap(4.0).children(
                        [(30, "30 fps"), (60, "60 fps"), (120, "120 fps")]
                            .into_iter()
                            .map(|(fps, name)| {
                                text_button(name, theme, Action::RecordFps(fps), options.fps == fps)
                            }),
                    ),
                ),
        )
        .child(
            row()
                .w_full()
                .items_center()
                .justify_between()
                .child(
                    col()
                        .gap(2.0)
                        .child(label("Quality", 13.0, 500.0, foreground))
                        .child(label(capture_size, 11.0, 450.0, muted)),
                )
                .child(
                    text_button(options.quality.label(), theme, Action::RecordQuality, false)
                        .key("recording-quality")
                        .w(108.0)
                        .help("Cycle recording quality"),
                ),
        )
        .child(setting(
            "Show pointer",
            options.cursor,
            Action::RecordCursor,
        ))
        .child(setting("Microphone", options.microphone, Action::RecordMic))
        .child(setting(
            "System audio",
            options.system_audio,
            Action::RecordAudio,
        ))
        .child(
            label(
                "Use karuto stop to finish from a compositor shortcut.",
                11.0,
                450.0,
                muted,
            )
            .wrap(),
        )
        .child(
            row()
                .w_full()
                .justify_end()
                .gap(8.0)
                .child(text_button("Cancel", theme, Action::CloseDialog, false))
                .child(text_button(
                    "Start Recording",
                    theme,
                    Action::StartRecording,
                    true,
                )),
        )
}

fn recording_status(
    theme: Theme,
    time: std::time::Duration,
    controls: &crate::backend::RecordingControls,
) -> El {
    use std::sync::atomic::Ordering;
    let pulse = (1.0 - (time.as_secs_f32() * std::f32::consts::TAU / 2.8).cos()) / 2.0;
    let red = rgb([255, 85, 98]);
    let seconds = time.as_secs();
    let elapsed = if seconds < 3600 {
        format!("{:02}:{:02}", seconds / 60, seconds % 60)
    } else {
        format!(
            "{}:{:02}:{:02}",
            seconds / 3600,
            seconds / 60 % 60,
            seconds % 60
        )
    };
    let toggle = |title, on, available, glyph, off_glyph, action| {
        icon_control(
            Control {
                title,
                glyph: if on { glyph } else { off_glyph },
                action,
                selected: on,
                enabled: available,
            },
            theme,
            31.0,
            34.0,
            18.0,
            false,
        )
        .role("checkbox")
        .checked(on)
    };
    let divider = || el().size(1.0, 24.0).fill(rgb(theme.border));
    let stop = icon_control(
        Control {
            title: "Stop recording",
            glyph: &icons::STOP,
            action: Action::Stop,
            selected: true,
            enabled: true,
        },
        theme,
        33.0,
        34.0,
        20.0,
        false,
    );
    let bar = panel(
        row()
            .key("recording-status")
            .role("toolbar")
            .label("Recording controls")
            .w_full()
            .h_full()
            .hit()
            .px(9.0)
            .gap(7.0)
            .items_center()
            .child(
                el().size(22.0, 30.0).center().label("Recording").child(
                    el().size(11.0, 11.0)
                        .radius(6.0)
                        .fill(red.alpha(0.82 + 0.18 * pulse))
                        .shadow(0.0, 4.0 + 8.0 * pulse, red.alpha(0.28 + 0.44 * pulse)),
                ),
            )
            .child(label(elapsed, 11.5, 600.0, rgb(theme.foreground)).grow(1.0))
            .child(divider())
            .child(
                row()
                    .gap(2.0)
                    .items_center()
                    .child(toggle(
                        "System audio",
                        controls.system_audio.load(Ordering::Acquire),
                        controls.has_system_audio(),
                        &icons::AUDIO,
                        &icons::AUDIO_OFF,
                        Action::RecordAudio,
                    ))
                    .child(toggle(
                        "Microphone",
                        controls.microphone.load(Ordering::Acquire),
                        controls.has_microphone(),
                        &icons::MIC,
                        &icons::MIC_OFF,
                        Action::RecordMic,
                    ))
                    .child(toggle(
                        "Mouse cursor",
                        controls.cursor.load(Ordering::Acquire),
                        true,
                        &icons::CURSOR,
                        &icons::CURSOR_OFF,
                        Action::RecordCursor,
                    )),
            )
            .child(divider())
            .child(stop),
        theme,
        17.0,
    );
    el().w_full()
        .h_full()
        .padding(RECORDING_CONTROL_PADDING)
        .child(bar)
}

fn status(session: &Session) -> El {
    let theme = session.theme;
    let foreground = rgb(theme.foreground);
    let muted = rgb(theme.muted);
    if let Some(active) = &session.status {
        if let Some(controls) = &active.recording {
            return recording_status(theme, active.time.elapsed(), controls);
        }
        if let ScrollStatus::Paused {
            reason,
            can_resume,
            has_controls,
        } = &active.scroll
        {
            let mut actions = row().w_full().justify_end().gap(7.0).child(text_button(
                "Discard",
                theme,
                Action::Discard,
                false,
            ));
            if active.can_finish() {
                actions = actions.child(text_button(
                    "Save Partial",
                    theme,
                    Action::Stop,
                    !can_resume,
                ));
            }
            let mut detail = if active.height == 0 {
                "Return to the start of the pane before continuing.".to_owned()
            } else if *can_resume {
                format!(
                    "{} px kept. Scroll back to the last captured rows, then down slowly.",
                    active.height
                )
            } else {
                format!("{} px ready to save.", active.height)
            };
            if *can_resume {
                actions = actions.child(text_button(
                    "Scroll Manually",
                    theme,
                    Action::ResumeManually,
                    true,
                ));
                if !has_controls {
                    detail.push_str(" Pause for 4 seconds to finish.");
                }
            }
            return panel(
                col()
                    .key("scroll-paused")
                    .w_full()
                    .h_full()
                    .hit()
                    .padding(16.0)
                    .gap(10.0)
                    .child(label("Automatic scrolling paused", 16.0, 650.0, foreground))
                    .child(label(reason, 13.0, 500.0, foreground).wrap())
                    .child(label(detail, 12.0, 500.0, muted).wrap().grow(1.0))
                    .child(actions),
                theme,
                12.0,
            );
        }
        let title = match active.scroll {
            ScrollStatus::Manual => "Scroll down slowly",
            ScrollStatus::Reconnect => "Scroll back to reconnect",
            _ => "Auto-scrolling",
        };
        let detail = if active.height == 0 {
            "Checking pane…".into()
        } else {
            format!("{} px", active.height)
        };
        let mut actions = row().w_full().justify_end().gap(7.0).child(text_button(
            "Discard",
            theme,
            Action::Discard,
            false,
        ));
        if active.can_finish() {
            let finish = if active.scroll == ScrollStatus::Reconnect {
                "Save Partial"
            } else {
                "Finish"
            };
            actions = actions.child(text_button(finish, theme, Action::Stop, true));
        }
        let root = col()
            .key("capture-status")
            .w_full()
            .h_full()
            .hit()
            .padding(12.0)
            .gap(8.0)
            .child(
                row()
                    .w_full()
                    .justify_between()
                    .items_center()
                    .child(
                        row()
                            .gap(7.0)
                            .items_center()
                            .child(el().size(7.0, 7.0).radius(4.0).fill(rgb(theme.accent)))
                            .child(label(title, 14.0, 650.0, foreground)),
                    )
                    .child(label(detail, 11.5, 500.0, muted)),
            )
            .child(actions);
        return panel(root, theme, 12.0);
    }
    session.artifact.as_ref().map_or_else(
        || el().w_full().h_full(),
        |artifact| capture_preview(artifact, theme),
    )
}

pub(super) fn preview_size(artifact: Option<&Artifact>) -> (f32, f32) {
    let Some(artifact) = artifact else {
        return STATUS_SIZE;
    };
    let height = if artifact.thumbnail.is_some() {
        STATUS_SIZE.1
    } else {
        154.0
    };
    let error_space = if artifact.error.is_some() && !artifact.meta.path.as_os_str().is_empty() {
        54.0
    } else {
        0.0
    };
    (STATUS_SIZE.0, height + error_space)
}

fn capture_preview(artifact: &Artifact, theme: Theme) -> El {
    let foreground = rgb(theme.foreground);
    let muted = rgb(theme.muted);
    let video = artifact.meta.duration.is_some();
    let file_bytes = artifact.file_bytes();
    let can_open = !artifact.busy && file_bytes.is_some_and(|bytes| bytes > 0);
    let open_label = if video { "Play" } else { "Open" };
    let control = |title, glyph, action, enabled| {
        icon_control(
            Control {
                title,
                glyph,
                action,
                selected: false,
                enabled,
            },
            theme,
            32.0,
            32.0,
            17.0,
            false,
        )
    };
    let has_path = !artifact.meta.path.as_os_str().is_empty();
    let size = match file_bytes {
        Some(0) => "Empty file".into(),
        Some(bytes) if bytes >= 1024 * 1024 => {
            format!("{:.1} MiB", bytes as f64 / (1024.0 * 1024.0))
        }
        Some(bytes) => format!("{} KiB", bytes.div_ceil(1024)),
        None => "File unavailable".into(),
    };
    let mut detail = format!(
        "{} × {}  ·  {size}",
        artifact.meta.width, artifact.meta.height
    );
    if let Some(duration) = artifact.meta.duration {
        detail.push_str(&format!("  ·  {duration:.1} s"));
    }
    let close = control("Dismiss preview", &icons::CLOSE, Action::Dismiss, true);
    let mut root = col()
        .key("capture-result")
        .w_full()
        .h_full()
        .hit()
        .padding(12.0)
        .gap(8.0)
        .on_hover_change(|s: &mut Surface, hovering, tx| {
            if let Some(artifact) = &mut s.session.lock().unwrap().artifact {
                artifact.hover(hovering);
                if let Some(expiry) = artifact.expires {
                    tx.wake_after(expiry.saturating_duration_since(Instant::now()));
                }
            }
        })
        .child(
            row()
                .w_full()
                .justify_between()
                .items_center()
                .child(
                    col()
                        .gap(3.0)
                        .child(label(artifact.meta.kind.clone(), 14.0, 650.0, foreground))
                        .children(has_path.then(|| label(detail, 11.0, 500.0, muted))),
                )
                .child(close),
        );
    if let Some(thumb) = &artifact.thumbnail {
        let mut preview = el()
            .key("capture-thumbnail")
            .w_full()
            .h(140.0)
            .radius(9.0)
            .clip_rounded(9.0)
            .fill(Color::BLACK.alpha(0.22))
            .pixels_fit(thumb, SurfaceFit::Fit)
            .children(video.then(|| {
                el().w_full().h_full().center().child(
                    el().size(38.0, 38.0)
                        .center()
                        .radius(19.0)
                        .fill(Color::BLACK.alpha(0.62))
                        .child(icon(&icons::PLAY, 20.0).color(Color::WHITE)),
                )
            }));
        if can_open {
            preview = preview
                .hit()
                .cursor(Cursor::Pointer)
                .role("button")
                .label(if video {
                    "Play recording"
                } else {
                    "Open image"
                })
                .on_press_tx(|s: &mut Surface, tx| act(s, Action::OpenResult, tx));
        }
        root = root.child(preview);
    } else if has_path && file_bytes.is_some_and(|bytes| bytes > 0) {
        root = root.child(label("Preview unavailable", 11.0, 500.0, muted));
    }
    if let Some(error) = &artifact.error {
        root = root.child(label(error.clone(), 11.0, 500.0, rgb([237, 122, 128])).wrap());
    }
    if has_path {
        let mut actions = row()
            .gap(3.0)
            .items_center()
            .child(text_button(open_label, theme, Action::OpenResult, true).disabled(!can_open))
            .child(control(
                "Show in folder",
                &icons::FOLDER,
                Action::RevealResult,
                !artifact.busy,
            ));
        if !video {
            actions = actions.child(control(
                "Copy image",
                &icons::COPY,
                Action::CopyResult,
                can_open,
            ));
            if !artifact.meta.saved {
                actions = actions.child(control(
                    "Save to capture folder",
                    &icons::SAVE,
                    Action::SaveResult,
                    can_open,
                ));
            }
        }
        let trash_label = if artifact.meta.saved {
            "Move to Trash"
        } else {
            "Discard unsaved capture"
        };
        root = root.child(
            row()
                .w_full()
                .items_center()
                .justify_between()
                .child(actions)
                .child(control(
                    trash_label,
                    &icons::TRASH,
                    Action::TrashResult,
                    !artifact.busy && file_bytes.is_some(),
                )),
        );
    }
    el().w_full()
        .h_full()
        .padding(PREVIEW_PADDING)
        .child(panel(root, theme, 16.0))
}
