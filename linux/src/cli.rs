use crate::backend::{
    AutomaticScroll, Desktop, Recording, RecordingOptions, Rect, ScrollCapture, Target,
    automatic_scroll_available, recognize_text, save_png,
};
use crate::model::RecordingQuality;
use anyhow::{Context, Result, bail, ensure};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::thread;
use std::time::{Duration, Instant};

const HELP: &str = "Usage: karuto COMMAND [OPTIONS]

  capture             Open the capture toolbar
  tray                Run the desktop tray
  previous-area       Capture the previous area
  restore-last        Restore the last capture preview
  stop                Finish the active interactive capture
  settings            Open settings
  shortcuts           Open the keyboard shortcut reference
  about               Open information about Karuto
  --version           Print the installed version
  update              Upgrade a Homebrew installation
  configure --auto    Set up the desktop shortcut for capture
  permissions         Report capture capabilities
  list displays       List connected displays and their bounds
  list windows        List visible windows and their bounds
  screenshot          Capture a display, window or area to PNG
  record              Record a display, window or area to MP4
  scroll              Stitch a scrolling area to PNG
  scroll-region       Query scroll-pane suggestion availability
  ocr                 Recognize words in a display, window or area

Use 'karuto help COMMAND' for details.";
const TARGET_HELP: &str = "TARGET is one of --display NAME, --window ID, or --area DISPLAY X Y WIDTH HEIGHT. Coordinates are global logical pixels with a top-left origin. Use 'karuto list displays' and 'karuto list windows' to discover targets.";

pub fn run(args: Vec<String>) -> ExitCode {
    let args = args.strip_prefix(&[String::from("--cli")]).unwrap_or(&args);
    let Some((command, arguments)) = args.split_first() else {
        println!("{HELP}");
        return ExitCode::SUCCESS;
    };
    let result = match command.as_str() {
        "--help" | "-h" => help(&[]),
        "--version" | "-V" if arguments.is_empty() => {
            println!("karuto {}", env!("CARGO_PKG_VERSION"));
            return ExitCode::SUCCESS;
        }
        "help" => help(arguments),
        command if arguments == ["--help"] || arguments == ["-h"] => help(&[command.to_string()]),
        _ => dispatch(command, arguments),
    };
    match result {
        Ok(output) => {
            if let Some(value) = output {
                println!("{value}");
            }
            ExitCode::SUCCESS
        }
        Err(error) => {
            let code = error
                .downcast_ref::<CliError>()
                .map_or_else(|| exit_for(&error), |failure| failure.code);
            eprintln!("{}", json!({"error": format!("{error:#}"), "code": code}));
            ExitCode::from(code)
        }
    }
}

fn dispatch(command: &str, args: &[String]) -> Result<Option<Value>> {
    let value = match command {
        "configure" => {
            arguments(args == ["--auto"], "Usage: karuto configure --auto")?;
            crate::configure::auto()?;
            return Ok(None);
        }
        "update" => {
            arguments(args.is_empty(), "Usage: karuto update")?;
            update()?;
            return Ok(None);
        }
        "permissions" => {
            arguments(args.is_empty(), "Usage: karuto permissions")?;
            let screens = Desktop::discover().is_ok() && executable("grim");
            json!({
                "screen_recording": if screens { "unknown" } else { "unavailable" },
                "display_session": screens,
                "automatic_scrolling": if automatic_scroll_available() { "available" } else { "unavailable" },
                "microphone": "unknown",
                "tools": {
                    "grim": executable("grim"), "wl-copy": executable("wl-copy"),
                    "ffmpeg": executable("ffmpeg"), "ffprobe": executable("ffprobe"),
                    "gpu-screen-recorder": executable("gpu-screen-recorder"), "tesseract": executable("tesseract")
                }
            })
        }
        "list" => {
            arguments(
                args == ["displays"] || args == ["windows"],
                "Usage: karuto list displays | windows",
            )?;
            let desktop = Desktop::discover()?;
            if args == ["displays"] {
                let displays: Vec<_> = desktop.displays.iter().map(|display| json!({
                    "id": display.name, "name": display.name, "bounds": display.rect, "scale": display.scale,
                })).collect();
                json!({"displays": displays})
            } else {
                let windows: Vec<_> = desktop.windows.iter().map(|window| json!({
                    "id": window.id, "title": window.title, "application": window.app, "bounds": window.rect,
                })).collect();
                json!({"windows": windows})
            }
        }
        "scroll-region" => scroll_region(args)?,
        "screenshot" | "record" | "scroll" | "ocr" => capture(command, args)?,
        _ => return Err(CliError::new(2, format!("Unknown command: {command}")).into()),
    };
    Ok(Some(value))
}

fn help(args: &[String]) -> Result<Option<Value>> {
    let usage = match args {
        [] => HELP.to_string(),
        [command] => match command.as_str() {
            "screenshot" => format!("Usage: karuto screenshot TARGET --output PATH [--cursor] [--no-shadow]\n{TARGET_HELP}"),
            "record" => format!("Usage: karuto record TARGET --output PATH --duration SECONDS [--fps 30|60|120] [--quality balanced|larger-file|native|smaller-file] [--system-audio] [--microphone] [--no-cursor]\nRecords at native resolution with balanced quality by default.\n{TARGET_HELP}"),
            "scroll" => "Usage: karuto scroll --area DISPLAY X Y WIDTH HEIGHT --output PATH [--duration SECONDS] [--manual]\nFor automatic scrolling, leave the pointer over the pane. For manual scrolling, specify duration and scroll slowly. Duration must be 1–120 seconds.".into(),
            "scroll-region" => "Usage: karuto scroll-region --window ID --point X Y".into(),
            "ocr" => format!("Usage: karuto ocr TARGET\n{TARGET_HELP}"),
            "list" => "Usage: karuto list displays | windows".into(),
            "permissions" => "Usage: karuto permissions\nReports compositor and tool availability without entering capture or prompting.".into(),
            "update" => "Usage: karuto update\nUpgrades Karuto through Homebrew. For Arch packages or source builds, use the original installation method.".into(),
            "configure" => "Usage: karuto configure --auto\nSets up Ctrl+Shift+4 to launch Karuto on Hyprland or GNOME Wayland. Run inside your desktop session.".into(),
            "capture" => "Usage: karuto capture [area|fullscreen|window|scrolling|record]".into(),
            "settings" | "shortcuts" | "about" | "tray" | "previous-area" | "restore-last" | "stop" => {
                format!("Usage: karuto {command}")
            }
            _ => return Err(CliError::new(2, format!("Unknown command: {command}")).into()),
        },
        _ => return Err(CliError::new(2, "Usage: karuto help [command]").into()),
    };
    println!("{usage}");
    Ok(None)
}

fn update() -> Result<()> {
    let executable = std::env::current_exe()?.canonicalize()?;
    let keg = executable
        .parent()
        .filter(|dir| dir.ends_with("bin"))
        .and_then(Path::parent)
        .filter(|dir| dir.parent().is_some_and(|rack| rack.ends_with("Cellar/karuto")))
        .context("This installation is not managed by the Karuto Homebrew tap. Update it using its original installation method.")?;

    let receipt: Value = serde_json::from_slice(
        &std::fs::read(keg.join("INSTALL_RECEIPT.json"))
            .context("Read Homebrew install receipt")?,
    )
    .context("Parse Homebrew install receipt")?;
    ensure!(
        receipt["source"]["tap"].as_str() == Some("rayhagimoto/karuto"),
        "This installation is from another Homebrew tap. Update it using that tap."
    );

    let prefix = keg.ancestors().nth(3).context("Find Homebrew prefix")?;
    let brew = prefix.join("bin/brew");
    let status = Command::new(&brew)
        .arg("update")
        .status()
        .with_context(|| format!("Run {}", brew.display()))?;
    ensure!(status.success(), "Homebrew update failed ({status})");

    let status = Command::new(&brew)
        .args(["upgrade", "--formula", "rayhagimoto/karuto/karuto"])
        .status()
        .with_context(|| format!("Run {}", brew.display()))?;
    ensure!(status.success(), "Homebrew upgrade failed ({status})");
    Ok(())
}

#[derive(Debug)]
struct CliError {
    code: u8,
    message: String,
}

impl CliError {
    fn new(code: u8, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl std::fmt::Display for CliError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for CliError {}

fn arguments(condition: bool, message: impl Into<String>) -> Result<()> {
    ensure!(condition, CliError::new(2, message));
    Ok(())
}

fn exit_for(error: &anyhow::Error) -> u8 {
    let message = format!("{error:#}").to_ascii_lowercase();
    if message.contains("screencopy permission denied")
        || message.contains("capture permission denied")
    {
        3
    } else {
        1
    }
}

fn executable(name: &str) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::env::var_os("PATH").is_some_and(|paths| {
        std::env::split_paths(&paths).any(|dir| {
            dir.join(name).metadata().is_ok_and(|metadata| {
                metadata.is_file() && metadata.permissions().mode() & 0o111 != 0
            })
        })
    })
}

enum Selection {
    Area(String, Rect),
    Display(String),
    Window(String),
}

impl Selection {
    fn resolve(self, desktop: &Desktop) -> Result<Target> {
        let display = |name: &str| {
            desktop.displays.iter().find(|display| display.name == name).cloned()
            .with_context(|| format!("Display '{name}' is no longer available. Run 'karuto list displays' for current names."))
        };
        match self {
            Self::Area(name, rect) => {
                let display = display(&name)?;
                arguments(display.rect.contains(rect), "Area must lie within the specified display")?;
                Ok(Target::Area(display, rect))
            }
            Self::Display(name) => Ok(Target::Display(display(&name)?)),
            Self::Window(id) => desktop.windows.iter().find(|window| window.id == id).cloned().map(Target::Window)
                .with_context(|| format!("Window '{id}' is no longer visible. Run 'karuto list windows' for current IDs.")),
        }
    }
}

struct Request {
    target: Selection,
    output: Option<PathBuf>,
    duration: Option<Duration>,
    recording: RecordingOptions,
    cursor: bool,
    manual: bool,
}

fn parse(command: &str, args: &[String]) -> Result<Request> {
    let mut target = None;
    let mut output = None;
    let mut duration = None;
    let mut fps = None;
    let mut quality = None;
    let mut fit_1080p = None;
    let mut recording = RecordingOptions::default();
    let mut cursor = false;
    let mut manual = false;
    let mut args = args.iter();
    while let Some(flag) = args.next() {
        let mut value = || {
            args.next()
                .map(String::as_str)
                .ok_or_else(|| CliError::new(2, format!("Missing value for {flag}")))
        };
        match flag.as_str() {
            "--display" | "--window" | "--area" => {
                arguments(target.is_none(), "Specify exactly one target")?;
                let id = value()?.to_owned();
                arguments(!id.is_empty(), "The target ID must not be empty")?;
                target = Some(match flag.as_str() {
                    "--display" => Selection::Display(id),
                    "--window" => Selection::Window(id),
                    _ => {
                        let rect = Rect {
                            x: number(value()?, "area x coordinate")?,
                            y: number(value()?, "area y coordinate")?,
                            width: number(value()?, "area width")?,
                            height: number(value()?, "area height")?,
                        };
                        arguments(
                            rect.width > 0 && rect.height > 0,
                            "Area width and height must be positive",
                        )?;
                        Selection::Area(id, rect)
                    }
                });
            }
            "--output" if command != "ocr" => {
                arguments(output.is_none(), "Output specified twice")?;
                let path = value()?;
                arguments(!path.is_empty(), "Output path must not be empty")?;
                output = Some(std::path::absolute(path)?);
            }
            "--duration" if command == "record" || command == "scroll" => {
                let seconds: f64 = number(value()?, "duration")?;
                let range = if command == "record" {
                    0.1..=3600.0
                } else {
                    1.0..=120.0
                };
                arguments(
                    duration.is_none() && range.contains(&seconds),
                    format!(
                        "Specify one duration between {} and {} seconds",
                        range.start(),
                        range.end()
                    ),
                )?;
                duration = Some(Duration::from_secs_f64(seconds));
            }
            "--fps" if command == "record" => {
                let rate: u32 = number(value()?, "frame rate")?;
                arguments(
                    fps.is_none() && matches!(rate, 30 | 60 | 120),
                    "Specify one frame rate of 30, 60 or 120 fps",
                )?;
                fps = Some(rate);
            }
            "--no-cursor" if command == "record" => recording.cursor = false,
            "--quality" if command == "record" => {
                arguments(quality.is_none(), "Specify at most one recording quality")?;
                quality = Some(match value()? {
                    "balanced" => RecordingQuality::Balanced,
                    "larger-file" => RecordingQuality::LargerFile,
                    "native" => RecordingQuality::Native,
                    "smaller-file" => RecordingQuality::SmallerFile,
                    _ => return Err(CliError::new(2, "Choose balanced, larger-file, native or smaller-file for recording quality").into()),
                });
            }
            // Preserve resolution flags used by existing scripts.
            "--native" | "--fit-1080p" if command == "record" => {
                arguments(
                    fit_1080p.is_none(),
                    "Specify at most one recording resolution",
                )?;
                fit_1080p = Some(flag == "--fit-1080p");
            }
            "--microphone" if command == "record" => recording.microphone = true,
            "--system-audio" if command == "record" => recording.system_audio = true,
            "--cursor" if command == "screenshot" => cursor = true,
            // Grim's isolated source owns decoration policy. This flag is accepted
            // for compatibility with existing headless screenshot scripts.
            "--no-shadow" if command == "screenshot" => {}
            "--manual" if command == "scroll" => manual = true,
            _ => return Err(CliError::new(2, format!("Unknown option: {flag}")).into()),
        }
    }
    let target = target.ok_or_else(|| CliError::new(2, "A capture target is required"))?;
    arguments(
        command == "ocr" || output.is_some(),
        "An --output path is required",
    )?;
    arguments(
        command != "record" || duration.is_some(),
        "Recording requires --duration",
    )?;
    arguments(
        command != "scroll" || matches!(&target, Selection::Area(..)),
        "Scrolling requires a target specified with --area",
    )?;
    arguments(
        !manual || duration.is_some(),
        "Manual scrolling requires --duration",
    )?;
    recording.fps = fps.unwrap_or(recording.fps);
    recording.quality = quality.unwrap_or(recording.quality);
    recording.fit_1080p = fit_1080p.unwrap_or(recording.fit_1080p);
    Ok(Request {
        target,
        output,
        duration,
        recording,
        cursor,
        manual,
    })
}

fn number<T: std::str::FromStr>(input: &str, label: &str) -> Result<T> {
    input
        .parse()
        .map_err(|_| CliError::new(2, format!("Invalid {label}: {input}")).into())
}

fn capture(command: &str, args: &[String]) -> Result<Value> {
    let Request {
        target,
        output,
        duration,
        recording,
        cursor,
        manual,
    } = parse(command, args)?;
    if let Some(output) = &output {
        validate_destination(output)?;
    }
    if command == "scroll" && !manual && !automatic_scroll_available() {
        return Err(CliError::new(3, "Automatic scrolling is unavailable. Use --manual --duration SECONDS and scroll inside the selected pane.").into());
    }
    let desktop = Desktop::discover()?;
    let target = target.resolve(&desktop)?;
    match command {
        "screenshot" => {
            let output = output.context("Missing screenshot destination")?;
            let image = target.screenshot(cursor)?;
            save_png(&image, &output)?;
            Ok(
                json!({"path": output, "type": "image", "width": image.width(), "height": image.height()}),
            )
        }
        "ocr" => {
            let image = target.screenshot(false)?;
            let words = recognize_text(&image)?;
            let mut text = String::new();
            for (index, word) in words.iter().enumerate() {
                if index > 0 {
                    text.push(if words[index - 1].line == word.line {
                        ' '
                    } else {
                        '\n'
                    });
                }
                text.push_str(&word.text);
            }
            Ok(
                json!({"text": text, "words": words, "width": image.width(), "height": image.height()}),
            )
        }
        "record" => {
            let output = output.context("Missing recording destination")?;
            let mut live = Recording::start(&target, &recording, &output)?;
            let end = Instant::now() + duration.context("Missing recording duration")?;
            while Instant::now() < end && live.is_running()? {
                thread::sleep(
                    Duration::from_millis(100).min(end.saturating_duration_since(Instant::now())),
                );
            }
            let result = live.finish()?;
            Ok(
                json!({"path": output, "type": "video", "width": result.width, "height": result.height, "duration": result.duration}),
            )
        }
        "scroll" => {
            let output = output.context("Missing scroll destination")?;
            let Target::Area(display, rect) = target else {
                bail!("Missing scrolling area")
            };
            let end = Instant::now() + duration.unwrap_or(Duration::from_secs(120));
            let result = if manual {
                let mut scroll = ScrollCapture::begin(display, rect)?;
                while Instant::now() < end {
                    thread::sleep(
                        Duration::from_millis(90)
                            .min(end.saturating_duration_since(Instant::now())),
                    );
                    scroll.sample()?;
                }
                scroll.finish(&output)?
            } else {
                let mut driver = AutomaticScroll::start(rect)?;
                let mut scroll = ScrollCapture::begin(display, rect)?;
                loop {
                    ensure!(
                        Instant::now() < end,
                        "Automatic scrolling reached its time limit. Try a shorter page or use manual scrolling."
                    );
                    if driver.advance(&mut scroll).context(
                        "Automatic scrolling paused. Retry with --manual --duration SECONDS",
                    )? {
                        break;
                    }
                }
                scroll.finish(&output)?
            };
            let mut result = serde_json::to_value(result)?;
            result["path"] = json!(output);
            result["type"] = json!("image");
            result["scrolling"] = json!(if manual { "manual" } else { "automatic" });
            Ok(result)
        }
        _ => bail!("Unknown capture command"),
    }
}

fn validate_destination(output: &Path) -> Result<()> {
    ensure!(
        !output.exists(),
        "Output already exists at {}",
        output.display()
    );
    ensure!(
        output.parent().is_some_and(Path::is_dir),
        "Output directory does not exist for {}",
        output.display()
    );
    Ok(())
}

fn scroll_region(args: &[String]) -> Result<Value> {
    let (id, x, y) = match args {
        [window, id, point, x, y] if window == "--window" && point == "--point" => (id, x, y),
        [point, x, y, window, id] if window == "--window" && point == "--point" => (id, x, y),
        _ => {
            return Err(
                CliError::new(2, "Usage: karuto scroll-region --window ID --point X Y").into(),
            );
        }
    };
    let x = number(x, "point x coordinate")?;
    let y = number(y, "point y coordinate")?;
    let desktop = Desktop::discover()?;
    let window = desktop
        .windows
        .iter()
        .find(|window| window.id == *id)
        .context("The window is no longer visible")?;
    arguments(
        window.rect.contains_point(x, y) && desktop.display_at(x, y).is_some(),
        "The point must lie inside the selected window and on a display",
    )?;
    Ok(
        json!({"window": window.id, "suggested": false, "bounds": null, "verified": false, "capability": "unavailable"}),
    )
}
