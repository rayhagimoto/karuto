import AppKit
import Carbon

/// Action IDs are the stable persistence contract; titles and presentation may change.
enum ShortcutScope: String, Codable, Sendable {
    case global, application, overlay, textEditing, recognizedText, selectionDimensions, manualScroll

    fileprivate func legacyConflicts(with other: Self) -> Bool {
        self == .global || other == .global || self == other
            || (self == .application && other == .overlay) || (self == .overlay && other == .application)
    }
}

private enum ShortcutContext: String {
    case background = "Background"
    case inProgress = "Capture in progress"
    case application = "While Karuto is active"
    case overlay = "All overlays"
    case snapshot = "Snapshot overlay"
    case selection = "Snapshot selection"
    case recordingSetup = "Recording overlay"
    case textEditing = "Annotation text editor"
    case recognizedText = "Recognized text"
    case selectionDimensions = "Selection dimensions"
    case manualScroll = "Manual scrolling capture"

    func conflicts(with other: Self) -> Bool {
        if self == other { return true }
        if self == .application { return other.overlapsApplication }
        if other == .application { return overlapsApplication }
        return (self == .inProgress && other == .manualScroll) || (self == .manualScroll && other == .inProgress)
    }

    private var overlapsApplication: Bool {
        switch self {
        case .background, .inProgress, .overlay, .snapshot, .selection, .recordingSetup: true
        default: false
        }
    }
}

enum ShortcutAction: String, CaseIterable, Codable, Sendable {
    case openCapture, openLastArea, openAreaCapture, openWindowCapture, openFullscreenCapture, openScrollingCapture, openScreenRecording
    case previousArea, restoreCapture, stopCapture
    case preferences, keymap, closePreferences, quit
    case confirmCapture, cancelCapture, toggleInstantCapture, toggleFreezeDisplay, toggleOCR
    case copyScreenshot, saveScreenshot
    case areaMode, fullscreenMode, windowMode, scrollingMode, timerMode, recordingMode
    case snapshotMode, toggleCaptureMode
    case toggleToolbarVisibility = "toggleOverlayVisibility"
    case selectLastArea, undoAnnotation, redoAnnotation
    case nextToolbarGroup, previousToolbarGroup, previousToolbarGroupAlternate
    case nextToolbarControl, previousToolbarControl, activateToolbarControl
    case alignTextLeft, alignTextCenter, alignTextRight, boldText, italicText, underlineText
    case selectAllText, cutText, copyText, pasteText, undoText, redoText
    case confirmText, finishText, insertTextLineBreak
    case selectAllRecognizedText, copyRecognizedTextSelection
    case nextDimensionField, previousDimensionField, applyDimensions, cancelDimensionEdit
    case scrollUp, scrollDown

    var overlayLaunch: (mode: CaptureMode, region: CaptureRegion?)? {
        switch self {
        case .openCapture, .openLastArea: (.snapshot, nil)
        case .openAreaCapture: (.snapshot, .area)
        case .openWindowCapture: (.snapshot, .window)
        case .openFullscreenCapture: (.snapshot, .fullscreen)
        case .openScrollingCapture: (.snapshot, .scrolling)
        case .openScreenRecording: (.screenRecording, nil)
        default: nil
        }
    }
    var scope: ShortcutScope {
        if overlayLaunch != nil { return .global }
        return switch self {
        case .previousArea, .restoreCapture, .stopCapture: .global
        case .preferences, .keymap, .closePreferences, .quit: .application
        case .alignTextLeft, .alignTextCenter, .alignTextRight, .boldText, .italicText, .underlineText,
             .selectAllText, .cutText, .copyText, .pasteText, .undoText, .redoText,
             .confirmText, .finishText, .insertTextLineBreak: .textEditing
        case .selectAllRecognizedText, .copyRecognizedTextSelection: .recognizedText
        case .nextDimensionField, .previousDimensionField, .applyDimensions, .cancelDimensionEdit: .selectionDimensions
        case .scrollUp, .scrollDown: .manualScroll
        default: .overlay
        }
    }
    fileprivate var context: ShortcutContext {
        switch scope {
        case .global: self == .stopCapture ? .inProgress : .background
        case .application: .application
        case .overlay:
            switch self {
            case .selectLastArea, .toggleFreezeDisplay, .toggleOCR, .scrollingMode, .recordingMode: .snapshot
            case .copyScreenshot, .saveScreenshot, .undoAnnotation, .redoAnnotation: .selection
            case .snapshotMode: .recordingSetup
            default: .overlay
            }
        case .textEditing: .textEditing
        case .recognizedText: .recognizedText
        case .selectionDimensions: .selectionDimensions
        case .manualScroll: .manualScroll
        }
    }
    /// Displayed and searched only in Keyboard Shortcuts settings.
    var group: String { context.rawValue }
    var title: String {
        switch self {
        case .openCapture: "Open capture toolbar"
        case .openLastArea: "Open with Last Selection"
        case .openAreaCapture: "Open area capture"
        case .openWindowCapture: "Open window capture"
        case .openFullscreenCapture: "Open fullscreen capture"
        case .openScrollingCapture: "Open scrolling capture"
        case .openScreenRecording: "Open screen recording"
        case .previousArea: "Capture previous area"
        case .restoreCapture: "Restore last capture"
        case .stopCapture: "Stop capture"
        case .preferences: "Open Preferences"
        case .closePreferences: "Close Preferences"
        case .keymap: "Open keyboard shortcuts"
        case .quit: "Quit Karuto"
        case .confirmCapture: "Confirm capture"
        case .copyScreenshot: "Copy screenshot without saving"
        case .saveScreenshot: "Save screenshot to the Save folder"
        case .cancelCapture: "Cancel capture"
        case .toggleInstantCapture: "Toggle Instant Capture for the current mode"
        case .toggleFreezeDisplay: "Toggle Freeze Display for snapshots"
        case .toggleOCR: "Toggle OCR for this session"
        case .areaMode: "Select Area mode"
        case .fullscreenMode: "Select Fullscreen mode"
        case .windowMode: "Select Window mode"
        case .scrollingMode: "Select Scrolling mode"
        case .timerMode: "Toggle 3-second capture timer"
        case .recordingMode: "Select Screen Recording"
        case .snapshotMode: "Select Snapshot"
        case .toggleCaptureMode: "Switch between Snapshot and Screen Recording"
        case .toggleToolbarVisibility: "Hide or show the capture toolbar"
        case .selectLastArea: "Select last capture region"
        case .undoAnnotation: "Undo annotation"
        case .redoAnnotation: "Redo annotation"
        case .nextToolbarGroup: "Next toolbar group"
        case .previousToolbarGroup: "Previous toolbar group"
        case .previousToolbarGroupAlternate: "Previous toolbar group (alternate)"
        case .nextToolbarControl: "Next control in toolbar group"
        case .previousToolbarControl: "Previous control in toolbar group"
        case .activateToolbarControl: "Activate focused toolbar control"
        case .alignTextLeft: "Align text left"
        case .alignTextCenter: "Center text"
        case .alignTextRight: "Align text right"
        case .boldText: "Toggle bold"
        case .italicText: "Toggle italic"
        case .underlineText: "Toggle underline"
        case .selectAllText: "Select all text"
        case .cutText: "Cut text"
        case .copyText: "Copy text"
        case .pasteText: "Paste text"
        case .undoText: "Undo text edit"
        case .redoText: "Redo text edit"
        case .confirmText: "Confirm text"
        case .finishText: "Finish text editing"
        case .insertTextLineBreak: "Insert line break"
        case .selectAllRecognizedText: "Select all recognized text"
        case .copyRecognizedTextSelection: "Copy selected recognized text"
        case .nextDimensionField: "Next selection dimension field"
        case .previousDimensionField: "Previous selection dimension field"
        case .applyDimensions: "Apply selection dimensions"
        case .cancelDimensionEdit: "Cancel editing selection dimensions"
        case .scrollUp: "Scroll up during manual capture"
        case .scrollDown: "Scroll down during manual capture"
        }
    }
    var defaultBinding: ShortcutBinding? {
        switch self {
        case .openCapture: ShortcutBinding(keyCode: 19, modifiers: [.control, .shift])
        case .preferences: ShortcutBinding(keyCode: 43, modifiers: .command)
        case .closePreferences: ShortcutBinding(keyCode: 13, modifiers: .command)
        case .keymap: ShortcutBinding(keyCode: 43, modifiers: [.command, .option])
        case .quit: ShortcutBinding(keyCode: 12, modifiers: .command)
        case .confirmCapture, .confirmText, .applyDimensions: ShortcutBinding(keyCode: 36, modifiers: [])
        case .toggleOCR: ShortcutBinding(keyCode: UInt16(kVK_ANSI_O), modifiers: [])
        case .areaMode: ShortcutBinding(keyCode: UInt16(kVK_ANSI_1), modifiers: [])
        case .fullscreenMode: ShortcutBinding(keyCode: UInt16(kVK_ANSI_2), modifiers: [])
        case .windowMode: ShortcutBinding(keyCode: UInt16(kVK_ANSI_3), modifiers: [])
        case .scrollingMode: ShortcutBinding(keyCode: UInt16(kVK_ANSI_4), modifiers: [])
        case .toggleCaptureMode: ShortcutBinding(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [])
        case .toggleToolbarVisibility: ShortcutBinding(keyCode: UInt16(kVK_Tab), modifiers: [])
        case .copyScreenshot, .copyText, .copyRecognizedTextSelection: ShortcutBinding(keyCode: UInt16(kVK_ANSI_C), modifiers: .command)
        case .saveScreenshot: ShortcutBinding(keyCode: UInt16(kVK_ANSI_S), modifiers: .command)
        case .cancelCapture, .finishText, .cancelDimensionEdit: ShortcutBinding(keyCode: 53, modifiers: [])
        case .selectLastArea: ShortcutBinding(keyCode: 15, modifiers: .command)
        case .undoAnnotation, .undoText: ShortcutBinding(keyCode: 6, modifiers: .command)
        case .redoAnnotation, .redoText: ShortcutBinding(keyCode: 6, modifiers: [.command, .shift])
        case .nextToolbarGroup, .scrollDown: ShortcutBinding(keyCode: UInt16(kVK_DownArrow), modifiers: [])
        case .previousToolbarGroup, .scrollUp: ShortcutBinding(keyCode: UInt16(kVK_UpArrow), modifiers: [])
        case .previousToolbarGroupAlternate, .previousDimensionField: ShortcutBinding(keyCode: UInt16(kVK_Tab), modifiers: .shift)
        case .nextToolbarControl: ShortcutBinding(keyCode: UInt16(kVK_RightArrow), modifiers: [])
        case .previousToolbarControl: ShortcutBinding(keyCode: UInt16(kVK_LeftArrow), modifiers: [])
        case .activateToolbarControl: ShortcutBinding(keyCode: UInt16(kVK_Space), modifiers: [])
        case .alignTextLeft: ShortcutBinding(keyCode: UInt16(kVK_ANSI_L), modifiers: [.command, .shift])
        case .alignTextCenter: ShortcutBinding(keyCode: UInt16(kVK_ANSI_E), modifiers: [.command, .shift])
        case .alignTextRight: ShortcutBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .shift])
        case .boldText: ShortcutBinding(keyCode: UInt16(kVK_ANSI_B), modifiers: .command)
        case .italicText: ShortcutBinding(keyCode: UInt16(kVK_ANSI_I), modifiers: .command)
        case .underlineText: ShortcutBinding(keyCode: UInt16(kVK_ANSI_U), modifiers: .command)
        case .selectAllText, .selectAllRecognizedText: ShortcutBinding(keyCode: UInt16(kVK_ANSI_A), modifiers: .command)
        case .cutText: ShortcutBinding(keyCode: UInt16(kVK_ANSI_X), modifiers: .command)
        case .pasteText: ShortcutBinding(keyCode: UInt16(kVK_ANSI_V), modifiers: .command)
        case .insertTextLineBreak: ShortcutBinding(keyCode: 36, modifiers: .shift)
        case .nextDimensionField: ShortcutBinding(keyCode: UInt16(kVK_Tab), modifiers: [])
        default: nil
        }
    }
}

/// Physical keys remain stable across layouts; labels use the active keyboard layout.
struct ShortcutBinding: Codable, Hashable, Sendable {
    let keyCode: UInt16
    private let modifiers: UInt
    private static let allowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    private static let modifierKeys: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode == 76 ? 36 : keyCode
        self.modifiers = modifiers.intersection(Self.allowedModifiers).rawValue
    }
    init?(event: NSEvent) {
        guard event.type == .keyDown, !event.isARepeat,
              !Self.modifierKeys.contains(event.keyCode) else { return nil }
        self.init(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }
    var modifierFlags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var isValid: Bool {
        keyCode < 128 && keyCode != 76 && !Self.modifierKeys.contains(keyCode)
            && modifiers == modifierFlags.intersection(Self.allowedModifiers).rawValue
    }
    var hasCommandModifier: Bool { !modifierFlags.intersection([.command, .control, .option]).isEmpty }
    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if modifierFlags.contains(.command) { value |= UInt32(cmdKey) }
        if modifierFlags.contains(.control) { value |= UInt32(controlKey) }
        if modifierFlags.contains(.option) { value |= UInt32(optionKey) }
        if modifierFlags.contains(.shift) { value |= UInt32(shiftKey) }
        return value
    }
    @MainActor var displayString: String {
        var result = ""
        if modifierFlags.contains(.control) { result += "⌃" }
        if modifierFlags.contains(.option) { result += "⌥" }
        if modifierFlags.contains(.shift) { result += "⇧" }
        if modifierFlags.contains(.command) { result += "⌘" }
        return result + (Self.specialLabels[keyCode] ?? translatedKey()?.uppercased() ?? "Key \(keyCode)")
    }
    @MainActor var menuKeyEquivalent: String {
        switch keyCode {
        case 36: return "\r"
        case 53: return "\u{1b}"
        case 48: return "\t"
        case 49: return " "
        case 51: return "\u{8}"
        case 117: return String(UnicodeScalar(NSDeleteFunctionKey)!)
        case 123: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case 124: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case 125: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case 126: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        default:
            if let number = Self.functionKeys[keyCode] { return String(UnicodeScalar(NSF1FunctionKey + number - 1)!) }
            return translatedKey()?.lowercased() ?? ""
        }
    }
    private static let functionKeys: [UInt16: Int] = [122:1,120:2,99:3,118:4,96:5,97:6,98:7,100:8,101:9,109:10,103:11,111:12,105:13,107:14,113:15,106:16,64:17,79:18,80:19,90:20]
    private static let specialLabels: [UInt16: String] = {
        var labels: [UInt16: String] = [36:"↩",53:"⎋",48:"⇥",49:"Space",51:"⌫",117:"⌦",123:"←",124:"→",125:"↓",126:"↑",115:"Home",119:"End",116:"Page Up",121:"Page Down",71:"Clear"]
        for (key, number) in functionKeys { labels[key] = "F\(number)" }
        return labels
    }()
    @MainActor private func translatedKey() -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let value = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(value).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKey, characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}

/// An absent action inherits its default; an explicit nil assignment means unassigned.
struct KeymapConfiguration: Codable, Equatable, Sendable {
    struct Assignment: Codable, Equatable, Sendable { var binding: ShortcutBinding? }
    var version = 1
    private var assignments: [String: Assignment] = [:]

    func binding(for action: ShortcutAction) -> ShortcutBinding? {
        if let assignment = assignments[action.rawValue] { return assignment.binding }
        return action.defaultBinding
    }
    func setting(_ binding: ShortcutBinding?, for action: ShortcutAction) -> Self {
        var result = self
        result.assignments[action.rawValue] = Assignment(binding: binding)
        return result
    }
    /// Exact routing lookup for application and focused controls. Overlay and Carbon routing need their active contexts.
    func action(for binding: ShortcutBinding, in scope: ShortcutScope) -> ShortcutAction? {
        ShortcutAction.allCases.first { $0.scope == scope && self.binding(for: $0) == binding }
    }
    func overlayAction(for binding: ShortcutBinding, mode: CaptureMode, hasSelection: Bool) -> ShortcutAction? {
        let contexts: [ShortcutContext] = switch mode {
        case .snapshot: hasSelection ? [.selection, .snapshot, .overlay] : [.snapshot, .overlay]
        case .screenRecording: [.recordingSetup, .overlay]
        }
        for context in contexts {
            if let action = ShortcutAction.allCases.first(where: { $0.context == context && self.binding(for: $0) == binding }) {
                return action
            }
        }
        return nil
    }
    func overlayFallback(for binding: ShortcutBinding, recordingBusy: Bool) -> ShortcutAction? {
        let choices: [ShortcutAction] = recordingBusy ? [.stopCapture, .previousArea, .restoreCapture]
            : [.previousArea, .restoreCapture, .stopCapture]
        return choices.first { self.binding(for: $0) == binding }
    }
    /// Existing custom shortcuts take precedence over newly introduced defaults.
    func adoptingNewDefaults() -> Self { resolvingLegacyDefaults(preserve: false) }

    /// Record intentional sharing so reopening v1 data does not treat it as a legacy omission.
    func preservingSharedDefaults() -> Self { resolvingLegacyDefaults(preserve: true) }

    private func resolvingLegacyDefaults(preserve: Bool) -> Self {
        var result = self
        let editorActions = [ShortcutAction.selectLastArea, .undoAnnotation, .redoAnnotation, .copyScreenshot, .saveScreenshot,
                             .toggleOCR, .toggleCaptureMode, .toggleToolbarVisibility, .nextToolbarGroup, .previousToolbarGroup,
                             .previousToolbarGroupAlternate, .nextToolbarControl, .previousToolbarControl, .activateToolbarControl,
                             .areaMode, .fullscreenMode, .windowMode, .scrollingMode]
            + ShortcutAction.allCases.filter { [.textEditing, .recognizedText, .selectionDimensions, .manualScroll].contains($0.scope) }
        for action in editorActions {
            guard assignments[action.rawValue] == nil, let binding = action.defaultBinding,
                  assignments.contains(where: { name, assignment in
                      guard let other = ShortcutAction(rawValue: name), other != .openLastArea else { return false }
                      return assignment.binding == binding && action.scope.legacyConflicts(with: other.scope)
                  }) else { continue }
            result = result.setting(preserve ? binding : nil, for: action)
        }
        return result
    }
    func validated() throws -> Self {
        guard version == 1 else { throw KeymapError.unsupportedVersion }
        var used: [ShortcutBinding: [ShortcutAction]] = [:]
        for action in ShortcutAction.allCases {
            guard let binding = binding(for: action) else { continue }
            guard binding.isValid else { throw KeymapError.invalidBinding }
            if (action.scope == .global || action.scope == .application) && !binding.hasCommandModifier {
                throw KeymapError.modifierRequired
            }
            if let previous = used[binding]?.first(where: { action.context.conflicts(with: $0.context) }) {
                throw KeymapError.conflict(previous, action)
            }
            used[binding, default: []].append(action)
        }
        return self
    }
    func globalBindings(background: Bool, inProgress: Bool) -> [ShortcutAction: ShortcutBinding] {
        let stop = inProgress ? binding(for: .stopCapture) : nil
        var bindings: [ShortcutAction: ShortcutBinding] = [:]
        if background {
            for action in ShortcutAction.allCases where action.context == .background {
                if let binding = binding(for: action), binding != stop { bindings[action] = binding }
            }
        }
        bindings[.stopCapture] = stop
        return bindings
    }
}

enum KeymapError: LocalizedError {
    case invalidBinding, modifierRequired, unsupportedVersion
    case conflict(ShortcutAction, ShortcutAction)
    case unavailable(ShortcutAction)
    var errorDescription: String? {
        switch self {
        case .invalidBinding: "Choose a key with optional Command, Control, Option, or Shift modifiers."
        case .modifierRequired: "App and system-wide shortcuts need Command, Control, or Option to avoid intercepting typing."
        case .unsupportedVersion: "This keyboard configuration was saved by a newer version of Karuto."
        case .conflict(let first, let second): "The same shortcut cannot be used for “\(first.title)” and “\(second.title)” in these contexts. Choose a different shortcut or clear one of these bindings."
        case .unavailable(let action): "The shortcut for \(action.title) could not be registered. Another app or macOS may already use it. Your saved shortcuts have not changed."
        }
    }
}

@MainActor
final class KeymapController {
    private let settings: AppSettings
    private let global: GlobalShortcut
    private(set) var configuration: KeymapConfiguration
    private(set) var isRecordingShortcut = false
    private var suspendedGlobalBindings: Set<ShortcutBinding> = []
    private var started = false
    private var background = true
    private var inProgress = false
    private var reportedRegistrationError: String?
    var onAction: ((ShortcutAction) -> Void)?
    var onChange: (() -> Void)?
    var onGlobalRegistrationChange: (() -> Void)?
    var onError: ((Error) -> Void)?

    init(settings: AppSettings, global: GlobalShortcut = GlobalShortcut()) {
        self.settings = settings
        self.global = global
        configuration = settings.keymap
        global.onAction = { [weak self] action in
            guard let self, !isRecordingShortcut else { return }
            onAction?(action)
        }
    }
    func start() throws {
        started = true
        guard !isRecordingShortcut else { return }
        try reconcileGlobalBindings()
    }
    func setGlobalContexts(background: Bool, inProgress: Bool) {
        self.background = background
        self.inProgress = inProgress
        guard started, !isRecordingShortcut else { return }
        do { try reconcileGlobalBindings() }
        catch { reportRegistrationError(error) }
    }
    private func reconcileGlobalBindings() throws {
        defer { onGlobalRegistrationChange?() }
        try global.replace(with: globalBindings(for: configuration), atomically: false)
        reportedRegistrationError = nil
    }
    private func globalBindings(for configuration: KeymapConfiguration) -> [ShortcutAction: ShortcutBinding] {
        configuration.globalBindings(background: background, inProgress: inProgress)
    }
    private func reportRegistrationError(_ error: Error) {
        let message = error.localizedDescription
        guard message != reportedRegistrationError else { return }
        reportedRegistrationError = message
        onError?(error)
    }
    var hasUnavailableGlobalShortcut: Bool {
        started && !isRecordingShortcut && globalBindings(for: configuration).keys.contains { !global.isRegistered($0) }
    }
    var activeCaptureShortcut: ShortcutBinding? { registeredGlobalBinding(for: .openCapture) }
    func registeredGlobalBinding(for action: ShortcutAction) -> ShortcutBinding? {
        global.isRegistered(action) ? configuration.binding(for: action) : nil
    }
    func update(action: ShortcutAction, binding: ShortcutBinding?) throws {
        try apply(configuration.setting(binding, for: action))
    }
    func resetDefaults() throws { try apply(KeymapConfiguration()) }
    private func apply(_ candidate: KeymapConfiguration) throws {
        let candidate = try candidate.validated()
        if started {
            let desired = globalBindings(for: candidate)
            // A saved edit must preserve working chords that the recorder temporarily released.
            var checks = desired.filter { suspendedGlobalBindings.contains($0.value) }
            for action in ShortcutAction.allCases where action.scope == .global {
                if let binding = candidate.binding(for: action), binding != configuration.binding(for: action) {
                    checks[action] = binding
                }
            }
            // Check changed chords before saving, even if their context is inactive.
            try global.replace(with: desired, checking: checks)
        }
        configuration = candidate
        settings.keymap = candidate
        isRecordingShortcut = false
        suspendedGlobalBindings.removeAll()
        if started {
            // Previously unavailable, unchanged chords cannot block an edit.
            do { try reconcileGlobalBindings() }
            catch { reportRegistrationError(error) }
        }
        onChange?()
    }
    func beginRecording() {
        guard !isRecordingShortcut else { return }
        suspendedGlobalBindings = Set(globalBindings(for: configuration).keys.compactMap(registeredGlobalBinding(for:)))
        isRecordingShortcut = true
        global.removeAll()
        onGlobalRegistrationChange?()
    }
    func endRecording() throws {
        guard isRecordingShortcut else { return }
        isRecordingShortcut = false
        suspendedGlobalBindings.removeAll()
        if started {
            do { try reconcileGlobalBindings() }
            catch { reportRegistrationError(error); throw error }
        }
    }
    func action(for event: NSEvent, in scope: ShortcutScope) -> ShortcutAction? {
        guard !isRecordingShortcut, scope != .global, let binding = ShortcutBinding(event: event) else { return nil }
        return configuration.action(for: binding, in: scope)
    }
    func shutdown() {
        global.shutdown()
        started = false
        reportedRegistrationError = nil
        isRecordingShortcut = false
        suspendedGlobalBindings.removeAll()
    }
}
