import AppKit
import CoreGraphics

@MainActor
final class CaptureUIController: NSObject {
    var onCapture: ((CaptureMode, CaptureRegion, CaptureTarget, [AreaAnnotation], SnapshotDestination) -> Void)?
    let editor: AreaAnnotationEditor
    var previousArea: (() -> (CaptureTarget, CGRect)?)? { didSet { updateToolbar() } }
    private var stageAreaForEditing = false
    private var captureOnRelease: Bool { instantCapture && !stageAreaForEditing && !capturesText }
    private var canChooseSnapshotDestination: Bool {
        mode == .snapshot && !instantCapture && region != .scrolling && !capturesText && target != nil
    }
    var onScrollInputPoint: ((CGPoint?) -> Void)?
    private(set) var selectedScrollPoint: CGPoint?
    // A query seam keeps stale-result behavior testable without sending AX messages.
    var scrollRegionQuery: (@Sendable (ScrollRegionRequest) async -> CGRect?)?
    private let scrollRegionResolver = ScrollRegionResolver()
    private var scrollSuggestionTask: Task<Void, Never>?
    private var pendingScrollRequest: ScrollRegionRequest?
    private var scrollSuggestionGeneration: UInt64 = 0
    private var scrollHoverPoint = CGPoint.zero
    private var scrollHoverWindowID: UInt32?
    private var hoverAreaLabel = ""
    var onCancel: (() -> Void)?
    var onSelectionSourceChange: (() -> Void)?
    var allowsRecording = true {
        didSet { shortcutButtons[.recordingMode]?.isEnabled = allowsRecording }
    }
    var onOpenKeymap: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var keymap: KeymapController? { didSet { refreshKeymap() } }
    private var shortcutConfiguration: KeymapConfiguration { keymap?.configuration ?? KeymapConfiguration() }
    var instantCapture: Bool {
        get { preferences.instantCapture }
        set {
            preferences.instantCapture = newValue
            stageAreaForEditing = false
            refreshKeymap()
        }
    }
    var freezeDisplay: Bool { preferences.freezeDisplay }
    var delaySeconds: Int { preferences.delaySeconds }
    var usesFrozenSelection: Bool { usesFrozenSelection(for: region) }

    func usesFrozenSelection(in catalog: CaptureCatalog, preselectLastArea: Bool) -> Bool {
        let openingRegion: CaptureRegion = recalledArea(in: catalog, when: preselectLastArea) == nil ? region : .area
        return usesFrozenSelection(for: openingRegion)
    }

    private func usesFrozenSelection(for region: CaptureRegion) -> Bool {
        mode == .snapshot && region != .scrolling && delaySeconds == 0 && freezeDisplay
    }

    private func recalledArea(in catalog: CaptureCatalog, when requested: Bool) -> CaptureTarget? {
        guard requested, mode == .snapshot else { return nil }
        return settings?.lastSelectedArea?.target(in: catalog)
    }
    var samplePreview: ((CaptureTarget) async throws -> CGImage)? {
        didSet { editor.sampleImage = samplePreview }
    }
    var copyRecognizedText: (String) throws -> Bool = { try TextCaptureService.copy($0) }
    private var copyStatus: String?
    var ocrEnabled = false {
        didSet {
            if capturesText { useNativeInput() }
            if ocrEnabled, region == .area { hoverArea = nil }
            if ocrEnabled, editor.tool != .select { editor.select(.select) }
            overlays.forEach { updateAccessibilityHelp(for: $0) }
            refreshSelection()
        }
    }
    var capturesText: Bool { ocrEnabled && supportsOCR }
    private var supportsOCR: Bool { mode == .snapshot && region != .scrolling }
    private var confirmTitle: String {
        if capturesText { return "Copy All Text" }
        return mode == .screenRecording || region == .scrolling ? "Continue" : "Capture"
    }
    var selectedRegion: CaptureRegion { region }
    private var menuIsTracking = false
    private var pendingSourceChange = false
    private var pendingNavigation: (() -> Void)?
    var isMenuTracking: Bool { menuIsTracking }

    private var catalog = CaptureCatalog(displays: [], windows: [])
    private let settings: AppSettings?
    private var savedPreferences: [CaptureMode: CaptureSessionPreferences] = [:]
    private(set) var mode: CaptureMode = .snapshot {
        didSet { if mode != oldValue { updateShortcutHints() } }
    }
    private var preferences: CaptureSessionPreferences {
        get { savedPreferences[mode] ?? CaptureSessionPreferences(instantCapture: false) }
        set {
            savedPreferences[mode] = newValue
            settings?.saveCapturePreferences(newValue, for: mode)
        }
    }
    private var region: CaptureRegion = .area
    private var target: CaptureTarget? {
        didSet { if (target == nil) != (oldValue == nil) { updateShortcutHints() } }
    }
    private var overlayPanels: [CapturePanel] = []
    private var overlays: [SelectionOverlayView] = []
    private var toolbar: CapturePanel?
    private var toolbarScale: Double
    private var usesAutomaticToolbarVisibility = true
    private var lastToolbarFrame: CGRect?
    private var regionButtons: [CaptureRegion: CaptureToolbarButton] = [:]
    private let sizeControl = SelectionSizeControl()
    private var modeControl: CaptureModeSelector?
    private var regionControl: CaptureModeSelector?
    private var timerControl: CaptureToolbarButton?
    private var hint: NSTextField?
    private var focusGroups: [[CaptureToolbarButton]] = []
    private var shortcutButtons: [ShortcutAction: CaptureToolbarButton] = [:]
    private var shortcutHints: [ShortcutAction: String] = [:]
    private var eventMonitor: Any?
    private var hoverArea: CGRect?
    private var targetLocked = false
    private var hostDisplay: CaptureDisplay?
    private var priorApp: NSRunningApplication?
    private let hoverSession = CaptureHoverSession()
    var ownsCaptureKeyboard: Bool { eventMonitor != nil || hoverSession.isActive }
    private var takingHoveredSnapshot = false
    private var virtualPress: VirtualPress?
    private enum VirtualPress {
        case canvas(SelectionOverlayView, originalTarget: CaptureTarget?)
        case panel(CapturePanel, button: NSButton?, start: CGPoint, frame: CGRect)
        case dimensions
    }
    private var pointerLocation: CGPoint { hoverSession.point ?? NSEvent.mouseLocation }
    private var hasDeferredAnnotationClear: Bool { overlays.contains(where: \.defersAnnotationClear) }
    private var canKeepHover: Bool { mode == .snapshot && region != .scrolling && delaySeconds == 0 && !capturesText }


    init(settings: AppSettings? = nil) {
        self.settings = settings
        editor = AreaAnnotationEditor(settings: settings)
        toolbarScale = settings?.captureToolbarScale ?? 1
        super.init()
        sizeControl.onLeaveFields = { [weak self] backwards in
            guard let self else { return }
            focusGroup(backwards ? focusGroups.count - 1 : 0)
        }
        editor.onConfirm = { [weak self] in self?.confirm() }
        editor.onToggleOCR = { [weak self] in
            guard let self else { return }
            stageAreaForEditing = true
            handleShortcut(.toggleOCR)
        }
        editor.presentMenu = { [weak self] menu, button in self?.showMenu(menu, from: button) }
        editor.onPaletteResize = { [weak self] in self?.updateSizeControl() }
        editor.onSelectTool = { [weak self] tool in
            guard let self else { return }
            if usesAutomaticToolbarVisibility { setToolbarVisible(tool == .select) }
            refreshCursor(at: pointerLocation)
        }
        sizeControl.onResize = { [weak self] size in self?.applyDimensions(size) }
        hoverSession.claimsShortcut = { [weak self] binding in self?.claimsVirtualShortcut(binding) == true }
        hoverSession.onInput = { [weak self] input, point in self?.handleVirtualInput(input, at: point) }
        hoverSession.onInterruption = { [weak self] in self?.onCancel?() }
        loadPreferences()
    }

    func loadPreferences(mode initialMode: CaptureMode = .snapshot, region initialRegion: CaptureRegion? = nil) {
        mode = initialMode
        if let settings {
            for mode in CaptureMode.allCases {
                savedPreferences[mode] = settings.capturePreferences(for: mode)
            }
        }
        if let initialRegion, mode.supports(initialRegion) { preferences.region = initialRegion }
        region = preferences.region
    }

    isolated deinit {
        scrollSuggestionTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    func present(catalog: CaptureCatalog, initialRegion: CaptureRegion? = nil, frozenFrames: [UInt32: CGImage] = [:],
                 preselectLastArea: Bool = false) {
        dismiss()
        self.catalog = catalog
        if let initialRegion, mode.supports(initialRegion) {
            preferences.region = initialRegion
            region = initialRegion
        }
        let recalledArea = recalledArea(in: catalog, when: preselectLastArea)
        if recalledArea != nil { region = .area }
        priorApp = NSWorkspace.shared.frontmostApplication
        let point = pointerLocation
        hostDisplay = catalog.displays.first(where: { $0.frame.contains(point) }) ?? catalog.displays.first
        guard let hostDisplay else { return }
        let pointerDisplayIsCurrent = hostDisplay.frame.contains(point) && NSScreen.screens.contains { screen in
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return id?.uint32Value == hostDisplay.id && screen.frame == hostDisplay.frame
        }
        let keepsHover = canKeepHover && pointerDisplayIsCurrent && hoverSession.start(
            at: point, displays: catalog.displays.map(\.frame), frontApp: priorApp)
        editor.usesVirtualPointer = keepsHover
        for display in catalog.displays {
            let panel = CapturePanel(contentRect: display.frame, level: CapturePanel.selectionCanvasLevel)
            panel.hasShadow = false
            let view = makeSelectionOverlay(for: display, frozenFrame: frozenFrames[display.id])
            // Keep AppKit's interactive Live Text view beside the layer-hosting canvas.
            let host = NSView(frame: view.frame)
            host.addSubview(view)
            panel.contentView = host
            panel.acceptsMouseMovedEvents = true
            panel.ignoresMouseEvents = keepsHover
            panel.orderFrontRegardless()
            overlayPanels.append(panel)
        }
        makeToolbar(on: hostDisplay)
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                if event.type == .keyDown { return self.handleKeyEvent(event) }
                if let window = event.window, self.sizeControl.contains(screenPoint: window.convertPoint(toScreen: event.locationInWindow)),
                   window === self.sizeControl.window {
                    self.editor.finishText()
                    window.makeKey()
                    return false
                }
                self.sizeControl.endEditing()
                // The toolbar is normally key. Let Live Text receive both clicks,
                // including the first one on another display's non-key panel.
                if self.capturesText, let window = event.window, !window.isKeyWindow,
                   let preview = self.textPreviews.first(where: { $0.window === window }),
                   preview.hasText(at: preview.convert(event.locationInWindow, from: nil)) {
                    window.makeKey()
                    window.makeFirstResponder(preview.text)
                }
                return false
            }
            return consumed ? nil : event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshCursorAfterActivation),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        toolbar?.ignoresMouseEvents = keepsHover
        toolbar?.orderFrontRegardless()
        if !keepsHover { activateSelection() }
        target = recalledArea
        resetSelection(keepingTarget: recalledArea != nil)
        refreshCursor(at: point)
    }

    private func activateSelection() {
        NSApp.activate(ignoringOtherApps: true)
        toolbar?.makeKey()
        toolbar?.makeFirstResponder(toolbar?.contentView)
    }

    private func useNativeInput() {
        guard let point = hoverSession.point else { return }
        hoverSession.stop()
        overlayPanels.forEach { $0.ignoresMouseEvents = false }
        editor.usesVirtualPointer = false
        toolbar?.ignoresMouseEvents = false
        cancelVirtualPressForHandoff()
        activateSelection()
        if let primary = NSScreen.screens.first {
            _ = CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
        }
        refreshCursor(at: point)
    }

    /// A native mouse-up cannot finish a press consumed by the virtual input tap.
    func cancelVirtualPressForHandoff() {
        let press = virtualPress
        virtualPress = nil
        guard case let .canvas(view, originalTarget) = press else { return }
        if view.isInteracting {
            view.cancelInteraction()
            target = originalTarget
            refreshSelection()
        } else if editor.isDrawing {
            editor.cancelDraft()
        }
    }

    private func button(at point: CGPoint, in window: NSWindow) -> NSButton? {
        var hit = window.contentView?.hitTest(window.convertPoint(fromScreen: point))
        while let view = hit {
            if let button = view as? NSButton { return button }
            hit = view.superview
        }
        return nil
    }

    func handleVirtualInput(_ input: CaptureHoverSession.Input, at point: CGPoint) {
        if case .shortcut(let binding) = input {
            handleVirtualShortcut(binding)
            return
        }
        guard !takingHoveredSnapshot else { return }

        let canvas = overlays.first { $0.display.frame.contains(point) }
        let overToolbar = toolbar?.isVisible == true && toolbar?.frame.contains(point) == true
        switch input {
        case .moved:
            if !overToolbar, !editor.containsPalette(point), !sizeControl.contains(screenPoint: point), let canvas {
                pointerMoved(point, display: canvas.display)
            }
        case .pressed(let clickCount):
            if let panel = editor.paletteWindow(at: point) {
                virtualPress = .panel(panel, button: button(at: point, in: panel), start: point, frame: panel.frame)
            } else if sizeControl.contains(screenPoint: point) {
                virtualPress = .dimensions
            } else if overToolbar, let toolbar {
                virtualPress = .panel(toolbar, button: button(at: point, in: toolbar), start: point, frame: toolbar.frame)
            } else if let canvas {
                virtualPress = .canvas(canvas, originalTarget: target)
                canvas.press(at: point, clickCount: clickCount, makeKey: false)
            }
        case .dragged:
            switch virtualPress {
            case let .canvas(view, originalTarget):
                view.drag(to: point, replacingVirtualTarget: originalTarget != nil)
            case let .panel(panel, button, start, frame):
                guard hypot(point.x - start.x, point.y - start.y) >= 3 || button == nil else { break }
                virtualPress = .panel(panel, button: nil, start: start, frame: frame)
                let moved = ToolbarGeometry.moved(frame, from: start, to: point,
                                                  visibleFrames: NSScreen.screens.map(\.visibleFrame))
                panel.setFrameOrigin(moved.origin)
                if panel === toolbar { lastToolbarFrame = moved }
                else { editor.markPaletteMoved() }
                updateSizeControl()
            default: break
            }
        case .released:
            let press = virtualPress
            virtualPress = nil
            switch press {
            case .canvas(let view, _): view.release(at: point)
            case let .panel(window, button?, _, _):
                if button.isEnabled, window.isVisible, self.button(at: point, in: window) === button {
                    button.performClick(nil)
                    if editor.tool == .text { useNativeInput() }
                }
            case .dimensions:
                if sizeControl.contains(screenPoint: point) {
                    useNativeInput()
                    sizeControl.focus(backwards: false)
                }
            default: break
            }
        case .scrolled(let delta):
            if overToolbar, let root = toolbar?.contentView as? CaptureToolbarView { root.scroll(by: delta) }
        case .shortcut: break
        }
        if hoverSession.isActive && !takingHoveredSnapshot { refreshCursor(at: point) }
    }

    func updateSelectionSource(catalog: CaptureCatalog, frozenFrames: [UInt32: CGImage] = [:]) {
        self.catalog = catalog
        invalidateScrollSuggestion()
        hoverArea = nil
        if case .window(let id) = target, !catalog.windows.contains(where: { $0.id == id }) {
            target = nil
            targetLocked = false
        }
        overlays.forEach { $0.setFrozenFrame(frozenFrames[$0.display.id], visible: usesFrozenSelection) }
        clearTextPreviews()
        if overlays.contains(where: \.isInteracting) { drawSelection() }
        else { refreshSelection() }
        if target == nil, let display = overlays.first(where: { $0.display.frame.contains(pointerLocation) })?.display,
           toolbar?.isVisible != true || toolbar?.frame.contains(pointerLocation) != true {
            pointerMoved(pointerLocation, display: display)
        }
    }

    @objc private func refreshCursorAfterActivation() { refreshCursor(at: pointerLocation) }

    /// Apply the cursor without waiting for a mouse-moved event. Non-key
    /// selection windows cannot rely on AppKit cursor rectangles alone.
    func refreshCursor(at point: CGPoint, clearToolbarHover: Bool = true) {
        guard !takingHoveredSnapshot, !overlays.isEmpty else { return }
        let cursor: NSCursor
        if let dragCursor = overlays.first(where: \.isInteracting)?.dragCursor {
            // The pressed canvas owns the cursor even over another display or control.
            cursor = dragCursor
        } else if editor.containsPalette(point) {
            cursor = .arrow
        } else if let toolbar, toolbar.isVisible, toolbar.frame.contains(point), let root = toolbar.contentView {
            if clearToolbarHover { clearHoverArea() }
            let hit = root.hitTest(toolbar.convertPoint(fromScreen: point))
            let editable = (hit as? NSTextField)?.isEditable == true || (hit as? NSTextView)?.isEditable == true
            cursor = editable ? .iBeam : .arrow
        } else if sizeControl.contains(screenPoint: point) {
            cursor = .iBeam
        } else if let overlay = overlays.first(where: { $0.display.frame.contains(point) }) {
            if let preview = overlay.textPreview, let window = preview.window,
               preview.hasText(at: preview.convert(window.convertPoint(fromScreen: point), from: nil)) {
                cursor = .iBeam
            } else {
                cursor = editor.cursor(at: point) ?? overlay.areaCursor(at: point)
            }
        } else {
            cursor = .arrow
        }
        if hoverSession.isActive { hoverSession.showPointer(cursor) }
        else { cursor.set() }
    }

    /// Build the same event surface independently of ordering its window front.
    func makeSelectionOverlay(for display: CaptureDisplay, frozenFrame: CGImage? = nil) -> NSView {
        let view = SelectionOverlayView(frame: NSRect(origin: .zero, size: display.frame.size), display: display, frozenFrame: frozenFrame)
        view.controller = self
        updateAccessibilityHelp(for: view)
        view.showFrozenFrame(usesFrozenSelection)
        overlays.append(view)
        return view
    }

    func finishHoverCapture() {
        takingHoveredSnapshot = false
        hoverSession.stop()
    }

    func dismiss(keepingHover: Bool = false) {
        if keepingHover { hoverSession.hidePointer() }
        else { finishHoverCapture() }
        virtualPress = nil
        target = nil
        usesAutomaticToolbarVisibility = true
        sizeControl.removeFromSuperview()
        stageAreaForEditing = false
        invalidateScrollSuggestion()
        selectedScrollPoint = nil
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: NSApp)
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        toolbar?.orderOut(nil)
        toolbar = nil
        editor.clear()
        clearTextPreviews()
        overlayPanels.forEach { $0.orderOut(nil) }
        overlayPanels.removeAll()
        overlays.forEach { $0.cancelInteraction(); $0.releaseFrozenFrame(); $0.controller = nil }
        overlays.removeAll()
        regionButtons.removeAll()
        focusGroups.removeAll()
        shortcutButtons.removeAll()
        modeControl = nil
        regionControl = nil
        timerControl = nil
        hint = nil
        editor.usesVirtualPointer = false
        if !keepingHover { NSCursor.arrow.set() }
    }

    private func setToolbarVisible(_ visible: Bool) {
        guard let toolbar, toolbar.isVisible != visible else { return }
        let pointer = pointerLocation
        if visible {
            toolbar.orderFrontRegardless()
        } else {
            if toolbar.isKeyWindow {
                let canvas = overlayPanels.first { $0.frame.contains(pointer) } ?? overlayPanels.first
                canvas?.makeKey()
            }
            toolbar.orderOut(nil)
        }
        refreshCursor(at: pointer)
    }

    private func cancel() {
        let app = priorApp
        dismiss()
        app?.activate(options: [])
        onCancel?()
    }

    /// Cancel the innermost selection operation before dismissing the overlay.
    /// Uses the configurable cancel action, rather than a hard-coded Escape key.
    private func cancelSelectionOrOverlay() {
        if editor.isTyping { editor.finishText(); return }
        if editor.deselectText() { return }
        if editor.isDrawing { editor.cancelDraft(); return }
        let dragging = overlays.contains { $0.isInteracting }
        let adjustableArea: Bool
        if case .area = target { adjustableArea = usesArea && (region != .area || !captureOnRelease) }
        else { adjustableArea = false }
        guard dragging || adjustableArea || targetLocked else { cancel(); return }
        overlays.forEach { $0.cancelInteraction() }
        stageAreaForEditing = false
        target = nil
        hoverArea = nil
        invalidateScrollSuggestion()
        selectedScrollPoint = nil
        targetLocked = false
        refreshSelection()
    }

    private func confirm(destination: SnapshotDestination = .capturePreferences) {
        sizeControl.endEditing()
        if capturesText {
            guard canCopyAll else { return }
            copyText(textPreviews.map { $0.text.text }.filter { !$0.isEmpty }.joined(separator: "\n"))
            return
        }
        guard let target else { NSSound.beep(); return }
        editor.finishGesture()
        let marks = hasDeferredAnnotationClear ? [] : editor.marks
        let selectedRegion = region
        var app = priorApp
        if selectedRegion == .scrolling, case let .area(_, rect) = target {
            let point = selectedScrollPoint ?? CGPoint(x: rect.midX, y: rect.midY)
            if let pid = catalog.windows.first(where: { $0.frame.contains(point) })?.processID {
                app = NSRunningApplication(processIdentifier: pid) ?? priorApp
            }
        }
        onScrollInputPoint?(selectedRegion == .scrolling ? selectedScrollPoint : nil)
        takingHoveredSnapshot = hoverSession.isActive && canKeepHover && onCapture != nil
        dismiss(keepingHover: takingHoveredSnapshot)
        if !takingHoveredSnapshot { app?.activate(options: []) }
        onCapture?(mode, selectedRegion, target, marks, destination)
    }

    private var selectingWindow: Bool { region == .window }
    private var selectingDisplay: Bool { region == .fullscreen }

    fileprivate func pointerMoved(_ point: CGPoint, display: CaptureDisplay) {
        if capturesText, region == .area { return }
        if (region == .area || region == .scrolling), target == nil {
            let window = catalog.windows.first { $0.frame.contains(point) }
            if region == .scrolling, let window {
                guard point != scrollHoverPoint || window.id != scrollHoverWindowID || hoverArea == nil else { return }
                scrollHoverPoint = point
                scrollHoverWindowID = window.id
                scrollSuggestionGeneration &+= 1
                hoverArea = window.frame.intersection(display.frame)
                hoverAreaLabel = "Window bounds — adjust area"
                pendingScrollRequest = ScrollRegionRequest(point: point, window: window, display: display, generation: scrollSuggestionGeneration)
                startScrollSuggestionQuery()
            } else {
                let next = window?.frame.intersection(display.frame)
                guard hoverArea != next || !hoverAreaLabel.isEmpty else { return }
                invalidateScrollSuggestion()
                hoverArea = next
                hoverAreaLabel = ""
            }
            refreshSelection()
        } else if selectingWindow && !targetLocked {
            let hit = catalog.windows.first { $0.frame.contains(point) }
            let next = hit.map { CaptureTarget.window(id: $0.id) }
            guard target != next else { return }
            target = next
            refreshSelection()
        } else if selectingDisplay && !targetLocked {
            let next = CaptureTarget.display(id: display.id)
            guard target != next else { return }
            target = next
            refreshSelection()
        }
    }

    private func invalidateScrollSuggestion() {
        scrollSuggestionGeneration &+= 1
        scrollSuggestionTask?.cancel()
        scrollSuggestionTask = nil
        pendingScrollRequest = nil
        scrollHoverWindowID = nil
        hoverAreaLabel = ""
    }

    private func startScrollSuggestionQuery() {
        guard scrollSuggestionTask == nil else { return }
        scrollSuggestionTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                guard let self, region == .scrolling, target == nil, let request = pendingScrollRequest else { break }
                pendingScrollRequest = nil
                let candidate: CGRect?
                if let query = scrollRegionQuery { candidate = await query(request) }
                else { candidate = await scrollRegionResolver.resolve(request) }
                guard !Task.isCancelled else { return }
                if region == .scrolling, target == nil,
                   ScrollRegionResolver.isCurrent(request, generation: scrollSuggestionGeneration, point: scrollHoverPoint, windowID: scrollHoverWindowID),
                   let candidate = candidate.flatMap({ ScrollRegionResolver.clippedCandidate($0, point: request.point, window: request.window.frame, display: request.display.frame) }) {
                    hoverArea = candidate
                    hoverAreaLabel = "Suggested scrolling area"
                    refreshSelection()
                }
                if pendingScrollRequest == nil { break }
            }
            self?.scrollSuggestionTask = nil
        }
    }

    fileprivate func clearHoverArea() {
        invalidateScrollSuggestion()
        guard hoverArea != nil else { return }
        hoverArea = nil
        refreshSelection()
    }

    fileprivate func proposedArea(at point: CGPoint, display: CaptureDisplay) -> CGRect? {
        guard target == nil, region == .area || region == .scrolling else { return nil }
        pointerMoved(point, display: display)
        return hoverArea
    }

    /// All area-producing gestures end here, including a click on a proposed window.
    fileprivate func commitArea(_ rect: CGRect, display: CaptureDisplay, scrollPoint: CGPoint? = nil,
                                allowsInstantCapture: Bool = true) {
        areaChanged(rect, display: display)
        if usesArea, target == .area(displayID: display.id, rect: rect) {
            settings?.rememberSelectedArea(rect, on: display)
        }
        refreshSelection()
        if region == .scrolling {
            selectedScrollPoint = scrollPoint.flatMap { rect.contains($0) ? $0 : nil } ?? CGPoint(x: rect.midX, y: rect.midY)
        }
        if allowsInstantCapture { areaReleased(rect, display: display) }
    }

    fileprivate func clicked(_ point: CGPoint, display: CaptureDisplay) {
        guard selectingWindow || selectingDisplay else { return }
        targetLocked = false
        pointerMoved(point, display: display)
        targetLocked = target != nil
    }

    fileprivate func areaChanged(_ rect: CGRect, display: CaptureDisplay) {
        guard !selectingWindow, !selectingDisplay else { return }
        hoverArea = nil
        if scrollHoverWindowID != nil { invalidateScrollSuggestion() }
        selectedScrollPoint = nil
        let next: CaptureTarget? = rect.width >= 2 && rect.height >= 2 ? .area(displayID: display.id, rect: rect) : nil
        guard target != next else { return }
        target = next
        drawSelection()
    }

    fileprivate func areaReleased(_ rect: CGRect, display: CaptureDisplay) {
        guard region == .area, captureOnRelease, rect.width >= 2, rect.height >= 2,
              target == .area(displayID: display.id, rect: rect) else { return }
        confirm()
    }

    fileprivate func hideSelectionAccessoriesForDrag() {
        guard !sizeControl.isHidden else { return }
        sizeControl.isHidden = true
        editor.hideDuringAdjustment()
    }

    fileprivate var usesArea: Bool { !selectingWindow && !selectingDisplay }

    func setRegion(_ newRegion: CaptureRegion) {
        guard mode.supports(newRegion) else { return }
        if preferences.region != newRegion { preferences.region = newRegion }
        if region == newRegion, !overlays.contains(where: \.isInteracting) { return }
        let wasFrozen = usesFrozenSelection
        let oldRegion = region
        region = newRegion
        if !canKeepHover { useNativeInput() }
        if newRegion == .scrolling {
            target = scrollingArea()
            targetLocked = false
        }
        resetSelection(keepingTarget: newRegion == .scrolling || (oldRegion == .scrolling && newRegion == .area))
        selectionSourceChanged(from: wasFrozen)
    }

    func setMode(_ newMode: CaptureMode) {
        guard mode != newMode, newMode != .screenRecording || allowsRecording else { return }
        let wasFrozen = usesFrozenSelection
        let oldRegion = region
        mode = newMode
        if !canKeepHover { useNativeInput() }
        region = target == nil ? preferences.region : (mode.supports(oldRegion) ? oldRegion : .area)
        resetSelection(keepingTarget: target != nil)
        selectionSourceChanged(from: wasFrozen)
    }

    func setDelay(_ seconds: Int) {
        guard delaySeconds != seconds, CaptureSessionPreferences.delays.contains(seconds) else { return }
        let wasFrozen = usesFrozenSelection
        preferences.delaySeconds = seconds
        if !canKeepHover { useNativeInput() }
        updateModeControls()
        selectionSourceChanged(from: wasFrozen)
    }

    private func selectionSourceChanged(from wasFrozen: Bool) {
        guard wasFrozen != usesFrozenSelection else { return }
        overlays.forEach { $0.showFrozenFrame(usesFrozenSelection) }
        if menuIsTracking { pendingSourceChange = true }
        else { onSelectionSourceChange?() }
    }

    private func scrollingArea() -> CaptureTarget? {
        switch target {
        case .area: return target
        case .display(let id):
            return catalog.displays.first { $0.id == id }.map { .area(displayID: id, rect: $0.frame) }
        case .window(let id):
            guard let frame = catalog.windows.first(where: { $0.id == id })?.frame else { return nil }
            return catalog.displays.compactMap { display -> (UInt32, CGRect)? in
                let crop = display.frame.intersection(frame)
                return !crop.isNull && crop.width >= 2 && crop.height >= 2 ? (display.id, crop) : nil
            }.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
                .map { .area(displayID: $0.0, rect: $0.1) }
        case nil: return nil
        }
    }

    private func resetSelection(keepingTarget: Bool = false) {
        editor.clear()
        stageAreaForEditing = keepingTarget && region == .area
        invalidateScrollSuggestion()
        if region != .scrolling || !keepingTarget { selectedScrollPoint = nil }
        hoverArea = nil
        if !keepingTarget {
            targetLocked = false
            let display = catalog.displays.first { $0.frame.contains(pointerLocation) } ?? hostDisplay
            target = selectingDisplay ? display.map { .display(id: $0.id) } : nil
        }
        for (buttonRegion, button) in regionButtons {
            button.isEnabled = mode.supports(buttonRegion)
            button.state = buttonRegion == region ? .on : .off
            button.setAccessibilityValue(buttonRegion == region ? 1 : 0)
            button.needsDisplay = true
        }
        if let index = CaptureRegion.allCases.firstIndex(of: region) { regionControl?.select(index) }
        updateModeControls()
        overlays.forEach {
            $0.cancelInteraction()
            updateAccessibilityHelp(for: $0)
            $0.showFrozenFrame(usesFrozenSelection)
        }
        refreshSelection()
    }

    private func updateModeControls() {
        if let index = CaptureMode.allCases.firstIndex(of: mode) { modeControl?.select(index) }
        let timerStatus = delaySeconds == 0 ? "Off" : timerTitle(for: delaySeconds)
        timerControl?.symbolName = delaySeconds == 0 ? "clock" : "clock.fill"
        timerControl?.setAccessibilityValue(timerStatus)
        timerControl?.focusHint = "Capture timer: \(timerStatus)"
    }

    fileprivate func refreshSelection() {
        let rect = drawSelection()
        updateTextPreviews(rect: rect)
        editor.ocrEnabled = capturesText
        if !hasDeferredAnnotationClear {
            if mode == .snapshot, region == .area, !captureOnRelease,
               case .area(let id, let area) = target,
               let overlay = overlays.first(where: { $0.display.id == id }), let root = overlay.layer {
                editor.show(for: overlay.display, rect: area, in: root, avoiding: toolbar?.frame)
            } else {
                editor.clear()
            }
        }
        updateSizeControl()
        updateToolbar()
        refreshCursor(at: pointerLocation, clearToolbarHover: false)
    }

    @discardableResult
    private func drawSelection() -> CGRect? {
        var rect: CGRect?
        var text = ""
        switch target {
        case .area(_, let area):
            rect = area
            if overlays.contains(where: { $0.isInteracting }) {
                text = "\(Int(area.width.rounded())) × \(Int(area.height.rounded())) pt"
            }
        case .display(let id): rect = catalog.displays.first(where: { $0.id == id })?.frame
        case .window(let id):
            let window = catalog.windows.first(where: { $0.id == id })
            rect = window?.frame; text = window.map { $0.title.isEmpty ? $0.applicationName : $0.title } ?? ""
        case nil: rect = hoverArea; text = region == .scrolling ? hoverAreaLabel : ""
        }
        for overlay in overlays {
            let scanDisplay = capturesText && region == .area && target == nil && !overlay.isInteracting
            overlay.updateSelection(rect: scanDisplay ? overlay.display.frame : rect, text: text,
                                    resizable: usesArea && target != nil, preview: scanDisplay || (target == nil && hoverArea != nil))
        }
        return rect
    }

    private var textPreviews: [InlineTextPreview] { overlays.compactMap(\.textPreview) }

    private func textPreview(for window: NSWindow?) -> InlineTextPreview? {
        if window === toolbar {
            return textPreviews.first(where: { $0.text.hasActiveTextSelection }) ?? textPreviews.first
        }
        return textPreviews.first { $0.window === window }
    }

    private var canCopyAll: Bool {
        let previews = textPreviews
        return !previews.contains(where: \.isReading) && previews.contains { !$0.text.text.isEmpty }
    }

    private var textHint: String {
        if let copyStatus { return copyStatus }
        let previews = textPreviews
        if let ready = previews.first(where: { !$0.text.text.isEmpty }) { return ready.status }
        return previews.first(where: \.isReading)?.status ?? previews.first?.status ?? "Choose a " + region.title.lowercased()
    }

    fileprivate func clearTextPreviews() {
        copyStatus = nil
        for overlay in overlays {
            overlay.textPreview?.close()
            overlay.textPreview = nil
        }
    }

    private func updateTextPreviews(rect: CGRect?) {
        for overlay in overlays {
            let display = overlay.display
            let wholeDisplay = region == .area && target == nil
            let visible = (wholeDisplay ? display.frame : rect ?? .null).intersection(display.frame)
            let active = capturesText && !visible.isEmpty && !overlay.isInteracting
            let source: CaptureTarget = visible == display.frame ? .display(id: display.id) : .area(displayID: display.id, rect: visible)
            if active, overlay.textPreview?.target == source { continue }
            if let old = overlay.textPreview {
                old.close()
                overlay.textPreview = nil
                copyStatus = nil
            }
            guard active, let samplePreview, let host = overlay.superview, let canvas = overlay.layer else { continue }
            let frame = visible.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let preview = InlineTextPreview(frame: frame, target: source, canvas: canvas)
            preview.onCopy = { [weak self] in self?.copyText($0) }
            preview.onChange = { [weak self] in self?.refreshSelection() }
            overlay.textPreview = preview
            host.addSubview(preview, positioned: .above, relativeTo: overlay)
            preview.read(using: samplePreview)
        }
    }

    private func copyText(_ text: String) {
        do {
            guard try copyRecognizedText(text) else { return }
            copyStatus = "Copied to clipboard"
        } catch { copyStatus = error.localizedDescription }
        refreshSelection()
    }

    private var validPreviousArea: CaptureTarget? {
        guard let (previous, frame) = previousArea?(), case .area(let id, let rect) = previous,
              catalog.displays.contains(where: { $0.id == id && $0.frame == frame && frame.contains(rect) }) else { return nil }
        return previous
    }

    private func updateToolbar() {
        let confirmation = shortcutHints[.confirmCapture].map { "\($0) to \(confirmTitle.lowercased())" }
            ?? "Choose \(confirmTitle) in Capture options"
        var shortcuts: [String] = []
        if canChooseSnapshotDestination {
            for (action, label) in [(ShortcutAction.copyScreenshot, "Copy"), (.saveScreenshot, "Save")] {
                if let hint = shortcutHints[action] { shortcuts.append("\(hint) \(label)") }
            }
        }
        let stagedHint = ([confirmation] + shortcuts).joined(separator: " · ")
        let message = capturesText ? textHint : region == .area && captureOnRelease ? "Drag to capture" : target != nil ? stagedHint : selectingWindow ? "Choose a window" : selectingDisplay ? "Choose a display" : "Drag to select"
        let focused = toolbar?.firstResponder as? CaptureToolbarButton
        let visibleHint = toolbar?.isKeyWindow == true ? focused?.focusHint ?? message : message
        if hint?.stringValue != visibleHint { hint?.stringValue = visibleHint }
    }

    private func updateSizeControl() {
        guard case .area(let id, let rect) = target,
              let overlay = overlays.first(where: { $0.display.id == id }), !overlay.isInteracting,
              let host = overlay.superview, host === overlay.window?.contentView else {
            sizeControl.removeFromSuperview()
            return
        }
        if sizeControl.superview !== host { host.addSubview(sizeControl) }
        let display = overlay.display
        let bounds = NSScreen.screens.first { $0.frame == display.frame }?.visibleFrame ?? display.frame
        let frame = ToolbarGeometry.selectionSizeFrame(size: SelectionSizeControl.size, selection: rect, screen: bounds,
                                                       toolbar: toolbar?.frame ?? .null, palette: editor.visiblePaletteFrame ?? .null)
        sizeControl.frame = frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        sizeControl.update(size: rect.size)
        sizeControl.isHidden = false
    }

    private func applyDimensions(_ size: CGSize) {
        guard case let .area(id, existing) = target, let display = overlays.first(where: { $0.display.id == id })?.display else { return }
        let rect = SelectionGeometry.resized(existing, size: size, within: display.frame)
        guard rect != existing else { return }
        target = .area(displayID: id, rect: rect)
        settings?.rememberSelectedArea(rect, on: display)
        if let point = selectedScrollPoint, !rect.contains(point) {
            selectedScrollPoint = CGPoint(x: rect.midX, y: rect.midY)
        }
        refreshSelection()
    }

    private func makeToolbar(on display: CaptureDisplay) {
        let root = CaptureToolbarView(frame: .zero)
        root.autoresizingMask = [.width, .height]
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel("Karuto capture toolbar")
        root.onMove = { [weak self] frame in
            self?.lastToolbarFrame = frame
            self?.updateSizeControl()
        }
        let content = NSView()
        let surface = CaptureSurface(interactive: false, strongBackdrop: true)
        content.addSubview(surface)
        let row = NSStackView()
        row.alignment = .centerY
        surface.contentView.addSubview(row)

        var sizeDividers: [(CGFloat) -> Void] = []
        func divider(leading: CGFloat, trailing: CGFloat) {
            let previous = row.arrangedSubviews.last
            let line = NSBox()
            line.boxType = .separator
            row.addArrangedSubview(line)
            let width = line.widthAnchor.constraint(equalToConstant: 1)
            let height = line.heightAnchor.constraint(equalToConstant: 30)
            NSLayoutConstraint.activate([width, height])
            sizeDividers.append { scale in
                width.constant = scale
                height.constant = 30 * scale
                if let previous { row.setCustomSpacing(leading * scale, after: previous) }
                row.setCustomSpacing(trailing * scale, after: line)
            }
        }
        let modes = CaptureMode.allCases.map { mode in
            let button = CaptureToolbarButton(mode.title, symbol: mode == .snapshot ? "camera" : "record.circle") { [weak self] in
                self?.setMode(mode)
            }
            button.isRegionTile = true
            shortcutButtons[mode == .snapshot ? .snapshotMode : .recordingMode] = button
            button.isEnabled = mode == .snapshot || allowsRecording
            return button
        }
        let selector = CaptureModeSelector(buttons: modes)
        modeControl = selector
        row.addArrangedSubview(selector)
        // The capsule has a visible edge. An unselected region icon has its own side bearings.
        divider(leading: 13, trailing: 10)
        let regions: [(CaptureRegion, String, ShortcutAction)] = [
            (.area, "viewfinder", .areaMode), (.fullscreen, "display", .fullscreenMode),
            (.window, "macwindow", .windowMode), (.scrolling, "doc.text", .scrollingMode)
        ]
        var choices: [CaptureToolbarButton] = []
        for (region, symbol, action) in regions {
            let button = CaptureToolbarButton(region.title, symbol: symbol) { [weak self] in self?.setRegion(region) }
            button.isRegionTile = true
            button.setAccessibilityRole(.radioButton)
            regionButtons[region] = button
            shortcutButtons[action] = button
            choices.append(button)
        }
        let regionRow = CaptureModeSelector(buttons: choices, isAreaSelector: true)
        regionControl = regionRow
        row.addArrangedSubview(regionRow)
        // The narrow timer tile leaves less space around its icon than a region tile.
        divider(leading: 12, trailing: 13)
        let timer = CaptureToolbarButton("Capture timer", symbol: "clock")
        timer.handler = { [weak self, weak timer] in
            guard let self, let timer else { return }
            showMenu(makeTimerMenu(), from: timer)
        }
        timerControl = timer
        let options = CaptureToolbarButton("Capture options", symbol: "gearshape")
        options.handler = { [weak self, weak options] in
            guard let self, let options else { return }
            showMenu(makeOptionsMenu(), from: options)
        }
        let tools = [timer, options]
        tools.forEach { row.addArrangedSubview($0) }
        let cancel = CaptureToolbarButton("Cancel", symbol: "xmark") { [weak self] in self?.cancel() }
        row.addArrangedSubview(cancel)
        (tools + [cancel]).forEach { $0.showsPressEffect = false }
        shortcutButtons[.cancelCapture] = cancel
        focusGroups = [modes, choices, tools + [cancel]]
        let message = captureLabel("", size: 11)
        message.alignment = .center
        message.lineBreakMode = .byTruncatingTail
        content.addSubview(message)
        message.textColor = .white
        message.wantsLayer = true
        message.layer?.shadowColor = NSColor.black.cgColor
        message.layer?.shadowOpacity = 0.8
        message.layer?.shadowOffset = .zero
        hint = message
        let buttons = focusGroups.flatMap { $0 }
        for button in buttons {
            button.focusChanged = { [weak message, weak button] in
                if let button { button.scrollToVisible(button.bounds) }
                message?.stringValue = button?.focusHint ?? ""
            }
        }
        root.layoutContent = { [weak self] in
            guard let scale = self?.toolbarScale else { return }
            for button in buttons { button.symbolScale = scale }
            selector.applyScale(scale)
            regionRow.applyScale(scale)
            row.spacing = 3 * scale
            for sizeDivider in sizeDividers { sizeDivider(scale) }
            let rowSize = row.fittingSize
            let inset = 10 * scale
            let width = ceil(rowSize.width + 2 * inset)
            let surfaceHeight = 56 * scale
            content.setFrameSize(NSSize(width: width, height: ceil(76 * scale)))
            let surfaceFrame = NSRect(x: 0, y: content.bounds.height - surfaceHeight, width: width, height: surfaceHeight)
            surface.frame = content.backingAlignedRect(surfaceFrame, options: .alignAllEdgesNearest)
            surface.cornerRadius = 20 * scale
            surface.contentView.layer?.cornerRadius = surface.cornerRadius
            let rowFrame = NSRect(origin: CGPoint(x: inset, y: (surface.frame.height - rowSize.height) / 2), size: rowSize)
            row.frame = surface.contentView.backingAlignedRect(rowFrame, options: .alignAllEdgesNearest)
            message.font = .systemFont(ofSize: 11 * scale)
            message.layer?.shadowRadius = 3 * scale
            let height = message.intrinsicContentSize.height
            let hintFrame = NSRect(x: inset, y: surface.frame.minY - 4 * scale - height, width: width - 2 * inset, height: height)
            message.frame = content.backingAlignedRect(hintFrame, options: .alignAllEdgesNearest)
        }
        root.layoutContent?()
        root.installContent(content)
        let previous = lastToolbarFrame.flatMap { display.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) ? $0 : nil }
        let origin = CGPoint(x: (previous?.midX ?? display.frame.midX) - content.frame.width / 2, y: previous?.minY ?? display.frame.minY + 55)
        let panel = CapturePanel(contentRect: CGRect(origin: origin, size: content.frame.size), level: CapturePanel.selectionToolbarLevel)
        panel.contentMinSize = .zero
        let visibleFrame = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id })?.visibleFrame ?? display.frame
        panel.contentView = root
        panel.initialFirstResponder = root
        root.fit(within: visibleFrame)
        toolbar = panel
        updateShortcutHints()
    }

    private static let toolbarNavigation: [ShortcutAction] = [
        .nextToolbarGroup, .previousToolbarGroup, .previousToolbarGroupAlternate,
        .nextToolbarControl, .previousToolbarControl, .activateToolbarControl,
    ]

    private func updateShortcutHints() {
        // Mode, target presence and keymap changes invalidate labels, not target motion.
        let actions = Set(Array(shortcutButtons.keys) + Self.toolbarNavigation
            + [.confirmCapture, .cancelCapture, .copyScreenshot, .saveScreenshot])
        shortcutHints = [:]
        for action in actions {
            guard keymap != nil || Self.toolbarNavigation.contains(action),
                  let binding = shortcutConfiguration.binding(for: action),
                  overlayShortcut(for: binding) == action else { continue }
            shortcutHints[action] = binding.displayString
        }
        for (action, button) in shortcutButtons {
            let name = button.accessibilityLabel() ?? action.title
            button.focusHint = shortcutHints[action].map { "\(name) · \($0)" } ?? name
            button.shortcut = shortcutHints[action]
        }
        let hints = Self.toolbarNavigation.compactMap { action in
            shortcutHints[action].map { "\(action.title) · \($0)." }
        }
        toolbar?.contentView?.setAccessibilityHelp((hints + ["Drag the toolbar to move it."]).joined(separator: " "))
        overlays.forEach { updateAccessibilityHelp(for: $0) }
    }

    func refreshKeymap() {
        editor.keymap = keymap
        updateShortcutHints()
        refreshSelection()
    }

    func handleFocusedCaptureKeyEvent(_ event: NSEvent) -> Bool {
        if editor.isTyping { return editor.handleTextKeyEvent(event) }
        guard let binding = ShortcutBinding(event: event) else { return false }
        if event.window === sizeControl.window, sizeControl.isEditing {
            guard let action = shortcutConfiguration.action(for: binding, in: .selectionDimensions) else { return false }
            return sizeControl.handleShortcut(action)
        }
        guard capturesText, let preview = textPreview(for: event.window) else { return false }
        switch shortcutConfiguration.action(for: binding, in: .recognizedText) {
        case .copyRecognizedTextSelection:
            copyText(preview.text.selectedText)
        case .selectAllRecognizedText:
            let string = preview.text.text
            if !string.isEmpty { preview.text.selectedRanges = [string.startIndex..<string.endIndex] }
        default: return false
        }
        return true
    }

    private var confirmInstruction: String {
        shortcutHints[.confirmCapture].map { "press \($0)" } ?? "choose \(confirmTitle) in Capture options"
    }

    private var cancelInstruction: String {
        shortcutHints[.cancelCapture].map { "press \($0)" } ?? "click Cancel"
    }

    private func updateAccessibilityHelp(for view: SelectionOverlayView) {
        if capturesText {
            let copy = shortcutConfiguration.binding(for: .copyRecognizedTextSelection)
                .map { " Drag over text and press \($0.displayString) to copy a passage." } ?? ""
            view.setAccessibilityHelp("Double-click a word to copy it." + copy)
            return
        }
        view.updateAccessibilityHelp(capturesOnRelease: region == .area && captureOnRelease,
                                     confirmation: confirmInstruction, cancellation: cancelInstruction)
    }

    private func overlayShortcut(for binding: ShortcutBinding) -> ShortcutAction? {
        shortcutConfiguration.overlayAction(for: binding, mode: mode, hasSelection: target != nil)
    }

    private func captureShortcut(for binding: ShortcutBinding) -> ShortcutAction? {
        overlayShortcut(for: binding)
            ?? shortcutConfiguration.overlayFallback(for: binding, recordingBusy: !allowsRecording)
    }

    func claimsVirtualShortcut(_ binding: ShortcutBinding) -> Bool {
        guard keymap?.isRecordingShortcut != true else { return false }
        let configuration = shortcutConfiguration
        // Admit candidate chords, not actions: earlier queued input can change the mode or target.
        // A launcher is suspended during selection; never send its chord to the source app.
        return ShortcutAction.allCases.contains {
            ($0.scope == .overlay || $0.scope == .application || (keymap != nil && $0.overlayLaunch != nil))
                && configuration.binding(for: $0) == binding
        } || configuration.overlayFallback(for: binding, recordingBusy: true) != nil
    }

    func handleVirtualShortcut(_ binding: ShortcutBinding) {
        guard !menuIsTracking, NSApp.modalWindow == nil, keymap?.isRecordingShortcut != true else { return }
        if takingHoveredSnapshot {
            if shortcutConfiguration.binding(for: .cancelCapture) == binding { onCancel?() }
            else if shortcutConfiguration.binding(for: .stopCapture) == binding { keymap?.onAction?(.stopCapture) }
            return
        }
        // Entering a native editor releases the tap; queued tap events are dropped by the session.
        if let action = captureShortcut(for: binding) {
            if Self.toolbarNavigation.contains(action) { useNativeInput() }
            _ = performKeyboardShortcut(action, in: toolbar)
        } else {
            switch shortcutConfiguration.action(for: binding, in: .application) {
            case .preferences: onOpenPreferences?()
            case .keymap: onOpenKeymap?()
            case .quit:
                dismiss()
                NSApp.terminate(nil)
            default: break
            }
        }
    }

    /// Focused controls get first refusal, then exactly one capture shortcut is dispatched.
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard !menuIsTracking, NSApp.modalWindow == nil, keymap?.isRecordingShortcut != true else { return false }
        if handleFocusedCaptureKeyEvent(event) { return true }
        if editor.isTyping || (event.window === sizeControl.window && sizeControl.isEditing) { return false }
        if let field = event.window?.firstResponder as? NSTextView, field.isEditable { return false }
        let binding: ShortcutBinding
        if event.isARepeat {
            binding = ShortcutBinding(keyCode: event.keyCode, modifiers: event.modifierFlags)
        } else if let chord = ShortcutBinding(event: event) {
            binding = chord
        } else { return false }
        guard let action = captureShortcut(for: binding), keymap != nil || Self.toolbarNavigation.contains(action) else {
            return false
        }
        if action == .copyScreenshot || action == .saveScreenshot {
            guard let window = event.window, !(window.firstResponder is NSTextView),
                  window === toolbar || editor.isPaletteWindow(window) || overlays.contains(where: { $0.window === window }) else {
                return false
            }
        }
        if event.isARepeat { return true }
        if performKeyboardShortcut(action, in: event.window) { return true }
        // An unavailable winner must still shadow any other command sharing the chord.
        let configuration = shortcutConfiguration
        return ShortcutAction.allCases.contains {
            $0 != action && $0.scope == .overlay && configuration.binding(for: $0) == binding
        } || (action.scope == .overlay && configuration.overlayFallback(for: binding, recordingBusy: !allowsRecording) != nil)
    }

    private func performKeyboardShortcut(_ action: ShortcutAction, in window: NSWindow?) -> Bool {
        if Self.toolbarNavigation.contains(action) { return navigateToolbar(action, in: window) }
        switch action {
        case .previousArea:
            handleShortcut(.selectLastArea)
            return true
        case .stopCapture, .restoreCapture:
            keymap?.onAction?(action)
            return true
        default: return handleShortcut(action)
        }
    }

    private func focusGroup(_ index: Int) {
        guard let toolbar, toolbar.isVisible, focusGroups.indices.contains(index) else { return }
        let group = focusGroups[index].filter { $0.isEnabled }
        let selected = group.first { $0.accessibilityRole() == .radioButton && ($0.accessibilityValue() as? Int) == 1 }
        guard let button = selected ?? group.first else { return }
        toolbar.makeKey()
        toolbar.makeFirstResponder(button)
    }

    private func navigateToolbar(_ action: ShortcutAction, in window: NSWindow?) -> Bool {
        guard let toolbar, toolbar.isVisible, let window,
              window === toolbar || overlayPanels.contains(where: { $0 === window }) else { return false }
        var focused = window.firstResponder as? CaptureToolbarButton
        if focused == nil, (window === toolbar && window.firstResponder === toolbar.contentView || overlayPanels.contains(where: { $0 === window })),
           action == .nextToolbarControl || action == .previousToolbarControl {
            focusGroup(1)
            focused = toolbar.firstResponder as? CaptureToolbarButton
        }
        let group = focusGroups.firstIndex { buttons in buttons.contains { $0 === focused } }
        if action == .nextToolbarGroup || action == .previousToolbarGroup || action == .previousToolbarGroupAlternate {
            let backwards = action != .nextToolbarGroup
            let stops = focusGroups.indices.filter { focusGroups[$0].contains { $0.isEnabled } }
            guard let first = stops.first, let last = stops.last else { return false }
            let position = group.flatMap { stops.firstIndex(of: $0) }
            let next = position.map { $0 + (backwards ? -1 : 1) }
            if let next, stops.indices.contains(next) {
                focusGroup(stops[next])
            } else if sizeControl.window != nil, !sizeControl.isHidden, next != nil || !backwards {
                sizeControl.focus(backwards: backwards)
            } else {
                focusGroup(backwards ? last : first)
            }
            return true
        }
        guard let focused, let group else { return false }
        if action == .activateToolbarControl {
            if focused.isEnabled { focused.performClick(nil) }
            return true
        }
        guard action == .nextToolbarControl || action == .previousToolbarControl else { return false }
        let peers = focusGroups[group].filter { $0.isEnabled }
        guard peers.count > 1, let index = peers.firstIndex(of: focused) else { return false }
        let step = action == .previousToolbarControl ? -1 : 1
        let next = peers[(index + peers.count + step) % peers.count]
        toolbar.makeFirstResponder(next)
        if next.accessibilityRole() == .radioButton { next.performClick(nil) }
        return true
    }

    /// Shared by event dispatch, menu actions, and offscreen interaction checks.
    @discardableResult
    func handleShortcut(_ action: ShortcutAction) -> Bool {
        guard !menuIsTracking else { return false }
        switch action {
        case .selectLastArea:
            guard mode == .snapshot, let previous = validPreviousArea else { return false }
            if region != .area { setRegion(.area) }
            else { resetSelection() }
            stageAreaForEditing = true
            target = previous
            overlays.forEach { updateAccessibilityHelp(for: $0) }
            refreshSelection()
        case .undoAnnotation:
            guard !capturesText, !hasDeferredAnnotationClear, editor.canUndo else { return false }
            editor.undo()
        case .redoAnnotation:
            guard !capturesText, !hasDeferredAnnotationClear, editor.canRedo else { return false }
            editor.redo()
        case .copyScreenshot, .saveScreenshot:
            guard canChooseSnapshotDestination, !editor.isTyping,
                  !overlays.contains(where: { $0.isInteracting }) else { return false }
            confirm(destination: action == .copyScreenshot ? .clipboard : .saveFolder)
        case .confirmCapture:
            confirm()
        case .cancelCapture: cancelSelectionOrOverlay()
        case .toggleOCR:
            guard supportsOCR else { return false }
            ocrEnabled.toggle()
        case .toggleInstantCapture: changeInstantCapture()
        case .toggleFreezeDisplay:
            guard mode == .snapshot else { return false }
            changeFreezeDisplay()
        case .areaMode: setRegion(.area)
        case .fullscreenMode: setRegion(.fullscreen)
        case .windowMode: setRegion(.window)
        case .scrollingMode:
            guard mode.supports(.scrolling) else { return false }
            setRegion(.scrolling)
        case .timerMode: setDelay(delaySeconds == 0 ? 3 : 0)
        case .toggleCaptureMode:
            guard mode == .screenRecording || allowsRecording else { return false }
            setMode(mode == .snapshot ? .screenRecording : .snapshot)
        case .toggleToolbarVisibility:
            guard let toolbar else { return false }
            let visible = !toolbar.isVisible
            usesAutomaticToolbarVisibility = false
            setToolbarVisible(visible)
        case .snapshotMode: setMode(.snapshot)
        case .recordingMode:
            guard allowsRecording else { return false }
            setMode(.screenRecording)
        default: return false
        }
        return true
    }

    private func assignShortcut(_ action: ShortcutAction, to item: NSMenuItem) {
        guard let binding = keymap?.configuration.binding(for: action),
              action.scope == .application || overlayShortcut(for: binding) == action else { return }
        item.keyEquivalent = binding.menuKeyEquivalent
        item.keyEquivalentModifierMask = binding.modifierFlags
    }

    @objc private func toggleAnnotation(_ sender: NSMenuItem) {
        stageAreaForEditing.toggle()
        refreshSelection()
    }

    func makeOptionsMenu() -> NSMenu {
        let menu = NSMenu(title: "Capture options")
        menu.font = .systemFont(ofSize: 14)
        menu.minimumWidth = 320
        menu.autoenablesItems = false
        let sessionHeading = NSMenuItem(title: mode.title, action: nil, keyEquivalent: "")
        sessionHeading.isEnabled = false
        menu.addItem(sessionHeading)
        let instant = NSMenuItem(title: "Instant Capture", action: #selector(toggleInstantCapture(_:)), keyEquivalent: "")
        instant.target = self
        instant.state = instantCapture ? .on : .off
        instant.toolTip = "Continue on mouse release, or turn off to adjust the area and \(confirmInstruction)."
        assignShortcut(.toggleInstantCapture, to: instant)
        menu.addItem(instant)
        let annotate = NSMenuItem(title: "Annotate after selection", action: #selector(toggleAnnotation(_:)), keyEquivalent: "")
        annotate.target = self
        annotate.state = stageAreaForEditing ? .on : .off
        annotate.isEnabled = mode == .snapshot && region == .area && instantCapture && !capturesText
        menu.addItem(annotate)
        let freeze = NSMenuItem(title: "Freeze Display During Capture", action: #selector(toggleFreezeDisplay(_:)), keyEquivalent: "")
        freeze.target = self
        freeze.state = freezeDisplay ? .on : .off
        freeze.isEnabled = mode == .snapshot
        freeze.toolTip = "Freeze the display for still snapshots with the timer off. Apps and audio keep running."
        assignShortcut(.toggleFreezeDisplay, to: freeze)
        menu.addItem(freeze)
        menu.addItem(.separator())
        let size = NSMenuItem(title: "Toolbar size", action: nil, keyEquivalent: "")
        size.view = ToolbarSizeMenuView(title: size.title, scale: toolbarScale) { [weak self] scale in
            self?.changeToolbarScale(scale)
        }
        menu.addItem(size)
        menu.addItem(.separator())
        let shortcuts = NSMenuItem(title: "Keyboard Shortcuts…", action: #selector(openKeymap(_:)), keyEquivalent: "")
        shortcuts.target = self
        assignShortcut(.keymap, to: shortcuts)
        menu.addItem(shortcuts)
        let preferences = NSMenuItem(title: "Settings…", action: #selector(openPreferences(_:)), keyEquivalent: "")
        preferences.target = self
        assignShortcut(.preferences, to: preferences)
        menu.addItem(preferences)
        if mode == .snapshot, region == .area, previousArea?() != nil {
            menu.addItem(.separator())
            let recall = menu.addItem(withTitle: "Select Last Capture Region", action: #selector(recallArea), keyEquivalent: "")
            recall.target = self
            assignShortcut(.selectLastArea, to: recall)
        }
        if capturesText ? canCopyAll : target != nil {
            menu.addItem(.separator())
            let item = menu.addItem(withTitle: confirmTitle, action: #selector(confirmFromMenu), keyEquivalent: "")
            item.target = self
        }
        return menu
    }

    private func changeToolbarScale(_ scale: Double) {
        guard toolbarScale != scale else { return }
        toolbarScale = scale
        settings?.captureToolbarScale = scale
        guard let toolbar, let root = toolbar.contentView as? CaptureToolbarView,
              let visibleFrame = toolbar.screen?.visibleFrame ?? hostDisplay?.frame else { return }
        root.fit(within: visibleFrame)
        lastToolbarFrame = toolbar.frame
        updateSizeControl()
    }

    @objc private func confirmFromMenu() {
        if menuIsTracking { pendingNavigation = { [weak self] in self?.confirm() } }
        else { confirm() }
    }

    @objc private func recallArea() {
        if menuIsTracking { pendingNavigation = { [weak self] in self?.handleShortcut(.selectLastArea) } }
        else { handleShortcut(.selectLastArea) }
    }

    private func timerTitle(for delay: Int) -> String {
        switch delay {
        case 0: "Off"
        case 1: "1 second"
        default: "\(delay) seconds"
        }
    }

    func makeTimerMenu() -> NSMenu {
        let menu = NSMenu(title: "Capture timer")
        menu.font = .systemFont(ofSize: 14)
        for delay in CaptureSessionPreferences.delays {
            let item = NSMenuItem(title: timerTitle(for: delay), action: #selector(timerChanged(_:)), keyEquivalent: "")
            item.tag = delay
            item.target = self
            item.state = delay == delaySeconds ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func showMenu(_ menu: NSMenu, from sender: NSButton) {
        useNativeInput()
        let openedByMouse = NSApp.currentEvent?.type == .leftMouseDown || NSApp.currentEvent?.type == .leftMouseUp
        menuIsTracking = true
        menu.update()
        let anchor = sender.window?.convertToScreen(sender.convert(sender.bounds, to: nil)) ?? .zero
        let anchorCenter = CGPoint(x: anchor.midX, y: anchor.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) }) ?? sender.window?.screen ?? NSScreen.main
        let placement = ToolbarGeometry.menuPlacement(anchor: anchor, menuSize: menu.size,
                                                       visibleFrame: screen?.visibleFrame ?? catalog.displays.first?.frame ?? anchor)
        // A screen-space top-left anchor lets the whole menu use the available
        // display space rather than being clipped below a near-bottom button.
        menu.popUp(positioning: nil, at: placement.topLeft, in: nil)
        menuIsTracking = false
        sender.highlight(false)
        if openedByMouse, sender.window?.firstResponder === sender {
            sender.window?.makeFirstResponder(sender.window?.contentView)
        }
        // Switch the selection source after menu tracking ends.
        if pendingSourceChange {
            pendingSourceChange = false
            onSelectionSourceChange?()
        }
        let navigation = pendingNavigation
        pendingNavigation = nil
        navigation?()
    }

    @objc private func openKeymap(_ sender: NSMenuItem) {
        if menuIsTracking { pendingNavigation = onOpenKeymap }
        else { onOpenKeymap?() }
    }

    @objc private func openPreferences(_ sender: NSMenuItem) {
        if menuIsTracking { pendingNavigation = onOpenPreferences }
        else { onOpenPreferences?() }
    }

    @objc private func toggleInstantCapture(_ sender: NSMenuItem) {
        changeInstantCapture()
        sender.state = instantCapture ? .on : .off
    }

    @objc private func toggleFreezeDisplay(_ sender: NSMenuItem) {
        changeFreezeDisplay()
        sender.state = freezeDisplay ? .on : .off
    }

    private func changeInstantCapture() {
        instantCapture.toggle()
    }

    private func changeFreezeDisplay() {
        guard mode == .snapshot else { return }
        let wasFrozen = usesFrozenSelection
        preferences.freezeDisplay.toggle()
        selectionSourceChanged(from: wasFrozen)
    }

    @objc private func timerChanged(_ sender: NSMenuItem) {
        setDelay(sender.tag)
    }
}

@MainActor
final class CaptureToolbarView: NSView, NSGestureRecognizerDelegate {
    var onMove: ((CGRect) -> Void)?
    var layoutContent: (() -> Void)?
    private let scrollView = NSScrollView()
    private var initialFrame: CGRect?
    private var initialPointer = CGPoint.zero
    private var pan: NSPanGestureRecognizer!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pan = NSPanGestureRecognizer(target: self, action: #selector(moveToolbar(_:)))
        pan.buttonMask = 1
        // AppKit holds clicks until the pan fails. A drag wins before controls
        // receive mouse-down; a stationary click is delivered normally.
        pan.delaysPrimaryMouseButtonEvents = true
        pan.delegate = self
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutContent?()
    }

    func installContent(_ content: NSView) {
        setFrameSize(content.frame.size)
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .legacy
        scrollView.documentView = content
        addSubview(scrollView)
    }

    func scroll(by delta: CGFloat) {
        let clip = scrollView.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
        scrollView.reflectScrolledClipView(clip)
    }

    func fit(within screen: CGRect) {
        guard let window, let content = scrollView.documentView else { return }
        layoutContent?()
        let available = screen.insetBy(dx: 8, dy: 8)
        let width = ceil(content.frame.width)
        let height = ceil(content.frame.height)
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let vertical = height + (width > available.width ? bar : 0) > available.height
        let horizontal = width + (vertical ? bar : 0) > available.width
        scrollView.hasHorizontalScroller = horizontal
        scrollView.hasVerticalScroller = vertical
        let size = CGSize(width: min(width + (vertical ? bar : 0), available.width),
                          height: min(height + (horizontal ? bar : 0), available.height))
        let origin = CGPoint(x: window.frame.midX - size.width / 2, y: window.frame.minY)
        let frame = ToolbarGeometry.clamped(CGRect(origin: origin, size: size), to: screen)
        window.setFrame(frame, display: false)
        content.layoutSubtreeIfNeeded()
        if let button = window.firstResponder as? NSButton { button.scrollToVisible(button.bounds) }
        window.displayIfNeeded()
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        for scroller in [scrollView.horizontalScroller, scrollView.verticalScroller].compactMap({ $0 }) {
            if !scroller.isHidden, scroller.bounds.contains(scroller.convert(point, from: self)) { return false }
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        // Buttons, segmented controls and field editors must wait for the pan
        // decision, rather than activating or editing when a drag starts there.
        gestureRecognizer === pan && otherGestureRecognizer !== pan
            && otherGestureRecognizer.view?.isDescendant(of: self) == true
    }

    @objc private func moveToolbar(_ recognizer: NSPanGestureRecognizer) {
        guard let window else { return }
        let point = window.convertPoint(toScreen: recognizer.location(in: nil))
        if recognizer.state == .began {
            initialFrame = window.frame
            let translation = recognizer.translation(in: nil)
            initialPointer = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
        }
        if [.began, .changed, .ended].contains(recognizer.state), let initialFrame {
            let next = ToolbarGeometry.moved(initialFrame, from: initialPointer, to: point,
                                             visibleFrames: NSScreen.screens.map(\.visibleFrame))
            window.setFrameOrigin(next.origin)
            if recognizer.state == .ended, let screen = window.screen {
                fit(within: screen.visibleFrame)
            }
            onMove?(window.frame)
        }
        if [.ended, .cancelled, .failed].contains(recognizer.state) { initialFrame = nil }
    }
}

@MainActor
private final class SelectionOverlayView: NSView {
    weak var controller: CaptureUIController?
    let display: CaptureDisplay
    private(set) var selectedRect: CGRect?
    fileprivate var textPreview: InlineTextPreview?
    private let renderer: SelectionOverlayRenderer
    private var frozenFrame: CGImage?
    private var tracking: NSTrackingArea?
    private var dragStart = CGPoint.zero
    private var originalRect: CGRect?
    private var areaInteractionActive = false
    var isInteracting: Bool { areaInteractionActive }
    private(set) var defersAnnotationClear = false
    private var proposedRect: CGRect?
    private var interaction: Interaction = .new
    private enum Interaction { case new, move(allowed: Bool), resize(Int) }

    // Same order as handlePoints. In screen coordinates, minY is the bottom.
    private static let resizeCursors: [NSCursor] = [
        .bottomLeft, .bottom, .bottomRight, .right, .topRight, .top, .topLeft, .left
    ].map { NSCursor.frameResize(position: $0, directions: .all) }

    var dragCursor: NSCursor? {
        guard areaInteractionActive else { return nil }
        switch interaction {
        case .new: return nil
        case .move(let allowed): return allowed ? .closedHand : .crosshair
        case .resize(let index): return Self.resizeCursors[index]
        }
    }

    func areaCursor(at point: CGPoint) -> NSCursor {
        guard !areaInteractionActive else { return .crosshair }
        switch areaInteraction(at: point, in: selectedRect?.intersection(display.frame)) {
        case .new: return .crosshair
        case .move(let allowed): return allowed ? .openHand : .crosshair
        case .resize(let index): return Self.resizeCursors[index]
        }
    }

    private func areaInteraction(at point: CGPoint, in rect: CGRect?) -> Interaction {
        guard let controller, controller.usesArea, controller.editor.tool == .select,
              let rect, !rect.isNull else { return .new }
        if let index = SelectionOverlayRenderer.handlePoints(in: rect).firstIndex(where: {
            abs($0.x - point.x) <= 8 && abs($0.y - point.y) <= 8
        }) { return .resize(index) }
        guard rect.insetBy(dx: -5, dy: -5).contains(point) else { return .new }
        if abs(point.x - rect.minX) <= 5 { return .resize(7) }
        if abs(point.x - rect.maxX) <= 5 { return .resize(3) }
        if abs(point.y - rect.minY) <= 5 { return .resize(1) }
        if abs(point.y - rect.maxY) <= 5 { return .resize(5) }
        return .move(allowed: rect.width < display.frame.width || rect.height < display.frame.height)
    }

    init(frame: CGRect, display: CaptureDisplay, frozenFrame: CGImage?) {
        self.display = display
        self.frozenFrame = frozenFrame
        renderer = SelectionOverlayRenderer(size: frame.size, scale: display.scale)
        super.init(frame: frame)
        // Assigning the layer before wantsLayer makes this a layer-hosting view.
        // AppKit owns event delivery; Core Animation owns the retained artwork.
        layer = renderer.rootLayer
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Capture selection on " + display.name)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var acceptsFirstResponder: Bool { true }
    // The toolbar is key when selection starts. Accept its first mouse-down
    // instead of consuming that click only to activate the overlay window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func cancelInteraction() {
        areaInteractionActive = false
        defersAnnotationClear = false
        originalRect = nil
        proposedRect = nil
    }

    func showFrozenFrame(_ visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Layer contents sit above hit-test coverage and below selection artwork.
        renderer.rootLayer.contents = visible ? frozenFrame : nil
        renderer.rootLayer.contentsGravity = .resize
        CATransaction.commit()
    }

    func releaseFrozenFrame() {
        setFrozenFrame(nil, visible: false)
    }

    func setFrozenFrame(_ frame: CGImage?, visible: Bool) {
        frozenFrame = frame
        showFrozenFrame(visible)
    }

    func updateAccessibilityHelp(capturesOnRelease: Bool, confirmation: String, cancellation: String) {
        setAccessibilityHelp(capturesOnRelease
            ? "Drag to select an area and release to capture. To reset a drag, \(cancellation); with no selection, this closes capture. For an exact size, turn off Instant Capture and edit the dimensions at the selection edge."
            : "Drag to select an area. Resize by dragging its edges. Edit the width and height at the selection edge, then \(confirmation) to capture. To clear the selection, \(cancellation); repeat with no selection to close capture.")
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderer.updateScale(window?.backingScaleFactor ?? display.scale)
    }

    func updateSelection(rect: CGRect?, text: String, resizable: Bool, preview: Bool = false) {
        selectedRect = preview ? nil : rect.flatMap { $0.intersects(display.frame) ? $0 : nil }
        let local = rect.map { $0.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) }
        renderer.update(rect: local, text: text, resizable: resizable, preview: preview)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
        super.updateTrackingAreas()
    }

    private func global(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? .zero
    }

    // activeAlways does not deliver cursorUpdate events; explicitly refresh on
    // entry and movement even while the toolbar is the key window. A blanket
    // cursor rect would override the controller's hover and drag cursors.
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { controller?.clearHoverArea() }
    override func mouseMoved(with event: NSEvent) {
        let point = global(event)
        controller?.pointerMoved(point, display: display)
        controller?.refreshCursor(at: point)
    }
    override func mouseDown(with event: NSEvent) {
        let point = global(event)
        press(at: point, clickCount: event.clickCount, makeKey: true)
        controller?.refreshCursor(at: point)
    }

    func press(at point: CGPoint, clickCount: Int, makeKey: Bool) {
        let handledByEditor = controller?.editor.begin(at: point, displayID: display.id, clickCount: clickCount) == true
        if makeKey, let panel = window as? CapturePanel, !panel.isKeyWindow,
           !handledByEditor || (controller?.editor.tool == .text && controller?.editor.isTyping == false) {
            panel.makeKey()
        }
        if handledByEditor { return }
        guard controller?.usesArea == true else { controller?.clicked(point, display: display); return }
        proposedRect = controller?.proposedArea(at: point, display: display)
        areaInteractionActive = true
        dragStart = point
        originalRect = selectedRect?.intersection(display.frame)
        interaction = areaInteraction(at: point, in: originalRect)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = global(event)
        drag(to: point)
        controller?.refreshCursor(at: point)
    }

    func drag(to point: CGPoint, replacingVirtualTarget: Bool = false) {
        if controller?.editor.isDrawing == true { controller?.editor.drag(to: point); return }
        guard areaInteractionActive else { return }
        if case .move(false) = interaction { return }
        if case .new = interaction, (originalRect != nil || replacingVirtualTarget), !defersAnnotationClear {
            if replacingVirtualTarget {
                // A native handoff can still discard this replacement and restore the original crop.
                defersAnnotationClear = true
                controller?.editor.hideDuringAdjustment()
            } else {
                controller?.editor.clear()
            }
            originalRect = nil
        }
        if controller?.capturesText == true { controller?.clearTextPreviews() }
        controller?.hideSelectionAccessoriesForDrag()
        proposedRect = nil
        updateDrag(to: point)
    }

    override func mouseUp(with event: NSEvent) {
        let point = global(event)
        release(at: point)
        controller?.refreshCursor(at: point)
    }

    func release(at point: CGPoint) {
        if controller?.editor.handlesPointerRelease == true { controller?.editor.end(at: point); return }
        guard areaInteractionActive else { return }
        // The release event can contain a newer pointer location than the final
        // drag event. Commit it synchronously before Return/capture can observe it.
        let moved = abs(point.x - dragStart.x) >= 2 || abs(point.y - dragStart.y) >= 2
        if case .new = interaction, defersAnnotationClear || (moved && originalRect != nil) {
            defersAnnotationClear = false
            controller?.editor.clear()
        }
        if !moved, let proposedRect {
            areaInteractionActive = false
            self.proposedRect = nil
            controller?.commitArea(proposedRect, display: display, scrollPoint: point)
            return
        }
        let adjustsExistingArea = switch interaction {
        case .new, .move(false): false
        case .move(true), .resize: true
        }
        if adjustsExistingArea, point == dragStart, let originalRect {
            // A click within the handle's hit slop must not snap the edge to the pointer.
            cancelInteraction()
            if selectedRect != originalRect { controller?.areaChanged(originalRect, display: display) }
            controller?.refreshSelection()
            return
        }
        // A small move or resize can change an existing area without crossing the capture threshold.
        let smallAdjustment = !moved && adjustsExistingArea
        if !moved, !smallAdjustment, controller?.capturesText == true {
            areaInteractionActive = false
            return
        }
        let rect = updateDrag(to: point)
        areaInteractionActive = false
        proposedRect = nil
        if let rect, moved || (smallAdjustment && rect != originalRect) {
            controller?.commitArea(rect, display: display, allowsInstantCapture: moved)
        } else {
            controller?.refreshSelection()
        }
    }

    @discardableResult
    private func updateDrag(to point: CGPoint) -> CGRect? {
        guard areaInteractionActive, controller?.usesArea == true else { return nil }
        var rect: CGRect
        switch interaction {
        case .new: rect = SelectionGeometry.rectangle(from: dragStart, to: point, within: display.frame)
        case .move(let allowed):
            guard allowed, let originalRect else { return nil }
            rect = SelectionGeometry.moved(originalRect, delta: CGSize(width: point.x - dragStart.x, height: point.y - dragStart.y), within: display.frame)
        case .resize(let index):
            guard let originalRect else { return nil }
            var minX = originalRect.minX, maxX = originalRect.maxX, minY = originalRect.minY, maxY = originalRect.maxY
            if [0, 6, 7].contains(index) { minX = point.x }
            if [2, 3, 4].contains(index) { maxX = point.x }
            if [0, 1, 2].contains(index) { minY = point.y }
            if [4, 5, 6].contains(index) { maxY = point.y }
            rect = SelectionGeometry.rectangle(from: CGPoint(x: minX, y: minY), to: CGPoint(x: maxX, y: maxY), within: display.frame)
        }
        rect = rect.integral.intersection(display.frame)
        controller?.areaChanged(rect, display: display)
        return rect
    }
}
