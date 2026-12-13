import AppKit

@MainActor
final class SessionControlsController {
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    var onManual: (() -> Void)?
    var onReselect: (() -> Void)?
    var onRecordingToggle: ((RecordingToggle, Bool) -> Void)?
    var topInset: CGFloat = 18
    private var panel: CapturePanel?
    private var titleLabel: NSTextField?
    private var messageLabel: NSTextField?
    private var recordingButtons: [RecordingToggle: CaptureActionButton] = [:]

    func show(title: String, message: String, stopTitle: String, allowsCancel: Bool = true, allowsManual: Bool = false, allowsReselect: Bool = false, recordingOptions: RecordingOptions? = nil) {
        let expanded = allowsManual || allowsReselect
        dismiss()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 720)
        let width: CGFloat = expanded ? 560 : 420
        let height: CGFloat = expanded ? 118 : 82
        let panel = CapturePanel(contentRect: CGRect(x: bounds.midX - width / 2, y: bounds.maxY - height - topInset, width: width, height: height), level: .statusBar)
        panel.isMovableByWindowBackground = true
        let surface = CaptureSurface(frame: NSRect(origin: .zero, size: panel.contentRect(forFrameRect: panel.frame).size))
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface
        let row = NSStackView()
        row.spacing = 12
        row.orientation = expanded ? .vertical : .horizontal
        row.alignment = expanded ? .leading : .centerY
        pinSubview(row, to: surface.contentView, inset: 12)
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 5
        let titleLabel = captureLabel(title, size: 13, color: .labelColor)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.toolTip = title
        self.titleLabel = titleLabel
        column.addArrangedSubview(titleLabel)
        let label = captureLabel(message, size: 11)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 2
        column.addArrangedSubview(label)
        messageLabel = label
        row.addArrangedSubview(column)
        let actions = NSStackView()
        actions.orientation = .horizontal
        actions.spacing = 10
        row.addArrangedSubview(actions)
        if expanded {
            column.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
            label.lineBreakMode = .byWordWrapping
            label.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            let spacer = NSView()
            actions.addArrangedSubview(spacer)
            actions.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        }
        if allowsReselect {
            let adjust = CaptureActionButton(title: "Adjust Area") { [weak self] in self?.onReselect?() }
            actions.addArrangedSubview(adjust)
        }
        if allowsManual {
            let manual = CaptureActionButton(title: "Scroll Manually") { [weak self] in self?.onManual?() }
            manual.setAccessibilityLabel("Switch to manual scrolling")
            actions.addArrangedSubview(manual)
        }
        if let recordingOptions {
            for toggle in RecordingToggle.allCases {
                let button = CaptureActionButton(title: "") { [weak self] in
                    guard let self, let button = recordingButtons[toggle] else { return }
                    onRecordingToggle?(toggle, !button.isToolActive)
                }
                button.setAccessibilityRole(.checkBox)
                recordingButtons[toggle] = button
                setRecordingEnabled(recordingOptions[keyPath: toggle.option], for: toggle)
                actions.addArrangedSubview(button)
            }
        }
        if !stopTitle.isEmpty {
            let stop = CaptureActionButton(title: stopTitle, symbol: "stop.fill") { [weak self] in self?.onStop?() }
            stop.emphasized = true
            stop.contentTintColor = .systemRed
            stop.setContentCompressionResistancePriority(.required, for: .horizontal)
            actions.addArrangedSubview(stop)
        }
        if allowsCancel {
            let cancel = CaptureActionButton(title: "Cancel") { [weak self] in self?.onCancel?() }
            actions.addArrangedSubview(cancel)
        }
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func update(message: String) { messageLabel?.stringValue = message }
    func update(title: String) {
        titleLabel?.stringValue = title
        titleLabel?.toolTip = title
    }

    func setRecordingEnabled(_ enabled: Bool, for toggle: RecordingToggle) {
        guard let button = recordingButtons[toggle] else { return }
        let (label, symbol, help): (String, String, String)
        switch toggle {
        case .microphone:
            label = "Record microphone"
            symbol = enabled ? "mic.fill" : "mic.slash.fill"
            help = enabled ? "Mute microphone" : "Unmute microphone"
        case .systemAudio:
            label = "Record system audio"
            symbol = enabled ? "speaker.wave.2.fill" : "speaker.slash.fill"
            help = enabled ? "Mute system audio" : "Unmute system audio"
        case .pointer:
            label = "Show pointer"
            symbol = enabled ? "cursorarrow" : "cursorarrow.slash"
            help = enabled ? "Hide pointer" : "Show pointer"
        }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.setAccessibilityLabel(label)
        button.toolTip = help
        button.isToolActive = enabled
        button.needsDisplay = true
    }

    func setRecordingUpdating(_ updating: Bool) {
        for button in recordingButtons.values { button.isEnabled = !updating }
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
        titleLabel = nil
        messageLabel = nil
        recordingButtons.removeAll()
    }
}
