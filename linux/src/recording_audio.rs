use super::{PendingOutput, RecordingOptions, bounded_output, read_diagnostics, wait_for_exit};
use anyhow::{Context, Result, ensure};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, TryRecvError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const PERIOD: Duration = Duration::from_millis(10);
const BLOCK_BYTES: usize = 480 * 2 * 2; // 10 ms of stereo, 48 kHz, signed 16-bit PCM.
type Block = [u8; BLOCK_BYTES];

pub struct RecordingControls {
    pub cursor: AtomicBool,
    pub microphone: AtomicBool,
    pub system_audio: AtomicBool,
    microphone_source: Option<String>,
    monitor_source: Option<String>,
}

impl RecordingControls {
    pub(super) fn new(options: &RecordingOptions) -> Result<Self> {
        let (microphone_source, monitor_source) = if Command::new("parec")
            .arg("--version")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|status| status.success())
        {
            let monitor = pulse_default("get-default-sink").map(|name| format!("{name}.monitor"));
            let microphone =
                pulse_default("get-default-source").filter(|name| Some(name) != monitor.as_ref());
            (microphone, monitor)
        } else {
            (None, None)
        };
        ensure!(
            !options.microphone || microphone_source.is_some(),
            "No default microphone is available"
        );
        ensure!(
            !options.system_audio || monitor_source.is_some(),
            "No default system audio source is available"
        );
        Ok(Self {
            cursor: AtomicBool::new(options.cursor),
            microphone: AtomicBool::new(options.microphone),
            system_audio: AtomicBool::new(options.system_audio),
            microphone_source,
            monitor_source,
        })
    }

    pub fn has_microphone(&self) -> bool {
        self.microphone_source.is_some()
    }

    pub fn has_system_audio(&self) -> bool {
        self.monitor_source.is_some()
    }
}

fn pulse_default(verb: &str) -> Option<String> {
    let mut command = Command::new("pactl");
    command.arg(verb);
    let value = String::from_utf8(bounded_output(command, 4096).ok()?).ok()?;
    let value = value.trim();
    (!value.is_empty()).then(|| value.to_owned())
}

pub(super) struct LiveAudio {
    stop: Arc<AtomicBool>,
    worker: Option<JoinHandle<Result<Option<AudioTrack>>>>,
}

impl LiveAudio {
    pub(super) fn start(controls: Arc<RecordingControls>, destination: PathBuf) -> Option<Self> {
        if !controls.has_microphone() && !controls.has_system_audio() {
            return None;
        }
        let start = Instant::now();
        let stop = Arc::new(AtomicBool::new(false));
        let signal = stop.clone();
        let worker = thread::spawn(move || {
            let mut microphone = None;
            let mut monitor = None;
            let mut encoder = None;
            let mut next = start;
            while !signal.load(Ordering::Acquire) {
                thread::sleep(next.saturating_duration_since(Instant::now()));
                if signal.load(Ordering::Acquire) {
                    break;
                }
                let mic = sample(
                    &mut microphone,
                    &controls.microphone,
                    &controls.microphone_source,
                );
                let system = sample(
                    &mut monitor,
                    &controls.system_audio,
                    &controls.monitor_source,
                );
                if encoder.is_none() && (microphone.is_some() || monitor.is_some()) {
                    encoder = Some(AudioEncoder::start(
                        &destination,
                        next.duration_since(start),
                    )?);
                }
                if let Some(encoder) = &mut encoder {
                    let block = match (mic, system) {
                        (Some(mic), Some(system)) => mix(mic, system),
                        (Some(block), None) | (None, Some(block)) => block,
                        (None, None) => [0; BLOCK_BYTES],
                    };
                    encoder.input.as_mut().unwrap().write_all(&block)?;
                }
                next += PERIOD;
            }
            drop(microphone);
            drop(monitor);
            encoder.map(AudioEncoder::finish).transpose()
        });
        Some(Self {
            stop,
            worker: Some(worker),
        })
    }

    pub(super) fn stop(&self) {
        self.stop.store(true, Ordering::Release);
    }

    pub(super) fn finish(mut self) -> Result<Option<AudioTrack>> {
        self.stop();
        self.worker
            .take()
            .unwrap()
            .join()
            .map_err(|_| anyhow::anyhow!("Recording audio worker failed"))?
    }
}

impl Drop for LiveAudio {
    fn drop(&mut self) {
        self.stop();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

fn sample(
    source: &mut Option<PulseSource>,
    enabled: &AtomicBool,
    device: &Option<String>,
) -> Option<Block> {
    if !enabled.load(Ordering::Acquire) {
        *source = None;
        return None;
    }
    if source.is_none() {
        let device = device.as_deref()?;
        match PulseSource::open(device) {
            Ok(pulse) => *source = Some(pulse),
            Err(error) => {
                eprintln!("karuto: Could not open audio source {device}: {error}");
                enabled.store(false, Ordering::Release);
                return None;
            }
        }
    }
    match source.as_ref()?.blocks.try_recv() {
        Ok(block) => enabled.load(Ordering::Acquire).then_some(block),
        Err(TryRecvError::Empty) => None,
        Err(TryRecvError::Disconnected) => {
            eprintln!("karuto: Recording audio source disconnected");
            *source = None;
            enabled.store(false, Ordering::Release);
            None
        }
    }
}

struct PulseSource {
    child: Child,
    blocks: Receiver<Block>,
}

impl PulseSource {
    fn open(device: &str) -> Result<Self> {
        let mut child = Command::new("parec")
            .args([
                "--raw",
                "--format=s16le",
                "--rate=48000",
                "--channels=2",
                "--latency-msec=30",
                "--process-time-msec=10",
                "--client-name=Karuto",
                "--device",
                device,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()?;
        let mut output = child.stdout.take().expect("piped PCM output");
        let (send, blocks) = mpsc::sync_channel(4);
        thread::spawn(move || {
            let mut block = [0; BLOCK_BYTES];
            while output.read_exact(&mut block).is_ok() {
                if let Err(mpsc::TrySendError::Disconnected(_)) = send.try_send(block) {
                    break;
                }
            }
        });
        Ok(Self { child, blocks })
    }
}

impl Drop for PulseSource {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn mix(mut first: Block, second: Block) -> Block {
    for (a, b) in first.chunks_exact_mut(2).zip(second.chunks_exact(2)) {
        let value =
            i16::from_le_bytes([a[0], a[1]]).saturating_add(i16::from_le_bytes([b[0], b[1]]));
        a.copy_from_slice(&value.to_le_bytes());
    }
    first
}

struct AudioEncoder {
    child: Child,
    input: Option<ChildStdin>,
    diagnostics: Option<JoinHandle<Result<Vec<u8>>>>,
    track: Option<AudioTrack>,
}

impl AudioEncoder {
    fn start(destination: &Path, offset: Duration) -> Result<Self> {
        let temporary = PendingOutput::new(destination)?;
        let mut child = Command::new("ffmpeg")
            .args([
                "-hide_banner",
                "-loglevel",
                "error",
                "-nostdin",
                "-y",
                "-f",
                "s16le",
                "-ar",
                "48000",
                "-ac",
                "2",
                "-i",
                "pipe:0",
                "-c:a",
                "aac",
                "-f",
                "mp4",
            ])
            .arg(temporary.path())
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .context("Could not start the recording audio encoder")?;
        Ok(Self {
            input: child.stdin.take(),
            diagnostics: Some(read_diagnostics(&mut child)),
            child,
            track: Some(AudioTrack { temporary, offset }),
        })
    }

    fn finish(mut self) -> Result<AudioTrack> {
        drop(self.input.take());
        let status = wait_for_exit(&mut self.child)?;
        let diagnostics = self
            .diagnostics
            .take()
            .and_then(|reader| reader.join().ok().and_then(Result::ok))
            .unwrap_or_default();
        ensure!(
            status.success(),
            "Recording audio encoder failed: {}",
            String::from_utf8_lossy(&diagnostics).trim()
        );
        Ok(self.track.take().unwrap())
    }
}

impl Drop for AudioEncoder {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub(super) struct AudioTrack {
    temporary: PendingOutput,
    offset: Duration,
}

impl AudioTrack {
    pub(super) fn mux(
        self,
        video: &PendingOutput,
        destination: &Path,
        duration: f64,
    ) -> Result<PendingOutput> {
        let output = PendingOutput::new(destination)?;
        let status = Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i"])
            .arg(video.path())
            .args(["-itsoffset", &self.offset.as_secs_f64().to_string(), "-i"])
            .arg(self.temporary.path())
            .args([
                "-map",
                "0:v:0",
                "-map",
                "1:a:0",
                "-c",
                "copy",
                "-t",
                &duration.to_string(),
                "-movflags",
                "+faststart",
                "-f",
                "mp4",
            ])
            .arg(output.path())
            .status()
            .context("Could not combine the recording audio and video")?;
        ensure!(
            status.success(),
            "Could not combine the recording audio and video ({status})"
        );
        Ok(output)
    }
}
