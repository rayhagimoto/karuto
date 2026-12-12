import AppKit
import Carbon
import Testing
@testable import Karuto

@MainActor
struct KeymapTests {
    @Test func directOpenShortcutsAreUnassignedAndLaunchTheirRequestedSelection() throws {
        let fixture = Fixture()
        let controller = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        let ui = CaptureUIController(settings: fixture.settings)
        ui.loadPreferences(mode: .screenRecording, region: .window)
        let launches: [(ShortcutAction, CaptureMode, CaptureRegion)] = [
            (.openAreaCapture, .snapshot, .area), (.openWindowCapture, .snapshot, .window),
            (.openFullscreenCapture, .snapshot, .fullscreen), (.openScrollingCapture, .snapshot, .scrolling),
            (.openScreenRecording, .screenRecording, .window)
        ]
        try controller.start()
        defer { controller.shutdown() }
        var dispatched: ShortcutAction?
        controller.onAction = { action in
            dispatched = action
            if let launch = action.overlayLaunch { ui.loadPreferences(mode: launch.mode, region: launch.region) }
        }
        for (index, launch) in launches.enumerated() {
            let (action, mode, region) = launch
            #expect(action.scope == .global)
            #expect(controller.configuration.binding(for: action) == nil)
            let binding = ShortcutBinding(keyCode: UInt16(index), modifiers: [.command, .option])
            try controller.update(action: action, binding: binding)
            let id = try #require(fixture.backend.bindings.first { $0.value == binding }?.key)
            fixture.backend.onPress?(id)
            #expect(dispatched == action)
            #expect(ui.mode == mode)
            #expect(ui.selectedRegion == region)
            #expect(fixture.settings.keymap.binding(for: action) == binding)
        }
        ui.loadPreferences()
        #expect(ui.mode == .snapshot)
        #expect(ui.selectedRegion == .fullscreen)
    }

    @Test func defaultsUnassignmentAndNewActionsSurviveRoundTrip() throws {
        let defaults = KeymapConfiguration()
        #expect(defaults.binding(for: .preferences) == ShortcutBinding(keyCode: 43, modifiers: .command))
        #expect(defaults.binding(for: .toggleInstantCapture) == nil)
        #expect(defaults.binding(for: .toggleFreezeDisplay) == nil)
        let edited = defaults.setting(nil, for: .confirmCapture)
        let decoded = try JSONDecoder().decode(KeymapConfiguration.self, from: JSONEncoder().encode(edited))
        #expect(decoded.binding(for: .confirmCapture) == nil)
        #expect(decoded.binding(for: .cancelCapture) == defaults.binding(for: .cancelCapture))
        #expect(try decoded.validated() == edited)
    }

    @Test func existingCustomBindingsWinOverNewEditorDefaults() throws {
        let fixture = Fixture()
        let recall = try #require(ShortcutAction.selectLastArea.defaultBinding)
        let old = KeymapConfiguration().setting(recall, for: .areaMode)
        fixture.defaults.set(try JSONEncoder().encode(old), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .selectLastArea) == nil)
        #expect(fixture.settings.keymap.binding(for: .areaMode) == recall)
        #expect(fixture.settings.keymap.binding(for: .undoAnnotation) == ShortcutAction.undoAnnotation.defaultBinding)
    }

    @Test func numberKeysSelectOverlayRegionsAndRespectExistingAssignments() throws {
        let fixture = Fixture()
        let keys: [(Int, ShortcutAction)] = [
            (kVK_ANSI_1, .areaMode), (kVK_ANSI_2, .fullscreenMode),
            (kVK_ANSI_3, .windowMode), (kVK_ANSI_4, .scrollingMode)
        ]
        let defaults = try fixture.settings.keymap.validated()
        for (key, action) in keys {
            let binding = ShortcutBinding(keyCode: UInt16(key), modifiers: [])
            #expect(defaults.action(for: binding, in: .overlay) == action)
            #expect(defaults.action(for: binding, in: .global) == nil)
        }
        let one = ShortcutBinding(keyCode: UInt16(kVK_ANSI_1), modifiers: [])
        let existing = defaults.setting(one, for: .toggleInstantCapture).setting(nil, for: .scrollingMode)
        fixture.defaults.set(try JSONEncoder().encode(existing), forKey: "keymap.v1")
        let migrated = fixture.settings.keymap
        #expect(migrated.action(for: one, in: .overlay) == .toggleInstantCapture)
        #expect(migrated.binding(for: .areaMode) == nil)
        #expect(migrated.binding(for: .scrollingMode) == nil)
        #expect(migrated.binding(for: .fullscreenMode) == defaults.binding(for: .fullscreenMode))
    }

    @Test func copyAndSaveDefaultsRespectExistingBindingsAndExplicitClears() throws {
        let fixture = Fixture()
        let copy = ShortcutBinding(keyCode: 8, modifiers: .command)
        let save = ShortcutBinding(keyCode: 1, modifiers: .command)
        #expect(fixture.settings.keymap.binding(for: .copyScreenshot) == copy)
        #expect(fixture.settings.keymap.binding(for: .saveScreenshot) == save)
        let old = KeymapConfiguration().setting(copy, for: .previousArea).setting(save, for: .confirmCapture)
        fixture.defaults.set(try JSONEncoder().encode(old), forKey: "keymap.v1")
        let migrated = fixture.settings.keymap
        #expect(migrated.binding(for: .copyScreenshot) == nil)
        #expect(migrated.binding(for: .saveScreenshot) == nil)
        #expect(migrated.binding(for: .previousArea) == copy)
        #expect(migrated.binding(for: .confirmCapture) == save)
        let replacement = ShortcutBinding(keyCode: 7, modifiers: [.option, .command])
        fixture.settings.keymap = migrated.setting(replacement, for: .copyScreenshot).setting(nil, for: .saveScreenshot)
        let reopened = AppSettings(defaults: fixture.defaults).keymap
        #expect(reopened.binding(for: .copyScreenshot) == replacement)
        #expect(reopened.binding(for: .saveScreenshot) == nil)
    }

    @Test func OCRDefaultPreservesCustomAndClearedShortcuts() throws {
        let fixture = Fixture()
        let o = ShortcutBinding(keyCode: 31, modifiers: [])
        #expect(fixture.settings.keymap.binding(for: .toggleOCR) == o)
        let existing = KeymapConfiguration().setting(o, for: .windowMode)
        fixture.defaults.set(try JSONEncoder().encode(existing), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .windowMode) == o)
        #expect(fixture.settings.keymap.binding(for: .toggleOCR) == nil)
        fixture.settings.keymap = KeymapConfiguration().setting(nil, for: .toggleOCR)
        #expect(fixture.settings.keymap.binding(for: .toggleOCR) == nil)
    }

    @Test(arguments: [(ShortcutAction.toggleCaptureMode, UInt16(50)), (.toggleToolbarVisibility, UInt16(48))])
    func overlayToggleDefaultsRespectExistingBindingsAndExplicitClears(action: ShortcutAction, keyCode: UInt16) throws {
        let fixture = Fixture()
        let binding = ShortcutBinding(keyCode: keyCode, modifiers: [])
        #expect(action.scope == .overlay)
        #expect(fixture.settings.keymap.binding(for: action) == binding)
        let existing = KeymapConfiguration().setting(binding, for: .windowMode)
        fixture.defaults.set(try JSONEncoder().encode(existing), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .windowMode) == binding)
        #expect(fixture.settings.keymap.binding(for: action) == nil)
        fixture.settings.keymap = KeymapConfiguration().setting(nil, for: action)
        #expect(fixture.settings.keymap.binding(for: action) == nil)
    }

    @Test func duplicateAcrossScopesAndUnsafeGlobalBindingAreRejected() throws {
        let defaults = KeymapConfiguration()
        let appChord = try #require(defaults.binding(for: .preferences))
        #expect(throws: KeymapError.self) { try defaults.setting(appChord, for: .areaMode).validated() }
        #expect(throws: KeymapError.self) { try defaults.setting(ShortcutBinding(keyCode: 0, modifiers: []), for: .openCapture).validated() }
        #expect(throws: KeymapError.self) { try defaults.setting(ShortcutBinding(keyCode: 55, modifiers: .command), for: .areaMode).validated() }
        var future = defaults; future.version = 99
        #expect(throws: KeymapError.self) { try future.validated() }
    }

    @Test func textShortcutsCanOverrideApplicationChordsButNotGlobalChords() throws {
        let fixture = Fixture()
        let close = ShortcutBinding(keyCode: 13, modifiers: .command)
        let keymap = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        try keymap.update(action: .alignTextLeft, binding: close)
        let reopened = AppSettings(defaults: fixture.defaults).keymap
        #expect(reopened.action(for: close, in: .textEditing) == .alignTextLeft)
        #expect(reopened.action(for: close, in: .application) == .closePreferences)
        #expect(throws: KeymapError.self) { try keymap.update(action: .alignTextCenter, binding: close) }
        #expect(throws: KeymapError.self) { try keymap.update(action: .previousArea, binding: close) }
        let alignRight = try #require(ShortcutAction.alignTextRight.defaultBinding)
        let old = KeymapConfiguration().setting(alignRight, for: .previousArea)
        fixture.defaults.set(try JSONEncoder().encode(old), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .alignTextRight) == nil)
        #expect(fixture.settings.keymap.binding(for: .previousArea) == alignRight)
    }

    @Test func auditedShortcutsHaveTheirOwnConfigurableContexts() throws {
        let fixture = Fixture()
        let down = ShortcutBinding(keyCode: 125, modifiers: [])
        let tab = ShortcutBinding(keyCode: 48, modifiers: [])
        let commandC = ShortcutBinding(keyCode: 8, modifiers: .command)
        let defaults = try fixture.settings.keymap.validated()
        #expect(defaults.action(for: down, in: .manualScroll) == .scrollDown)
        #expect(defaults.action(for: down, in: .overlay) == .nextToolbarGroup)
        #expect(defaults.action(for: tab, in: .selectionDimensions) == .nextDimensionField)
        #expect(defaults.action(for: tab, in: .overlay) == .toggleToolbarVisibility)
        #expect(defaults.action(for: commandC, in: .recognizedText) == .copyRecognizedTextSelection)
        #expect(defaults.action(for: commandC, in: .textEditing) == .copyText)
        let old = defaults.setting(down, for: .areaMode)
        fixture.defaults.set(try JSONEncoder().encode(old), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .nextToolbarGroup) == nil)
        #expect(fixture.settings.keymap.binding(for: .areaMode) == down)
        #expect(fixture.settings.keymap.binding(for: .scrollDown) == down)
    }

    @Test func shortcutSearchFiltersRowsByFuzzyNameGroupAndBinding() throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        let keymap = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        let view = KeymapSettingsView(keymap: keymap)
        view.frame = CGRect(x: 0, y: 0, width: 620, height: 500)
        let search = try #require(view.subviews.compactMap { $0 as? NSSearchField }.first)
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        func visible(_ view: NSView) -> [NSView] {
            guard !view.isHidden else { return [] }
            return [view] + view.subviews.flatMap(visible)
        }
        func records() -> [String] {
            visible(document).compactMap { ($0 as? NSButton)?.accessibilityLabel() }.filter { $0.hasPrefix("Record shortcut for ") }
        }
        func filter(_ query: String) throws {
            search.stringValue = query
            let action = try #require(search.action)
            #expect(NSApp.sendAction(action, to: search.target, from: search))
            view.layoutSubtreeIfNeeded()
        }
        view.layoutSubtreeIfNeeded()
        let fullHeight = document.frame.height
        #expect(records().count == ShortcutAction.allCases.count)
        try filter("algn lft")
        #expect(records() == ["Record shortcut for Align text left"])
        #expect(document.frame.height < fullHeight)
        try filter("next control")
        #expect(records().contains("Record shortcut for Next control in toolbar group"))
        try filter("manual scrolling capture")
        #expect(records() == ["Record shortcut for Scroll up during manual capture", "Record shortcut for Scroll down during manual capture"])
        try keymap.update(action: .alignTextLeft, binding: ShortcutBinding(keyCode: 13, modifiers: .command))
        try filter("cmd+w")
        #expect(records() == ["Record shortcut for Close Preferences", "Record shortcut for Align text left"])
        try keymap.update(action: .alignTextLeft, binding: nil)
        view.refresh()
        #expect(records() == ["Record shortcut for Close Preferences"])
        try filter("zzzzqqqq")
        #expect(records().isEmpty)
        #expect(visible(document).contains { ($0 as? NSTextField)?.stringValue == "No matching shortcuts" })
        try filter("")
        #expect(records().count == ShortcutAction.allCases.count)
        #expect(document.frame.height == fullHeight)
    }

    @Test func legacyMigrationAndCorruptStorageNeverTrapOrLoseExplicitClear() throws {
        let fixture = Fixture()
        fixture.defaults.set(21, forKey: "shortcutKey")
        #expect(fixture.settings.keymap.binding(for: .openCapture) == ShortcutBinding(keyCode: 21, modifiers: [.control, .shift]))
        fixture.settings.keymap = fixture.settings.keymap.setting(nil, for: .openCapture)
        #expect(AppSettings(defaults: fixture.defaults).keymap.binding(for: .openCapture) == nil)
        fixture.defaults.set(Data("not JSON".utf8), forKey: "keymap.v1")
        #expect(fixture.settings.keymap == KeymapConfiguration())
        fixture.defaults.removeObject(forKey: "keymap.v1")
        fixture.defaults.set(-1, forKey: "shortcutKey")
        #expect(fixture.settings.keymap == KeymapConfiguration())
        fixture.defaults.set(Int.max, forKey: "shortcutKey")
        #expect(fixture.settings.keymap == KeymapConfiguration())
    }

    @Test func normalizationAndExactScopesAvoidRepeatOrDuplicateDispatch() throws {
        let fixture = Fixture()
        let controller = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.capsLock, .numericPad], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 76))
        #expect(controller.action(for: enter, in: .overlay) == .confirmCapture)
        #expect(controller.action(for: enter, in: .application) == nil)
        #expect(controller.action(for: enter, in: .global) == nil)
        let repeatEvent = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: true, keyCode: 36))
        #expect(controller.action(for: repeatEvent, in: .overlay) == nil)
        try controller.update(action: .confirmCapture, binding: nil)
        #expect(controller.action(for: enter, in: .overlay) == nil)
        controller.beginRecording()
        #expect(controller.action(for: enter, in: .overlay) == nil)
        try controller.endRecording()
    }

    @Test func failedReplacementKeepsOldBindingsAndDispatch() throws {
        let backend = FakeBackend()
        let registry = GlobalShortcut(backend: backend)
        let original = ShortcutBinding(keyCode: 19, modifiers: [.control, .shift])
        let addition = ShortcutBinding(keyCode: 20, modifiers: [.control, .shift])
        let unavailable = ShortcutBinding(keyCode: 21, modifiers: [.control, .shift])
        try registry.replace(with: [.openCapture: original])
        let oldIDs = backend.bindings
        backend.denied.insert(unavailable)
        #expect(throws: KeymapError.self) {
            try registry.replace(with: [.openCapture: addition, .previousArea: unavailable])
        }
        #expect(backend.bindings == oldIDs)
        var actions: [ShortcutAction] = []
        registry.onAction = { actions.append($0) }
        backend.onPress?(try #require(oldIDs.keys.first))
        #expect(actions == [.openCapture])
        // Moving an existing chord to a different action needs no new registration.
        try registry.replace(with: [.previousArea: original])
        #expect(backend.bindings == oldIDs)
        backend.onPress?(try #require(oldIDs.keys.first))
        #expect(actions == [.openCapture, .previousArea])
        registry.shutdown()
        #expect(backend.bindings.isEmpty)
    }

    @Test func failedStartupStillRegistersSubsequentEditsAndNeverSavesFailedEdits() throws {
        let fixture = Fixture()
        let controller = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        let initial = try #require(controller.configuration.binding(for: .openCapture))
        fixture.backend.denied.insert(initial)
        #expect(throws: KeymapError.self) { try controller.start() }
        let replacement = ShortcutBinding(keyCode: 20, modifiers: [.control, .shift])
        try controller.update(action: .openCapture, binding: replacement)
        #expect(fixture.backend.bindings.values.contains(replacement))
        #expect(fixture.settings.keymap.binding(for: .openCapture) == replacement)
        #expect(throws: KeymapError.self) { try controller.update(action: .openCapture, binding: initial) }
        #expect(controller.configuration.binding(for: .openCapture) == replacement)
        #expect(fixture.settings.keymap.binding(for: .openCapture) == replacement)
        #expect(fixture.backend.bindings.values.contains(replacement))
        controller.shutdown()
    }

    @Test func recordingSuspendsGlobalsAndRestoresOrReportsConflict() throws {
        let fixture = Fixture()
        let controller = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        try controller.start()
        let oldBinding = try #require(controller.configuration.binding(for: .openCapture))
        controller.beginRecording()
        #expect(controller.isRecordingShortcut)
        #expect(fixture.backend.bindings.isEmpty)
        try controller.endRecording()
        #expect(!controller.isRecordingShortcut)
        #expect(fixture.backend.bindings.values.contains(oldBinding))
        controller.beginRecording()
        fixture.backend.denied.insert(oldBinding)
        var errors = 0
        controller.onError = { _ in errors += 1 }
        #expect(throws: KeymapError.self) { try controller.endRecording() }
        #expect(!controller.isRecordingShortcut)
        #expect(errors == 1)
        #expect(controller.configuration.binding(for: .openCapture) == oldBinding)
        let replacement = ShortcutBinding(keyCode: 20, modifiers: [.control, .shift])
        controller.beginRecording()
        try controller.update(action: .openCapture, binding: replacement)
        #expect(!controller.isRecordingShortcut)
        #expect(fixture.backend.bindings.values.contains(replacement))
        controller.shutdown()
    }

    @MainActor
    private final class Fixture {
        let suite = "KarutoTests.Keymap." + UUID().uuidString
        let defaults: UserDefaults
        let settings: AppSettings
        let backend = FakeBackend()
        init() {
            defaults = UserDefaults(suiteName: suite)!
            settings = AppSettings(defaults: defaults)
        }
        isolated deinit { defaults.removePersistentDomain(forName: suite) }
    }
    @MainActor
    private final class FakeBackend: GlobalHotKeyBackend {
        var onPress: ((UInt32) -> Void)?
        var bindings: [UInt32: ShortcutBinding] = [:]
        var denied: Set<ShortcutBinding> = []
        func register(_ binding: ShortcutBinding, id: UInt32) -> Bool {
            guard !denied.contains(binding), !bindings.values.contains(binding) else { return false }
            bindings[id] = binding
            return true
        }
        func unregister(id: UInt32) { bindings.removeValue(forKey: id) }
        func shutdown() { bindings.removeAll() }
    }
}
