import AppKit

/// The text view sits in the capture. A separate floating panel keeps controls
/// outside the box and lets the insertion point survive formatting changes.
@MainActor
final class AnnotationTextEditor: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    private static let alignmentShortcuts: [(value: AnnotationTextStyle.Alignment, name: String, action: ShortcutAction)] = [
        (.left, "left", .alignTextLeft), (.center, "center", .alignTextCenter), (.right, "right", .alignTextRight)
    ]
    private static let styleShortcuts: [(name: String, action: ShortcutAction, property: WritableKeyPath<AnnotationTextStyle, Bool>)] = [
        ("Bold", .boldText, \.bold), ("Italic", .italicText, \.italic), ("Underline", .underlineText, \.underline)
    ]

    let input: CapturePanel
    let formatting: CapturePanel
    let textView = NSTextView()
    private let slider = NSSlider()
    private let sizeField = NSTextField()
    private let alignment = NSSegmentedControl()
    private var styleButtons: [CaptureActionButton] = []
    private(set) var style: AnnotationTextStyle
    private let color: AnnotationColor
    var keymap: KeymapController? { didSet { updateShortcutHints() } }
    private var shortcuts: KeymapConfiguration { keymap?.configuration ?? KeymapConfiguration() }
    let initialBox: CGRect
    var onChange: (() -> Void)?
    var onCommit: (() -> Void)?

    init(mark: AreaAnnotation, keymap: KeymapController?) {
        style = mark.textStyle
        color = mark.color
        initialBox = mark.rect
        self.keymap = keymap
        input = CapturePanel(contentRect: mark.rect, level: CapturePanel.annotationInputLevel)
        formatting = CapturePanel(contentRect: CGRect(x: 0, y: 0, width: 316, height: 78), level: CapturePanel.annotationFormattingLevel)
        super.init()
        formatting.becomesKeyOnlyIfNeeded = true
        input.contentMinSize = .zero
        input.hasShadow = false
        input.backgroundColor = NSColor.black.withAlphaComponent(0.01)
        input.setAccessibilityLabel("Edit annotation text")
        textView.drawsBackground = false
        textView.selectedTextAttributes[.backgroundColor] = NSColor.gray.withAlphaComponent(0.45)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: AnnotationTextStyle.inset, height: AnnotationTextStyle.inset)
        textView.setAccessibilityLabel("Annotation text")
        textView.string = mark.label
        textView.delegate = self
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.documentView = textView
        input.contentView = scroll

        let surface = CaptureSurface()
        surface.cornerRadius = 11
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        pinSubview(rows, to: surface.contentView, inset: 8)
        let sizeRow = NSStackView()
        sizeRow.spacing = 6
        sizeRow.addArrangedSubview(NSTextField(labelWithString: "Size"))
        slider.minValue = AnnotationTextStyle.sizes.lowerBound
        slider.maxValue = AnnotationTextStyle.sizes.upperBound
        slider.isContinuous = true
        slider.trackFillColor = .secondaryLabelColor
        slider.target = self
        slider.action = #selector(slideSize)
        slider.setAccessibilityLabel("Font size slider")
        sizeRow.addArrangedSubview(slider)
        sizeField.alignment = .right
        sizeField.delegate = self
        sizeField.setAccessibilityLabel("Font size in points")
        sizeField.widthAnchor.constraint(equalToConstant: 44).isActive = true
        sizeRow.addArrangedSubview(sizeField)
        sizeRow.addArrangedSubview(NSTextField(labelWithString: "pt"))
        rows.addArrangedSubview(sizeRow)
        sizeRow.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true

        let choices = NSStackView()
        choices.spacing = 4
        alignment.segmentCount = Self.alignmentShortcuts.count
        alignment.trackingMode = .selectOne
        alignment.selectedSegmentBezelColor = NSColor(white: 0.4, alpha: 1)
        alignment.setAccessibilityLabel("Text alignment")
        for (value, name, _) in Self.alignmentShortcuts {
            let index = value.rawValue
            let label = "Align \(name)"
            alignment.setImage(NSImage(systemSymbolName: "text.align" + name, accessibilityDescription: label), forSegment: index)
            alignment.setWidth(28, forSegment: index)
        }
        alignment.target = self
        alignment.action = #selector(changeAlignment)
        choices.addArrangedSubview(alignment)
        for (name, _, property) in Self.styleShortcuts {
            let button = CaptureActionButton(title: "", symbol: name.lowercased()) { [weak self] in
                guard let self else { return }
                toggleStyle(property)
                focusText()
            }
            button.setAccessibilityLabel(name)
            choices.addArrangedSubview(button)
            styleButtons.append(button)
        }
        choices.addArrangedSubview(NSView())
        let done = CaptureActionButton(title: "Done") { [weak self] in self?.onCommit?() }
        done.emphasized = true
        choices.addArrangedSubview(done)
        rows.addArrangedSubview(choices)
        choices.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        formatting.contentView = surface
        formatting.setAccessibilityLabel("Text formatting")
        updateShortcutHints()
        updateFormat()
    }

    private func updateShortcutHints() {
        func hint(_ label: String, for action: ShortcutAction) -> String {
            shortcuts.binding(for: action).map { "\(label) · \($0.displayString)" } ?? label
        }
        for (value, name, action) in Self.alignmentShortcuts {
            alignment.setToolTip(hint("Align \(name)", for: action), forSegment: value.rawValue)
        }
        for (button, shortcut) in zip(styleButtons, Self.styleShortcuts) {
            button.toolTip = hint(shortcut.name, for: shortcut.action)
        }
    }

    func position(box: CGRect, screen: CGRect, palette: CGRect?) {
        if input.frame != box { input.setFrame(box, display: true) }
        textView.setFrameSize(CGSize(width: box.width, height: max(box.height, textView.frame.height)))
        // Keep the slider under the pointer when a larger font grows the box.
        guard !formatting.isVisible else { return }
        let frame = ToolbarGeometry.paletteFrame(size: formatting.frame.size, selection: box,
                                               screen: screen, toolbar: palette ?? .null)
        formatting.setFrameOrigin(frame.origin)
    }

    func show() {
        formatting.orderFrontRegardless()
        focusText()
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    func close() {
        onChange = nil
        onCommit = nil
        textView.undoManager?.removeAllActions(withTarget: self)
        sizeField.delegate = nil
        textView.delegate = nil
        formatting.orderOut(nil)
        input.orderOut(nil)
    }

    @objc private func slideSize() {
        style.size = slider.doubleValue.rounded()
        updateFormat()
    }

    @objc private func changeAlignment() {
        guard let value = AnnotationTextStyle.Alignment(rawValue: alignment.selectedSegment) else { return }
        setAlignment(value)
        focusText()
    }

    private func setAlignment(_ value: AnnotationTextStyle.Alignment) {
        guard style.alignment != value else { return }
        var updated = style
        updated.alignment = value
        applyStyle(updated)
    }

    private func focusText() {
        input.makeKeyAndOrderFront(nil)
        input.makeFirstResponder(textView)
    }

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard keymap?.isRecordingShortcut != true, let window = event.window, window === input || window === formatting,
              let binding = ShortcutBinding(event: event), let action = shortcuts.action(for: binding, in: .textEditing) else { return false }
        let responder = window.firstResponder as? NSTextView
        guard responder?.hasMarkedText() != true else { return false }
        if action == .finishText || (action == .confirmText && window === input) {
            onCommit?()
            return true
        }
        if action == .confirmText && window === formatting {
            acceptSizeEntry()
            focusText()
            return true
        }
        guard let responder else { return false }
        if responder === textView, let shortcut = Self.alignmentShortcuts.first(where: { $0.action == action }) {
            setAlignment(shortcut.value)
            return true
        }
        if responder === textView, let shortcut = Self.styleShortcuts.first(where: { $0.action == action }) {
            toggleStyle(shortcut.property)
            return true
        }
        switch action {
        case .selectAllText: responder.selectAll(nil)
        case .copyText: responder.copy(nil)
        case .cutText: responder.cut(nil)
        case .pasteText: responder.paste(nil)
        case .undoText: responder.undoManager?.undo()
        case .redoText: responder.undoManager?.redo()
        case .insertTextLineBreak where responder === textView:
            responder.insertText("\n", replacementRange: responder.selectedRange())
        default: return false
        }
        return true
    }

    private func toggleStyle(_ property: WritableKeyPath<AnnotationTextStyle, Bool>) {
        var updated = style
        updated[keyPath: property].toggle()
        applyStyle(updated)
    }

    private func applyStyle(_ updated: AnnotationTextStyle) {
        let previous = style
        textView.undoManager?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated { editor.applyStyle(previous) }
        }
        style = updated
        updateFormat()
    }

    private var enteredSize: Double? {
        let typed = sizeField.currentEditor()?.string ?? sizeField.stringValue
        guard let size = try? Double(typed.trimmingCharacters(in: .whitespaces), format: .number, lenient: false),
              size.isFinite else { return nil }
        return size
    }

    func acceptSizeEntry() {
        if let size = enteredSize {
            style.size = min(max(size, AnnotationTextStyle.sizes.lowerBound), AnnotationTextStyle.sizes.upperBound)
        }
        updateFormat()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let size = enteredSize, AnnotationTextStyle.sizes.contains(size) else { return }
        style.size = size
        updateFormat(syncEntry: false)
    }

    func controlTextDidEndEditing(_ obj: Notification) { acceptSizeEntry() }

    func textDidChange(_ notification: Notification) { onChange?() }

    private func updateFormat(syncEntry: Bool = true) {
        let attributes = style.attributes(color: color)
        textView.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: (textView.string as NSString).length))
        textView.typingAttributes = attributes
        // NSTextView also uses this paragraph style for empty lines.
        textView.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        slider.doubleValue = style.size
        if syncEntry { sizeField.stringValue = style.size.formatted(.number.precision(.fractionLength(0...2))) }
        alignment.selectedSegment = style.alignment.rawValue
        for (button, enabled) in zip(styleButtons, [style.bold, style.italic, style.underline]) {
            button.isToolActive = enabled
        }
        onChange?()
    }
}
