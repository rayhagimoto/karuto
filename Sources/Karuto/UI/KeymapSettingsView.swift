import AppKit

/// A recorder edits the command registry, never a separate set of UI shortcuts.
@MainActor
final class KeymapSettingsView: NSView {
    private let keymap: KeymapController
    private let searchField = NSSearchField()
    private let scroll = NSScrollView()
    private let rows = NSStackView()
    private let emptyResults = NSStackView()
    private let feedback = NSTextField(wrappingLabelWithString: "Choose Record, then press a shortcut. Clear removes an assignment.")
    private let cancelButton = ClosureButton(title: "Cancel Recording")
    private let restoreButton = ClosureButton(title: "Restore Defaults")
    private var recordButtons: [ShortcutAction: ClosureButton] = [:]
    private var bindingLabels: [ShortcutAction: NSTextField] = [:]
    private var clearButtons: [ShortcutAction: ClosureButton] = [:]
    private var shortcutRows: [ShortcutAction: NSView] = [:]
    private var groupHeaders: [String: NSView] = [:]
    private var recordingAction: ShortcutAction?
    private var eventMonitor: Any?

    init(keymap: KeymapController) {
        self.keymap = keymap
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let openMacSettings = ClosureButton(title: ScreenshotShortcutSettings.buttonTitle) { [weak self] in
            guard !ScreenshotShortcutSettings.open() else { return }
            self?.feedback.stringValue = "Couldn’t open \(ScreenshotShortcutSettings.path)."
            self?.feedback.textColor = .systemRed
        }
        styleSettingsButton(openMacSettings)
        let guide = NSTextField(wrappingLabelWithString: ScreenshotShortcutSettings.instructions + " " + ScreenshotShortcutSettings.path + ".")
        guide.font = .systemFont(ofSize: 12)
        guide.textColor = .secondaryLabelColor
        guide.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let shortcutGuide = NSStackView(views: [guide, openMacSettings])
        shortcutGuide.alignment = .centerY
        shortcutGuide.spacing = 16
        shortcutGuide.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        shortcutGuide.wantsLayer = true
        shortcutGuide.layer?.cornerRadius = 16
        shortcutGuide.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.035).cgColor
        shortcutGuide.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shortcutGuide)
        let precedence = NSTextField(wrappingLabelWithString: "When a shortcut is shared in the overlay, focused editing takes priority, followed by selection, capture mode, and general overlay actions. During capture, Stop Capture takes priority over background shortcuts.")
        precedence.font = .systemFont(ofSize: 12)
        precedence.textColor = .secondaryLabelColor
        precedence.translatesAutoresizingMaskIntoConstraints = false
        addSubview(precedence)
        searchField.placeholderString = "Search shortcuts or contexts"
        searchField.setAccessibilityLabel("Search keyboard shortcuts")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(searchField)

        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let document = FlippedKeymapDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rows)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -14),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        let actionsByGroup = Dictionary(grouping: ShortcutAction.allCases, by: \.group)
        for action in ShortcutAction.allCases where groupHeaders[action.group] == nil {
            let group = NSTextField(labelWithString: action.group)
            group.font = .systemFont(ofSize: 12, weight: .semibold)
            group.textColor = .secondaryLabelColor
            let header = NSStackView(views: [group])
            header.edgeInsets = NSEdgeInsets(top: groupHeaders.isEmpty ? 4 : 28, left: 16, bottom: 12, right: 16)
            rows.addArrangedSubview(header)
            groupHeaders[action.group] = header
            for member in actionsByGroup[action.group, default: []] { addRow(for: member) }
        }
        emptyResults.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        emptyResults.addArrangedSubview(captureLabel("No matching shortcuts", size: 13))
        rows.addArrangedSubview(emptyResults)
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .secondaryLabelColor
        feedback.maximumNumberOfLines = 3
        feedback.translatesAutoresizingMaskIntoConstraints = false
        addSubview(feedback)
        cancelButton.handler = { [weak self] in self?.cancelRecording() }
        restoreButton.handler = { [weak self] in self?.restoreDefaults() }
        styleSettingsButton(restoreButton)
        styleSettingsButton(cancelButton)
        let footer = NSStackView(views: [restoreButton, NSView(), cancelButton])
        footer.orientation = .horizontal
        footer.spacing = 12
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footer)
        NSLayoutConstraint.activate([
            shortcutGuide.topAnchor.constraint(equalTo: topAnchor),
            shortcutGuide.leadingAnchor.constraint(equalTo: leadingAnchor),
            shortcutGuide.trailingAnchor.constraint(equalTo: trailingAnchor),
            precedence.topAnchor.constraint(equalTo: shortcutGuide.bottomAnchor, constant: 12),
            precedence.leadingAnchor.constraint(equalTo: leadingAnchor),
            precedence.trailingAnchor.constraint(equalTo: trailingAnchor),
            searchField.topAnchor.constraint(equalTo: precedence.bottomAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: feedback.topAnchor, constant: -16),
            feedback.leadingAnchor.constraint(equalTo: leadingAnchor),
            feedback.trailingAnchor.constraint(equalTo: trailingAnchor),
            feedback.heightAnchor.constraint(equalToConstant: 42),
            feedback.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 32)
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func addRow(for action: ShortcutAction) {
        let title = NSTextField(wrappingLabelWithString: action.title)
        title.font = .systemFont(ofSize: 13)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.toolTip = action.title
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let binding = NSTextField(labelWithString: "")
        binding.alignment = .right
        binding.font = .systemFont(ofSize: 13, weight: .medium)
        binding.widthAnchor.constraint(equalToConstant: 94).isActive = true
        let record = ClosureButton(title: "Record") { [weak self] in self?.beginRecording(action) }
        record.setAccessibilityLabel("Record shortcut for " + action.title)
        styleSettingsButton(record)
        record.widthAnchor.constraint(equalToConstant: 88).isActive = true
        let clear = ClosureButton(title: "", symbol: "xmark.circle") { [weak self] in self?.clear(action) }
        clear.isBordered = false
        clear.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        clear.heightAnchor.constraint(equalToConstant: 32).isActive = true
        clear.contentTintColor = .secondaryLabelColor
        clear.toolTip = "Clear shortcut"
        clear.setAccessibilityLabel("Clear shortcut for " + action.title)
        clear.widthAnchor.constraint(equalToConstant: 32).isActive = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [title, spacer, binding, record, clear])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 12)
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        row.heightAnchor.constraint(equalToConstant: 56).isActive = true
        recordButtons[action] = record
        bindingLabels[action] = binding
        clearButtons[action] = clear
        shortcutRows[action] = row
    }

    func refresh() {
        for action in ShortcutAction.allCases {
            let binding = keymap.configuration.binding(for: action)
            bindingLabels[action]?.stringValue = binding?.displayString ?? "Unassigned"
            bindingLabels[action]?.textColor = binding == nil ? .secondaryLabelColor : .labelColor
            bindingLabels[action]?.setAccessibilityLabel(action.title + ": " + (binding?.displayString ?? "Unassigned"))
            recordButtons[action]?.title = recordingAction == action ? "Listening…" : "Record"
            recordButtons[action]?.isEnabled = recordingAction == nil
            clearButtons[action]?.isEnabled = recordingAction == nil && binding != nil
        }
        cancelButton.isHidden = recordingAction == nil
        restoreButton.isEnabled = recordingAction == nil
        searchField.isEnabled = recordingAction == nil
        filterShortcuts()
    }

    @objc private func searchChanged() {
        filterShortcuts()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func filterShortcuts() {
        let query = Self.searchTerms(searchField.stringValue)
        let searchesBinding = query.first.map { ["command", "option", "control", "shift"].contains($0) } ?? false
        var visibleGroups: Set<String> = []
        for action in ShortcutAction.allCases {
            let binding = keymap.configuration.binding(for: action)?.displayString ?? "Unassigned"
            let keys = Self.searchTerms(binding)
            let fields = [action.title, action.group, binding].map { Self.searchTerms($0).joined(separator: " ") }
            let matches = searchesBinding ? query.allSatisfy(keys.contains) : query.allSatisfy { term in
                fields.contains { field in term.isSubsequence(of: field) }
            }
            shortcutRows[action]?.isHidden = !matches
            if matches { visibleGroups.insert(action.group) }
        }
        for (group, header) in groupHeaders { header.isHidden = !visibleGroups.contains(group) }
        emptyResults.isHidden = !visibleGroups.isEmpty
    }

    private static func searchTerms(_ value: String) -> [String] {
        let symbols: [Character: String] = [
            "⌘": "command", "⌥": "option", "⌃": "control", "⇧": "shift", "↩": "return",
            "⎋": "escape", "⇥": "tab", "↑": "up", "↓": "down", "←": "left", "→": "right",
            "⌫": "backspace", "⌦": "delete"
        ]
        let aliases = ["cmd": "command", "alt": "option", "opt": "option", "ctrl": "control",
                       "ctl": "control", "esc": "escape", "enter": "return"]
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let expanded = folded.map { (character: Character) -> String in
            if let symbol = symbols[character] { return " \(symbol) " }
            return String(character)
        }.joined()
        let terms = expanded.split { $0.isWhitespace || "+-–—".contains($0) }
        return terms.map { aliases[String($0)] ?? String($0) }
    }

    private func beginRecording(_ action: ShortcutAction) {
        guard recordingAction == nil else { return }
        keymap.beginRecording()
        recordingAction = action
        feedback.stringValue = "Press a shortcut for “\(action.title)”. Escape can be assigned; use Cancel Recording to stop."
        feedback.textColor = .secondaryLabelColor
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, self.recordingAction != nil else { return false }
                if let binding = ShortcutBinding(event: event) { self.assign(binding) }
                // Consume command keys before native menu equivalents or controls.
                return true
            }
            return consumed ? nil : event
        }
        refresh()
    }

    private func assign(_ binding: ShortcutBinding) {
        guard let action = recordingAction else { return }
        do {
            try keymap.update(action: action, binding: binding)
            finishRecording()
            feedback.stringValue = "\(action.title): \(binding.displayString)"
            feedback.textColor = .secondaryLabelColor
        } catch { show(error) }
        refresh()
    }

    func cancelRecording() {
        guard recordingAction != nil else { return }
        finishRecording()
        do {
            try keymap.endRecording()
            feedback.stringValue = "Recording canceled. Your shortcuts are unchanged."
            feedback.textColor = .secondaryLabelColor
        } catch { show(error) }
        refresh()
    }

    private func finishRecording() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        recordingAction = nil
    }

    private func clear(_ action: ShortcutAction) {
        do {
            try keymap.update(action: action, binding: nil)
            feedback.stringValue = "\(action.title) is unassigned."
            feedback.textColor = .secondaryLabelColor
        } catch { show(error) }
        refresh()
    }

    private func restoreDefaults() {
        do {
            try keymap.resetDefaults()
            feedback.stringValue = "Default shortcuts restored. Session toggles are unassigned."
            feedback.textColor = .secondaryLabelColor
        } catch { show(error) }
        refresh()
    }

    private func show(_ error: Error) {
        feedback.stringValue = error.localizedDescription
        feedback.textColor = .systemOrange
    }
}

private extension String {
    func isSubsequence(of text: String) -> Bool {
        var remaining = makeIterator()
        var next = remaining.next()
        for character in text where character == next { next = remaining.next() }
        return next == nil
    }
}

@MainActor
private final class FlippedKeymapDocument: NSView {
    override var isFlipped: Bool { true }
}
