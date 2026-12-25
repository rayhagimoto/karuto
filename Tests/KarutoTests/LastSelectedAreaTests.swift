import AppKit
import Testing
@testable import Karuto

@MainActor
struct LastSelectedAreaTests {
    private let display = CaptureDisplay(id: 51, name: "Last selected area test",
                                         frame: CGRect(x: -1000, y: 200, width: 800, height: 600), scale: 2)
    private let selected = CGRect(x: -900, y: 300, width: 300, height: 200)

    @Test func onlyFinalizedValidGeometrySurvivesCancellation() throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        let view = try open(ui)

        try send(.leftMouseDown, x: 100, y: 100, to: view)
        try send(.leftMouseDragged, x: 300, y: 250, to: view)
        #expect(settings.lastSelectedArea == nil)
        ui.handleShortcut(.cancelCapture)
        try send(.leftMouseUp, x: 400, y: 300, to: view)
        #expect(settings.lastSelectedArea == nil)
        try drag(from: (100, 100), to: (400, 101), in: view)
        #expect(settings.lastSelectedArea == nil)

        try drag(from: (100, 100), to: (400, 300), in: view)
        #expect(settings.lastSelectedArea?.rect == selected)
        try drag(from: (200, 200), to: (220, 230), in: view)
        #expect(settings.lastSelectedArea?.rect == selected.offsetBy(dx: 20, dy: 30))
        try drag(from: (420, 330), to: (470, 380), in: view)
        let resized = CGRect(x: -880, y: 330, width: 350, height: 250)
        #expect(settings.lastSelectedArea?.rect == resized)

        let control = try #require(view.superview?.subviews.compactMap { $0 as? SelectionSizeControl }.first)
        let field = try #require(control.arrangedSubviews.first as? NSTextField)
        let edit = Notification(name: NSControl.textDidEndEditingNotification, object: field)
        field.stringValue = "1"
        control.controlTextDidEndEditing(edit)
        #expect(settings.lastSelectedArea?.rect == resized)
        field.stringValue = "275"
        control.controlTextDidEndEditing(edit)
        let dimensioned = CGRect(x: -880, y: 330, width: 275, height: 250)
        #expect(settings.lastSelectedArea?.rect == dimensioned)

        ui.handleShortcut(.cancelCapture)
        ui.handleShortcut(.cancelCapture)
        let readBack = AppSettings(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(readBack.lastSelectedArea == LastSelectedArea(displayID: display.id, displayFrame: display.frame, rect: dimensioned))
        #expect(Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? []) == ["capture.lastSelectedArea"])
    }

    @Test(arguments: [false, true])
    func onePointAdjustmentsPersistWithoutInstantCapture(ocr: Bool) throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        let view = try open(ui)
        try drag(from: (100, 100), to: (400, 300), in: view)
        ui.instantCapture = true
        ui.ocrEnabled = ocr
        var captures = 0
        ui.onCapture = { _, _, _, _, _ in captures += 1 }

        try drag(from: (200, 200), to: (200, 200), in: view)
        #expect(settings.lastSelectedArea?.rect == selected)
        try send(.leftMouseDown, x: 200, y: 200, to: view)
        try send(.leftMouseDragged, x: 201, y: 200, to: view)
        #expect(settings.lastSelectedArea?.rect == selected)
        try send(.leftMouseUp, x: 201, y: 200, to: view)
        #expect(settings.lastSelectedArea?.rect == selected.offsetBy(dx: 1, dy: 0))

        try drag(from: (401, 300), to: (402, 301), in: view)
        let resized = CGRect(x: -899, y: 300, width: 301, height: 201)
        #expect(settings.lastSelectedArea?.rect == resized)
        try drag(from: (402, 301), to: (102, 301), in: view)
        #expect(settings.lastSelectedArea?.rect == resized)
        #expect(captures == 0)
    }

    @Test(arguments: [false, true])
    func resizeReleaseAtPressPointRestoresCropAndAccessories(ocr: Bool) throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        let view = try open(ui)
        try drag(from: (100, 100), to: (400, 300), in: view)
        ui.ocrEnabled = ocr
        let control = try #require(view.superview?.subviews.compactMap { $0 as? SelectionSizeControl }.first)
        let width = try #require(control.arrangedSubviews.first as? NSTextField)
        let resizeCursor = try #require(NSCursor.frameResize(position: .right, directions: .all).image.tiffRepresentation)

        // Press four points inside the right-edge handle, not exactly on the crop edge.
        try send(.leftMouseDown, x: 396, y: 200, to: view)
        #expect(NSCursor.current.image.tiffRepresentation == resizeCursor)
        if ocr {
            try send(.leftMouseDragged, x: 450, y: 200, to: view)
            #expect(control.isHidden)
        }
        try send(.leftMouseUp, x: 396, y: 200, to: view)
        #expect(NSCursor.current.image.tiffRepresentation == resizeCursor)
        #expect(!control.isHidden && width.stringValue == "300")
        #expect(settings.lastSelectedArea?.rect == selected)

        ui.ocrEnabled = false
        var confirmed: CaptureTarget?
        ui.onCapture = { _, _, target, _, _ in confirmed = target }
        ui.handleShortcut(.confirmCapture)
        #expect(confirmed == .area(displayID: display.id, rect: selected))
    }

    @Test func remembersAreaBeforeInstantCaptureCallback() throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.instantCapture = true
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        let view = try open(ui)
        var captures = 0
        ui.onCapture = { _, _, target, _, _ in
            captures += 1
            #expect(target == .area(displayID: display.id, rect: selected))
            #expect(settings.lastSelectedArea?.rect == selected)
        }
        try drag(from: (100, 100), to: (400, 300), in: view)
        #expect(captures == 1)
    }

    @Test func recalledAreaIsEditableWithInstantCaptureAndFreezeButDoesNotChangePreferences() throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let prefs = CaptureSessionPreferences(region: .window, instantCapture: true, freezeDisplay: true)
        settings.saveCapturePreferences(prefs, for: .snapshot)
        settings.rememberSelectedArea(selected, on: display)
        let reopened = AppSettings(defaults: try #require(UserDefaults(suiteName: suite)))
        let ui = CaptureUIController(settings: reopened)
        defer { ui.dismiss() }
        let frozen = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        var targets: [CaptureTarget] = []
        ui.onCapture = { _, _, target, _, _ in targets.append(target) }
        #expect(ui.usesFrozenSelection)
        let view = try open(ui, recall: true, frozenFrames: [display.id: frozen])
        #expect(ui.selectedRegion == .area)
        #expect(ui.instantCapture && ui.usesFrozenSelection && view.layer?.contents != nil)
        #expect(targets.isEmpty)
        try drag(from: (200, 200), to: (220, 230), in: view)
        #expect(targets.isEmpty)
        ui.handleShortcut(.confirmCapture)
        #expect(targets == [.area(displayID: display.id, rect: selected.offsetBy(dx: 20, dy: 30))])
        #expect(reopened.capturePreferences(for: .snapshot) == prefs)

        // Ordinary opens on the same controller reload the usual region and never stage the memory.
        _ = try open(ui)
        #expect(ui.selectedRegion == .window)
        #expect(targets.count == 1)
    }

    @Test func freezeUsesTheEffectiveRegionOnlyForUsableRecall() throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.saveCapturePreferences(CaptureSessionPreferences(region: .window, instantCapture: false, freezeDisplay: true), for: .snapshot)
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        let catalog = CaptureCatalog(displays: [display], windows: [])
        ui.loadPreferences(region: .scrolling)
        #expect(!ui.usesFrozenSelection(in: catalog, preselectLastArea: true))
        _ = try open(ui, recall: true, region: .scrolling)
        #expect(ui.selectedRegion == .scrolling)

        settings.rememberSelectedArea(selected, on: display)
        #expect(!ui.usesFrozenSelection(in: catalog, preselectLastArea: false))
        #expect(ui.usesFrozenSelection(in: catalog, preselectLastArea: true))
        _ = try open(ui, recall: true, region: .scrolling)
        #expect(ui.selectedRegion == .area)
        #expect(ui.usesFrozenSelection)
        #expect(settings.capturePreferences(for: .snapshot).region == .window)
    }

    private enum UnusableArea: CaseIterable { case absent, otherDisplay, changedFrame, outsideFrame, degenerate }

    @Test(arguments: UnusableArea.allCases)
    private func unusableMemoryUsesTheNormalOverlay(_ unusable: UnusableArea) throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let prefs = CaptureSessionPreferences(region: .fullscreen, instantCapture: true)
        settings.saveCapturePreferences(prefs, for: .snapshot)
        let memory: LastSelectedArea? = switch unusable {
        case .absent: nil
        case .otherDisplay: LastSelectedArea(displayID: 9, displayFrame: display.frame, rect: selected)
        case .changedFrame: LastSelectedArea(displayID: display.id, displayFrame: display.frame.insetBy(dx: -10, dy: -10), rect: selected)
        case .outsideFrame: LastSelectedArea(displayID: display.id, displayFrame: display.frame, rect: selected.offsetBy(dx: -120, dy: 0))
        case .degenerate: LastSelectedArea(displayID: display.id, displayFrame: display.frame, rect: selected.insetBy(dx: 150, dy: 0))
        }
        if let memory { defaults.set(try JSONEncoder().encode(memory), forKey: "capture.lastSelectedArea") }
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        var targets: [CaptureTarget] = []
        ui.onCapture = { _, _, target, _, _ in targets.append(target) }
        _ = try open(ui, recall: true)
        #expect(ui.selectedRegion == .fullscreen)
        #expect(targets.isEmpty)
        ui.handleShortcut(.confirmCapture)
        #expect(targets == [.display(id: display.id)])
        #expect(settings.capturePreferences(for: .snapshot) == prefs)
        #expect(settings.lastSelectedArea == memory)
    }

    @Test func previousCapturedAreaAndAutomaticConversionDoNotReplaceSelectedMemory() throws {
        let (suite, defaults) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.rememberSelectedArea(selected, on: display)
        let ui = CaptureUIController(settings: settings)
        defer { ui.dismiss() }
        _ = try open(ui)
        #expect(!ui.handleShortcut(.selectLastArea))
        ui.setRegion(.fullscreen)
        ui.setRegion(.scrolling)
        #expect(settings.lastSelectedArea?.rect == selected)

        let previous = CaptureTarget.area(displayID: display.id, rect: selected.offsetBy(dx: 50, dy: 0))
        ui.previousArea = { (previous, display.frame) }
        #expect(ui.handleShortcut(.selectLastArea))
        var captured: CaptureTarget?
        ui.onCapture = { _, _, target, _, _ in captured = target }
        ui.handleShortcut(.confirmCapture)
        #expect(captured == previous)
        #expect(settings.lastSelectedArea?.rect == selected)
    }

    private func testDefaults() throws -> (String, UserDefaults) {
        _ = NSApplication.shared
        let suite = "KarutoLastSelectedAreaTests." + UUID().uuidString
        return (suite, try #require(UserDefaults(suiteName: suite)))
    }

    private func open(_ ui: CaptureUIController, recall: Bool = false, region: CaptureRegion? = nil,
                      frozenFrames: [UInt32: CGImage] = [:]) throws -> NSView {
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        ui.loadPreferences(region: region)
        ui.present(catalog: CaptureCatalog(displays: [display], windows: []), frozenFrames: frozenFrames, preselectLastArea: recall)
        let canvas = NSApp.windows.lazy.filter { !existing.contains(ObjectIdentifier($0)) }
            .compactMap { $0.contentView?.subviews.first { $0.accessibilityLabel() == "Capture selection on " + display.name } }.first
        return try #require(canvas)
    }

    private func drag(from: (CGFloat, CGFloat), to: (CGFloat, CGFloat), in view: NSView) throws {
        try send(.leftMouseDown, x: from.0, y: from.1, to: view)
        try send(.leftMouseUp, x: to.0, y: to.1, to: view)
    }

    private func send(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat, to view: NSView) throws {
        let window = try #require(view.window)
        let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: preconditionFailure("Unsupported mouse event")
        }
    }
}
