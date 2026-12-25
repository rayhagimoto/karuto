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
        #expect(defaults.binding(for: .openLastArea) == nil)
        #expect(ShortcutAction.openLastArea.scope == .global)
        #expect(ShortcutAction.openLastArea.overlayLaunch?.mode == .snapshot)
        #expect(ShortcutAction.openLastArea.overlayLaunch?.region == nil)
        #expect(ShortcutAction.openLastArea.rawValue == "openLastArea")
        let recall = ShortcutBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .shift])
        let edited = defaults.setting(nil, for: .confirmCapture).setting(recall, for: .openLastArea)
        let decoded = try JSONDecoder().decode(KeymapConfiguration.self, from: JSONEncoder().encode(edited))
        #expect(decoded.binding(for: .confirmCapture) == nil)
        #expect(decoded.binding(for: .cancelCapture) == defaults.binding(for: .cancelCapture))
        #expect(decoded.binding(for: .openLastArea) == recall)
        #expect(decoded.adoptingNewDefaults().binding(for: .alignTextRight) == recall)
        #expect(try decoded.adoptingNewDefaults().validated() == edited)
    }

    @Test func existingCustomBindingsWinOverNewEditorDefaults() throws {
        let fixture = Fixture()
        let recall = try #require(ShortcutAction.selectLastArea.defaultBinding)
        let old = KeymapConfiguration().setting(recall, for: .toggleFreezeDisplay)
        fixture.defaults.set(try JSONEncoder().encode(old), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .selectLastArea) == nil)
        #expect(fixture.settings.keymap.binding(for: .toggleFreezeDisplay) == recall)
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
            #expect(defaults.overlayAction(for: binding, mode: .snapshot, hasSelection: false) == action)
            #expect(defaults.overlayAction(for: binding, mode: .screenRecording, hasSelection: false) == (action == .scrollingMode ? nil : action))
        }
        let one = ShortcutBinding(keyCode: UInt16(kVK_ANSI_1), modifiers: [])
        let existing = defaults.setting(one, for: .toggleInstantCapture).setting(nil, for: .scrollingMode)
        fixture.defaults.set(try JSONEncoder().encode(existing), forKey: "keymap.v1")
        let migrated = fixture.settings.keymap
        #expect(migrated.overlayAction(for: one, mode: .snapshot, hasSelection: false) == .toggleInstantCapture)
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
        let legacy = #"""
        {"version":1,"assignments":{
          "previousArea":{"binding":{"keyCode":8,"modifiers":\#(NSEvent.ModifierFlags.command.rawValue)}},
          "confirmCapture":{"binding":{"keyCode":1,"modifiers":\#(NSEvent.ModifierFlags.command.rawValue)}}
        }}
        """#
        fixture.defaults.set(Data(legacy.utf8), forKey: "keymap.v1")
        let migrated = fixture.settings.keymap
        #expect(migrated.binding(for: .copyScreenshot) == nil)
        #expect(migrated.binding(for: .saveScreenshot) == nil)
        #expect(migrated.binding(for: .previousArea) == copy)
        #expect(migrated.binding(for: .confirmCapture) == save)
        #expect(migrated.overlayAction(for: save, mode: .snapshot, hasSelection: true) == .confirmCapture)
        let replacement = ShortcutBinding(keyCode: 7, modifiers: [.option, .command])
        fixture.settings.keymap = migrated.setting(replacement, for: .copyScreenshot).setting(nil, for: .saveScreenshot)
        let reopened = AppSettings(defaults: fixture.defaults).keymap
        #expect(reopened.binding(for: .copyScreenshot) == replacement)
        #expect(reopened.binding(for: .saveScreenshot) == nil)
    }

    @Test func newlySharedDefaultAndUnknownAssignmentSurviveSettingsEditAndReload() throws {
        let fixture = Fixture()
        let modifier = NSEvent.ModifierFlags.command.rawValue
        let legacy = #"""
        {"version":1,"assignments":{"futureAction":{"binding":{"keyCode":1,"modifiers":\#(modifier)}}}}
        """#
        fixture.defaults.set(Data(legacy.utf8), forKey: "keymap.v1")
        let controller = KeymapController(settings: fixture.settings, global: GlobalShortcut(backend: fixture.backend))
        let save = try #require(ShortcutAction.saveScreenshot.defaultBinding)
        try controller.update(action: .confirmCapture, binding: save)
        let reopened = AppSettings(defaults: fixture.defaults).keymap
        #expect(reopened.version == 1)
        #expect(reopened.binding(for: .confirmCapture) == save)
        #expect(reopened.binding(for: .saveScreenshot) == save)
        #expect(reopened.overlayAction(for: save, mode: .snapshot, hasSelection: true) == .saveScreenshot)
        let data = try #require(fixture.defaults.data(forKey: "keymap.v1"))
        let document = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let assignments = try #require(document?["assignments"] as? [String: [String: [String: Int]]])
        #expect(assignments["saveScreenshot"]?["binding"]?["keyCode"] == Int(save.keyCode))
        #expect(assignments["futureAction"]?["binding"] == ["keyCode": 1, "modifiers": Int(modifier)])
        try controller.update(action: .saveScreenshot, binding: nil)
        #expect(AppSettings(defaults: fixture.defaults).keymap.binding(for: .saveScreenshot) == nil)
    }

    @Test func OCRDefaultPreservesCustomAndClearedShortcuts() throws {
        let fixture = Fixture()
        let o = ShortcutBinding(keyCode: 31, modifiers: [])
        #expect(fixture.settings.keymap.binding(for: .toggleOCR) == o)
        let existing = KeymapConfiguration().setting(o, for: .toggleFreezeDisplay)
        fixture.defaults.set(try JSONEncoder().encode(existing), forKey: "keymap.v1")
        #expect(fixture.settings.keymap.binding(for: .toggleFreezeDisplay) == o)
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

    @Test func simultaneousApplicationChordsAndUnsafeBindingsAreRejected() throws {
        let defaults = KeymapConfiguration()
        let appChord = try #require(defaults.binding(for: .preferences))
        for action in [ShortcutAction.openLastArea, .stopCapture, .areaMode, .recordingMode, .copyScreenshot, .snapshotMode] {
            #expect(throws: KeymapError.self) { try defaults.setting(appChord, for: action).validated() }
        }
        let unsafe = ShortcutBinding(keyCode: UInt16(kVK_ANSI_A), modifiers: .shift)
        for action in [ShortcutAction.openLastArea, .stopCapture, .quit] {
            #expect(throws: KeymapError.self) { try defaults.setting(unsafe, for: action).validated() }
        }
        #expect(throws: KeymapError.self) { try defaults.setting(ShortcutBinding(keyCode: 55, modifiers: .command), for: .areaMode).validated() }
        var future = defaults; future.version = 99
        #expect(throws: KeymapError.self) { try future.validated() }
    }

    @Test func textShortcutsCanReuseApplicationAndBackgroundChords() throws {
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
        fixture.settings.keymap = old
        #expect(fixture.settings.keymap.binding(for: .alignTextRight) == alignRight)
        fixture.settings.keymap = old.setting(nil, for: .alignTextRight)
        #expect(fixture.settings.keymap.binding(for: .alignTextRight) == nil)
    }

    @Test func oneChordCanLaunchStopAndResolveByOverlayContext() throws {
        let chord = ShortcutBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .shift])
        let actions: [ShortcutAction] = [.openLastArea, .stopCapture, .cancelCapture, .recordingMode, .undoAnnotation, .snapshotMode]
        let assigned = actions.reduce(KeymapConfiguration()) { $0.setting(chord, for: $1) }
        let keymap = try assigned.preservingSharedDefaults().adoptingNewDefaults().validated()
        for action in actions { #expect(keymap.binding(for: action) == chord) }
        #expect(keymap.action(for: chord, in: .textEditing) == .alignTextRight)
        #expect(keymap.overlayAction(for: chord, mode: .snapshot, hasSelection: true) == .undoAnnotation)
        #expect(keymap.overlayAction(for: chord, mode: .snapshot, hasSelection: false) == .recordingMode)
        #expect(keymap.overlayAction(for: chord, mode: .screenRecording, hasSelection: true) == .snapshotMode)
        #expect(keymap.setting(nil, for: .snapshotMode).overlayAction(for: chord, mode: .screenRecording, hasSelection: true) == .cancelCapture)
        #expect(keymap.setting(nil, for: .recordingMode).overlayAction(for: chord, mode: .snapshot, hasSelection: false) == .cancelCapture)
        #expect(keymap.globalBindings(background: true, inProgress: false)[.openLastArea] == chord)
        #expect(keymap.globalBindings(background: true, inProgress: false)[.stopCapture] == nil)
        #expect(keymap.globalBindings(background: false, inProgress: true) == [.stopCapture: chord])
        #expect(keymap.globalBindings(background: false, inProgress: false).isEmpty)
        let concurrent = keymap.globalBindings(background: true, inProgress: true)
        #expect(concurrent[.openLastArea] == nil)
        #expect(concurrent[.stopCapture] == chord)
        #expect(concurrent[.openCapture] == ShortcutAction.openCapture.defaultBinding)
    }

    @Test(arguments: [(ShortcutAction.recordingMode, CaptureMode.snapshot), (.snapshotMode, .screenRecording)])
    func directModeShortcutsOnlySwitchFromTheOtherMode(action: ShortcutAction, from mode: CaptureMode) throws {
        let chord = ShortcutBinding(keyCode: UInt16(kVK_ANSI_Y), modifiers: [])
        let keymap = try KeymapConfiguration().setting(chord, for: action).validated()
        let destination: CaptureMode = mode == .snapshot ? .screenRecording : .snapshot
        #expect(keymap.overlayAction(for: chord, mode: mode, hasSelection: false) == action)
        #expect(keymap.overlayAction(for: chord, mode: destination, hasSelection: true) == nil)
    }

    @Test func sameTierAndManualScrollStopCollisionsAreRejected() throws {
        let chord = ShortcutBinding(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command)
        let defaults = KeymapConfiguration()
        let collisions: [(ShortcutAction, ShortcutAction)] = [
            (.openLastArea, .previousArea), (.confirmCapture, .cancelCapture), (.toggleOCR, .recordingMode),
            (.undoAnnotation, .copyScreenshot), (.alignTextLeft, .finishText), (.stopCapture, .scrollDown)
        ]
        for (first, second) in collisions {
            let assigned = defaults.setting(chord, for: first)
            #expect(throws: KeymapError.self) { try assigned.setting(chord, for: second).validated() }
            let reassigned = try assigned.setting(nil, for: first).setting(chord, for: second).validated()
            #expect(reassigned.binding(for: first) == nil)
            #expect(reassigned.binding(for: second) == chord)
        }
    }

    @Test(arguments: [ShortcutAction.previousArea, .restoreCapture])
    func overlayFallbackPrioritizesStopOnlyWhileRecording(action: ShortcutAction) throws {
        let chord = ShortcutBinding(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command)
        let keymap = try KeymapConfiguration().setting(chord, for: action).setting(chord, for: .stopCapture).validated()
        #expect(keymap.overlayAction(for: chord, mode: .snapshot, hasSelection: true) == nil)
        #expect(keymap.overlayFallback(for: chord, recordingBusy: false) == action)
        #expect(keymap.overlayFallback(for: chord, recordingBusy: true) == .stopCapture)
        #expect(keymap.setting(nil, for: action).overlayFallback(for: chord, recordingBusy: false) == .stopCapture)
        #expect(keymap.setting(nil, for: .stopCapture).overlayFallback(for: chord, recordingBusy: true) == action)
        let backgroundOnly = KeymapConfiguration().setting(chord, for: .openLastArea)
        #expect(backgroundOnly.overlayFallback(for: chord, recordingBusy: false) == nil)
    }

    @Test func auditedShortcutsHaveTheirOwnConfigurableContexts() throws {
        let fixture = Fixture()
        let down = ShortcutBinding(keyCode: 125, modifiers: [])
        let tab = ShortcutBinding(keyCode: 48, modifiers: [])
        let commandC = ShortcutBinding(keyCode: 8, modifiers: .command)
        let defaults = try fixture.settings.keymap.validated()
        #expect(defaults.action(for: down, in: .manualScroll) == .scrollDown)
        #expect(defaults.overlayAction(for: down, mode: .snapshot, hasSelection: false) == .nextToolbarGroup)
        #expect(defaults.action(for: tab, in: .selectionDimensions) == .nextDimensionField)
        #expect(defaults.overlayAction(for: tab, mode: .snapshot, hasSelection: false) == .toggleToolbarVisibility)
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
        let groups = ["Background", "Capture in progress", "While Karuto is active", "All overlays", "Snapshot overlay",
                      "Snapshot selection", "Recording overlay", "Annotation text editor", "Recognized text", "Selection dimensions",
                      "Manual scrolling capture"]
        let groupLabels = visible(document).compactMap { ($0 as? NSTextField)?.stringValue }.filter(groups.contains)
        #expect(groupLabels == groups)
        try filter("snapshot overlay")
        #expect(records().contains("Record shortcut for Toggle OCR for this session"))
        #expect(!records().contains("Record shortcut for Open with Last Selection"))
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
