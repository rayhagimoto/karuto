use anyhow::{Context, Result};
use image::{ImageFormat, Rgba, RgbaImage, imageops};
use rune::{Tray, TrayEvent, TrayIcon, TrayItem, TraySpec};
use std::fs::{self, OpenOptions, TryLockError};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::os::unix::net::UnixDatagram;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::time::Duration;

const ICON: &[u8] = include_bytes!("../assets/tray.png");

pub fn run() -> Result<()> {
    let directory = std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .context("XDG_RUNTIME_DIR is unavailable")?
        .join("karuto");
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&directory)?;
    let lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .mode(0o600)
        .open(directory.join("tray.lock"))?;
    match lock.try_lock() {
        Ok(()) => {}
        Err(TryLockError::WouldBlock) => return Ok(()),
        Err(error) => return Err(error).context("Could not claim the Karuto tray"),
    }

    let executable = std::env::current_exe().context("Could not resolve the Karuto executable")?;
    let control = directory.join("capture-control.sock");
    let idle = image::load_from_memory_with_format(ICON, ImageFormat::Png)?.into_rgba8();
    let active_icon = annotated_icon(idle.clone());
    let idle_icon = icon(idle);
    let mut active = capture_active(&control);
    let (events, pending) = mpsc::channel();
    let tray = Tray::new(
        TraySpec::new(
            "local.karuto.app",
            "Karuto",
            if active {
                active_icon.clone()
            } else {
                idle_icon.clone()
            },
        )
        .tooltip(if active {
            "Karuto capture in progress"
        } else {
            "Karuto"
        })
        .menu(menu(active)),
        move |event| {
            let _ = events.send(event);
        },
    )?;

    let mut children = Vec::new();
    loop {
        match pending.recv_timeout(Duration::from_secs(1)) {
            Ok(TrayEvent::Activate { token }) if !capture_active(&control) => {
                open(&executable, "capture", token, &mut children);
            }
            Ok(TrayEvent::Menu(action)) => match action.as_str() {
                "capture" | "previous-area" | "restore-last" | "settings" | "shortcuts"
                | "about"
                    if !capture_active(&control) =>
                {
                    open(&executable, &action, None, &mut children);
                }
                "stop" => {
                    if let Err(error) = crate::ui::stop_session() {
                        eprintln!("karuto: {error:#}");
                    }
                }
                "quit" => break,
                _ => {}
            },
            Ok(_) | Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => break,
        }
        children.retain_mut(|child| child.try_wait().is_ok_and(|status| status.is_none()));
        let next = capture_active(&control);
        if active != next {
            active = next;
            tray.set_menu(menu(active));
            tray.set_tooltip(if active {
                "Karuto capture in progress"
            } else {
                "Karuto"
            });
            tray.set_icon(if active {
                active_icon.clone()
            } else {
                idle_icon.clone()
            })?;
        }
    }
    Ok(())
}

fn menu(active: bool) -> Vec<TrayItem> {
    let mut items = vec![
        TrayItem::action("capture", "Open Capture Toolbar").enabled(!active),
        TrayItem::action("previous-area", "Capture Previous Area").enabled(!active),
        TrayItem::action("restore-last", "Restore Last Capture").enabled(!active),
    ];
    if active {
        items.push(TrayItem::action("stop", "Stop Capture"));
    }
    items.extend([
        TrayItem::Separator,
        TrayItem::action("settings", "Settings").enabled(!active),
        TrayItem::action("shortcuts", "Keyboard Shortcuts").enabled(!active),
        TrayItem::action("about", "About Karuto").enabled(!active),
        TrayItem::action("quit", "Quit Tray"),
    ]);
    items
}

fn capture_active(control: &Path) -> bool {
    UnixDatagram::unbound()
        .and_then(|socket| socket.connect(control))
        .is_ok()
}

fn open(executable: &Path, action: &str, token: Option<String>, children: &mut Vec<Child>) {
    let mut command = Command::new(executable);
    command.arg(action);
    if let Some(token) = token {
        command.env("XDG_ACTIVATION_TOKEN", token);
    }
    match command.spawn() {
        Ok(child) => children.push(child),
        Err(error) => eprintln!("karuto: Could not open {action}: {error}"),
    }
}

fn icon(image: RgbaImage) -> TrayIcon {
    let compact = imageops::resize(&image, 22, 22, imageops::FilterType::Lanczos3);
    TrayIcon::rgba(22, 22, compact.into_raw()).with_rgba(44, 44, image.into_raw())
}

fn annotated_icon(mut image: RgbaImage) -> TrayIcon {
    for (x, y, pixel) in image.enumerate_pixels_mut() {
        let distance = (i64::from(x) - 34).pow(2) + (i64::from(y) - 34).pow(2);
        if distance <= 49 {
            *pixel = Rgba([235, 52, 73, 255]);
        } else if distance <= 81 {
            *pixel = Rgba([255, 255, 255, 255]);
        }
    }
    icon(image)
}
