import AppKit

enum AppearancePreference: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"

    static let lightSurfaceColor = NSColor(srgbRed: 243 / 255, green: 239 / 255, blue: 232 / 255, alpha: 1)

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum AppIconPreference: String, CaseIterable {
    case system = "Follow System", light = "Light", dark = "Dark"
}


/// The last explicitly finalized area, independent of whether it was captured.
struct LastSelectedArea: Codable, Equatable {
    let displayID: UInt32
    let displayFrame: CGRect
    let rect: CGRect

    var isValid: Bool {
        [displayFrame, rect].allSatisfy { bounds in
            bounds.size.width >= 2 && bounds.size.height >= 2
                && [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite)
        } && displayFrame.contains(rect)
    }

    func target(in catalog: CaptureCatalog) -> CaptureTarget? {
        guard isValid, catalog.displays.contains(where: { $0.id == displayID && $0.frame == displayFrame }) else { return nil }
        return .area(displayID: displayID, rect: rect)
    }
}

@MainActor
final class AppSettings {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var firstLaunchStep: FirstLaunchStep {
        get { FirstLaunchStep(rawValue: defaults.string(forKey: "firstLaunchStep") ?? "") ?? .screenRecording }
        set { defaults.set(newValue.rawValue, forKey: "firstLaunchStep") }
    }
    var firstLaunchSetupDeferred: Bool {
        get { defaults.bool(forKey: "firstLaunchSetupDeferred") }
        set { defaults.set(newValue, forKey: "firstLaunchSetupDeferred") }
    }
    var appearance: AppearancePreference {
        get { AppearancePreference(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "appearance") }
    }
    var appIcon: AppIconPreference {
        get { AppIconPreference(rawValue: defaults.string(forKey: "appIcon") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "appIcon") }
    }
    var saveFolder: URL {
        get {
            if let path = defaults.string(forKey: "saveFolder") { return URL(fileURLWithPath: path, isDirectory: true) }
            return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Karuto", isDirectory: true)
        }
        set { defaults.set(newValue.path, forKey: "saveFolder") }
    }
    var autoSave: Bool {
        get { defaults.bool(forKey: "autoSave") }
        set { defaults.set(newValue, forKey: "autoSave") }
    }
    var autoSaveScrollingScreenshots: Bool {
        get { defaults.object(forKey: "autoSaveScrollingScreenshots") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoSaveScrollingScreenshots") }
    }
    func automaticallySaves(_ kind: ArtifactKind) -> Bool {
        kind == .video || autoSave
    }
    var autoCopyScreenshots: Bool {
        get { defaults.object(forKey: "autoCopyScreenshots") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoCopyScreenshots") }
    }
    var captureToolbarScale: Double {
        get { ToolbarScale.snapped(defaults.object(forKey: "captureToolbarScale") as? Double ?? 1) }
        set { defaults.set(ToolbarScale.snapped(newValue), forKey: "captureToolbarScale") }
    }
    var annotationPaletteScale: Double {
        get { ToolbarScale.snapped(defaults.object(forKey: "annotationPaletteScale") as? Double ?? 1) }
        set { defaults.set(ToolbarScale.snapped(newValue), forKey: "annotationPaletteScale") }
    }
    var previewAutoDismiss: Bool {
        get { defaults.bool(forKey: "previewAutoDismiss") }
        set { defaults.set(newValue, forKey: "previewAutoDismiss") }
    }
    var previewDismissDelay: TimeInterval {
        get {
            let value = (defaults.object(forKey: "previewDismissDelay") as? NSNumber)?.doubleValue ?? 5
            return value.isFinite ? min(300, max(1, value)) : 5
        }
        set { defaults.set(newValue.isFinite ? min(300, max(1, newValue)) : 5, forKey: "previewDismissDelay") }
    }
    var previewDismissInterval: TimeInterval? { previewAutoDismiss ? previewDismissDelay : nil }
    var instantCapture: Bool {
        get { defaults.bool(forKey: "instantCapture") }
        set { defaults.set(newValue, forKey: "instantCapture") }
    }
    var freezeDisplay: Bool {
        get { defaults.bool(forKey: "freezeDisplay") }
        set { defaults.set(newValue, forKey: "freezeDisplay") }
    }
    var lastSelectedArea: LastSelectedArea? {
        guard let data = defaults.data(forKey: "capture.lastSelectedArea") else { return nil }
        return try? JSONDecoder().decode(LastSelectedArea.self, from: data)
    }
    func rememberSelectedArea(_ rect: CGRect, on display: CaptureDisplay) {
        let area = LastSelectedArea(displayID: display.id, displayFrame: display.frame, rect: rect)
        guard area.isValid, let data = try? JSONEncoder().encode(area) else { return }
        defaults.set(data, forKey: "capture.lastSelectedArea")
    }
    func capturePreferences(for mode: CaptureMode) -> CaptureSessionPreferences {
        let prefix = "capture.\(mode.rawValue)"
        let region = CaptureRegion(rawValue: defaults.string(forKey: prefix + ".region") ?? "") ?? .area
        let delay = defaults.integer(forKey: prefix + ".delay")
        return CaptureSessionPreferences(
            region: region == .scrolling ? .area : region,
            delaySeconds: CaptureSessionPreferences.delays.contains(delay) ? delay : 0,
            instantCapture: mode == .snapshot ? instantCapture : defaults.bool(forKey: prefix + ".instant"),
            freezeDisplay: mode == .snapshot && freezeDisplay
        )
    }
    func saveCapturePreferences(_ preferences: CaptureSessionPreferences, for mode: CaptureMode) {
        let prefix = "capture.\(mode.rawValue)"
        // Scrolling belongs to the current overlay. Preserve the last regular region.
        if preferences.region != .scrolling {
            defaults.set(preferences.region.rawValue, forKey: prefix + ".region")
        }
        defaults.set(preferences.delaySeconds, forKey: prefix + ".delay")
        if mode == .snapshot {
            instantCapture = preferences.instantCapture
            freezeDisplay = preferences.freezeDisplay
        } else {
            defaults.set(preferences.instantCapture, forKey: prefix + ".instant")
        }
    }
    var automaticScrolling: Bool {
        get { defaults.object(forKey: "automaticScrolling") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "automaticScrolling") }
    }
    var includeShadow: Bool {
        get { defaults.object(forKey: "includeShadow") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "includeShadow") }
    }
    var recording: RecordingOptions {
        get {
            RecordingOptions(systemAudio: defaults.bool(forKey: "systemAudio"),
                             microphone: defaults.bool(forKey: "microphone"),
                             showsCursor: defaults.object(forKey: "showsCursor") as? Bool ?? true,
                             frameRate: RecordingFrameRate(rawValue: defaults.integer(forKey: "recordingFrameRate")) ?? .fps30,
                             videoBitrate: RecordingQuality(rawValue: defaults.integer(forKey: "recordingBitrate"))?.rawValue
                                 ?? RecordingQuality.standard.rawValue)
        }
        set {
            defaults.set(newValue.systemAudio, forKey: "systemAudio")
            defaults.set(newValue.microphone, forKey: "microphone")
            defaults.set(newValue.showsCursor, forKey: "showsCursor")
            defaults.set(newValue.frameRate.rawValue, forKey: "recordingFrameRate")
            defaults.set(newValue.videoBitrate, forKey: "recordingBitrate")
        }
    }
    var keymap: KeymapConfiguration {
        get {
            if let data = defaults.data(forKey: "keymap.v1"),
               let decoded = try? JSONDecoder().decode(KeymapConfiguration.self, from: data),
               let validated = try? decoded.adoptingNewDefaults().validated() { return validated }
            var configuration = KeymapConfiguration()
            // Preserve the old Control-Shift digit choice on first migration.
            if defaults.data(forKey: "keymap.v1") == nil,
               let legacy = defaults.object(forKey: "shortcutKey") as? Int,
               (0..<128).contains(legacy) {
                let binding = ShortcutBinding(keyCode: UInt16(legacy), modifiers: [.control, .shift])
                if binding.isValid { configuration = configuration.setting(binding, for: .openCapture) }
            }
            return configuration
        }
        set {
            guard let validated = try? newValue.validated(),
                  let data = try? JSONEncoder().encode(validated.preservingSharedDefaults()) else { return }
            defaults.set(data, forKey: "keymap.v1")
        }
    }
}
