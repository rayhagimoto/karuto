import AppKit
import Testing
@testable import Karuto

@MainActor
struct UICursorTests {
    @Test func sizeSliderScalesLiveAcrossLogarithmicMarksAndRemembersTheSetting() throws {
        _ = NSApplication.shared
        let suite = "KarutoToolbarTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1.12, forKey: "captureToolbarScale") // A size saved before the slider had stops.
        let settings = AppSettings(defaults: defaults)
        let controller = CaptureUIController(settings: settings)
        let display = CaptureDisplay(id: 75, name: "Toolbar size", frame: CGRect(x: 0, y: 0, width: 1000, height: 700), scale: 1)
        let catalog = CaptureCatalog(displays: [display], windows: [])
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.present(catalog: catalog)
        defer { controller.dismiss() }
        let root = try #require(NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.contentView is CaptureToolbarView }?.contentView as? CaptureToolbarView)
        root.layoutSubtreeIfNeeded()
        let area = try #require(descendants(root).first { $0.accessibilityLabel() == "Area" })
        let originalSize = area.convert(area.bounds, to: root).size
        #expect(originalSize == CGSize(width: 52, height: 44))
        let menu = controller.makeOptionsMenu()
        let control = try #require(menu.item(withTitle: "Toolbar size")?.view)
        let slider = try #require(control.subviews.compactMap { $0 as? NSSlider }.first)
        #expect(slider.doubleValue == 0 && slider.isContinuous)
        #expect(slider.minValue == -2 && slider.maxValue == 2)
        #expect(slider.numberOfTickMarks == 9 && slider.allowsTickMarkValuesOnly)
        let marks = control.subviews.compactMap { $0 as? NSTextField }.suffix(5)
        #expect(marks.map(\.stringValue) == ["¼×", "½×", "1×", "2×", "4×"])
        let scroll = try #require(area.enclosingScrollView)
        for exponent in [-2.0, -1.55, -0.98, -0.3, 0, 0.24, 0.26, 1.21, 1.3, 2] {
            slider.doubleValue = exponent
            #expect(slider.sendAction(slider.action, to: slider.target))
            root.layoutSubtreeIfNeeded()
            let stop = (exponent * 2).rounded() / 2
            let scale = exp2(stop)
            #expect(slider.doubleValue == stop)
            #expect(scroll.magnification == 1)
            #expect(abs(area.bounds.width - originalSize.width * scale) <= 1)
            #expect(area.convert(area.bounds, to: root).size == area.bounds.size)
            #expect(settings.captureToolbarScale == scale)
            #expect(settings.annotationPaletteScale == 1)
            if exponent == -2 {
                #expect(!scroll.hasHorizontalScroller && !scroll.hasVerticalScroller)
                #expect(root.bounds.contains(area.convert(area.bounds, to: root)))
                let center = area.convert(CGPoint(x: area.bounds.midX, y: area.bounds.midY), to: root)
                #expect(root.hitTest(center) === area)
            }
        }
        root.fit(within: display.frame)
        #expect(scroll.hasHorizontalScroller)
        let options = try #require(descendants(root).first { $0.accessibilityLabel() == "Capture options" })
        options.scrollToVisible(options.bounds)
        #expect(root.bounds.contains(options.convert(options.bounds, to: root)))
        let center = options.convert(CGPoint(x: options.bounds.midX, y: options.bounds.midY), to: root)
        #expect(root.hitTest(center) === options)
        controller.dismiss()
        let reopened = CaptureUIController(settings: AppSettings(defaults: defaults))
        reopened.present(catalog: catalog)
        defer { reopened.dismiss() }
        let restored = try #require(reopened.makeOptionsMenu().item(withTitle: "Toolbar size")?.view)
        #expect(restored.subviews.compactMap { $0 as? NSSlider }.first?.doubleValue == 2)
    }

    @Test func annotationPaletteResizesIndependentlyAndRestoresItsStop() throws {
        _ = NSApplication.shared
        let suite = "KarutoPaletteTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.captureToolbarScale = 2
        let display = CaptureDisplay(id: 75, name: "Palette", frame: CGRect(x: 0, y: 0, width: 1000, height: 700), scale: 2)
        let selection = CGRect(x: 200, y: 250, width: 450, height: 200)
        func open(_ editor: AreaAnnotationEditor) throws -> (NSSlider, NSButton) {
            editor.show(for: display, rect: selection, in: CALayer(), avoiding: CGRect(x: 0, y: 0, width: 400, height: 50))
            let panel = try #require(NSApp.windows.first(where: editor.isPaletteWindow))
            let root = try #require(panel.contentView)
            let button = try #require(descendants(root).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Annotation palette size" })
            var menu: NSMenu?
            editor.presentMenu = { shown, _ in menu = shown }
            button.performClick(nil)
            let view = try #require(menu?.item(withTitle: "Annotation palette size")?.view)
            let slider = try #require(view.subviews.compactMap { $0 as? NSSlider }.first)
            return (slider, button)
        }
        let editor = AreaAnnotationEditor(settings: settings)
        defer { editor.clear() }
        let (slider, button) = try open(editor)
        let scroll = try #require(button.enclosingScrollView)
        #expect(slider.doubleValue == 0 && slider.numberOfTickMarks == 9 && slider.allowsTickMarkValuesOnly)
        for (input, stop) in [(-2.0, -2.0), (1.8, 2.0), (0.3, 0.5)] {
            slider.doubleValue = input
            #expect(slider.sendAction(slider.action, to: slider.target))
            #expect(slider.doubleValue == stop)
            #expect(scroll.magnification == 1)
            #expect(abs(button.bounds.width - 26 * exp2(stop)) <= 1)
            #expect(button.convert(button.bounds, to: nil).size == button.bounds.size)
            #expect(scroll.hasHorizontalScroller == (stop == 2))
            #expect(display.frame.contains(try #require(editor.visiblePaletteFrame)))
            #expect(settings.captureToolbarScale == 2)
        }
        editor.clear()
        let reopened = AreaAnnotationEditor(settings: AppSettings(defaults: defaults))
        defer { reopened.clear() }
        let (restored, restoredButton) = try open(reopened)
        #expect(restored.doubleValue == 0.5)
        let restoredScroll = try #require(restoredButton.enclosingScrollView)
        #expect(restoredScroll.magnification == 1)
        #expect(abs(restoredButton.bounds.width - 26 * sqrt(2)) <= 1)
    }

    @Test func toolbarModeButtonsAndTimerMenuStayInSync() throws {
        _ = NSApplication.shared
        let pointer = NSEvent.mouseLocation
        let display = CaptureDisplay(id: 73, name: "Toolbar fixture", frame: CGRect(x: pointer.x - 500, y: pointer.y - 400, width: 1000, height: 800), scale: 1)
        let controller = CaptureUIController()
        defer { controller.dismiss() }
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        let toolbar = try #require(NSApp.windows.first { $0.contentView is CaptureToolbarView && $0.isVisible && display.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) })
        toolbar.contentView?.layoutSubtreeIfNeeded()
        let views = descendants(toolbar.contentView)
        let selector = try #require(views.compactMap { $0 as? CaptureModeSelector }.first)
        let buttons = selector.arrangedSubviews.compactMap { $0 as? CaptureToolbarButton }
        let snapshot = try #require(buttons.first)
        let recording = try #require(buttons.last)
        let timer = try #require(views.compactMap { $0 as? CaptureToolbarButton }.first { $0.accessibilityLabel() == "Capture timer" })
        #expect(buttons.map { $0.accessibilityLabel() } == CaptureMode.allCases.map(\.title))
        #expect(buttons.map(\.symbolName) == ["camera", "record.circle"])
        #expect(timer.title.isEmpty)
        #expect(timer.symbolName == "clock")
        #expect(timer.accessibilityValue() as? String == "Off")
        #expect(snapshot.accessibilityValue() as? Int == 1)
        #expect(buttons.allSatisfy { $0.frame.size == NSSize(width: 52, height: 44) })
        #expect(timer.frame.size == NSSize(width: 34, height: 32))
        let highlight = try #require(selector.layer?.sublayers?.first { $0.backgroundColor != nil })
        #expect(highlight.frame == snapshot.frame.insetBy(dx: 3, dy: 3))

        recording.performClick(nil)
        #expect(controller.mode == .screenRecording)
        #expect(recording.accessibilityValue() as? Int == 1)
        #expect(snapshot.accessibilityValue() as? Int == 0)
        #expect(highlight.frame == recording.frame.insetBy(dx: 3, dy: 3))
        #expect((highlight.animation(forKey: "position") != nil) != NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let menu = controller.makeTimerMenu()
        #expect(menu.items.map(\.tag) == CaptureSessionPreferences.delays)
        let threeSeconds = try #require(menu.item(withTag: 3))
        let action = try #require(threeSeconds.action)
        #expect(NSApp.sendAction(action, to: threeSeconds.target, from: threeSeconds))
        #expect(timer.accessibilityValue() as? String == "3 seconds")
        #expect(controller.makeTimerMenu().item(withTag: 3)?.state == .on)
        let icons = views.compactMap { $0 as? CaptureToolbarButton }
        #expect(icons.allSatisfy { $0.toolTip == $0.accessibilityLabel() })

        #expect(controller.handleShortcut(.snapshotMode))
        #expect(snapshot.accessibilityValue() as? Int == 1)
        #expect(timer.accessibilityValue() as? String == "Off")
        #expect(controller.handleShortcut(.recordingMode))
        #expect(timer.accessibilityValue() as? String == "3 seconds")
    }

    @Test func keyboardMovesBetweenGroupsAndActivatesTools() throws {
        _ = NSApplication.shared
        let display = CaptureDisplay(id: 73, name: "Keyboard", frame: CGRect(x: 0, y: 0, width: 1000, height: 800), scale: 1)
        let controller = CaptureUIController()
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        controller.keymap = KeymapController(settings: AppSettings(defaults: defaults))
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        defer { controller.dismiss() }
        let panel = try #require(NSApp.windows.first { $0.contentView is CaptureToolbarView && !existing.contains(ObjectIdentifier($0)) })
        func key(_ code: UInt16, shift: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            #expect(controller.handleKeyEvent(event))
        }
        func focused() -> String? { (panel.firstResponder as? NSButton)?.accessibilityLabel() }
        try key(125)
        #expect(focused() == "Snapshot")
        let selector = try #require(descendants(panel.contentView).compactMap { $0 as? CaptureModeSelector }
            .first { $0.accessibilityLabel() == "Capture mode" })
        let indicator = try #require(selector.layer?.sublayers?.first { $0.backgroundColor != nil })
        #expect(indicator.borderWidth > 0)
        #expect(controller.handleShortcut(.recordingMode))
        #expect(focused() == CaptureMode.screenRecording.title)
        #expect(indicator.borderWidth > 0)
        try key(123)
        #expect(controller.mode == .snapshot)
        #expect(focused() == "Snapshot")
        try key(125)
        #expect(focused() == "Area")
        #expect(indicator.borderWidth == 0)
        try key(124)
        #expect(focused() == "Fullscreen")
        #expect(controller.selectedRegion == .fullscreen)
        try key(125)
        #expect(focused() == "Capture timer")
        try key(31)
        #expect(controller.capturesText)
        try key(31)
        #expect(!controller.capturesText)
        try key(126)
        #expect(focused() == "Fullscreen")
        try key(48, shift: true)
        #expect(focused() == "Snapshot")
    }

    @Test func arrowKeysSelectAreaModesWhenToolbarOpens() throws {
        _ = NSApplication.shared
        let display = CaptureDisplay(id: 75, name: "Arrow keys", frame: CGRect(x: 0, y: 0, width: 1000, height: 800), scale: 1)
        let controller = CaptureUIController()
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        defer { controller.dismiss() }
        let panel = try #require(NSApp.windows.first { $0.contentView is CaptureToolbarView && !existing.contains(ObjectIdentifier($0)) })
        func key(_ code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code))
            #expect(controller.handleKeyEvent(event))
        }
        #expect(controller.selectedRegion == .area)
        try key(124)
        #expect(controller.selectedRegion == .fullscreen)
        try key(123)
        #expect(controller.selectedRegion == .area)
        try key(123)
        #expect(controller.selectedRegion == .scrolling)
    }

    @Test func toolbarShowsOverlayBindingsAndRefreshesWhenChanged() throws {
        _ = NSApplication.shared
        let display = CaptureDisplay(id: 74, name: "Shortcuts", frame: CGRect(x: 0, y: 0, width: 1000, height: 800), scale: 1)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let keymap = KeymapController(settings: AppSettings(defaults: defaults))
        try keymap.update(action: .areaMode, binding: ShortcutBinding(keyCode: 18, modifiers: []))
        try keymap.update(action: .openWindowCapture, binding: ShortcutBinding(keyCode: 20, modifiers: .command))
        let controller = CaptureUIController()
        controller.keymap = keymap
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        defer { controller.dismiss() }
        let panel = try #require(NSApp.windows.first { $0.contentView is CaptureToolbarView && !existing.contains(ObjectIdentifier($0)) })
        let buttons = descendants(panel.contentView).compactMap { $0 as? CaptureToolbarButton }
        let area = try #require(buttons.first { $0.accessibilityLabel() == "Area" })
        let window = try #require(buttons.first { $0.accessibilityLabel() == "Window" })
        let regions = try ["Area", "Fullscreen", "Window", "Scrolling"].map { label in
            try #require(buttons.first { $0.accessibilityLabel() == label })
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        #expect(regions.allSatisfy { $0.isRegionTile && $0.frame.size == NSSize(width: 52, height: 44) })
        #expect(regions.map { $0.frame.minX } == [0, 52, 104, 156])
        let regionSelector = try #require(descendants(panel.contentView).compactMap { $0 as? CaptureModeSelector }
            .first { $0.accessibilityLabel() == "Area selection mode" })
        let regionHighlight = try #require(regionSelector.layer?.sublayers?.first { $0.backgroundColor != nil })
        #expect(regionHighlight.frame == area.frame)
        #expect(controller.handleShortcut(.windowMode))
        #expect(regionHighlight.frame == window.frame)
        #expect(window.accessibilityValue() as? Int == 1)
        #expect(area.shortcut == keymap.configuration.binding(for: .areaMode)?.displayString)
        #expect(window.shortcut == keymap.configuration.binding(for: .windowMode)?.displayString)
        #expect(window.shortcut != keymap.configuration.binding(for: .openWindowCapture)?.displayString)
        try keymap.update(action: .areaMode, binding: ShortcutBinding(keyCode: 19, modifiers: .shift))
        controller.refreshKeymap()
        #expect(area.shortcut == keymap.configuration.binding(for: .areaMode)?.displayString)
        try keymap.update(action: .areaMode, binding: nil)
        controller.refreshKeymap()
        #expect(area.shortcut == nil)
    }

    @Test func presentationSetsCrosshairWithoutMovementAndDismissRestoresArrow() throws {
        _ = NSApplication.shared
        let pointer = NSEvent.mouseLocation
        let display = CaptureDisplay(id: 71, name: "Cursor fixture", frame: CGRect(x: pointer.x - 500, y: pointer.y - 400, width: 1000, height: 800), scale: 1)
        let controller = CaptureUIController()
        defer { controller.dismiss() }
        NSCursor.arrow.set()
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        #expect(NSCursor.current === NSCursor.crosshair)
        let toolbar = try #require(NSApp.windows.first { $0.contentView is CaptureToolbarView && $0.isVisible && display.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) })
        toolbar.contentView?.layoutSubtreeIfNeeded()
        let button = try #require(descendants(toolbar.contentView).first { $0.accessibilityLabel() == "Area" })
        controller.refreshCursor(at: toolbar.convertPoint(toScreen: button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)))
        #expect(NSCursor.current === NSCursor.arrow)
        #expect(!descendants(toolbar.contentView).contains { ($0 as? NSTextField)?.isEditable == true })
        let rect = CGRect(x: display.frame.minX + 30, y: display.frame.minY + 400, width: 240, height: 120)
        controller.previousArea = { (.area(displayID: display.id, rect: rect), display.frame) }
        #expect(controller.handleShortcut(.selectLastArea))
        let control = try #require(NSApp.windows.compactMap { descendants($0.contentView).compactMap { $0 as? SelectionSizeControl }.first }.first)
        let field = try #require(descendants(control).compactMap { $0 as? NSTextField }.first { $0.isEditable })
        let overlay = try #require(control.window)
        #expect(overlay !== toolbar)
        #expect(field.integerValue == 240)
        toolbar.makeFirstResponder(toolbar.contentView)
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: toolbar.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 125))
        #expect(controller.handleKeyEvent(down))
        #expect(field.currentEditor() != nil)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        controller.keymap = KeymapController(settings: AppSettings(defaults: defaults))
        let o = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: overlay.windowNumber, context: nil, characters: "o", charactersIgnoringModifiers: "o",
            isARepeat: false, keyCode: 31))
        #expect(!controller.handleKeyEvent(o))
        #expect(!controller.capturesText)
        control.endEditing()
        controller.refreshCursor(at: overlay.convertPoint(toScreen: field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)))
        #expect(NSCursor.current === NSCursor.iBeam)
        controller.refreshCursor(at: pointer)
        #expect(NSCursor.current === NSCursor.crosshair)
        controller.dismiss()
        #expect(NSCursor.current === NSCursor.arrow)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func selectionDimensionsFollowDragsAndCommitFieldEdits() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -1800, y: 200, width: 900, height: 700)
        let display = CaptureDisplay(id: 74, name: "Size fixture", frame: screen, scale: 2)
        let controller = CaptureUIController()
        defer { controller.dismiss() }
        var captured: CaptureTarget?
        controller.onCapture = { _, _, target, _, _ in captured = target }
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        let canvas = try #require(NSApp.windows.flatMap { descendants($0.contentView) }.first {
            $0.accessibilityLabel() == "Capture selection on Size fixture"
        })
        let overlay = try #require(canvas.window)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                timestamp: 0, windowNumber: overlay.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            case .leftMouseUp: canvas.mouseUp(with: event)
            default: break
            }
        }
        func inputs() -> [NSTextField] {
            descendants(overlay.contentView).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        }
        #expect(inputs().isEmpty)
        try mouse(.leftMouseDown, 160, 280)
        try mouse(.leftMouseDragged, 400, 440)
        #expect(inputs().isEmpty)
        try mouse(.leftMouseUp, 400, 440)
        let width = try #require(inputs().first { $0.accessibilityLabel() == "Selection width" })
        let height = try #require(inputs().first { $0.accessibilityLabel() == "Selection height" })
        #expect(width.integerValue == 240 && height.integerValue == 160)
        let control = try #require(width.superview as? SelectionSizeControl)
        let initialOrigin = control.frame.origin
        try mouse(.leftMouseDown, 250, 350)
        try mouse(.leftMouseDragged, 290, 370)
        #expect(control.isHidden)
        try mouse(.leftMouseUp, 290, 370)
        #expect(!control.isHidden)
        #expect(control.frame.origin == CGPoint(x: initialOrigin.x + 40, y: initialOrigin.y + 20))
        try mouse(.leftMouseDown, 440, 460)
        try mouse(.leftMouseUp, 470, 490)
        #expect(width.integerValue == 270 && height.integerValue == 190)
        overlay.makeKey()
        func edit(_ field: NSTextField, value: String, keyCode: UInt16) throws {
            field.selectText(nil)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.string = value
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: overlay.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: keyCode))
            #expect(controller.handleKeyEvent(event))
        }
        try edit(width, value: "315", keyCode: 48)
        #expect(width.integerValue == 315 && height.currentEditor() != nil)
        try edit(height, value: "888", keyCode: 53)
        #expect(height.integerValue == 190)
        try edit(width, value: "oops", keyCode: 36)
        #expect(width.integerValue == 315)
        try edit(height, value: "9999", keyCode: 36)
        #expect(height.integerValue == 700)
        #expect(captured == nil)
        #expect(controller.handleShortcut(.confirmCapture))
        #expect(captured == .area(displayID: display.id, rect: CGRect(x: screen.minX + 200, y: screen.minY, width: 315, height: 700)))
        #expect(control.superview == nil)
    }

    @Test func nonKeyCanvasEntryAndMovementRefreshCrosshair() throws {
        _ = NSApplication.shared
        let display = CaptureDisplay(id: 72, name: "Non-key cursor fixture", frame: CGRect(x: -1000, y: 100, width: 800, height: 600), scale: 1)
        let controller = CaptureUIController()
        let view = controller.makeSelectionOverlay(for: display)
        let window = CapturePanel(contentRect: display.frame)
        window.contentView = view
        defer { controller.dismiss(); window.close() }
        #expect(!window.isKeyWindow)
        view.updateTrackingAreas()
        let tracking = try #require(view.trackingAreas.first)
        #expect(tracking.options.contains(.activeAlways))
        #expect(tracking.options.contains(.mouseEnteredAndExited))
        #expect(tracking.options.contains(.mouseMoved))
        #expect(!tracking.options.contains(.cursorUpdate))
        let moved = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 100, y: 100), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
        NSCursor.arrow.set()
        view.mouseEntered(with: moved)
        #expect(NSCursor.current === NSCursor.crosshair)
        NSCursor.arrow.set()
        view.mouseMoved(with: moved)
        #expect(NSCursor.current === NSCursor.crosshair)
        controller.dismiss()
        view.mouseMoved(with: moved)
        #expect(NSCursor.current === NSCursor.arrow)
    }

    @Test func recordingAreaCursorsMatchPressTargetsAndStayWithThePressedDisplay() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -1200, y: 200, width: 600, height: 600)
        let display = CaptureDisplay(id: 76, name: "Pressed canvas", frame: screen, scale: 1)
        let neighbor = CaptureDisplay(id: 77, name: "Adjacent canvas", frame: screen.offsetBy(dx: 600, dy: 0), scale: 1)
        let controller = CaptureUIController()
        controller.loadPreferences(mode: .screenRecording)
        let canvas = controller.makeSelectionOverlay(for: display)
        let otherCanvas = controller.makeSelectionOverlay(for: neighbor)
        let panel = CapturePanel(contentRect: screen)
        let otherPanel = CapturePanel(contentRect: neighbor.frame)
        panel.contentView = canvas
        otherPanel.contentView = otherCanvas
        defer { controller.dismiss(); panel.close(); otherPanel.close() }

        let rect = CGRect(x: -1050, y: 430, width: 240, height: 150)
        let across = CGPoint(x: neighbor.frame.midX, y: rect.midY)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let topRight = CGPoint(x: rect.maxX, y: rect.maxY)
        func selectCrop() throws {
            try sendMouse(.leftMouseDown, to: canvas, at: rect.origin)
            try sendMouse(.leftMouseUp, to: canvas, at: topRight)
        }
        try selectCrop()

        let targets: [(CGPoint, NSCursor.FrameResizePosition)] = [
            (rect.origin, .bottomLeft),
            (CGPoint(x: rect.midX, y: rect.minY), .bottom),
            (CGPoint(x: rect.maxX, y: rect.minY), .bottomRight),
            (CGPoint(x: rect.maxX, y: rect.midY), .right),
            (CGPoint(x: rect.maxX, y: rect.maxY), .topRight),
            (CGPoint(x: rect.midX, y: rect.maxY), .top),
            (CGPoint(x: rect.minX, y: rect.maxY), .topLeft),
            (CGPoint(x: rect.minX, y: rect.midY), .left),
            (CGPoint(x: rect.minX + 3, y: rect.minY + 7), .bottomLeft), // Handle wins over left edge.
            (CGPoint(x: rect.minX - 7, y: rect.maxY + 7), .topLeft), // Handle extends past the edge band.
            (CGPoint(x: rect.minX + 3, y: rect.minY + 24), .left),
            (CGPoint(x: rect.maxX - 3, y: rect.minY + 24), .right),
            (CGPoint(x: rect.minX + 24, y: rect.minY + 3), .bottom),
            (CGPoint(x: rect.minX + 24, y: rect.maxY - 3), .top),
        ]
        for (point, position) in targets {
            let expected = NSCursor.frameResize(position: position, directions: .all)
            let image = try #require(expected.image.tiffRepresentation)
            try sendMouse(.mouseMoved, to: canvas, at: point)
            #expect(NSCursor.current.image.tiffRepresentation == image)
            try sendMouse(.leftMouseDown, to: canvas, at: point)
            try sendMouse(.mouseMoved, to: otherCanvas, at: across)
            #expect(NSCursor.current.image.tiffRepresentation == image)
            #expect(controller.handleShortcut(.cancelCapture))
            try selectCrop()
        }
        try sendMouse(.leftMouseDown, to: canvas, at: topRight)
        try sendMouse(.leftMouseDragged, to: canvas, at: across)
        let diagonal = try #require(NSCursor.frameResize(position: .topRight, directions: .all).image.tiffRepresentation)
        #expect(NSCursor.current.image.tiffRepresentation == diagonal)
        try sendMouse(.leftMouseUp, to: canvas, at: across)
        #expect(NSCursor.current === NSCursor.crosshair)
        #expect(controller.handleShortcut(.cancelCapture))
        try selectCrop()

        try sendMouse(.mouseMoved, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.openHand)
        try sendMouse(.leftMouseDown, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.closedHand)
        try sendMouse(.leftMouseUp, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.openHand)
        try sendMouse(.leftMouseDown, to: canvas, at: center)
        try sendMouse(.leftMouseDragged, to: canvas, at: across)
        panel.resetCursorRects()
        otherPanel.resetCursorRects()
        #expect(NSCursor.current === NSCursor.closedHand)
        try sendMouse(.leftMouseUp, to: canvas, at: across)
        #expect(NSCursor.current === NSCursor.crosshair)
    }

    @Test func stationaryCursorFollowsRestoredAreaAnnotationToolsAndCancel() throws {
        _ = NSApplication.shared
        let pointer = NSEvent.mouseLocation
        let screen = CGRect(x: pointer.x - 500, y: pointer.y - 400, width: 1000, height: 800)
        let display = CaptureDisplay(id: 78, name: "Stationary cursor", frame: screen, scale: 1)
        let controller = CaptureUIController()
        defer { controller.dismiss() }
        controller.present(catalog: CaptureCatalog(displays: [display], windows: []))
        let canvas = try #require(NSApp.windows.flatMap { descendants($0.contentView) }.first {
            $0.accessibilityLabel() == "Capture selection on Stationary cursor"
        })
        let rect = CGRect(x: pointer.x - 100, y: pointer.y - 70, width: 200, height: 140)
        controller.previousArea = { (.area(displayID: display.id, rect: rect), screen) }
        #expect(NSCursor.current === NSCursor.crosshair)
        #expect(controller.handleShortcut(.selectLastArea))
        #expect(NSCursor.current === NSCursor.openHand)
        NSCursor.arrow.set()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(NSCursor.current === NSCursor.openHand)
        controller.editor.select(.pen)
        #expect(NSCursor.current === NSCursor.crosshair)
        controller.editor.select(.text)
        #expect(NSCursor.current === NSCursor.iBeam)
        controller.editor.select(.select)
        #expect(NSCursor.current === NSCursor.openHand)
        #expect(controller.handleShortcut(.fullscreenMode))
        #expect(NSCursor.current === NSCursor.crosshair)
        #expect(controller.handleShortcut(.selectLastArea))
        try sendMouse(.leftMouseDown, to: canvas, at: pointer)
        #expect(NSCursor.current === NSCursor.closedHand)
        #expect(controller.handleShortcut(.cancelCapture))
        #expect(NSCursor.current === NSCursor.crosshair)
        try sendMouse(.leftMouseUp, to: canvas, at: pointer)
        #expect(NSCursor.current === NSCursor.crosshair)
    }

    @Test func fullDisplayCropDoesNotPanButStillResizes() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -1200, y: 200, width: 600, height: 600)
        let display = CaptureDisplay(id: 79, name: "Full crop", frame: screen, scale: 1)
        let controller = CaptureUIController()
        let canvas = controller.makeSelectionOverlay(for: display)
        let panel = CapturePanel(contentRect: screen)
        panel.contentView = canvas
        defer { controller.dismiss(); panel.close() }
        var captured: CaptureTarget?
        controller.onCapture = { _, _, target, _, _ in captured = target }

        try sendMouse(.leftMouseDown, to: canvas, at: screen.origin)
        try sendMouse(.leftMouseUp, to: canvas, at: CGPoint(x: screen.maxX, y: screen.maxY))
        let center = CGPoint(x: screen.midX, y: screen.midY)
        let destination = CGPoint(x: center.x + 40, y: center.y + 50)
        try sendMouse(.mouseMoved, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.crosshair)
        try sendMouse(.leftMouseDown, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.crosshair)
        try sendMouse(.leftMouseUp, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.crosshair)
        #expect(captured == nil)
        try sendMouse(.leftMouseDown, to: canvas, at: center)
        try sendMouse(.leftMouseDragged, to: canvas, at: destination)
        #expect(NSCursor.current === NSCursor.crosshair)
        try sendMouse(.leftMouseUp, to: canvas, at: destination)

        let edge = CGPoint(x: screen.minX, y: screen.midY)
        let inset = CGPoint(x: edge.x + 50, y: edge.y)
        try sendMouse(.mouseMoved, to: canvas, at: edge)
        let horizontal = try #require(NSCursor.frameResize(position: .left, directions: .all).image.tiffRepresentation)
        #expect(NSCursor.current.image.tiffRepresentation == horizontal)
        try sendMouse(.leftMouseDown, to: canvas, at: edge)
        try sendMouse(.leftMouseUp, to: canvas, at: inset)
        try sendMouse(.mouseMoved, to: canvas, at: center)
        #expect(NSCursor.current === NSCursor.openHand) // Height fills the display; horizontal movement is possible.
        #expect(captured == nil)
        #expect(controller.handleShortcut(.confirmCapture))
        #expect(captured == .area(displayID: display.id, rect: CGRect(x: inset.x, y: screen.minY, width: 550, height: 600)))
    }

    @Test func virtualHandoffClearsTheLatchedCursorAndDiscardsUnfinishedGestures() throws {
        _ = NSApplication.shared
        let suite = "KarutoVirtualHandoffTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let screen = CGRect(x: -1200, y: 200, width: 600, height: 600)
        let display = CaptureDisplay(id: 80, name: "Handoff", frame: screen, scale: 1)
        let controller = CaptureUIController(settings: settings)
        controller.instantCapture = false
        let canvas = controller.makeSelectionOverlay(for: display)
        let panel = CapturePanel(contentRect: screen)
        panel.contentView = canvas
        defer { controller.dismiss(); panel.close() }
        var captured: CaptureTarget?
        controller.onCapture = { _, _, target, _, _ in captured = target }

        let crop = CGRect(x: -1100, y: 300, width: 200, height: 140)
        let interior = CGPoint(x: crop.midX, y: crop.midY)
        let moved = CGPoint(x: interior.x + 180, y: interior.y + 110)
        controller.handleVirtualInput(.pressed(clickCount: 1), at: crop.origin)
        controller.handleVirtualInput(.released, at: CGPoint(x: crop.maxX, y: crop.maxY))
        controller.handleVirtualInput(.pressed(clickCount: 1), at: interior)
        controller.handleVirtualInput(.dragged, at: moved)
        controller.refreshCursor(at: moved)
        #expect(NSCursor.current === NSCursor.closedHand)

        controller.cancelVirtualPressForHandoff()
        controller.handleVirtualInput(.released, at: moved) // A queued tap release is harmless.
        try sendMouse(.leftMouseUp, to: canvas, at: moved) // So is a native release without a new press.
        #expect(NSCursor.current === NSCursor.crosshair)
        controller.refreshCursor(at: interior)
        #expect(NSCursor.current === NSCursor.openHand)
        #expect(settings.lastSelectedArea?.rect == crop)
        #expect(captured == nil)

        controller.editor.select(.pen)
        controller.handleVirtualInput(.pressed(clickCount: 1), at: interior)
        #expect(controller.editor.isDrawing)
        controller.cancelVirtualPressForHandoff()
        #expect(!controller.editor.isDrawing)
        #expect(controller.editor.marks.isEmpty)
        #expect(controller.handleShortcut(.confirmCapture))
        #expect(captured == .area(displayID: display.id, rect: crop))
    }

    enum ReplacementFinish: CaseIterable { case handoff, release, confirm }

    @Test(arguments: ReplacementFinish.allCases, [false, true])
    func virtualReplacementOnlyKeepsOldAnnotationsAfterHandoff(finish: ReplacementFinish, onOtherDisplay: Bool) {
        _ = NSApplication.shared
        let screen = CGRect(x: -1200, y: 200, width: 600, height: 600)
        let display = CaptureDisplay(id: 81, name: "Replacement", frame: screen, scale: 1)
        let neighbor = CaptureDisplay(id: 82, name: "Replacement neighbor", frame: screen.offsetBy(dx: screen.width, dy: 0), scale: 1)
        let controller = CaptureUIController()
        _ = controller.makeSelectionOverlay(for: display)
        if onOtherDisplay { _ = controller.makeSelectionOverlay(for: neighbor) }
        defer { controller.dismiss() }
        var capturedTarget: CaptureTarget?
        var capturedMarks: [AreaAnnotation] = []
        controller.onCapture = { _, _, target, marks, _ in
            capturedTarget = target
            capturedMarks = marks
        }

        let original = CGRect(x: -1100, y: 300, width: 200, height: 140)
        controller.handleVirtualInput(.pressed(clickCount: 1), at: original.origin)
        controller.handleVirtualInput(.released, at: CGPoint(x: original.maxX, y: original.maxY))
        let inkStart = CGPoint(x: original.midX, y: original.midY)
        let inkEnd = CGPoint(x: inkStart.x + 10, y: inkStart.y + 12)
        controller.editor.select(.pen)
        controller.handleVirtualInput(.pressed(clickCount: 1), at: inkStart)
        controller.handleVirtualInput(.dragged, at: inkEnd)
        controller.handleVirtualInput(.released, at: inkEnd)
        controller.editor.select(.select)
        let originalMarks = controller.editor.marks
        #expect(originalMarks.count == 1)

        let replacementDisplay = onOtherDisplay ? neighbor : display
        let replacement = CGRect(x: replacementDisplay.frame.minX + 380, y: 500, width: 140, height: 130)
        let end = CGPoint(x: replacement.maxX, y: replacement.maxY)
        controller.handleVirtualInput(.pressed(clickCount: 1), at: replacement.origin)
        controller.handleVirtualInput(.dragged, at: end)
        controller.refreshKeymap() // A refresh during the preview must not rebase the old ink.
        #expect(!controller.handleShortcut(.undoAnnotation))

        switch finish {
        case .handoff:
            controller.cancelVirtualPressForHandoff()
            controller.handleVirtualInput(.released, at: end)
            #expect(controller.editor.marks == originalMarks)
            #expect(controller.handleShortcut(.undoAnnotation))
            #expect(controller.editor.marks.isEmpty)
            #expect(controller.handleShortcut(.redoAnnotation))
            #expect(controller.editor.marks == originalMarks)
        case .release:
            controller.handleVirtualInput(.released, at: end)
            #expect(controller.editor.marks.isEmpty)
            #expect(!controller.editor.canUndo)
        case .confirm: break
        }
        #expect(capturedTarget == nil)
        #expect(controller.handleShortcut(.confirmCapture))
        let expectedTarget = finish == .handoff ? CaptureTarget.area(displayID: display.id, rect: original)
            : .area(displayID: replacementDisplay.id, rect: replacement)
        #expect(capturedTarget == expectedTarget)
        #expect(capturedMarks == (finish == .handoff ? originalMarks : []))
    }

    private func sendMouse(_ type: NSEvent.EventType, to view: NSView, at point: CGPoint) throws {
        let window = try #require(view.window)
        let event = try #require(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: type == .mouseMoved ? 0 : 1, pressure: 0))
        switch type {
        case .mouseMoved: view.mouseMoved(with: event)
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: Issue.record("Unexpected mouse event")
        }
    }

    private func descendants(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { descendants($0) }
    }
}
