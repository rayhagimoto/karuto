use super::{Display, HyprDisplay, PendingOutput, Rect, Target, bounded_output, hypr_json};
use crate::model::RecordingQuality;
use anyhow::{Context, Result, ensure};
use image::{Rgb, RgbImage, imageops};
use serde::Deserialize;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

#[path = "recording_audio.rs"]
mod audio;
#[path = "recording_frames.rs"]
mod capture;

use audio::LiveAudio;
pub use audio::RecordingControls;

#[derive(Debug, Clone)]
pub struct RecordingOptions {
    pub fps: u32,
    pub quality: RecordingQuality,
    pub fit_1080p: bool,
    pub cursor: bool,
    pub microphone: bool,
    pub system_audio: bool,
}

impl Default for RecordingOptions {
    fn default() -> Self {
        Self {
            fps: 30,
            quality: RecordingQuality::default(),
            fit_1080p: false,
            cursor: true,
            microphone: false,
            system_audio: false,
        }
    }
}

#[derive(Debug, serde::Serialize)]
pub struct RecordingResult {
    pub width: u32,
    pub height: u32,
    pub duration: f64,
}

pub struct Recording {
    child: Child,
    diagnostics: Option<JoinHandle<Result<Vec<u8>>>>,
    frames: Option<FrameWorker>,
    audio: Option<LiveAudio>,
    temporary: Option<PendingOutput>,
    destination: PathBuf,
}

struct FrameWorker {
    stop: Arc<AtomicBool>,
    thread: JoinHandle<Result<()>>,
}

impl Recording {
    /// Start after the capture chrome has been unmapped. The owner calls
    /// `finish` to finalize and publish the recording, or drops it to discard.
    pub fn start(target: &Target, options: &RecordingOptions, destination: &Path) -> Result<Self> {
        let temporary = reserve_recording(options, destination)?;
        if Path::new("/dev/dri").is_dir()
            && let Some(source) = gpu_capture_source(target, options)
            && let Ok(mut child) = gpu_command(&source, options, temporary.path()).spawn()
        {
            let diagnostics = read_diagnostics(&mut child);
            thread::sleep(Duration::from_millis(180));
            if child.try_wait()?.is_none() {
                return Ok(Self {
                    child,
                    diagnostics: Some(diagnostics),
                    frames: None,
                    audio: None,
                    temporary: Some(temporary),
                    destination: destination.to_owned(),
                });
            }
        }
        Self::start_software(
            target.clone(),
            options.clone(),
            destination,
            temporary,
            None,
        )
    }

    pub fn start_interactive(
        target: &Target,
        options: &RecordingOptions,
        destination: &Path,
    ) -> Result<(Self, Arc<RecordingControls>)> {
        let temporary = reserve_recording(options, destination)?;
        let controls = Arc::new(RecordingControls::new(options)?);
        let recording = Self::start_software(
            target.clone(),
            options.clone(),
            destination,
            temporary,
            Some(controls.clone()),
        )?;
        Ok((recording, controls))
    }

    fn start_software(
        target: Target,
        options: RecordingOptions,
        destination: &Path,
        temporary: PendingOutput,
        controls: Option<Arc<RecordingControls>>,
    ) -> Result<Self> {
        let mut native = capture::WaylandFrames::new(&target).ok();
        let first = if let Some(frames) = &mut native {
            match frames.next(options.cursor) {
                Ok(frame) => frame,
                Err(_) => {
                    native = None;
                    target.recording_frame(options.cursor)?
                }
            }
        } else {
            target.recording_frame(options.cursor)?
        };
        let (width, height) = first.dimensions();
        let (output_width, output_height) = recording_size(width, height, options.fit_1080p)?;
        let mut command = Command::new("ffmpeg");
        command.args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-nostdin",
            "-y",
            "-use_wallclock_as_timestamps",
            "1",
            "-probesize",
            "32",
            "-analyzeduration",
            "0",
            "-f",
            "rawvideo",
            "-pixel_format",
            "rgb24",
            "-video_size",
            &format!("{width}x{height}"),
            "-framerate",
            &options.fps.to_string(),
            "-i",
            "pipe:0",
        ]);
        let microphone = controls.is_none() && options.microphone;
        let system_audio = controls.is_none() && options.system_audio;
        if controls.is_none() {
            append_audio_input(&mut command, &options)?;
        }
        command.args(["-map", "0:v:0"]);
        match (microphone, system_audio) {
            (true, true) => {
                command.args([
                    "-filter_complex",
                    "[1:a][2:a]amix=inputs=2:duration=longest[a]",
                    "-map",
                    "[a]",
                ]);
            }
            (true, false) | (false, true) => {
                command.args(["-map", "1:a:0"]);
            }
            (false, false) => {
                command.arg("-an");
            }
        }
        if microphone || system_audio {
            command.args(["-c:a", "aac", "-shortest"]);
        }
        if (width, height) != (output_width, output_height) {
            command.args([
                "-vf",
                &format!("scale={output_width}:{output_height}:flags=fast_bilinear,setsar=1"),
            ]);
        }
        command
            .args([
                "-r",
                &options.fps.to_string(),
                "-fps_mode",
                "cfr",
                "-video_track_timescale",
                "12000",
                "-pix_fmt",
                "yuv420p",
                "-c:v",
                "libx264",
                "-crf",
                software_quality(options.quality),
                "-preset",
                "ultrafast",
                "-threads",
                "2",
                "-movflags",
                "+faststart",
                "-f",
                "mp4",
            ])
            .arg(temporary.path())
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped());
        let mut child = command
            .spawn()
            .context("Could not start FFmpeg recording")?;
        let diagnostics = read_diagnostics(&mut child);
        let mut input = child.stdin.take().expect("piped FFmpeg input");
        let stop = Arc::new(AtomicBool::new(false));
        let signal = stop.clone();
        let capture_controls = controls.clone();
        let (ready, started) = mpsc::sync_channel(1);
        let worker = thread::spawn(move || {
            input
                .write_all(first.as_raw())
                .context("FFmpeg rejected the first frame")?;
            let _ = ready.send(());
            let period = Duration::from_secs_f64(1.0 / f64::from(options.fps));
            let mut next = Instant::now() + period;
            while !signal.load(Ordering::Acquire) {
                thread::sleep(next.saturating_duration_since(Instant::now()));
                if signal.load(Ordering::Acquire) {
                    break;
                }
                let cursor = capture_controls
                    .as_ref()
                    .map_or(options.cursor, |controls| {
                        controls.cursor.load(Ordering::Acquire)
                    });
                let frame = if let Some(frames) = &mut native {
                    frames.next(cursor)?
                } else {
                    target.recording_frame(cursor)?
                };
                let frame = fit_frame(frame, width, height)?;
                input
                    .write_all(frame.as_raw())
                    .context("FFmpeg rejected a recording frame")?;
                next += period;
                if next + period < Instant::now() {
                    next = Instant::now();
                }
            }
            Ok(())
        });
        let frames = Some(FrameWorker {
            stop,
            thread: worker,
        });
        let mut recording = Self {
            child,
            diagnostics: Some(diagnostics),
            frames,
            audio: None,
            temporary: Some(temporary),
            destination: destination.to_owned(),
        };
        started
            .recv_timeout(Duration::from_secs(10))
            .context("The recording encoder could not accept its first frame")?;
        if let Some(controls) = controls {
            recording.audio = LiveAudio::start(controls, destination.to_owned());
        }
        Ok(recording)
    }

    pub fn is_running(&mut self) -> Result<bool> {
        Ok(self.child.try_wait()?.is_none()
            && self
                .frames
                .as_ref()
                .is_none_or(|worker| !worker.thread.is_finished()))
    }

    pub fn finish(mut self) -> Result<RecordingResult> {
        if let Some(worker) = &self.frames {
            worker.stop.store(true, Ordering::Release);
        } else if self.child.try_wait()?.is_none() {
            // Only signal the child this object started, asking it to drain the
            // encoder and write the MP4 index before exiting.
            let status = Command::new("kill")
                .arg("-INT")
                .arg(self.child.id().to_string())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status()
                .context("Could not stop GPU Screen Recorder")?;
            ensure!(
                status.success(),
                "Could not signal GPU Screen Recorder to finish"
            );
        }
        if let Some(audio) = &self.audio {
            audio.stop();
        }
        let status = wait_for_exit(&mut self.child)?;
        let diagnostics = self
            .diagnostics
            .take()
            .and_then(|reader| reader.join().ok().and_then(Result::ok))
            .unwrap_or_default();
        ensure!(
            status.success(),
            "Recording encoder failed ({status}): {}",
            String::from_utf8_lossy(&diagnostics).trim()
        );
        if let Some(worker) = self.frames.take() {
            worker
                .thread
                .join()
                .map_err(|_| anyhow::anyhow!("Recording frame worker failed"))??;
        }
        let mut output = self.temporary.take().context("Recording has no output")?;
        let result = inspect_video(output.path())?;
        if let Some(audio) = self.audio.take()
            && let Some(track) = audio.finish()?
        {
            output = track.mux(&output, &self.destination, result.duration)?;
        }
        output.publish(&self.destination)?;
        Ok(result)
    }
}

impl Drop for Recording {
    fn drop(&mut self) {
        if let Some(worker) = &self.frames {
            worker.stop.store(true, Ordering::Release);
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn reserve_recording(options: &RecordingOptions, destination: &Path) -> Result<PendingOutput> {
    ensure!(
        matches!(options.fps, 30 | 60 | 120),
        "Recording frame rate must be 30, 60 or 120 fps"
    );
    ensure!(
        !destination.exists(),
        "Output already exists at {}",
        destination.display()
    );
    PendingOutput::new(destination)
}

fn gpu_capture_source(target: &Target, options: &RecordingOptions) -> Option<String> {
    match target {
        Target::Display(display) => Some(display.name.clone()),
        Target::Area(display, area)
            if std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some()
                && display.scale == 1.0 =>
        {
            let monitors: Vec<HyprDisplay> = hypr_json("monitors").ok()?;
            gpu_region_source(display, *area, options, &monitors)
        }
        _ => None,
    }
}

fn gpu_region_source(
    display: &Display,
    area: Rect,
    options: &RecordingOptions,
    monitors: &[HyprDisplay],
) -> Option<String> {
    if display.scale != 1.0
        || !display.rect.contains(area)
        || area.width % 2 != 0
        || area.height % 2 != 0
        || recording_size(area.width, area.height, options.fit_1080p).is_err()
    {
        return None;
    }
    let mut candidates = monitors.iter().filter_map(|monitor| {
        let bounds = monitor.bounds()?;
        bounds.intersection(area).map(|_| (monitor, bounds))
    });
    let (active, bounds) = candidates.next()?;
    // GSR resolves a region by its center, in the compositor's logical units.
    // Keep exact odd-pixel, scaled and rotated crops on the software path.
    if candidates.next().is_some()
        || active.name != display.name
        || active.scale != display.scale
        || active.transform != 0
        || bounds != display.rect
        || monitors
            .iter()
            .any(|monitor| !monitor.disabled && monitor.mirror_of == display.name)
    {
        return None;
    }
    Some(format!(
        "{}x{}+{}+{}",
        area.width, area.height, area.x, area.y
    ))
}

fn gpu_command(source: &str, options: &RecordingOptions, path: &Path) -> Command {
    let mut command = Command::new("gpu-screen-recorder");
    command.args([
        "-w",
        source,
        "-c",
        "mp4",
        "-k",
        "h264",
        "-ac",
        "aac",
        "-fallback-cpu-encoding",
        "yes",
        "-f",
        &options.fps.to_string(),
        "-fm",
        "cfr",
        "-bm",
        "qp",
        "-q",
        gpu_quality(options.quality),
        "-s",
        if options.fit_1080p {
            "1920x1080"
        } else {
            "0x0"
        },
        "-cursor",
        if options.cursor { "yes" } else { "no" },
    ]);
    match (options.microphone, options.system_audio) {
        (true, true) => {
            command.args(["-a", "default_input|default_output"]);
        }
        (true, false) => {
            command.args(["-a", "default_input"]);
        }
        (false, true) => {
            command.args(["-a", "default_output"]);
        }
        (false, false) => {}
    }
    command
        .arg("-o")
        .arg(path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
    command
}

fn software_quality(quality: RecordingQuality) -> &'static str {
    match quality {
        RecordingQuality::Balanced => "23",
        RecordingQuality::LargerFile => "17",
        RecordingQuality::Native => "10",
        RecordingQuality::SmallerFile => "29",
    }
}

fn gpu_quality(quality: RecordingQuality) -> &'static str {
    match quality {
        RecordingQuality::Balanced => "high",
        RecordingQuality::LargerFile => "very_high",
        RecordingQuality::Native => "ultra",
        RecordingQuality::SmallerFile => "medium",
    }
}

fn append_audio_input(command: &mut Command, options: &RecordingOptions) -> Result<()> {
    if options.microphone {
        command.args(["-f", "pulse", "-i", "default"]);
    }
    if options.system_audio {
        let mut pactl = Command::new("pactl");
        pactl.arg("get-default-sink");
        let sink = String::from_utf8(bounded_output(pactl, 4096)?)?;
        ensure!(
            !sink.trim().is_empty(),
            "No default system audio sink is available"
        );
        command.args(["-f", "pulse", "-i", &format!("{}.monitor", sink.trim())]);
    }
    Ok(())
}

fn read_diagnostics(child: &mut Child) -> JoinHandle<Result<Vec<u8>>> {
    let mut diagnostics = child.stderr.take().expect("piped recorder diagnostics");
    thread::spawn(move || {
        let mut bytes = Vec::new();
        (&mut diagnostics)
            .take(256 * 1024)
            .read_to_end(&mut bytes)?;
        io::copy(&mut diagnostics, &mut io::sink())?;
        Ok(bytes)
    })
}

fn wait_for_exit(child: &mut Child) -> Result<ExitStatus> {
    let start = Instant::now();
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(status);
        }
        ensure!(
            start.elapsed() < Duration::from_secs(20),
            "Recording finalization timed out"
        );
        thread::sleep(Duration::from_millis(10));
    }
}

pub fn recording_size_hint(target: &Target) -> Option<(u32, u32)> {
    let (display, region) = match target {
        Target::Area(display, region) => (display, *region),
        Target::Display(display) => (display, display.rect),
        Target::Window(_) => return None,
    };
    if display.scale < 1.0 || display.scale.fract() != 0.0 {
        return None;
    }
    let scale = display.scale as u32;
    let width = region.width.checked_mul(scale)?;
    let height = region.height.checked_mul(scale)?;
    recording_size(width, height, false).ok()
}

fn recording_size(width: u32, height: u32, fit_1080p: bool) -> Result<(u32, u32)> {
    ensure!(
        width >= 2 && height >= 2,
        "Choose an area at least 2 pixels wide and high"
    );
    let scale = if fit_1080p {
        (1920.0 / f64::from(width))
            .min(1080.0 / f64::from(height))
            .min(1.0)
    } else {
        1.0
    };
    let width = ((f64::from(width) * scale) as u32 / 2 * 2).max(2);
    let height = ((f64::from(height) * scale) as u32 / 2 * 2).max(2);
    ensure!(
        width <= 4096 && height <= 4096,
        "Choose a capture area no larger than 4096 × 4096 pixels"
    );
    Ok((width, height))
}

fn fit_frame(frame: RgbImage, width: u32, height: u32) -> Result<RgbImage> {
    if frame.dimensions() == (width, height) {
        return Ok(frame);
    }
    ensure!(
        frame.width() > 0 && frame.height() > 0,
        "The recording target has no pixels"
    );
    let scale = (f64::from(width) / f64::from(frame.width()))
        .min(f64::from(height) / f64::from(frame.height()));
    let scaled_width = (f64::from(frame.width()) * scale).round().max(1.0) as u32;
    let scaled_height = (f64::from(frame.height()) * scale).round().max(1.0) as u32;
    let scaled = imageops::resize(
        &frame,
        scaled_width,
        scaled_height,
        imageops::FilterType::Triangle,
    );
    let mut canvas = RgbImage::from_pixel(width, height, Rgb([0, 0, 0]));
    imageops::overlay(
        &mut canvas,
        &scaled,
        i64::from((width - scaled_width) / 2),
        i64::from((height - scaled_height) / 2),
    );
    Ok(canvas)
}

fn inspect_video(path: &Path) -> Result<RecordingResult> {
    #[derive(Deserialize)]
    struct VideoInfo {
        streams: Vec<VideoStream>,
        format: VideoFormat,
    }
    #[derive(Deserialize)]
    struct VideoStream {
        width: u32,
        height: u32,
        codec_name: String,
    }
    #[derive(Deserialize)]
    struct VideoFormat {
        duration: String,
    }

    let mut command = Command::new("ffprobe");
    command
        .args([
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=width,height,codec_name:format=duration",
            "-of",
            "json",
        ])
        .arg(path);
    let metadata: VideoInfo = serde_json::from_slice(&bounded_output(command, 32 * 1024)?)?;
    let video = metadata
        .streams
        .first()
        .context("The recording contains no video stream")?;
    let duration: f64 = metadata.format.duration.parse()?;
    ensure!(
        video.codec_name == "h264"
            && video.width > 0
            && video.height > 0
            && duration.is_finite()
            && duration > 0.0,
        "The recording did not produce a playable H.264 stream"
    );
    Ok(RecordingResult {
        width: video.width,
        height: video.height,
        duration,
    })
}

pub fn recording_thumbnail(path: &Path) -> Result<image::RgbaImage> {
    let mut command = Command::new("ffmpeg");
    command
        .args(["-v", "error", "-nostdin", "-threads", "2", "-i"])
        .arg(path)
        .args([
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-filter_threads",
            "1",
            "-vf",
            "scale=w='min(512,iw)':h='min(288,ih)':force_original_aspect_ratio=decrease",
            "-f",
            "image2pipe",
            "-c:v",
            "png",
            "pipe:1",
        ]);
    let bytes = bounded_output(command, 1024 * 1024)?;
    Ok(image::load_from_memory_with_format(&bytes, image::ImageFormat::Png)?.into_rgba8())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn monitor() -> HyprDisplay {
        HyprDisplay {
            name: "DP-1".into(),
            x: -1920,
            y: -360,
            width: 1920,
            height: 1080,
            scale: 1.0,
            transform: 0,
            focused: true,
            disabled: false,
            mirror_of: String::new(),
        }
    }

    fn display() -> Display {
        let monitor = monitor();
        Display {
            rect: monitor.bounds().unwrap(),
            name: monitor.name,
            scale: monitor.scale,
        }
    }

    const AREA: Rect = Rect {
        x: -1720,
        y: -330,
        width: 400,
        height: 200,
    };

    #[test]
    fn gsr_region_is_one_global_geometry_argument() {
        let options = RecordingOptions {
            fps: 120,
            fit_1080p: true,
            cursor: false,
            microphone: true,
            system_audio: true,
            ..RecordingOptions::default()
        };
        let source = gpu_region_source(&display(), AREA, &options, &[monitor()]).unwrap();
        let command = gpu_command(&source, &options, Path::new("capture file.partial"));
        assert_eq!(command.get_program(), "gpu-screen-recorder");
        let args: Vec<_> = command.get_args().collect();
        assert_eq!(
            args,
            [
                "-w",
                "400x200+-1720+-330",
                "-c",
                "mp4",
                "-k",
                "h264",
                "-ac",
                "aac",
                "-fallback-cpu-encoding",
                "yes",
                "-f",
                "120",
                "-fm",
                "cfr",
                "-bm",
                "qp",
                "-q",
                "high",
                "-s",
                "1920x1080",
                "-cursor",
                "no",
                "-a",
                "default_input|default_output",
                "-o",
                "capture file.partial",
            ]
        );
        let native = RecordingOptions::default();
        let command = gpu_command(&source, &native, Path::new("native.partial"));
        let args: Vec<_> = command.get_args().collect();
        assert!(args.windows(2).any(|pair| pair == ["-s", "0x0"]));
        assert!(args.windows(2).any(|pair| pair == ["-cursor", "yes"]));
    }

    #[test]
    fn gsr_region_requires_one_unchanged_untransformed_output() {
        let display = display();
        let options = RecordingOptions::default();
        let too_wide = Rect {
            width: 2000,
            ..AREA
        };
        let odd = Rect { width: 399, ..AREA };
        assert!(gpu_region_source(&display, too_wide, &options, &[monitor()]).is_none());
        assert!(gpu_region_source(&display, odd, &options, &[monitor()]).is_none());
        assert!(
            gpu_region_source(
                &display,
                AREA,
                &options,
                &[HyprDisplay {
                    transform: 2,
                    ..monitor()
                }]
            )
            .is_none()
        );
        assert!(
            gpu_region_source(
                &display,
                AREA,
                &options,
                &[HyprDisplay {
                    scale: 1.25,
                    ..monitor()
                }]
            )
            .is_none()
        );
        assert!(
            gpu_region_source(
                &display,
                AREA,
                &options,
                &[HyprDisplay {
                    x: -1820,
                    ..monitor()
                }]
            )
            .is_none()
        );
        assert!(
            gpu_region_source(
                &display,
                AREA,
                &options,
                &[
                    monitor(),
                    HyprDisplay {
                        name: "HDMI-A-1".into(),
                        ..monitor()
                    }
                ]
            )
            .is_none()
        );
    }
}
