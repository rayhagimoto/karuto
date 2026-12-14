use super::output;
use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use std::{
    env, fs,
    io::Write,
    path::{Path, PathBuf},
};

const MARKER: &str = "Karuto overlay shortcut (karuto configure --auto)";

enum Format {
    Lua,
    Hyprlang,
}

impl Format {
    fn binding(&self, command: &str) -> Result<String> {
        match self {
            Self::Lua => Ok(format!(
                "\n-- {MARKER}\nhl.bind(\"CTRL + SHIFT + 4\", hl.dsp.exec_cmd({}), {{ description = \"{MARKER}\" }})\n",
                serde_json::to_string(command)?
            )),
            Self::Hyprlang => {
                ensure!(
                    !command.contains('#'),
                    "Hyprlang cannot safely use a Karuto path containing #"
                );
                Ok(format!(
                    "\n# {MARKER}\nbindd = CTRL SHIFT, 4, Karuto capture, exec, {command}\n"
                ))
            }
        }
    }
}

#[derive(Deserialize)]
struct Binding {
    modmask: u32,
    key: String,
    #[serde(default)]
    keycode: u32,
    #[serde(default)]
    submap: String,
    dispatcher: String,
    arg: String,
    #[serde(default)]
    description: String,
}

impl Binding {
    fn is_overlay_key(&self) -> bool {
        self.modmask == 5
            && (matches!(self.key.as_str(), "4" | "dollar") || self.keycode == 13)
            && matches!(self.submap.as_str(), "" | "reset")
    }

    fn launches(&self, command: &str) -> bool {
        self.description == MARKER
            || self.dispatcher == "exec" && (self.arg == command || self.arg == "karuto capture")
    }
}

pub fn configure(command: &str) -> Result<()> {
    let active = bindings()?;
    let mut matching = active.iter().filter(|binding| binding.is_overlay_key());
    if let Some(first) = matching.next() {
        ensure!(
            first.launches(command) && matching.all(|binding| binding.launches(command)),
            "Ctrl+Shift+4 is already assigned in Hyprland. Choose a free shortcut in your config."
        );
        println!("Hyprland already opens Karuto with Ctrl+Shift+4.");
        return Ok(());
    }

    let (config, format) = config_file()?;
    check_config()?;
    let before =
        fs::read_to_string(&config).with_context(|| format!("Read {}", config.display()))?;
    ensure!(
        !before.contains(MARKER),
        "The Karuto binding in {} is inactive. Check the active Hyprland config before retrying.",
        config.display()
    );
    let after = format!("{before}{}", format.binding(command)?);
    replace(&config, &before, &after)?;
    if let Err(error) = reload_and_verify(command) {
        replace(&config, &after, &before)
            .context("Could not restore your Hyprland config after the shortcut failed")?;
        reload().context("Restored the Hyprland config on disk but could not reload it")?;
        return Err(error.context("Restored your previous Hyprland configuration"));
    }
    println!("Hyprland shortcut enabled: Ctrl+Shift+4 opens Karuto.");
    Ok(())
}

fn config_file() -> Result<(PathBuf, Format)> {
    let path = if let Some(path) = env::var_os("HYPRLAND_CONFIG") {
        let path = PathBuf::from(path);
        ensure!(
            path.is_absolute(),
            "HYPRLAND_CONFIG must point to the active config with an absolute path"
        );
        path
    } else {
        let dir = env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .filter(|dir| dir.is_absolute())
            .or_else(|| env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))
            .context("Cannot locate the Hyprland configuration directory")?
            .join("hypr");
        let lua = dir.join("hyprland.lua");
        let conf = dir.join("hyprland.conf");
        match (lua.is_file(), conf.is_file()) {
            (true, false) => lua,
            (false, true) => conf,
            _ => bail!(
                "Cannot identify the active Hyprland config. Set HYPRLAND_CONFIG to the absolute path of the config your session uses."
            ),
        }
    };
    let format = match path.extension().and_then(|ext| ext.to_str()) {
        Some("lua") => Format::Lua,
        Some("conf") => Format::Hyprlang,
        _ => bail!("Expected a Hyprland .lua or .conf file"),
    };
    Ok((
        path.canonicalize()
            .context("Locate the active Hyprland config")?,
        format,
    ))
}

fn bindings() -> Result<Vec<Binding>> {
    serde_json::from_str(&output("hyprctl", &["-j", "binds"])?)
        .context("Read Hyprland shortcut list")
}

fn check_config() -> Result<()> {
    let errors = output("hyprctl", &["configerrors"])?;
    ensure!(
        errors.is_empty(),
        "Hyprland reports configuration errors: {errors}"
    );
    Ok(())
}

fn reload() -> Result<()> {
    let reply = output("hyprctl", &["reload"])?;
    ensure!(reply == "ok", "Hyprland reload failed: {reply}");
    check_config()
}

fn reload_and_verify(command: &str) -> Result<()> {
    reload()?;
    let entries = bindings()?;
    let mut matching = entries.iter().filter(|binding| binding.is_overlay_key());
    ensure!(
        matching
            .next()
            .is_some_and(|binding| binding.launches(command))
            && matching.all(|binding| binding.launches(command)),
        "Hyprland did not load the new shortcut from the selected config"
    );
    Ok(())
}

fn replace(path: &Path, expected: &str, contents: &str) -> Result<()> {
    let temporary = path.with_extension(format!("karuto-{}.tmp", std::process::id()));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)?;
    let result = (|| -> Result<()> {
        file.set_permissions(fs::metadata(path)?.permissions())?;
        file.write_all(contents.as_bytes())?;
        file.sync_all()?;
        ensure!(
            fs::read_to_string(path)? == expected,
            "{} changed during setup",
            path.display()
        );
        fs::rename(&temporary, path)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result.with_context(|| format!("Update {}", path.display()))
}
