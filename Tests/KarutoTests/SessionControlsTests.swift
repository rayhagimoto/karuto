import AppKit
import Testing
@testable import Karuto

@MainActor
struct SessionControlsTests {
    @Test func panelDismissalClearsTrackingBeforeDetachingAndPreservesHelp() throws {
        final class TrackedView: NSView {
            var clearedWhileAttached = false
            override var toolTip: String? {
                didSet {
                    if toolTip == nil && window != nil { clearedWhileAttached = true }
                }
            }
        }
        _ = NSApplication.shared
        for close in [false, true] {
            let panel = CapturePanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80))
            let container = NSView()
            panel.contentView?.addSubview(container)
            let button = TrackedView()
            button.toolTip = "Unmute microphone"
            container.addSubview(button)
            let alignment = NSSegmentedControl()
            alignment.segmentCount = 2
            alignment.setToolTip("Align left", forSegment: 0)
            container.addSubview(alignment)
            if close { panel.close() } else { panel.orderOut(nil) }
            #expect(button.clearedWhileAttached)
            #expect(button.toolTip == "Unmute microphone")
            #expect(alignment.toolTip(forSegment: 0) == "Align left")
            #expect(alignment.toolTip(forSegment: 1) == nil)
        }
    }

    @Test func recordingControlsToggleIndependentlyWithoutReplacingThePanel() throws {
        _ = NSApplication.shared
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = SessionControlsController()
        var options = RecordingOptions(systemAudio: true)
        controller.onRecordingToggle = { toggle, enabled in
            options[keyPath: toggle.option] = enabled
            controller.setRecordingEnabled(enabled, for: toggle)
        }
        controller.show(title: "Recording", message: "00:00", stopTitle: "Stop",
                        allowsCancel: false, recordingOptions: options)
        defer {
            controller.onRecordingToggle = nil
            controller.dismiss()
        }
        let window = try #require(NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) })
        window.orderOut(nil)
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let buttons = descendants(of: content).compactMap { $0 as? NSButton }
        let mic = try #require(buttons.first { $0.accessibilityLabel() == "Record microphone" })
        let system = try #require(buttons.first { $0.accessibilityLabel() == "Record system audio" })
        let pointer = try #require(buttons.first { $0.accessibilityLabel() == "Show pointer" })
        let stop = try #require(buttons.first { $0.title == "Stop" })
        for button in [mic, system, pointer, stop] {
            #expect(content.bounds.contains(button.convert(button.bounds, to: content)))
        }
        #expect(mic.toolTip == "Unmute microphone")
        #expect(system.toolTip == "Mute system audio")
        #expect(pointer.toolTip == "Hide pointer")
        #expect(pointer.image != nil)

        mic.performClick(nil)
        #expect(options.microphone && options.systemAudio)
        #expect(mic.toolTip == "Mute microphone")
        #expect(mic.accessibilityValue() as? Int == 1)
        system.performClick(nil)
        #expect(options.microphone && !options.systemAudio)
        #expect(system.toolTip == "Unmute system audio")
        #expect(system.accessibilityValue() as? Int == 0)
        pointer.performClick(nil)
        #expect(options.microphone && !options.systemAudio && !options.showsCursor)
        #expect(pointer.toolTip == "Show pointer")
        #expect(pointer.image != nil)
        #expect(pointer.accessibilityValue() as? Int == 0)
        pointer.performClick(nil)
        #expect(options.showsCursor)
        #expect(window.contentView === content)

        controller.setRecordingUpdating(true)
        #expect(!mic.isEnabled && !system.isEnabled && !pointer.isEnabled && stop.isEnabled)
        controller.setRecordingUpdating(false)
        #expect(mic.isEnabled && system.isEnabled && pointer.isEnabled)
    }

    @Test func automaticCaptureOffersManualFallbackAlongsideFinishAndCancel() throws {
        _ = NSApplication.shared
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = SessionControlsController()
        var manualCount = 0
        var stopCount = 0
        var cancelCount = 0
        controller.onManual = { manualCount += 1 }
        controller.onStop = { stopCount += 1 }
        controller.onCancel = { cancelCount += 1 }
        controller.show(title: "Scrolling capture", message: "Capturing automatically. Keep the content visible.", stopTitle: "Finish", allowsManual: true)
        defer { controller.dismiss() }
        let window = try #require(NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) })
        window.orderOut(nil)
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        let views = descendants(of: content)
        let labels = views.compactMap { $0 as? NSTextField }
        let title = try #require(labels.first { $0.stringValue == "Scrolling capture" })
        controller.update(title: "Scrolling capture · Down ⌃J")
        #expect(title.stringValue == "Scrolling capture · Down ⌃J")
        #expect(title.toolTip == title.stringValue)
        #expect(labels.contains { $0.stringValue == "Capturing automatically. Keep the content visible." })
        let buttons = views.compactMap { $0 as? NSButton }
        let manual = try #require(buttons.first { $0.title == "Scroll Manually" })
        let finish = try #require(buttons.first { $0.title == "Finish" })
        let cancel = try #require(buttons.first { $0.title == "Cancel" })
        for button in [manual, finish, cancel] {
            #expect(content.bounds.contains(button.convert(button.bounds, to: content)))
        }
        manual.performClick(nil)
        finish.performClick(nil)
        cancel.performClick(nil)
        #expect(manualCount == 1)
        #expect(stopCount == 1)
        #expect(cancelCount == 1)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
