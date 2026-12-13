import AppKit

/// Owns the recording lifecycle independently of screenshot selection and capture.
@MainActor
final class RecordingController {
    private enum Phase { case idle, preparing, recording, finalizing }
    private var phase: Phase = .idle { didSet { onStateChange?() } }
    var isBusy: Bool { phase != .idle }
    var isRecording: Bool { phase == .recording }
    var onStateChange: (() -> Void)?
    var onFinish: ((CaptureArtifact) async -> Void)?
    var onError: ((Error) -> Void)?

    private let engine = CaptureEngine()
    private let store: CaptureStore
    private let controls = SessionControlsController()
    private let outline = CaptureOutline(color: .systemRed, width: 2.5)
    private var task: Task<Void, Never>?
    private var updates: Task<Void, Never>?
    private var recordingUpdate: Task<Void, Never>?
    private var directory: URL?

    init(store: CaptureStore, capturableOwnWindowIDs: @escaping () -> Set<UInt32>) {
        self.store = store
        engine.capturableOwnWindowIDs = capturableOwnWindowIDs
        engine.onFailure = { [weak self] error in
            guard let self, isRecording else { return }
            endRecording(failure: error)
        }
        controls.onStop = { [weak self] in self?.stop() }
        controls.onCancel = { [weak self] in self?.stop() }
        controls.onRecordingToggle = { [weak self] toggle, enabled in self?.setToggle(toggle, enabled: enabled) }
    }

    func start(target: CaptureTarget, options: RecordingOptions, delaySeconds: Int) {
        guard !isBusy else { return }
        phase = .preparing
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if delaySeconds > 0 {
                    controls.show(title: "Recording starts soon", message: "\(delaySeconds)", stopTitle: "")
                    for remaining in (1...delaySeconds).reversed() {
                        controls.update(message: "\(remaining)")
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                try Task.checkCancellation()
                let directory = try store.newSession()
                self.directory = directory
                controls.show(title: "Preparing recording", message: "Starting local capture…", stopTitle: "")
                try await engine.startRecording(target: target, options: options, to: directory.appendingPathComponent("Recording.mp4"))
                phase = .recording
                controls.show(title: "Recording", message: "00:00", stopTitle: "Stop", allowsCancel: false, recordingOptions: options)
                follow(target)
            } catch {
                await discardRecording()
                if !(error is CancellationError) { onError?(error) }
            }
        }
    }

    func stop(after completion: (() -> Void)? = nil) {
        if phase == .preparing { task?.cancel() }
        if isRecording { endRecording() }
        if let completion {
            let pending = task
            Task {
                await pending?.value
                completion()
            }
        }
    }

    private func endRecording(failure: Error? = nil) {
        recordingUpdate?.cancel()
        recordingUpdate = nil
        updates?.cancel()
        updates = nil
        outline.dismiss()
        phase = .finalizing
        controls.show(title: "Finishing recording", message: "Saving your local file…", stopTitle: "", allowsCancel: false)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if let failure { throw failure }
                let result = try await engine.stopRecording()
                let artifact = CaptureArtifact(id: UUID(), url: result.url, kind: .video,
                                               width: result.width, height: result.height, duration: result.duration)
                await onFinish?(artifact)
                reset()
            } catch {
                await discardRecording()
                onError?(error)
            }
        }
    }

    private func setToggle(_ toggle: RecordingToggle, enabled: Bool) {
        guard isRecording, recordingUpdate == nil else { return }
        controls.setRecordingUpdating(true)
        recordingUpdate = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    recordingUpdate = nil
                    controls.setRecordingUpdating(false)
                }
            }
            do {
                try await engine.setRecordingToggle(toggle, enabled: enabled)
                try Task.checkCancellation()
                controls.setRecordingEnabled(enabled, for: toggle)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { onError?(error) }
            }
        }
    }

    private func follow(_ target: CaptureTarget) {
        if let rect = engine.visibleFrame(for: target) { outline.show(rect) }
        let interval: Duration = if case .window = target { .milliseconds(50) } else { .seconds(1) }
        let clock = ContinuousClock()
        let began = clock.now
        updates = Task { [weak self] in
            var elapsed: Int64 = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, isRecording else { return }
                if let rect = engine.visibleFrame(for: target) { outline.show(rect) }
                else { outline.dismiss() }
                let seconds = began.duration(to: clock.now).components.seconds
                if seconds != elapsed {
                    controls.update(message: String(format: "%02lld:%02lld", seconds / 60, seconds % 60))
                    elapsed = seconds
                }
            }
        }
    }

    private func discardRecording() async {
        await engine.waitForCleanup()
        if let directory { store.removeSession(directory) }
        reset()
    }

    private func reset() {
        controls.dismiss()
        directory = nil
        task = nil
        phase = .idle
    }
}
