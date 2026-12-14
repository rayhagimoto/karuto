mod gnome;
mod hyprland;

use anyhow::{Context, Result, bail, ensure};
use std::{env, path::Path, process::Command};

pub fn auto() -> Result<()> {
    let desktop = env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    let is_desktop = |name| {
        desktop
            .split(':')
            .any(|part| part.eq_ignore_ascii_case(name))
    };
    ensure!(
        env::var_os("WAYLAND_DISPLAY").is_some_and(|display| !display.is_empty()),
        "Run karuto configure --auto from a terminal inside your Wayland desktop session"
    );

    let command = capture_command()?;
    if is_desktop("hyprland")
        || (desktop.is_empty() && env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some())
    {
        hyprland::configure(&command)
    } else if is_desktop("gnome") {
        gnome::configure(&command)
    } else {
        bail!(
            "Automatic shortcut setup supports Hyprland and GNOME. Bind 'karuto capture' in your desktop settings."
        )
    }
}

fn capture_command() -> Result<String> {
    let executable = env::current_exe()?.canonicalize()?;
    // A binding to a versioned Homebrew keg would break after brew cleanup.
    let executable = executable
        .ancestors()
        .nth(4)
        .filter(|dir| dir.ends_with("Cellar"))
        .and_then(Path::parent)
        .map(|prefix| prefix.join("bin/karuto"))
        .filter(|path| path.canonicalize().ok().as_ref() == Some(&executable))
        .unwrap_or(executable);
    let path = executable
        .to_str()
        .context("Karuto executable path is not UTF-8")?;
    ensure!(
        !path.chars().any(char::is_control),
        "Karuto executable path contains a control character"
    );
    if path
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || b"/._-".contains(&byte))
    {
        Ok(format!("{path} capture"))
    } else {
        Ok(format!("'{}' capture", path.replace('\'', "'\\''")))
    }
}

fn output(program: &str, args: &[&str]) -> Result<String> {
    let result = Command::new(program)
        .args(args)
        .env("LC_ALL", "C")
        .output()
        .with_context(|| format!("Run {program}"))?;
    ensure!(
        result.status.success(),
        "{program} {} failed: {}",
        args.join(" "),
        String::from_utf8_lossy(&result.stderr).trim()
    );
    Ok(String::from_utf8(result.stdout)?.trim().into())
}
