use super::output;
use anyhow::{Result, ensure};

const MEDIA: &str = "org.gnome.settings-daemon.plugins.media-keys";
const LIST: &str = "custom-keybindings";
const BASE: &str = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/";
const KARUTO: &str = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/karuto/";
const NAME: &str = "Karuto capture";
const BINDING: &str = "<Ctrl><Shift>4";

pub fn configure(command: &str) -> Result<()> {
    let saved = output("gsettings", &["get", MEDIA, LIST])?;
    let paths = parse_paths(&saved)?;
    let own_schema = schema(KARUTO);
    if paths.contains(&KARUTO) {
        let name = output("gsettings", &["get", &own_schema, "name"])?;
        let installed = output("gsettings", &["get", &own_schema, "command"])?;
        ensure!(
            unquote(&name) == NAME && unquote(&installed).contains("karuto"),
            "The GNOME settings path for Karuto is already occupied. Check Settings → Keyboard → Custom Shortcuts."
        );
        println!("Karuto is already configured in GNOME Custom Shortcuts.");
        print_capture_note();
        return Ok(());
    }

    for path in &paths {
        let binding = output("gsettings", &["get", &schema(path), "binding"])?;
        ensure!(
            !is_overlay_key(unquote(&binding)),
            "Ctrl+Shift+4 is already assigned in GNOME Custom Shortcuts."
        );
    }
    for namespace in [
        MEDIA,
        "org.gnome.desktop.wm.keybindings",
        "org.gnome.shell.keybindings",
    ] {
        let values = output("gsettings", &["list-recursively", namespace])?;
        ensure!(
            !values.split(['\'', '"']).any(is_overlay_key),
            "Ctrl+Shift+4 is already assigned in GNOME keyboard settings."
        );
    }

    // Register the path last so GNOME never loads an incomplete shortcut.
    for (key, value) in [("name", NAME), ("command", command), ("binding", BINDING)] {
        output(
            "gsettings",
            &["set", &own_schema, key, &serde_json::to_string(value)?],
        )?;
    }
    let current = output("gsettings", &["get", MEDIA, LIST])?;
    ensure!(
        parse_paths(&current)? == paths,
        "GNOME Custom Shortcuts changed during setup. Run the command again."
    );
    let expected: Vec<_> = paths.into_iter().chain([KARUTO]).collect();
    let list = expected
        .iter()
        .map(|path| format!("'{path}'"))
        .collect::<Vec<_>>()
        .join(", ");
    output("gsettings", &["set", MEDIA, LIST, &format!("[{list}]")])?;
    ensure!(
        parse_paths(&output("gsettings", &["get", MEDIA, LIST])?)? == expected,
        "GNOME did not apply the shortcut. Run setup from your desktop session."
    );
    println!("GNOME shortcut enabled: Ctrl+Shift+4 launches Karuto.");
    print_capture_note();
    Ok(())
}

fn print_capture_note() {
    println!("Karuto's Wayland capture overlay has not been verified on GNOME.");
}

fn schema(path: &str) -> String {
    format!("{MEDIA}.custom-keybinding:{path}")
}

fn parse_paths(value: &str) -> Result<Vec<&str>> {
    let value = value.strip_prefix("@as ").unwrap_or(value);
    ensure!(
        value.starts_with('[') && value.ends_with(']'),
        "Unexpected GNOME custom shortcut list"
    );
    let inner = value[1..value.len() - 1].trim();
    if inner.is_empty() {
        return Ok(Vec::new());
    }
    inner
        .split(',')
        .map(|entry| {
            let entry = entry.trim();
            let path = unquote(entry);
            ensure!(
                path != entry
                    && path.starts_with(BASE)
                    && path.ends_with('/')
                    && path
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || b"/_-".contains(&byte)),
                "Unexpected GNOME custom shortcut settings path"
            );
            Ok(path)
        })
        .collect()
}

fn unquote(value: &str) -> &str {
    value
        .strip_prefix('\'')
        .and_then(|value| value.strip_suffix('\''))
        .or_else(|| {
            value
                .strip_prefix('"')
                .and_then(|value| value.strip_suffix('"'))
        })
        .unwrap_or(value)
}

fn is_overlay_key(value: &str) -> bool {
    matches!(
        value
            .to_ascii_lowercase()
            .replace("<control>", "<ctrl>")
            .replace("<primary>", "<ctrl>")
            .as_str(),
        "<ctrl><shift>4"
            | "<shift><ctrl>4"
            | "<ctrl><shift>dollar"
            | "<shift><ctrl>dollar"
            | "<ctrl>dollar"
    )
}
