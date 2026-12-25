import AppKit
import Testing
@testable import Karuto

@MainActor
struct CaptureKeyboardRoutingTests {
    private static let shared = ShortcutBinding(keyCode: 15, modifiers: [.command, .shift])

    @Test(arguments: [false, true])
    func liveContextShadowsCommonShortcutAndMenuEquivalent(virtual: Bool) throws {
        let chord = Self.shared
        let configuration = KeymapConfiguration()
            .setting(chord, for: .toggleInstantCapture)
            .setting(chord, for: .toggleFreezeDisplay)
            .setting(chord, for: .undoAnnotation)
            .setting(chord, for: .snapshotMode)
        let fixture = try Fixture(configuration)
        defer { fixture.close() }
        let ui = fixture.ui
        #expect(ui.ownsCaptureKeyboard)
        #expect(!ui.freezeDisplay && !ui.instantCapture)
        try fixture.press(chord, virtual: virtual)
        #expect(ui.freezeDisplay && !ui.instantCapture)
        let emptyMenu = ui.makeOptionsMenu()
        #expect(emptyMenu.item(withTitle: "Instant Capture")?.keyEquivalent == "")
        #expect(emptyMenu.item(withTitle: "Freeze Display During Capture")?.keyEquivalent == chord.menuKeyEquivalent)

        fixture.selectArea()
        try fixture.press(chord, virtual: virtual)
        // No undo history: the selected-area winner does nothing, not the snapshot or common command.
        #expect(ui.freezeDisplay && !ui.instantCapture)
        let selectedMenu = ui.makeOptionsMenu()
        #expect(selectedMenu.item(withTitle: "Instant Capture")?.keyEquivalent == "")
        #expect(selectedMenu.item(withTitle: "Freeze Display During Capture")?.keyEquivalent == "")

        ui.setMode(.screenRecording)
        try fixture.press(chord, virtual: virtual)
        #expect(ui.mode == .snapshot)
        #expect(!ui.instantCapture)
        ui.dismiss()
        #expect(!ui.ownsCaptureKeyboard)
    }

    @Test(arguments: [false, true])
    func toolbarNavigationDoesNotRunWhenSnapshotActionWins(virtual: Bool) throws {
        let chord = try #require(ShortcutAction.nextToolbarGroup.defaultBinding)
        let fixture = try Fixture(KeymapConfiguration().setting(chord, for: .toggleOCR))
        defer { fixture.close() }
        let toolbar = fixture.toolbar
        let responder = toolbar.firstResponder
        let navigationTitle = ShortcutAction.nextToolbarGroup.title
        #expect(toolbar.contentView?.accessibilityHelp()?.contains(navigationTitle) == false)
        try fixture.press(chord, virtual: virtual)
        #expect(fixture.ui.capturesText)
        #expect(toolbar.firstResponder === responder)

        fixture.ui.setMode(.screenRecording)
        #expect(toolbar.contentView?.accessibilityHelp()?.contains(navigationTitle) == true)
        try fixture.press(chord, virtual: virtual)
        #expect((toolbar.firstResponder as? NSButton)?.accessibilityLabel() == CaptureMode.screenRecording.title)
    }

    @Test func shadowedConfirmationAndCancellationHintsFollowTargetPresence() throws {
        let enter = try #require(ShortcutAction.confirmCapture.defaultBinding)
        let escape = try #require(ShortcutAction.cancelCapture.defaultBinding)
        let fixture = try Fixture(KeymapConfiguration()
            .setting(enter, for: .copyScreenshot)
            .setting(escape, for: .undoAnnotation))
        defer { fixture.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let root = try #require(fixture.toolbar.contentView)
        let views = descendants(root)
        let cancel = try #require(views.compactMap { $0 as? CaptureToolbarButton }.first { $0.accessibilityLabel() == "Cancel" })
        #expect(cancel.shortcut == escape.displayString)
        #expect(fixture.view.accessibilityHelp()?.contains("press \(enter.displayString)") == true)
        #expect(fixture.view.accessibilityHelp()?.contains("press \(escape.displayString)") == true)

        fixture.selectArea()
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains { $0.contains("Choose Capture in Capture options") && $0.contains("\(enter.displayString) Copy") })
        #expect(!labels.contains { $0.contains("\(enter.displayString) to capture") })
        #expect(cancel.shortcut == nil)
        #expect(fixture.view.accessibilityHelp()?.contains("choose Capture in Capture options") == true)
        #expect(fixture.view.accessibilityHelp()?.contains("click Cancel") == true)

        fixture.ui.handleShortcut(.cancelCapture)
        #expect(cancel.shortcut == escape.displayString)
        #expect(fixture.view.accessibilityHelp()?.contains("press \(enter.displayString)") == true)
    }

    @Test func virtualTapClaimsSuspendedLauncherWithoutReopening() throws {
        let chord = Self.shared
        let fixture = try Fixture(KeymapConfiguration().setting(chord, for: .openLastArea))
        defer { fixture.close() }
        var dispatched: [ShortcutAction] = []
        fixture.keymap.onAction = { dispatched.append($0) }
        #expect(fixture.ui.claimsVirtualShortcut(chord))
        #expect(!fixture.ui.claimsVirtualShortcut(ShortcutBinding(keyCode: 0, modifiers: .control)))
        fixture.ui.handleVirtualShortcut(chord)
        #expect(dispatched.isEmpty && fixture.ui.ownsCaptureKeyboard && !fixture.ui.instantCapture)

        try fixture.keymap.update(action: .toggleInstantCapture, binding: chord)
        #expect(fixture.ui.claimsVirtualShortcut(chord))
        fixture.ui.handleVirtualShortcut(chord)
        #expect(dispatched.isEmpty && fixture.ui.instantCapture)
    }

    @Test(arguments: [false, true])
    func previousAndStopFallbackUseRecordingStateAndOverlayPrecedence(virtual: Bool) throws {
        let chord = Self.shared
        let restore = ShortcutBinding(keyCode: 2, modifiers: .command)
        let fixture = try Fixture(KeymapConfiguration()
            .setting(chord, for: .previousArea)
            .setting(chord, for: .stopCapture)
            .setting(restore, for: .restoreCapture)
            .setting(restore, for: .undoAnnotation))
        defer { fixture.close() }
        var dispatched: [ShortcutAction] = []
        fixture.keymap.onAction = { dispatched.append($0) }
        let frame = fixture.display.frame
        let previous = CaptureTarget.area(displayID: fixture.display.id, rect: frame.insetBy(dx: 100, dy: 100))
        fixture.ui.previousArea = { (previous, frame) }
        try fixture.press(restore, virtual: virtual)
        #expect(dispatched == [.restoreCapture])
        try fixture.press(chord, virtual: virtual)
        #expect(fixture.ui.makeOptionsMenu().item(withTitle: "Capture") != nil)
        #expect(dispatched == [.restoreCapture])
        try fixture.press(restore, virtual: virtual)
        #expect(dispatched == [.restoreCapture]) // Disabled undo still shadows restore.
        fixture.ui.allowsRecording = false
        try fixture.press(chord, virtual: virtual)
        #expect(dispatched == [.restoreCapture, .stopCapture])
    }

    @Test func textEditorClaimsSharedAlignmentBeforeOverlayOrBackground() throws {
        let chord = Self.shared
        let fixture = try Fixture(KeymapConfiguration()
            .setting(chord, for: .toggleInstantCapture)
            .setting(chord, for: .openLastArea))
        defer { fixture.close() }
        fixture.selectArea()
        fixture.ui.editor.select(.text)
        let point = CGPoint(x: 200, y: 250)
        fixture.mouse(.leftMouseDown, at: point)
        fixture.mouse(.leftMouseUp, at: point)
        let input = try #require(NSApp.windows.first { $0.isVisible && $0.accessibilityLabel() == "Edit annotation text" })
        let body = try #require((input.contentView as? NSScrollView)?.documentView as? NSTextView)
        body.insertText("Align me", replacementRange: NSRange(location: 0, length: 0))
        #expect(try fixture.ui.handleKeyEvent(fixture.event(chord, window: input)))
        let enter = try #require(ShortcutAction.confirmText.defaultBinding)
        #expect(try fixture.ui.handleKeyEvent(fixture.event(enter, window: input)))
        #expect(fixture.ui.editor.marks.first?.textStyle.alignment == .right)
        #expect(!fixture.ui.instantCapture)
    }

    @Test func returnCanConfirmOCRWithoutASelectionAndRepeatDoesNotToggle() throws {
        let enter = try #require(ShortcutAction.confirmCapture.defaultBinding)
        let fixture = try Fixture(KeymapConfiguration().setting(enter, for: .undoAnnotation))
        defer { fixture.close() }
        let ocr = try #require(ShortcutAction.toggleOCR.defaultBinding)
        try fixture.press(ocr, virtual: false)
        #expect(fixture.ui.capturesText)
        #expect(try fixture.ui.handleKeyEvent(fixture.event(ocr, repeated: true)))
        #expect(fixture.ui.capturesText)
        #expect(try fixture.ui.handleKeyEvent(fixture.event(enter)))
        #expect(fixture.ui.capturesText && fixture.ui.ownsCaptureKeyboard)
    }

    @MainActor private final class Fixture {
        let ui: CaptureUIController
        let keymap: KeymapController
        let toolbar: NSWindow
        let canvas: NSWindow
        let view: NSView
        let defaults: UserDefaults
        let suite: String
        let display: CaptureDisplay

        init(_ configuration: KeymapConfiguration) throws {
            _ = NSApplication.shared
            let suite = "Karuto-CaptureKeyboard-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            let settings = AppSettings(defaults: defaults)
            settings.keymap = try configuration.validated()
            let keymap = KeymapController(settings: settings)
            let ui = CaptureUIController()
            ui.keymap = keymap
            let display = CaptureDisplay(id: UInt32.max, name: "Keyboard test", frame: CGRect(x: 0, y: 0, width: 900, height: 650), scale: 1)
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            ui.present(catalog: CaptureCatalog(displays: [display], windows: []), initialRegion: .area)
            do {
                let added = NSApp.windows.filter { !existing.contains(ObjectIdentifier($0)) }
                toolbar = try #require(added.first { $0.contentView is CaptureToolbarView })
                let selection = try #require(added.first { $0.level == CapturePanel.selectionCanvasLevel })
                canvas = selection
                view = try #require(selection.contentView?.subviews.first)
            } catch {
                ui.dismiss()
                defaults.removePersistentDomain(forName: suite)
                throw error
            }
            self.ui = ui
            self.keymap = keymap
            self.defaults = defaults
            self.suite = suite
            self.display = display
        }

        func close() {
            ui.dismiss()
            defaults.removePersistentDomain(forName: suite)
        }

        func press(_ binding: ShortcutBinding, virtual: Bool) throws {
            if virtual { ui.handleVirtualShortcut(binding) }
            else { #expect(try ui.handleKeyEvent(event(binding))) }
        }

        func event(_ binding: ShortcutBinding, window: NSWindow? = nil, repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: binding.modifierFlags,
                timestamp: 0, windowNumber: (window ?? toolbar).windowNumber, context: nil,
                characters: binding.menuKeyEquivalent, charactersIgnoringModifiers: binding.menuKeyEquivalent,
                isARepeat: repeated, keyCode: binding.keyCode))
        }

        func selectArea() {
            mouse(.leftMouseDown, at: CGPoint(x: 40, y: 60))
            mouse(.leftMouseUp, at: CGPoint(x: 650, y: 520))
        }

        func mouse(_ type: NSEvent.EventType, at point: CGPoint) {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: canvas.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1) else { Issue.record("Could not create pointer event"); return }
            if type == .leftMouseDown { view.mouseDown(with: event) }
            else { view.mouseUp(with: event) }
        }
    }
}
