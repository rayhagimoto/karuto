mod artwork;
mod backend;
mod cli;
mod configure;
mod model;
mod tray;
mod ui;

use std::process::ExitCode;

use anyhow::{Result, bail};
use model::Region;
use ui::Launch;

fn main() -> ExitCode {
    let mut args: Vec<_> = std::env::args().skip(1).collect();
    let result = match args.first().map(String::as_str) {
        None => ui::run(Launch::Picker),
        Some("tray") if args.len() == 1 => tray::run(),
        Some(
            "capture" | "settings" | "shortcuts" | "about" | "previous-area" | "restore-last"
            | "stop",
        ) => interactive(&args),
        Some("design-preview") if cfg!(debug_assertions) => {
            args.remove(0);
            ui::render_demo(args)
        }
        Some(_) => return cli::run(args),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("karuto: {error:#}");
            ExitCode::FAILURE
        }
    }
}

fn interactive(args: &[String]) -> Result<()> {
    let launch = match args {
        [action] if action == "capture" => Launch::Picker,
        [action, region] if action == "capture" => match region.as_str() {
            "area" => Launch::Region(Region::Area),
            "fullscreen" => Launch::Region(Region::Fullscreen),
            "window" => Launch::Region(Region::Window),
            "scrolling" => Launch::Region(Region::Scrolling),
            "record" => Launch::Record,
            _ => bail!("Use capture [area|fullscreen|window|scrolling|record]"),
        },
        [action] if action == "settings" => Launch::Settings,
        [action] if action == "shortcuts" => Launch::Shortcuts,
        [action] if action == "about" => Launch::About,
        [action] if action == "previous-area" => Launch::Previous,
        [action] if action == "restore-last" => Launch::Restore,
        [action] if action == "stop" => return ui::stop_session(),
        _ => bail!("Unexpected arguments to {}", args[0]),
    };
    ui::run(launch)
}
