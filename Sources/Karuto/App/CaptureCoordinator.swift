import AppKit
import ImageIO

@MainActor
final class CaptureCoordinator {
    enum Phase { case idle, selecting, preparing, scrolling, finalizing }
    private(set) var phase: Phase = .idle { didSet { onStateChange?() } }
    var onStateChange: (() -> Void)?
    private let engine = CaptureEngine()
    private let selectionEngine = CaptureEngine()
    private let recording: RecordingController
    var isRecording: Bool { recording.isRecording }
    var isRecordingBusy: Bool { recording.isBusy }
    private let captureUI: CaptureUIController
    private var isChoosingRecordingOptions = false
    var ownsCaptureKeyboard: Bool { isChoosingRecordingOptions || captureUI.ownsCaptureKeyboard }
    private let previews = ResultPreviewController()
    private let clipboard: CaptureClipboard
    private var savePanel: NSSavePanel?
    private let controls = SessionControlsController()
    let settings: AppSettings
    let settingsUI: SettingsController
    private let store: CaptureStore
    private var task: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var operationID: UUID?
    private var directory: URL?
    private var stitcher: StitchingSession?
    private var previousArea: CaptureTarget?
    private var previousDisplayFrame: CGRect?
    private var catalog: CaptureCatalog?
    private var frozenDesktop: FrozenDesktop?
    private var elapsedTask: Task<Void, Never>?
    private var recentArtifact: CaptureArtifact?
    private let scrollDriver = ScrollCaptureDriver()
    private var scrollingAutomatically = false
    private var scrollingNeedsAdjustment = false
    private var reviewingPartialScroll = false
    private var scrollInterruption: String?
    private var scrollInputPoint: CGPoint?
    private let scrollContentGuide = ScrollContentGuide()
    private var scrollingStarted: Date?

    init(settings: AppSettings, store: CaptureStore, clipboard: CaptureClipboard = CaptureClipboard(),
         setupSupport: any SetupSupporting = SystemSetupSupport()) {
        self.settings = settings; self.store = store
        self.clipboard = clipboard
        captureUI = CaptureUIController(settings: settings)
        let settingsUI = SettingsController(settings: settings, setupSupport: setupSupport)
        self.settingsUI = settingsUI
        let capturableOwnWindowIDs: () -> Set<UInt32> = { [weak settingsUI] in
            settingsUI?.captureWindowIDs ?? []
        }
        recording = RecordingController(store: store, capturableOwnWindowIDs: capturableOwnWindowIDs)
        engine.capturableOwnWindowIDs = capturableOwnWindowIDs
        selectionEngine.capturableOwnWindowIDs = capturableOwnWindowIDs
        recording.onStateChange = { [weak self] in
            guard let self else { return }
            captureUI.allowsRecording = !recording.isBusy
            onStateChange?()
        }
        recording.onFinish = { [weak self] artifact in await self?.publish(artifact) }
        recording.onError = { [weak self] error in self?.showError(error) }
        captureUI.onScrollInputPoint = { [weak self] point in self?.scrollInputPoint = point }
        captureUI.previousArea = { [weak self] in
            guard let self, let previousArea, let previousDisplayFrame else { return nil }
            return (previousArea, previousDisplayFrame)
        }
        captureUI.onCapture = { [weak self] mode, region, target, marks, destination in
            self?.perform(mode, region: region, target: target, annotations: marks, destination: destination)
        }
        captureUI.samplePreview = { [weak self] target in
            guard let self else { throw CancellationError() }
            if let frozenDesktop { return try frozenDesktop.image(for: target) }
            // Preview sampling runs independently of the final capture.
            let sampler = CaptureEngine()
            sampler.capturableOwnWindowIDs = engine.capturableOwnWindowIDs
            return try await sampler.capture(target: target, options: ScreenshotOptions(includeShadow: false))
        }
        captureUI.onCancel = { [weak self] in self?.cancel() }
        captureUI.onSelectionSourceChange = { [weak self] in self?.refreshSelectionSource() }
        captureUI.onOpenPreferences = { [weak self] in self?.showSettings() }
        captureUI.onOpenKeymap = { [weak self] in self?.showKeymap() }
        controls.onStop = { [weak self] in
            guard let self else { return }
            stopScrolling(allowPartial: reviewingPartialScroll)
        }
        controls.onCancel = { [weak self] in self?.cancel() }
        controls.onReselect = { [weak self] in
            self?.cancel { [weak self] in self?.openToolbar(initialRegion: .scrolling) }
        }
        controls.onManual = { [weak self] in self?.useManualScrolling("Scroll down with the trackpad or mouse.") }
        previews.onSave = { [weak self] in self?.saveAs($0) }
        previews.onCopy = { [weak self] in self?.copy($0) }
        previews.onReveal = { NSWorkspace.shared.activateFileViewerSelecting([$0.url]) }
        previews.onOpen = { [weak self] in self?.openArtifact($0) }
        previews.onTrash = { [weak self] in self?.trash($0) }
        engine.onFailure = { [weak self] error in self?.streamFailed(error) }
    }

    func openToolbar(initialMode: CaptureMode = .snapshot, initialRegion: CaptureRegion? = nil,
                     preselectLastArea: Bool = false) {
        guard phase == .idle else { return }
        captureUI.ocrEnabled = false
        captureUI.loadPreferences(mode: recording.isBusy ? .snapshot : initialMode, region: initialRegion)
        beginSelection(preselectLastArea: preselectLastArea)
    }

    private func beginSelection(preselectLastArea: Bool) {
        guard phase == .idle else { return }
        let freeze = captureUI.usesFrozenSelection
        let id = UUID(); operationID = id; phase = .selecting
        let pending = selectionTask
        selectionTask = Task { [weak self] in
            await pending?.value
            guard let self, operationID == id, !Task.isCancelled else { return }
            do {
                let live = freeze ? nil : selectionEngine.selectionCatalog()
                let freezeForRecall = live.map { captureUI.usesFrozenSelection(in: $0, preselectLastArea: preselectLastArea) } ?? false
                var frozen = freeze || freezeForRecall ? try await selectionEngine.freezeDesktop() : nil
                guard operationID == id, !Task.isCancelled else { return }
                var shouldRecall = preselectLastArea
                var catalog = frozen?.catalog ?? live ?? selectionEngine.selectionCatalog()
                if freezeForRecall, !captureUI.usesFrozenSelection(in: catalog, preselectLastArea: preselectLastArea) {
                    // The display changed while freezing. Resume the normal live overlay.
                    frozen = nil
                    shouldRecall = false
                    catalog = selectionEngine.selectionCatalog()
                }
                guard !catalog.displays.isEmpty else { throw CaptureError.targetMissing }
                frozenDesktop = frozen
                self.catalog = catalog
                captureUI.present(catalog: catalog, frozenFrames: frozen?.frames ?? [:], preselectLastArea: shouldRecall)
                if ownsCaptureKeyboard { onStateChange?() }
            } catch { fail(error, id: id) }
        }
    }

    private func refreshSelectionSource() {
        guard phase == .selecting, let id = operationID else { return }
        let pending = selectionTask
        pending?.cancel()
        frozenDesktop = nil
        guard captureUI.usesFrozenSelection else {
            let live = selectionEngine.selectionCatalog()
            catalog = live
            captureUI.updateSelectionSource(catalog: live)
            return
        }
        selectionTask = Task { [weak self] in
            await pending?.value
            guard let self, operationID == id, !Task.isCancelled else { return }
            do {
                let frozen = try await selectionEngine.freezeDesktop()
                guard operationID == id, !Task.isCancelled else { return }
                frozenDesktop = frozen
                catalog = frozen.catalog
                captureUI.updateSelectionSource(catalog: frozen.catalog, frozenFrames: frozen.frames)
            } catch {
                if !Task.isCancelled { fail(error, id: id) }
            }
        }
    }

    func showSettings() {
        if phase == .selecting {
            // Selection windows sit above normal windows. Remove them before
            // showing preferences so the settings window can receive input.
            cancel { [weak self] in self?.settingsUI.show() }
        } else {
            settingsUI.show()
        }
    }

    func showKeymap() {
        if phase == .selecting {
            cancel { [weak self] in self?.settingsUI.showKeymap() }
        } else {
            settingsUI.showKeymap()
        }
    }

    func configureKeymap(_ keymap: KeymapController) {
        captureUI.keymap = keymap
        settingsUI.keymap = keymap
        scrollDriver.manualKeymap = keymap.configuration
    }

    var isCaptureMenuTracking: Bool { captureUI.isMenuTracking }
    func handleFocusedCaptureKeyEvent(_ event: NSEvent) -> Bool { captureUI.handleFocusedCaptureKeyEvent(event) }
    func refreshKeymap() {
        captureUI.refreshKeymap()
        settingsUI.refreshKeymap()
        scrollDriver.manualKeymap = captureUI.keymap?.configuration ?? settings.keymap
        if phase == .scrolling, !scrollingAutomatically, !scrollingNeedsAdjustment,
           !reviewingPartialScroll, scrollInterruption == nil {
            controls.update(title: manualScrollTitle)
        }
    }

    func capturePrevious() {
        if phase == .selecting { captureUI.handleShortcut(.selectLastArea); return }
        guard phase == .idle else { return }
        captureUI.ocrEnabled = false
        guard let previousArea, case let .area(displayID, _) = previousArea else { openToolbar(); return }
        let id = UUID(); operationID = id; phase = .preparing
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let current = try await engine.catalog()
                guard operationID == id else { return }
                guard current.displays.first(where: { $0.id == displayID })?.frame == previousDisplayFrame else {
                    reset(); openToolbar(); return
                }
                catalog = current; perform(.snapshot, region: .area, target: previousArea)
            } catch { fail(error, id: id) }
        }
    }

    private func startFileSession() throws -> URL {
        let session = try store.newSession()
        directory = session
        return session
    }

    private func perform(_ mode: CaptureMode, region: CaptureRegion, target: CaptureTarget,
                         annotations: [AreaAnnotation] = [], destination: SnapshotDestination = .capturePreferences) {
        guard (phase == .selecting || phase == .preparing), mode.supports(region) else { return }
        let delaySeconds = settings.capturePreferences(for: mode).delaySeconds
        // Keep the same immutable pixels that were shown during selection.
        // Recording, scrolling and delayed captures always use live content.
        let frozen = mode == .snapshot && region != .scrolling && delaySeconds == 0 ? frozenDesktop : nil
        if phase == .selecting { selectionTask?.cancel() }
        frozenDesktop = nil
        if mode == .snapshot, case let .area(displayID, _) = target {
            previousArea = target; previousDisplayFrame = catalog?.displays.first(where: { $0.id == displayID })?.frame
        }
        if mode == .screenRecording {
            let id = operationID
            // The options modal owns its confirm/cancel chords after the overlay dismisses.
            isChoosingRecordingOptions = true
            onStateChange?()
            let options = settingsUI.chooseRecordingOptions(delaySeconds: delaySeconds)
            isChoosingRecordingOptions = false
            guard operationID == id else { onStateChange?(); return }
            if let options {
                recording.start(target: target, options: options, delaySeconds: delaySeconds)
            }
            reset()
            return
        }
        controls.topInset = recording.isBusy ? 110 : 18
        let id = UUID(); operationID = id; phase = .preparing
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if delaySeconds > 0 {
                    for remaining in (1...delaySeconds).reversed() {
                        guard operationID == id else { return }
                        controls.show(title: "Snapshot starts soon", message: "\(remaining)", stopTitle: "")
                        try await Task.sleep(for: .seconds(1))
                    }
                    controls.dismiss()
                }
                try Task.checkCancellation()
                guard operationID == id else { return }
                if region == .scrolling {
                    let session = try startFileSession()
                    scrollDriver.prepare(target: target, catalog: catalog, inputPoint: scrollInputPoint)
                    let contentHint = await scrollDriver.contentHint()
                    try Task.checkCancellation()
                    guard operationID == id else { return }
                    scrollingAutomatically = settings.automaticScrolling
                    let sessionStitcher = try StitchingSession(directory: session, detectScrollContent: true,
                                                               contentHint: contentHint, waitForBaseline: scrollingAutomatically)
                    stitcher = sessionStitcher; scrollingStarted = Date()
                    controls.show(title: "Preparing scrolling capture", message: "Starting local capture…", stopTitle: "Cancel")
                    try await engine.startFrames(target: target, automaticScrolling: scrollingAutomatically) { [weak self] frame in
                        do {
                            let progress = try sessionStitcher.append(frame)
                            DispatchQueue.main.async { [weak self] in
                                guard let self, self.operationID == id, self.phase == .scrolling || self.phase == .preparing else { return }
                                if progress.disposition == 2 && progress.contentRect == nil {
                                    self.requireScrollAdjustment()
                                    return
                                }
                                guard !self.scrollingNeedsAdjustment else { return }
                                self.scrollDriver.observe(progress)
                                if let region = progress.contentRect {
                                    self.scrollContentGuide.show(region: region, sourceSize: progress.sourceSize, target: target, catalog: self.catalog)
                                }
                                if self.phase == .scrolling { self.controls.update(message: progress.message) }
                            }
                        } catch {
                            Task { @MainActor [weak self] in self?.appshotFrameFailed(error, id: id) }
                        }
                    }
                    try Task.checkCancellation()
                    guard operationID == id else { await engine.stopFrames(); return }
                    phase = .scrolling
                    guard !scrollingNeedsAdjustment else { await engine.stopFrames(); return }
                    if scrollingAutomatically {
                        controls.show(title: "Automatic scrolling", message: "Keep the target visible. Capturing downward…",
                                      stopTitle: "Finish", allowsManual: true)
                        scrollDriver.startAutomatic(drainFrames: engine.waitForPendingFrames,
                                                    beginMotion: { try sessionStitcher.beginMotion(force: $0) },
                                                    onFinish: { [weak self] in self?.stopScrolling() },
                                                    onManualFallback: { [weak self] reason in self?.useManualScrolling(reason) })
                    } else {
                        scrollDriver.startManual()
                        controls.show(title: manualScrollTitle, message: "Scroll down with the trackpad or mouse.", stopTitle: "Finish")
                    }
                    startClock(id: id)
                } else {
                    let image: CGImage
                    do {
                        defer {
                            if operationID == id {
                                let hadCaptureKeyboard = ownsCaptureKeyboard
                                captureUI.finishHoverCapture()
                                if hadCaptureKeyboard { onStateChange?() }
                            }
                        }
                        if let frozen {
                            image = try frozen.image(for: target)
                        } else {
                            image = try await engine.capture(target: target, options: ScreenshotOptions(includeShadow: settings.includeShadow))
                        }
                    }
                    let output: CGImage
                    if case .area(_, let rect) = target, !annotations.isEmpty {
                        output = try await Task.detached(priority: .userInitiated) {
                            try AreaAnnotation.composite(annotations, over: image, size: rect.size)
                        }.value
                    } else { output = image }
                    try Task.checkCancellation()
                    guard operationID == id else { return }
                    try await finishSnapshot(output, destination: destination)
                }
            } catch is CancellationError {
                if operationID == id { discardAndReset() }
            } catch {
                fail(error, id: id)
            }
        }
    }

    private func requireScrollAdjustment() {
        guard !scrollingNeedsAdjustment else { return }
        scrollingNeedsAdjustment = true
        scrollDriver.stop()
        scrollContentGuide.dismiss()
        elapsedTask?.cancel()
        controls.show(title: "Adjust scrolling area", message: "Could not verify one moving pane. Adjust the area and try again.", stopTitle: "", allowsReselect: true)
        Task { await engine.stopFrames() }
    }

    private func useManualScrolling(_ message: String) {
        guard phase == .scrolling, !scrollingNeedsAdjustment else { return }
        scrollDriver.startManual()
        do {
            _ = try stitcher?.beginMotion(force: true)
        } catch {
            if let operationID { appshotFrameFailed(error, id: operationID) }
            return
        }
        scrollingAutomatically = false
        controls.show(title: manualScrollTitle, message: message, stopTitle: "Finish")
    }

    private var manualScrollTitle: String {
        guard scrollDriver.handlesManualShortcuts else { return "Manual scrolling" }
        let labels = [(ShortcutAction.scrollUp, "Up"), (.scrollDown, "Down")]
        let hints = labels.compactMap { action, label in
            scrollDriver.manualKeymap.binding(for: action).map { "\(label) \($0.displayString)" }
        }
        return (["Manual scrolling"] + hints).joined(separator: " · ")
    }

    private func startClock(id: UUID) {
        let began = Date()
        elapsedTask?.cancel()
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.operationID == id else { return }
                let seconds = Int(Date().timeIntervalSince(began))
                if self.phase == .scrolling, seconds >= 120 {
                    self.scrollInterruption = "The capture reached its time limit."
                    self.stopScrolling()
                    return
                }
            }
        }
    }

    func stop() {
        guard !isChoosingRecordingOptions else { return }
        if phase == .scrolling { stopScrolling() }
        else if recording.isBusy { recording.stop() }
        else if phase == .preparing || phase == .selecting { cancel() }
    }

    func finishForTermination(_ completion: @escaping (Bool) -> Void) {
        let finishRecording = { [weak self] in
            guard let self else { completion(true); return }
            recording.stop { completion(true) }
        }
        if phase == .scrolling {
            stopScrolling { [weak self] in
                if self?.phase == .scrolling { completion(false) }
                else { finishRecording() }
            }
        } else {
            cancel(after: finishRecording)
        }
    }

    private func stopScrolling(allowPartial: Bool = false, after completion: (() -> Void)? = nil) {
        guard phase == .scrolling else { completion?(); return }
        scrollDriver.stop()
        scrollContentGuide.dismiss()
        let id = operationID
        elapsedTask?.cancel(); phase = .finalizing
        controls.show(title: "Finishing capture", message: "Saving your local file…", stopTitle: "", allowsCancel: false)
        task = Task { [weak self] in
            guard let self else { return }
            defer { completion?() }
            do {
                await engine.stopFrames()
                guard let stitcher, let directory else { discardAndReset(); return }
                let reason = scrollInterruption ?? stitcher.partialReason
                if let reason, !allowPartial {
                    reviewingPartialScroll = true
                    phase = .scrolling
                    controls.show(title: "Partial scrolling capture", message: reason,
                                  stopTitle: "Save Partial", allowsReselect: true)
                    return
                }
                let partial = directory.appendingPathComponent("Scrolling.partial.png")
                let output = try await Task.detached(priority: .userInitiated) {
                    try stitcher.finish(to: partial, allowPartial: allowPartial)
                }.value
                guard operationID == id else { return }
                let url = directory.appendingPathComponent(reason == nil ? "Scrolling.png" : "Scrolling-Partial.png")
                try FileManager.default.moveItem(at: partial, to: url)
                await complete(CaptureArtifact(id: UUID(), url: url, kind: .image,
                                               width: output.width, height: output.height, isPartial: reason != nil),
                               autoSave: settings.autoSaveScrollingScreenshots)
            } catch { if let id { fail(error, id: id) } }
        }
    }

    func cancel(after completion: (() -> Void)? = nil) {
        if phase == .idle { completion?(); return }
        guard phase != .finalizing else { return }
        scrollDriver.stop()
        scrollContentGuide.dismiss()
        let pending = task
        pending?.cancel(); selectionTask?.cancel(); elapsedTask?.cancel()
        operationID = nil; frozenDesktop = nil; captureUI.dismiss(); controls.dismiss()
        phase = .finalizing
        Task { [weak self] in
            await pending?.value
            guard let self else { completion?(); return }
            await engine.stopFrames()
            stitcher?.cancel(); discardAndReset(); completion?()
        }
    }

    private func appshotFrameFailed(_ error: Error, id: UUID) {
        guard operationID == id, phase == .scrolling else { return }
        // Freeze at the last accepted strip. The user can still finish and save valid content.
        scrollDriver.stop()
        scrollContentGuide.dismiss()
        elapsedTask?.cancel()
        scrollInterruption = error.localizedDescription
        controls.show(title: "Scrolling paused",
                      message: "\(error.localizedDescription) Choose Finish to review the partial capture.",
                      stopTitle: "Finish")
        Task { await engine.stopFrames() }
    }

    private func streamFailed(_ error: Error) {
        guard let id = operationID, phase != .idle, phase != .selecting else { return }
        if phase == .scrolling {
            appshotFrameFailed(error, id: id)
            return
        }
        fail(error, id: id)
    }

    private func fail(_ error: Error, id: UUID) {
        guard operationID == id else { return }
        scrollDriver.stop()
        scrollContentGuide.dismiss()
        task?.cancel(); selectionTask?.cancel(); elapsedTask?.cancel()
        let oldDirectory = directory; let oldStitcher = stitcher
        frozenDesktop = nil; controls.dismiss(); captureUI.dismiss(); operationID = nil; phase = .finalizing
        Task { [weak self] in
            guard let self else { return }
            await engine.stopFrames()
            oldStitcher?.cancel()
            if let oldDirectory { store.removeSession(oldDirectory) }
            reset(); showError(error)
        }
    }

    func finishSnapshot(_ image: CGImage, destination: SnapshotDestination) async throws {
        let id = operationID
        if destination == .clipboard {
            try await clipboard.copy(image)
            if operationID == id { reset() }
            return
        }

        let session = try startFileSession()
        let url = try await Task.detached(priority: .userInitiated) { [store] in
            try store.writePNG(image, in: session)
        }.value
        guard operationID == id else { store.removeSession(session); return }
        let artifact = CaptureArtifact(id: UUID(), url: url, kind: .image, width: image.width, height: image.height)
        await complete(artifact, saveOnly: destination == .saveFolder)
    }

    private func complete(_ artifact: CaptureArtifact, saveOnly: Bool = false, autoSave: Bool? = nil) async {
        phase = .finalizing
        await publish(artifact, saveOnly: saveOnly, autoSave: autoSave, onPublished: reset)
    }

    private func publish(_ artifact: CaptureArtifact, saveOnly: Bool = false, autoSave: Bool? = nil,
                         onPublished: () -> Void = {}) async {
        var result = artifact
        var saveError: Error?
        var clipboardError: Error?
        let captureStore = store
        if saveOnly || (autoSave ?? settings.automaticallySaves(artifact.kind)) {
            let folder = settings.saveFolder
            do { result = try await Task.detached(priority: .userInitiated) { try captureStore.save(artifact, folder: folder) }.value }
            catch { saveError = error }
        }
        if !saveOnly && settings.autoCopyScreenshots && result.kind == .image {
            do { try await clipboard.copy(result) }
            catch is CancellationError { } // A newer explicit copy request takes precedence.
            catch { clipboardError = error }
        }
        recentArtifact = result
        previews.show(result, autoDismissAfter: settings.previewDismissInterval)
        onPublished()
        if let saveError { showError(saveError, title: "Couldn’t save to the selected folder. A temporary copy is available.") }
        if let clipboardError { showError(clipboardError, title: "Capture saved; clipboard copy failed") }
    }

    private func reset() {
        scrollDriver.stop(); scrollingAutomatically = false; scrollingNeedsAdjustment = false
        reviewingPartialScroll = false; scrollInterruption = nil
        scrollContentGuide.dismiss(); scrollInputPoint = nil
        controls.dismiss(); elapsedTask?.cancel(); elapsedTask = nil
        stitcher = nil; directory = nil; operationID = nil; scrollingStarted = nil; frozenDesktop = nil; task = nil; phase = .idle
    }
    private func discardAndReset() {
        if let directory { store.removeSession(directory) }
        reset()
    }
    func restoreRecent() {
        if let recentArtifact, FileManager.default.fileExists(atPath: recentArtifact.url.path) {
            previews.show(recentArtifact, autoDismissAfter: settings.previewDismissInterval)
        }
    }

    private func saveAs(_ artifact: CaptureArtifact) {
        guard savePanel == nil else { savePanel?.makeKeyAndOrderFront(nil); return }
        // Let the preview dismissal commit before creating the system file dialog.
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.savePanel == nil else { return }
            let panel = NSSavePanel()
            self.savePanel = panel
            panel.nameFieldStringValue = artifact.url.lastPathComponent
            panel.allowedContentTypes = artifact.kind == .video ? [.mpeg4Movie] : [.png]
            NSApp.activate(ignoringOtherApps: true)
            panel.begin { [weak self, weak panel] response in
                guard let self else { return }
                let destination = panel?.url
                self.savePanel = nil
                guard response == .OK, let destination else { return }
                let captureStore = self.store
                Task { @MainActor [weak self] in
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try captureStore.copyAtomically(from: artifact.url, to: destination)
                        }.value
                        var saved = artifact; saved.url = destination; saved.isSaved = true
                        // Saving an older preview must not replace a newer capture.
                        if self?.recentArtifact?.id == artifact.id { self?.recentArtifact = saved }
                    } catch { self?.showError(error, title: "Couldn't save capture") }
                }
            }
        }
    }

    private func copy(_ artifact: CaptureArtifact) {
        Task { [weak self] in
            guard let self else { return }
            do { try await clipboard.copy(artifact) }
            catch is CancellationError { }
            catch { showError(error, title: "Couldn't copy screenshot") }
        }
    }

    private func openArtifact(_ artifact: CaptureArtifact) {
        if !NSWorkspace.shared.open(artifact.url) {
            showError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSLocalizedDescriptionKey: "The capture couldn't be opened in its default application."]),
                      title: "Couldn't open capture")
        }
    }

    private func trash(_ artifact: CaptureArtifact) {
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.trashItem(at: artifact.url, resultingItemURL: nil)
                }.value
                if self?.recentArtifact?.id == artifact.id { self?.recentArtifact = nil }
            } catch { self?.showError(error, title: "Couldn't move capture to Trash") }
        }
    }
    func showError(_ error: Error, title: String = "Capture couldn't finish") {
        let alert = NSAlert(); alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true); alert.runModal()
    }
}
