import AppKit
import Carbon
import Testing
@testable import Karuto

@MainActor
struct GlobalShortcutContextTests {
    private let recall = ShortcutBinding(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .shift])
    private let stop = ShortcutBinding(keyCode: UInt16(kVK_ANSI_X), modifiers: [.control, .option])

    @Test func sharedChordRemapsInPlaceWhileRecordingAndSuspendsForOverlayInput() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        try keymap.update(action: .openLastArea, binding: recall)
        try keymap.update(action: .stopCapture, binding: recall)
        try keymap.start()
        let sharedID = try #require(fixture.backend.id(for: recall))
        let snapshot = try #require(keymap.activeCaptureShortcut)
        let snapshotID = try #require(fixture.backend.id(for: snapshot))
        var actions: [ShortcutAction] = []
        keymap.onAction = { actions.append($0) }

        fixture.backend.onPress?(sharedID)
        #expect(actions == [.openLastArea])
        #expect(actions.last?.overlayLaunch?.mode == .snapshot)
        #expect(actions.last?.overlayLaunch?.region == nil)
        #expect(keymap.registeredGlobalBinding(for: .stopCapture) == nil)
        #expect(keymap.configuration.binding(for: .alignTextRight) == recall)

        keymap.setGlobalContexts(background: true, inProgress: true)
        #expect(fixture.backend.id(for: recall) == sharedID)
        #expect(fixture.backend.id(for: snapshot) == snapshotID)
        #expect(keymap.registeredGlobalBinding(for: .openLastArea) == nil)
        fixture.backend.onPress?(sharedID)
        fixture.backend.onPress?(snapshotID)
        #expect(actions == [.openLastArea, .stopCapture, .openCapture])

        keymap.setGlobalContexts(background: false, inProgress: true)
        #expect(fixture.backend.bindings == [sharedID: recall])
        fixture.backend.onPress?(snapshotID)
        #expect(actions.count == 3)

        keymap.setGlobalContexts(background: false, inProgress: false)
        #expect(fixture.backend.bindings.isEmpty)
        fixture.backend.onPress?(sharedID)
        #expect(actions.count == 3)
        keymap.setGlobalContexts(background: true, inProgress: false)
        fixture.backend.onPress?(try #require(fixture.backend.id(for: recall)))
        #expect(actions.last == .openLastArea)
    }

    @Test func failedTransitionDropsObsoleteAndKeepsWorkingBindingsUntilRetry() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        try keymap.update(action: .openLastArea, binding: recall)
        try keymap.update(action: .stopCapture, binding: stop)
        keymap.setGlobalContexts(background: false, inProgress: true)
        try keymap.start()
        let obsoleteID = try #require(fixture.backend.id(for: stop))
        let snapshot = try #require(keymap.configuration.binding(for: .openCapture))
        var actions: [ShortcutAction] = []
        var errors: [String] = []
        keymap.onAction = { actions.append($0) }
        keymap.onError = { errors.append($0.localizedDescription) }
        fixture.backend.denied.insert(recall)

        keymap.setGlobalContexts(background: true, inProgress: false)
        let snapshotID = try #require(fixture.backend.id(for: snapshot))
        #expect(fixture.backend.bindings == [snapshotID: snapshot])
        #expect(keymap.hasUnavailableGlobalShortcut)
        fixture.backend.onPress?(obsoleteID)
        fixture.backend.onPress?(snapshotID)
        #expect(actions == [.openCapture])
        #expect(errors == [KeymapError.unavailable(.openLastArea).localizedDescription])

        keymap.setGlobalContexts(background: true, inProgress: false)
        #expect(errors.count == 1)
        fixture.backend.denied.remove(recall)
        keymap.setGlobalContexts(background: true, inProgress: false)
        #expect(!keymap.hasUnavailableGlobalShortcut)
        #expect(fixture.backend.id(for: snapshot) == snapshotID)
        #expect(fixture.backend.id(for: recall) != nil)
        #expect(fixture.settings.keymap.binding(for: .openLastArea) == recall)
    }

    @Test func recordingShortcutSuspendsAcrossTransitionsAndFailedSave() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        try keymap.update(action: .stopCapture, binding: stop)
        try keymap.start()
        keymap.beginRecording()
        keymap.setGlobalContexts(background: true, inProgress: true)
        keymap.setGlobalContexts(background: false, inProgress: true)
        #expect(fixture.backend.bindings.isEmpty)

        fixture.backend.denied.insert(recall)
        #expect(throws: KeymapError.self) { try keymap.update(action: .stopCapture, binding: recall) }
        #expect(keymap.isRecordingShortcut)
        #expect(fixture.backend.bindings.isEmpty)
        #expect(fixture.settings.keymap.binding(for: .stopCapture) == stop)
        try keymap.endRecording()
        #expect(!keymap.isRecordingShortcut)
        #expect(Set(fixture.backend.bindings.values) == [stop])
    }

    @Test func recordingOptionsOwnKeyboardAndHideStopWithoutLosingCatalogStop() {
        let catalog = AppDelegate.captureShortcutAvailability(phase: .selecting, ownsKeyboard: false, recordingBusy: false)
        #expect(!catalog.background && catalog.inProgress && catalog.showStop)
        let options = AppDelegate.captureShortcutAvailability(phase: .selecting, ownsKeyboard: true, recordingBusy: false)
        #expect(!options.background && !options.inProgress && !options.showStop)
        let liveOverlay = AppDelegate.captureShortcutAvailability(phase: .selecting, ownsKeyboard: true, recordingBusy: true)
        #expect(!liveOverlay.background && !liveOverlay.inProgress && liveOverlay.showStop)
    }

    @Test func editProbesInactiveStopAndRollsBackOrReleasesProbe() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        try keymap.update(action: .stopCapture, binding: stop)
        try keymap.start()
        let idleBindings = fixture.backend.bindings
        fixture.backend.denied.insert(recall)
        #expect(throws: KeymapError.self) { try keymap.update(action: .stopCapture, binding: recall) }
        #expect(fixture.settings.keymap.binding(for: .stopCapture) == stop)
        #expect(fixture.backend.bindings == idleBindings)

        fixture.backend.denied.remove(recall)
        try keymap.update(action: .stopCapture, binding: recall)
        #expect(fixture.settings.keymap.binding(for: .stopCapture) == recall)
        #expect(fixture.backend.bindings == idleBindings)
        keymap.setGlobalContexts(background: false, inProgress: true)
        #expect(Set(fixture.backend.bindings.values) == [recall])
    }

    @Test func unrelatedEditAndIndividualRepairsWorkWithMultipleUnavailableChords() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        let snapshot = try #require(keymap.configuration.binding(for: .openCapture))
        try keymap.update(action: .openLastArea, binding: recall)
        fixture.backend.denied = [snapshot, recall]
        #expect(throws: KeymapError.self) { try keymap.start() }

        try keymap.update(action: .toggleFreezeDisplay, binding: recall)
        #expect(fixture.settings.keymap.binding(for: .toggleFreezeDisplay) == recall)
        #expect(keymap.hasUnavailableGlobalShortcut)
        try keymap.update(action: .openCapture, binding: stop)
        #expect(Set(fixture.backend.bindings.values) == [stop])
        #expect(keymap.hasUnavailableGlobalShortcut)
        fixture.backend.denied.remove(recall)
        try keymap.update(action: .toggleFreezeDisplay, binding: nil)
        #expect(Set(fixture.backend.bindings.values) == [stop, recall])
        #expect(!keymap.hasUnavailableGlobalShortcut)
    }

    @Test func recordingEditMustRestorePreviouslyWorkingChordsBeforeSaving() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        try keymap.start()
        let snapshot = try #require(keymap.activeCaptureShortcut)
        keymap.beginRecording()
        fixture.backend.denied.insert(snapshot)
        #expect(throws: KeymapError.self) { try keymap.update(action: .openLastArea, binding: recall) }
        #expect(keymap.isRecordingShortcut)
        #expect(fixture.backend.bindings.isEmpty)
        #expect(fixture.settings.keymap.binding(for: .openLastArea) == nil)

        fixture.backend.denied.remove(snapshot)
        try keymap.update(action: .openLastArea, binding: recall)
        #expect(!keymap.isRecordingShortcut)
        #expect(Set(fixture.backend.bindings.values) == [snapshot, recall])
    }

    @Test func failedEditKeepsCurrentRegistrationAndLocalRepeatsDoNotDispatch() throws {
        let fixture = Fixture()
        let keymap = fixture.keymap
        try keymap.update(action: .openLastArea, binding: recall)
        try keymap.update(action: .stopCapture, binding: recall)
        try keymap.start()
        keymap.setGlobalContexts(background: true, inProgress: true)
        let existing = fixture.backend.bindings
        fixture.backend.denied.insert(stop)
        #expect(throws: KeymapError.self) { try keymap.update(action: .stopCapture, binding: stop) }
        #expect(fixture.backend.bindings == existing)
        #expect(keymap.registeredGlobalBinding(for: .stopCapture) == recall)
        #expect(fixture.settings.keymap.binding(for: .stopCapture) == recall)

        let press = try #require(keyEvent(isRepeat: false))
        let repeatPress = try #require(keyEvent(isRepeat: true))
        #expect(keymap.action(for: press, in: .textEditing) == .alignTextRight)
        #expect(keymap.action(for: repeatPress, in: .textEditing) == nil)
    }

    private func keyEvent(isRepeat: Bool) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                        windowNumber: 0, context: nil, characters: "R", charactersIgnoringModifiers: "R",
                        isARepeat: isRepeat, keyCode: recall.keyCode)
    }

    @MainActor
    private final class Fixture {
        let suite = "KarutoTests.GlobalShortcutContext." + UUID().uuidString
        let defaults: UserDefaults
        let settings: AppSettings
        let backend = FakeBackend()
        let keymap: KeymapController

        init() {
            defaults = UserDefaults(suiteName: suite)!
            settings = AppSettings(defaults: defaults)
            keymap = KeymapController(settings: settings, global: GlobalShortcut(backend: backend))
        }
        isolated deinit { defaults.removePersistentDomain(forName: suite) }
    }

    @MainActor
    private final class FakeBackend: GlobalHotKeyBackend {
        var onPress: ((UInt32) -> Void)?
        var bindings: [UInt32: ShortcutBinding] = [:]
        var denied: Set<ShortcutBinding> = []

        func register(_ binding: ShortcutBinding, id: UInt32) -> Bool {
            guard !denied.contains(binding), self.id(for: binding) == nil else { return false }
            bindings[id] = binding
            return true
        }
        func id(for binding: ShortcutBinding) -> UInt32? { bindings.first { $0.value == binding }?.key }
        func unregister(id: UInt32) { bindings.removeValue(forKey: id) }
        func shutdown() { bindings.removeAll() }
    }
}
