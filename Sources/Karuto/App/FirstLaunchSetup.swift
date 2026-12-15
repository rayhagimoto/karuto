import AppKit

enum FirstLaunchStep: String, CaseIterable {
    case screenRecording, accessibility, microphone, screenshotShortcuts, ready, finished

    var permission: SetupPermission? {
        switch self {
        case .screenRecording: .screenRecording
        case .accessibility: .accessibility
        case .microphone: .microphone
        default: nil
        }
    }

    var label: String {
        switch self {
        case .screenRecording: "Screen Access"
        case .accessibility: "Accessibility"
        case .microphone: "Microphone"
        case .screenshotShortcuts: "Screenshot Shortcuts"
        case .ready, .finished: "Finish"
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: "display"
        case .accessibility: "accessibility"
        case .microphone: "mic"
        case .screenshotShortcuts: "keyboard"
        case .ready, .finished: "flag"
        }
    }

    var next: FirstLaunchStep { Self.allCases.drop(while: { $0 != self }).dropFirst().first ?? .finished }
}

@MainActor
final class FirstLaunchSetup: NSObject, NSWindowDelegate {
    private static let accent = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 203 / 255, green: 166 / 255, blue: 247 / 255, alpha: 1)
        }
        return NSColor(srgbRed: 102 / 255, green: 68 / 255, blue: 146 / 255, alpha: 1)
    }
    private static let darkGlassTint = NSColor(srgbRed: 24 / 255, green: 24 / 255, blue: 37 / 255, alpha: 1)
    private static let accentButtonText = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkGlassTint : .white
    }
    private let settings: AppSettings
    private let support: any SetupSupporting
    private let skipsSetup: Bool
    private let captureShortcut: () -> ShortcutBinding?
    private let openCapture: () -> Void
    private var window: NSWindow?
    private weak var root: NSView?
    private var content: NSView?
    private var requestedScreenAccess = false
    private var requestingMicrophone = false
    private var openedKeyboardSettings = false
    private var message: NSTextField?

    init(settings: AppSettings, support: any SetupSupporting, skipsSetup: Bool = false,
         captureShortcut: @escaping () -> ShortcutBinding?, openCapture: @escaping () -> Void) {
        self.settings = settings
        self.support = support
        self.skipsSetup = skipsSetup
        self.captureShortcut = captureShortcut
        self.openCapture = openCapture
    }

    func showIfAutomatic() {
        guard !skipsSetup, !settings.firstLaunchSetupDeferred, window == nil else { return }
        show()
    }

    /// Let capture proceed after access is granted, even if the optional steps are deferred.
    func interceptCapture() -> Bool {
        guard !skipsSetup, settings.firstLaunchStep != .finished else { return false }
        if support.authorization(for: .screenRecording) != .allowed {
            show()
            return true
        }
        window?.close()
        return false
    }

    func show() {
        guard settings.firstLaunchStep != .finished else { return }
        settings.firstLaunchSetupDeferred = false
        if let window {
            refresh()
            window.makeKeyAndOrderFront(nil)
        } else {
            let size = NSSize(width: 640, height: 580)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Set up Karuto"
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            let glass = SettingsGlassSurface(opacity: 0.55, darkTint: Self.darkGlassTint)
            root = KarutoWindowStyle.configure(window, size: size, surface: glass).content
            self.window = window
            refresh()
            window.center()
            KarutoWindowStyle.show(window)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }

    func windowWillClose(_ notification: Notification) {
        if settings.firstLaunchStep != .finished { settings.firstLaunchSetupDeferred = true }
        window = nil
        content = nil
        message = nil
    }

    private func refresh() {
        guard window != nil, let root else { return }
        let screenAllowed = support.authorization(for: .screenRecording) == .allowed
        var step = screenAllowed ? settings.firstLaunchStep : .screenRecording
        while let permission = step.permission,
              (permission == .screenRecording ? screenAllowed : support.authorization(for: permission) == .allowed) {
            step = step.next
        }
        settings.firstLaunchStep = step

        content?.removeFromSuperview()
        let content = NSView()
        pinSubview(content, to: root)
        self.content = content

        let sidebar = NSStackView()
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 5
        let pages = FirstLaunchStep.allCases.dropLast()
        for page in pages {
            let current = page == step
            let granted = page.permission.map { support.authorization(for: $0) == .allowed } ?? false
            let symbol = NSImageView(image: NSImage(systemSymbolName: granted && !current ? "checkmark" : page.symbol,
                                                    accessibilityDescription: nil) ?? NSImage())
            symbol.contentTintColor = current || granted ? Self.accent : .secondaryLabelColor
            symbol.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            symbol.widthAnchor.constraint(equalToConstant: 20).isActive = true
            let color: NSColor = current ? Self.accent : .secondaryLabelColor
            let label = captureLabel(page.label, size: 13, color: color)
            label.font = .systemFont(ofSize: 13, weight: current ? .semibold : .medium)
            let row = NSStackView(views: [symbol, label, NSView()])
            row.spacing = 9
            row.setCustomSpacing(0, after: label)
            row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            if current {
                let highlight = NSBox()
                highlight.boxType = .custom
                highlight.cornerRadius = 12
                highlight.borderWidth = 0
                highlight.fillColor = Self.accent.withAlphaComponent(0.14)
                highlight.contentViewMargins = .zero
                highlight.contentView = row
                sidebar.addArrangedSubview(highlight)
                highlight.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
                highlight.heightAnchor.constraint(equalToConstant: 36).isActive = true
                label.setAccessibilityLabel(page.label + ", current step")
            } else {
                if granted { label.setAccessibilityLabel(page.label + ", allowed") }
                sidebar.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
            }
        }
        let appIcon = NSImageView(image: NSApp.applicationIconImage)
        appIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let identity = NSStackView(views: [appIcon, captureLabel("Karuto", size: 12)])
        identity.spacing = 8

        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 16
        let footer = NSStackView()
        footer.spacing = 8
        for view in [sidebar, identity, body, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: content.topAnchor, constant: 52),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            sidebar.widthAnchor.constraint(equalToConstant: 188),
            identity.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            identity.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            body.topAnchor.constraint(equalTo: sidebar.topAnchor),
            body.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 20),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            body.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor, constant: -16),
            footer.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            footer.leadingAnchor.constraint(greaterThanOrEqualTo: body.leadingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24)
        ])
        populate(step, body: body, footer: footer)
    }

    private func populate(_ step: FirstLaunchStep, body: NSStackView, footer: NSStackView) {
        func addText(_ text: String, to stack: NSStackView, heading: Bool = false) {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = .systemFont(ofSize: heading ? 24 : 13, weight: heading ? .semibold : .regular)
            label.textColor = heading ? .labelColor : .secondaryLabelColor
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        func intro(_ title: String, _ detail: String) {
            addText(title, to: body, heading: true)
            addText(detail, to: body)
        }
        func card(_ title: String, _ detail: String) {
            let text = NSStackView()
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 6
            let heading = captureLabel(title, size: 13, color: .labelColor)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            text.addArrangedSubview(heading)
            addText(detail, to: text)
            let card = NSView()
            card.wantsLayer = true
            card.layer?.cornerRadius = 16
            card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.035).cgColor
            pinSubview(text, to: card, inset: 16)
            body.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        func button(_ title: String, primary: Bool = false, enabled: Bool = true, action: @escaping (FirstLaunchSetup) -> Void) {
            let button = OnboardingPillButton(title: title, tint: primary ? Self.accent : .labelColor,
                                             fillOpacity: primary ? 0.80 : 0.25) { [weak self] in
                if let self { action(self) }
            }
            styleSettingsButton(button)
            if primary {
                button.keyEquivalent = "\r"
                if enabled {
                    button.attributedTitle = NSAttributedString(string: title, attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Self.accentButtonText
                    ])
                }
            }
            button.isEnabled = enabled
            footer.addArrangedSubview(button)
        }
        func openSettings(_ permission: SetupPermission) {
            button("Open System Settings…", primary: true) { $0.openSettings(for: permission) }
        }
        func skip(_ title: String = "Skip") { button(title) { $0.advance(from: step) } }

        switch step {
        case .screenRecording:
            intro(requestedScreenAccess ? "Enable Screen Access" : "Set up Karuto",
                  "Allow screen access to take screenshots and recordings.")
            card(SetupPermission.screenRecording.title, requestedScreenAccess
                 ? "Turn on Karuto in System Settings and return here. If macOS asks you to quit and reopen, setup will resume when Karuto reopens."
                 : "Required for capture.")
            button("Set Up Later") { $0.window?.close() }
            if requestedScreenAccess {
                button("Check Access") { $0.refresh() }
                openSettings(.screenRecording)
            } else {
                button("Enable Screen Access…", primary: true) {
                    $0.requestedScreenAccess = true
                    $0.support.requestScreenRecording()
                    $0.refresh()
                }
            }
        case .accessibility:
            intro("Accessibility", "Capture scrolling content automatically.")
            card("Optional", "Keep hover menus visible and find scrollable panes. Turn on Karuto in Accessibility settings. Use the add button if Karuto is missing.")
            skip()
            openSettings(.accessibility)
        case .microphone:
            intro("Microphone", "Add your voice to screen recordings.")
            let authorization = support.authorization(for: .microphone)
            card("Optional", authorization == .restricted ? "Microphone access is restricted on this Mac." : "Use your microphone when you turn it on for a recording.")
            skip()
            if authorization == .notRequested {
                button("Allow Microphone…", primary: true, enabled: !requestingMicrophone) { $0.requestMicrophone() }
            } else if authorization == .notEnabled {
                openSettings(.microphone)
            }
        case .screenshotShortcuts:
            intro("Use the macOS screenshot shortcut", ScreenshotShortcutSettings.instructions)
            card("macOS screenshot shortcuts", ScreenshotShortcutSettings.path)
            addText("Decide later in Karuto Settings → Keyboard Shortcuts.", to: body)
            skip(openedKeyboardSettings ? "Continue" : "Decide Later")
            button(ScreenshotShortcutSettings.buttonTitle, primary: true) {
                if ScreenshotShortcutSettings.open() {
                    $0.openedKeyboardSettings = true
                    $0.refresh()
                } else {
                    $0.message?.stringValue = "Couldn’t open macOS Keyboard Settings."
                }
            }
        case .ready:
            intro("Karuto is ready", "Open Karuto from the menu bar to start a capture.")
            if let shortcut = captureShortcut() { card("Open Capture Toolbar", shortcut.displayString) }
            button("Done") { $0.finish(capture: false) }
            button("Open Capture Toolbar", primary: true) { $0.finish(capture: true) }
        case .finished:
            return
        }
        let message = NSTextField(wrappingLabelWithString: "")
        message.font = .systemFont(ofSize: 12)
        message.textColor = .systemRed
        body.addArrangedSubview(message)
        message.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        self.message = message
    }

    private func openSettings(for permission: SetupPermission) {
        Task {
            do { try await support.requestAndOpenSettings(for: permission) }
            catch { message?.stringValue = error.localizedDescription }
        }
    }

    private func requestMicrophone() {
        guard !requestingMicrophone else { return }
        requestingMicrophone = true
        refresh()
        Task { [weak self, support] in
            await support.requestMicrophone()
            self?.requestingMicrophone = false
            self?.refresh()
        }
    }

    private func advance(from step: FirstLaunchStep) {
        guard settings.firstLaunchStep == step else { return }
        settings.firstLaunchStep = step.next
        refresh()
    }

    private func finish(capture: Bool) {
        guard support.authorization(for: .screenRecording) == .allowed else { refresh(); return }
        settings.firstLaunchStep = .finished
        window?.close()
        if capture { openCapture() }
    }
}

@MainActor
private final class OnboardingPillButton: ClosureButton {
    private let tint: NSColor
    private let fillOpacity: CGFloat

    init(title: String, tint: NSColor, fillOpacity: CGFloat, handler: @escaping () -> Void) {
        self.tint = tint
        self.fillOpacity = fillOpacity
        super.init(title: title, handler: handler)
        isBordered = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        let titleWidth = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13)]).width
        return NSSize(width: ceil(titleWidth) + 24, height: 32)
    }

    override func draw(_ dirtyRect: NSRect) {
        tint.withAlphaComponent(isEnabled ? fillOpacity : 0.10).setFill()
        let pill = pillPath(in: bounds)
        pill.fill()
        if isHighlighted {
            tint.withAlphaComponent(0.55).setStroke()
            pillPath(in: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { pillPath(in: bounds).fill() }

    private func pillPath(in rect: NSRect) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
    }
}
