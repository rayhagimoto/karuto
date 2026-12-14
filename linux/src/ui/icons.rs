use rune::Icon;

macro_rules! symbol {
    ($name:ident, $body:literal) => {
        pub(super) static $name: Icon = Icon {
            name: stringify!($name),
            view: 24.0,
            body: concat!(
                r#"<g fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round">"#,
                $body,
                "</g>"
            ),
        };
    };
}

symbol!(
    CAMERA,
    r#"<path d="M3.5 7.5h4l1.7-2.4h5.6l1.7 2.4h4A1.5 1.5 0 0 1 22 9v9a1.5 1.5 0 0 1-1.5 1.5h-17A1.5 1.5 0 0 1 2 18V9a1.5 1.5 0 0 1 1.5-1.5Z"/><circle cx="12" cy="13.3" r="3.5"/>"#
);
symbol!(
    RECORD,
    r#"<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="4" fill="currentColor" stroke="none"/>"#
);
symbol!(
    AREA,
    r#"<path d="M3 8V5a2 2 0 0 1 2-2h3m8 0h3a2 2 0 0 1 2 2v3m0 8v3a2 2 0 0 1-2 2h-3m-8 0H5a2 2 0 0 1-2-2v-3m9-7v6m-3-3h6"/>"#
);
symbol!(
    DISPLAY,
    r#"<rect x="2.5" y="4" width="19" height="13" rx="2"/><path d="M12 17v3.5m-4 0h8"/>"#
);
symbol!(
    WINDOW,
    r#"<rect x="3" y="4.5" width="18" height="15" rx="2"/><path d="M3.5 8.8h17M6 6.7h.1m2.4 0h.1"/>"#
);
symbol!(
    SCROLL,
    r#"<path d="M7 2.5h7l4 4v13a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-15a2 2 0 0 1 2-2Zm7 0v4h4M8 10h7m-7 3h7m-7 3h5"/>"#
);
symbol!(
    TIMER,
    r#"<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>"#
);
symbol!(
    OPTIONS,
    r#"<path d="M10 2.7h4l.6 2.5 2 .9 2.3-1.2 2 3.4-1.8 1.8.1 2.2 1.8 1.8-2 3.4-2.3-.7-2 1-.7 2.5h-4l-.6-2.5-2-1-2.3.7-2-3.4 1.7-1.8.1-2.2L3 8.3l2-3.4 2.3 1.2 2-.9Z"/><circle cx="12" cy="11.5" r="3.3"/>"#
);
symbol!(CLOSE, r#"<path d="m6 6 12 12M18 6 6 18"/>"#);
symbol!(CHECK, r#"<path d="m4.5 12.5 5 5 10-11"/>"#);
symbol!(CURSOR, r#"<path d="m5 3 13.5 9.5-6.1 1.4-3.2 5.6L5 3Z"/>"#);
symbol!(
    CURSOR_OFF,
    r#"<path d="m4 4 16 16M5 9l4.2 10.5 2-3.5m2-7.3 5.3 3.8-2.5.6"/>"#
);
symbol!(
    MIC,
    r#"<rect x="9" y="3" width="6" height="12" rx="3"/><path d="M6 11v1a6 6 0 0 0 12 0v-1m-6 7v3m-3 0h6"/>"#
);
symbol!(
    MIC_OFF,
    r#"<path d="m4 4 16 16M9 9v3a3 3 0 0 0 3 3m3-4V6a3 3 0 0 0-5.5-1.7M6 11v1a6 6 0 0 0 9 5m3-5v-1m-6 7v3m-3 0h6"/>"#
);
symbol!(
    AUDIO,
    r#"<path d="M11 5 6 9H3v6h3l5 4V5Zm4 4a4 4 0 0 1 0 6m3-9a8 8 0 0 1 0 12"/>"#
);
symbol!(
    AUDIO_OFF,
    r#"<path d="M11 5 6 9H3v6h3l5 4V5Zm5 4 5 6m0-6-5 6"/>"#
);
symbol!(
    STOP,
    r#"<rect x="6" y="6" width="12" height="12" rx="1.5" fill="currentColor" stroke="none"/>"#
);
symbol!(
    PEN,
    r#"<path d="m16.3 3.5 4.2 4.2L9 19.1l-5.5 1.4L5 15l11.3-11.5Zm-2.2 2.2 4.2 4.2"/>"#
);
symbol!(
    HIGHLIGHT,
    r#"<path d="m15 3 6 6-8.5 8.1-5.6-5.6L15 3Zm-6 11-4.5 4.5v2l4.5-1 3.6-3.3M3 21h7"/>"#
);
symbol!(ARROW, r#"<path d="M5 19 19 5m-8 0h8v8"/>"#);
symbol!(
    RECTANGLE,
    r#"<rect x="4" y="5.5" width="16" height="13" rx="1"/>"#
);
symbol!(ELLIPSE, r#"<ellipse cx="12" cy="12" rx="8.5" ry="6.7"/>"#);
symbol!(
    COUNTER,
    r#"<circle cx="12" cy="12" r="8.5"/><path d="m10 9 2-1.3v8.6m-2 0h4"/>"#
);
symbol!(
    MOSAIC,
    r#"<path d="M4 4h4v4H4zM10 10h4v4h-4zM16 16h4v4h-4zM16 4h4v4h-4zM4 16h4v4H4z" fill="currentColor" stroke="none"/>"#
);
symbol!(TEXT, r#"<path d="M5 8V5h14v3m-7-3v14m-3 0h6"/>"#);
symbol!(
    UNDO,
    r#"<path d="m8 5-5 5 5 5m-5-5h10a5.5 5.5 0 0 1 0 11"/>"#
);
symbol!(
    REDO,
    r#"<path d="m16 5 5 5-5 5m5-5H11a5.5 5.5 0 0 0 0 11"/>"#
);
symbol!(
    OCR,
    r#"<path d="M8 3H5a2 2 0 0 0-2 2v3m13-5h3a2 2 0 0 1 2 2v3m0 8v3a2 2 0 0 1-2 2h-3m-8 0H5a2 2 0 0 1-2-2v-3M7 9h10m-10 3h10m-10 3h6"/>"#
);
symbol!(
    GRIP,
    r#"<path d="M9 6h.1m5.9 0h.1M9 12h.1m5.9 0h.1M9 18h.1m5.9 0h.1" stroke-width="2.5"/>"#
);
symbol!(
    COPY,
    r#"<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/>"#
);
symbol!(SAVE, r#"<path d="M12 3v13m-4-4 4 4 4-4M5 16v4h14v-4"/>"#);
symbol!(
    FOLDER,
    r#"<path d="M3 8a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8Z"/>"#
);
symbol!(
    TRASH,
    r#"<path d="M4 6h16M9 6V4h6v2M6 6l1 13a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1l1-13M10 10v6m4-6v6"/>"#
);
symbol!(PLAY, r#"<path d="m9 5 11 7-11 7V5Z" fill="currentColor"/>"#);
