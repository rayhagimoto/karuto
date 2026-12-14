use std::path::PathBuf;

use rune::{Color, El, ScrollSpec, TextEdit, TextStyle, Tx, col, el, row, text, text_input};

use super::{Action, Dialog, Session, Surface, act};
use crate::model::{Appearance, Theme};

pub(super) fn render(session: &Session, full_window: bool, folder: &TextEdit) -> El {
    let theme = session.theme;
    let prefs = &session.selection.preferences;
    let record = &session.recording;
    let header = row()
        .w_full()
        .items_center()
        .justify_between()
        .gap(10.0)
        .child(
            col()
                .gap(3.0)
                .child(label("Settings", 24.0, 700.0, theme.foreground))
                .child(label(
                    "Make Karuto feel like yours",
                    12.0,
                    400.0,
                    theme.muted,
                )),
        )
        .child(
            row()
                .items_center()
                .gap(8.0)
                .child(button(
                    theme,
                    "Keyboard Shortcuts",
                    Action::Dialog(Dialog::Shortcuts),
                    false,
                ))
                .children((!full_window).then(|| button(theme, "Done", Action::CloseDialog, true))),
        );
    let folder_field = text_input(folder, TextStyle::new(13.0, 400.0))
        .key("settings-save-folder")
        .label("Save folder")
        .single_line()
        .placeholder("Absolute folder path", color(theme.muted))
        .color(color(theme.foreground))
        .w_full()
        .min_w(0.0)
        .grow(1.0)
        .h(32.0)
        .px(9.0)
        .py(7.0)
        .radius(6.0)
        .fill(color(theme.panel))
        .focus_ring(2.0, 1.0, color(theme.accent))
        .on_edit(|surface: &mut Surface| &mut surface.settings_folder)
        .on_submit(apply_folder);
    let save_folder = row()
        .w_full()
        .gap(6.0)
        .child(folder_field)
        .child(button_style(theme, "Apply", false).on_press_tx(apply_folder));
    let general = section(theme, "General")
        .child(label("Save folder", 13.0, 550.0, theme.foreground))
        .child(save_folder)
        .child(setting(
            theme,
            "Automatically save screenshots",
            toggle(
                theme,
                "Automatically save screenshots",
                prefs.auto_save,
                Action::AutoSave,
            ),
        ))
        .child(setting(
            theme,
            "Copy screenshots to the clipboard",
            toggle(
                theme,
                "Copy screenshots to the clipboard",
                prefs.auto_copy,
                Action::AutoCopy,
            ),
        ))
        .child(setting(
            theme,
            "Show capture preview",
            toggle(
                theme,
                "Show capture preview",
                prefs.preview,
                Action::Preview,
            ),
        ))
        .child(setting(
            theme,
            "Dismiss previews automatically",
            toggle(
                theme,
                "Dismiss previews automatically",
                prefs.preview_auto_dismiss,
                Action::AutoDismiss,
            ),
        ))
        .children(prefs.preview_auto_dismiss.then(|| {
            setting(
                theme,
                "Preview duration",
                stepper(
                    theme,
                    format!("{} s", prefs.preview_dismiss_delay),
                    Action::DismissDelay(-1),
                    Action::DismissDelay(1),
                ),
            )
        }));
    let appearance = section(theme, "Appearance")
        .child(setting(
            theme,
            "Theme",
            row()
                .gap(4.0)
                .child(button(
                    theme,
                    "Omarchy",
                    Action::Appearance(Appearance::System),
                    prefs.appearance == Appearance::System,
                ))
                .child(button(
                    theme,
                    "Light",
                    Action::Appearance(Appearance::Light),
                    prefs.appearance == Appearance::Light,
                ))
                .child(button(
                    theme,
                    "Dark",
                    Action::Appearance(Appearance::Dark),
                    prefs.appearance == Appearance::Dark,
                )),
        ))
        .child(setting(
            theme,
            "Toolbar size",
            scale_stepper(theme, prefs.toolbar_scale, false),
        ))
        .child(setting(
            theme,
            "Annotation palette size",
            scale_stepper(theme, prefs.palette_scale, true),
        ));
    let capture = section(theme, "Capture")
        .child(setting(
            theme,
            "Instant Capture",
            toggle(
                theme,
                "Instant Capture",
                session.selection.instant_capture(),
                Action::Instant,
            ),
        ))
        .child(setting(
            theme,
            "Freeze Display",
            toggle(
                theme,
                "Freeze Display",
                prefs.freeze_display,
                Action::Freeze,
            ),
        ));
    let recording = section(theme, "Recording")
        .child(setting(
            theme,
            "Frame rate",
            row()
                .gap(4.0)
                .child(button(
                    theme,
                    "30 fps",
                    Action::RecordFps(30),
                    record.fps == 30,
                ))
                .child(button(
                    theme,
                    "60 fps",
                    Action::RecordFps(60),
                    record.fps == 60,
                ))
                .child(button(
                    theme,
                    "120 fps",
                    Action::RecordFps(120),
                    record.fps == 120,
                )),
        ))
        .child(setting(
            theme,
            "Quality",
            button(theme, record.quality.label(), Action::RecordQuality, false)
                .key("recording-quality")
                .w(108.0)
                .help("Cycle recording quality"),
        ))
        .child(setting(
            theme,
            "Show cursor",
            toggle(theme, "Show cursor", record.cursor, Action::RecordCursor),
        ))
        .child(setting(
            theme,
            "Microphone",
            toggle(theme, "Microphone", record.microphone, Action::RecordMic),
        ))
        .child(setting(
            theme,
            "System audio",
            toggle(
                theme,
                "System audio",
                record.system_audio,
                Action::RecordAudio,
            ),
        ));
    let content = col()
        .gap(16.0)
        .w_full()
        .child(general)
        .child(appearance)
        .child(capture)
        .child(recording);
    panel(theme, header, content, session.notice.as_deref())
}

fn apply_folder(surface: &mut Surface, tx: &mut Tx) {
    let path = PathBuf::from(surface.settings_folder.text.trim());
    let mut session = surface.session.lock().unwrap();
    if path.is_absolute() {
        session.selection.preferences.save_folder = path;
        session.notice = None;
        session.save_prefs();
    } else {
        session.notice = Some("Enter an absolute path for the save folder.".into());
    }
    drop(session);
    surface.redraw();
    tx.instant();
}

const SHORTCUTS: &[(&str, &[(&str, &str)])] = &[
    (
        "In Overlay",
        &[
            ("Settings", "Ctrl+,"),
            ("Keyboard Shortcuts", "Ctrl+Alt+,"),
            ("Select area", "1"),
            ("Select display", "2"),
            ("Select window", "3"),
            ("Scrolling capture", "4"),
            ("Capture or continue", "Enter"),
            ("Cancel current edit or selection", "Escape"),
            ("Hide or show toolbar", "Tab"),
            ("Switch Snapshot and Recording", "`"),
            ("Recognize Text (OCR)", "O"),
            ("Select previous area", "Ctrl+R"),
            ("Copy screenshot without saving", "Ctrl+C"),
            ("Save screenshot", "Ctrl+S"),
        ],
    ),
    (
        "In Overlay Toolbar",
        &[
            ("Next group", "↓"),
            ("Previous group", "↑ / Shift+Tab"),
            ("Move within a group", "← / →"),
            ("Activate control", "Space"),
        ],
    ),
    (
        "In Dimension Editor",
        &[
            ("Move between dimensions", "Tab / Shift+Tab"),
            ("Apply dimensions", "Enter"),
            ("Cancel dimension editing", "Escape"),
        ],
    ),
    (
        "In Capture Editor",
        &[
            ("Undo annotation", "Ctrl+Z"),
            ("Redo annotation", "Ctrl+Shift+Z"),
        ],
    ),
    (
        "In Text Editor",
        &[
            ("Finish editing", "Enter / Escape"),
            ("Insert a line break", "Shift+Enter"),
            ("Bold", "Ctrl+B"),
            ("Italic", "Ctrl+I"),
            ("Underline", "Ctrl+U"),
            ("Align left", "Ctrl+Shift+L"),
            ("Align center", "Ctrl+Shift+E"),
            ("Align right", "Ctrl+Shift+R"),
        ],
    ),
];

pub(super) fn shortcuts(session: &Session, search: &TextEdit) -> El {
    let theme = session.theme;
    let header = row()
        .w_full()
        .items_center()
        .justify_between()
        .gap(10.0)
        .child(label("Keyboard Shortcuts", 21.0, 650.0, theme.foreground))
        .child(button(
            theme,
            "Settings",
            Action::Dialog(Dialog::Settings),
            false,
        ))
        .child(button(theme, "Done", Action::CloseDialog, true));
    let query = search.text.trim().to_lowercase();
    let search_field = text_input(search, TextStyle::new(13.0, 400.0))
        .key("settings-shortcut-search")
        .label("Search shortcuts")
        .single_line()
        .placeholder("Search commands or key chords", color(theme.muted))
        .color(color(theme.foreground))
        .w_full()
        .h(34.0)
        .px(10.0)
        .py(8.0)
        .radius(7.0)
        .fill(color(theme.panel))
        .focus_ring(2.0, 1.0, color(theme.accent))
        .on_edit(|surface: &mut Surface| &mut surface.settings_search);
    let mut content = col().gap(14.0).w_full().child(search_field);
    let mut found = false;
    for (group, commands) in SHORTCUTS {
        let group_matches = group.to_lowercase().contains(&query);
        let matches = commands
            .iter()
            .filter(|(name, chord)| {
                group_matches
                    || name.to_lowercase().contains(&query)
                    || chord.to_lowercase().contains(&query)
            })
            .collect::<Vec<_>>();
        if matches.is_empty() {
            continue;
        }
        found = true;
        let mut list = section(theme, group);
        for (name, chord) in matches {
            let badge = label(*chord, 12.0, 550.0, theme.foreground)
                .px(8.0)
                .py(4.0)
                .radius(5.0)
                .fill(color(theme.selected));
            list = list.child(setting(theme, name, badge));
        }
        content = content.child(list);
    }
    if !found {
        content = content.child(label("No matching shortcuts.", 13.0, 400.0, theme.muted));
    }
    panel(theme, header, content, None)
}

pub(super) fn about(session: &Session) -> El {
    let theme = session.theme;
    let header = row()
        .w_full()
        .items_center()
        .justify_between()
        .child(label("About Karuto", 21.0, 650.0, theme.foreground))
        .child(button(theme, "Done", Action::CloseDialog, true));
    let details = section(theme, concat!("Karuto ", env!("CARGO_PKG_VERSION")))
        .child(
            label(
                "Screenshots, annotations, scrolling captures and screen recordings",
                13.0,
                400.0,
                theme.foreground,
            )
            .wrap(),
        )
        .child(label("GPL-3.0-or-later", 12.0, 400.0, theme.muted));
    panel(theme, header, details, None)
}

fn panel(theme: Theme, header: El, content: El, notice: Option<&str>) -> El {
    let panel = col()
        .w_full()
        .h_full()
        .min_h(0.0)
        .padding(24.0)
        .gap(18.0)
        .items_center()
        .fill(color(theme.panel))
        .child(el().w_full().max_w(700.0).child(header))
        .child(
            col()
                .w_full()
                .max_w(700.0)
                .grow(1.0)
                .min_h(0.0)
                .scroll(ScrollSpec::default())
                .child(content),
        );
    if let Some(notice) = notice {
        panel.child(label(notice, 12.0, 550.0, theme.accent).wrap())
    } else {
        panel
    }
}

fn section(theme: Theme, title: &str) -> El {
    let description = match title {
        "General" => Some("Choose where captures go and how previews behave."),
        "Appearance" => Some("Adjust the look and size of your controls."),
        "Capture" => Some("Choose how a capture starts."),
        "Recording" => Some("Set video quality and audio sources."),
        _ => None,
    };
    col()
        .w_full()
        .gap(9.0)
        .padding(18.0)
        .radius(12.0)
        .fill(color(theme.selected).alpha(0.35))
        .child(label(title, 15.0, 650.0, theme.foreground))
        .children(description.map(|text| label(text, 12.0, 400.0, theme.muted).wrap()))
}

fn setting(theme: Theme, name: &str, control: El) -> El {
    row()
        .key(name)
        .w_full()
        .items_center()
        .justify_between()
        .gap(10.0)
        .py(3.0)
        .child(label(name, 13.0, 450.0, theme.foreground).min_w(0.0).wrap())
        .child(control)
}

fn stepper(theme: Theme, value: String, decrease: Action, increase: Action) -> El {
    row()
        .items_center()
        .gap(5.0)
        .child(button(theme, "−", decrease, false).label("Decrease"))
        .child(label(value, 12.0, 500.0, theme.foreground).w(46.0).center())
        .child(button(theme, "+", increase, false).label("Increase"))
}

fn scale_stepper(theme: Theme, scale: f32, palette: bool) -> El {
    let step = (scale.log2() * 2.0).round() as i8;
    stepper(
        theme,
        format!("{:.0}%", scale * 100.0),
        Action::Scale(step - 1, palette),
        Action::Scale(step + 1, palette),
    )
}

fn toggle(theme: Theme, name: &str, on: bool, action: Action) -> El {
    let track = if on { theme.accent } else { theme.border };
    let knob = theme.foreground;
    let track_row = row()
        .key("toggle")
        .size(37.0, 22.0)
        .padding(3.0)
        .items_center();
    let track_row = if on {
        track_row.justify_end()
    } else {
        track_row
    };
    track_row
        .radius(11.0)
        .fill(color(track))
        .role("switch")
        .label(name)
        .checked(on)
        .hit()
        .focusable(true)
        .focus_ring(2.0, 2.0, color(theme.accent))
        .child(el().size(16.0, 16.0).radius(8.0).fill(color(knob)))
        .on_press_tx(move |surface: &mut Surface, tx| act(surface, action, tx))
}

fn button(theme: Theme, name: &str, action: Action, selected: bool) -> El {
    button_style(theme, name, selected)
        .on_press_tx(move |surface: &mut Surface, tx| act(surface, action, tx))
}

fn button_style(theme: Theme, name: &str, selected: bool) -> El {
    row()
        .key(name)
        .h(30.0)
        .px(9.0)
        .center()
        .radius(6.0)
        .role("button")
        .label(name)
        .hit()
        .focusable(true)
        .focus_ring(2.0, 1.0, color(theme.accent))
        .fill(color(if selected {
            theme.accent
        } else {
            theme.selected
        }))
        .hover(color(if selected {
            theme.accent
        } else {
            theme.selected
        }))
        .child(label(
            name,
            12.0,
            550.0,
            if selected {
                theme.accent_text
            } else {
                theme.foreground
            },
        ))
}

fn label(value: impl Into<String>, size: f32, weight: f32, rgb: [u8; 3]) -> El {
    text(value)
        .font(TextStyle::new(size, weight))
        .color(color(rgb))
}

fn color(rgb: [u8; 3]) -> Color {
    let [r, g, b] = rgb.map(|channel| rune::color::srgb_decode(f32::from(channel) / 255.0));
    Color { r, g, b, a: 1.0 }
}
