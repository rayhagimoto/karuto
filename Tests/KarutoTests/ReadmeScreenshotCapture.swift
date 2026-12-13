import AppKit
import Testing
@testable import Karuto

/// An opt-in documentation fixture. It uses isolated preferences and Karuto's own views.
@MainActor
struct ReadmeScreenshotCapture {
    @Test func exportNativeViews() throws {
        guard let directory = ProcessInfo.processInfo.environment["KARUTO_README_SHOTS"] else { return }
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .aqua)
        let files = URL(fileURLWithPath: directory, isDirectory: true)
        let output = files.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let icon = try #require(NSImage(contentsOfFile: "assets/KarutoIcon-Light.png"))
        NSApp.applicationIconImage = icon
        let suite = "Karuto.Readme." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.appearance = .light
        settings.appIcon = .light
        settings.recording = RecordingOptions(showsCursor: true)
        let keymap = KeymapController(settings: settings)
        let controller = SettingsController(settings: settings)
        controller.keymap = keymap
        controller.show()
        let settingsWindow = try #require(NSApp.windows.first { $0.title == "Karuto Settings" })
        defer { settingsWindow.close() }
        let settingsView = try #require(settingsWindow.contentView)
        let appearanceButton = try #require(views(in: settingsView).compactMap { $0 as? NSButton }.first { $0.title == "Appearance" })
        appearanceButton.sendAction(appearanceButton.action, to: appearanceButton.target)
        settingsWindow.orderOut(nil)
        try save(snapshot: settingsView, to: output.appendingPathComponent("settings-appearance-current.png"))
        controller.showKeymap()
        settingsWindow.orderOut(nil)
        try save(snapshot: settingsView, to: output.appendingPathComponent("settings-shortcuts-current.png"))

        let pageURL = files.appendingPathComponent("lookbook.png")
        if let page = NSImage(contentsOf: pageURL) {
            try captureLookbook(page, files: files, settings: settings, keymap: keymap, output: output)
            try captureSession(page: NSImage(contentsOf: files.appendingPathComponent("lookbook-scrolled.png")) ?? page,
                               recording: false, to: output.appendingPathComponent("scrolling-capture.png"))
            try captureSession(page: page, recording: true, to: output.appendingPathComponent("recording-capture.png"))
        }
        try captureRecordingOptions(controller, to: output.appendingPathComponent("recording-setup.png"))
    }

    @Test func exportLiveText() async throws {
        guard let directory = ProcessInfo.processInfo.environment["KARUTO_README_SHOTS"] else { return }
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .aqua)
        let files = URL(fileURLWithPath: directory, isDirectory: true)
        let output = files.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let page = try #require(NSImage(contentsOf: files.appendingPathComponent("ocr-card.png")))
        let frame = CGRect(x: -4000, y: 0, width: 960, height: 700)
        let display = CaptureDisplay(id: 41, name: "Materials", frame: frame, scale: 1)
        let source = try compose(page: page, overlay: nil, host: nil, toolbar: nil, display: display,
                                 crop: CGRect(origin: .zero, size: frame.size), additionalWindows: [])
        let pixels = try #require(source.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let host = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let hostView = try #require(host.contentView)
        let renderer = SelectionOverlayRenderer(size: frame.size, scale: 1)
        renderer.update(rect: hostView.bounds, text: "", resizable: false, preview: true)
        let canvas = NSView(frame: hostView.bounds)
        canvas.layer = renderer.rootLayer
        canvas.wantsLayer = true
        hostView.addSubview(canvas)
        let preview = InlineTextPreview(frame: hostView.bounds, target: .display(id: display.id), canvas: renderer.rootLayer)
        hostView.addSubview(preview)
        defer { preview.close() }
        preview.read { _ in pixels }
        let deadline = ContinuousClock.now + .seconds(10)
        while preview.isReading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        try #require(preview.text.text.contains("Rice paper"))
        let crop = CGRect(x: 65, y: 130, width: 830, height: 525)
        let shot = try compose(page: page, overlay: renderer.rootLayer, host: hostView, toolbar: nil,
                               display: display, crop: crop, additionalWindows: [])
        try save(image: shot, to: output.appendingPathComponent("inline-ocr.png"))
    }

    private func captureRecordingOptions(_ controller: SettingsController, to output: URL) throws {
        let shot = RecordingShot()
        let timer = Timer(timeInterval: 0.2, repeats: false) { _ in
            MainActor.assumeIsolated {
                defer { NSApp.stopModal(withCode: .cancel) }
                shot.result = Result {
                    let panel = try #require(NSApp.modalWindow)
                    let view = try #require(panel.contentView)
                    try save(snapshot: view, to: output)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        _ = controller.chooseRecordingOptions(delaySeconds: 0)
        let result = try #require(shot.result)
        try result.get()
    }

    private func captureLookbook(_ page: NSImage, files: URL, settings: AppSettings,
                                 keymap: KeymapController, output: URL) throws {
        let frame = CGRect(x: -4000, y: 0, width: 960, height: 700)
        let display = CaptureDisplay(id: 41, name: "Lookbook", frame: frame, scale: 1)
        let ui = CaptureUIController(settings: settings)
        ui.keymap = keymap
        ui.present(catalog: CaptureCatalog(displays: [display], windows: []))
        defer { ui.dismiss() }
        let toolbar = try #require(NSApp.windows.first { $0.contentView is CaptureToolbarView })
        let host = try #require(NSApp.windows.first { $0.frame == frame })
        let hostView = try #require(host.contentView)
        let selection = CGRect(x: 111, y: 145, width: 738, height: 502)
        let selectedOnDisplay = selection.offsetBy(dx: frame.minX, dy: frame.minY)
        ui.previousArea = { (.area(displayID: display.id, rect: selectedOnDisplay), frame) }
        try #require(ui.handleShortcut(.selectLastArea))
        toolbar.orderOut(nil)
        host.orderOut(nil)
        let layers = try #require(hostView.subviews.first?.layer)
        let crop = CGRect(x: 65, y: 25, width: 830, height: 670)
        let baseline: () throws -> NSImage = {
            try compose(page: page, overlay: layers, host: hostView, toolbar: toolbar,
                        display: display, crop: crop, additionalWindows: [])
        }
        try save(image: baseline(), to: output.appendingPathComponent("capture-toolbar-light.png"))

        ui.editor.select(.ellipse)
        let colorAction = NSSelectorFromString("changeColor:")
        let color = NSMenuItem()
        color.representedObject = AnnotationColor.black.rawValue
        _ = NSApp.sendAction(colorAction, to: ui.editor, from: color)
        let start = CGPoint(x: frame.minX + 417, y: 370)
        let end = CGPoint(x: frame.minX + 587, y: 530)
        _ = ui.editor.begin(at: start, displayID: display.id)
        ui.editor.drag(to: end)
        ui.editor.end(at: end)
        ui.editor.select(.counter)
        let counterPoint = CGPoint(x: frame.minX + 607, y: 525)
        _ = ui.editor.begin(at: counterPoint, displayID: display.id)
        ui.editor.end(at: counterPoint)
        let palette = try #require(NSApp.windows.first { ui.editor.isPaletteWindow($0) })
        palette.orderOut(nil)
        try save(image: compose(page: page, overlay: layers, host: hostView, toolbar: toolbar,
                                display: display, crop: crop, additionalWindows: [palette]),
                 to: output.appendingPathComponent("area-annotations.png"))

        let cleanImage = try compose(page: page, overlay: nil, host: nil, toolbar: nil,
                                     display: display, crop: selection, additionalWindows: [])
        let pixels = try #require(cleanImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let annotated = try AreaAnnotation.composite(ui.editor.marks, over: pixels, size: selection.size)
        let artifactImage = NSImage(cgImage: annotated, size: selection.size)
        let artifactURL = files.appendingPathComponent("sample.png")
        try save(image: artifactImage, to: artifactURL)
        let artifact = CaptureArtifact(id: UUID(), url: artifactURL, kind: .image,
                                       width: Int(selection.width), height: Int(selection.height))
        let preview = ResultPreviewController()
        preview.show(artifact)
        defer { preview.dismiss(artifact.id) }
        let previewWindow = try #require(NSApp.windows.first { $0.identifier?.rawValue == "capture-preview-\(artifact.id)" })
        previewWindow.orderOut(nil)
        let previewView = try #require(previewWindow.contentView)
        let imageView = try #require(views(in: previewView).compactMap { $0 as? DraggableCaptureImageView }.first)
        imageView.image = artifactImage
        try save(snapshot: previewView, to: output.appendingPathComponent("result-preview.png"))
        let toolbarView = try #require(toolbar.contentView)
        try captureSlider(title: "Toolbar size", alongside: toolbarView, to: output.appendingPathComponent("toolbar-size-slider.png"))
        let paletteView = try #require(palette.contentView)
        try captureSlider(title: "Annotation palette size", alongside: paletteView, to: output.appendingPathComponent("annotation-palette-size.png"))
    }

    private func captureSlider(title: String, alongside controls: NSView, to url: URL) throws {
        let slider = ToolbarSizeMenuView(title: title, scale: 2.0.squareRoot(), onChange: { _ in })
        let controlsImage = try snapshot(controls)
        let card = NSView(frame: CGRect(x: 0, y: 0, width: 332, height: 94))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        card.layer?.cornerRadius = 15
        slider.frame.origin = CGPoint(x: 16, y: 9)
        card.addSubview(slider)
        let sliderImage = try snapshot(card)
        let size = CGSize(width: max(controlsImage.size.width, sliderImage.size.width) + 32,
                          height: controlsImage.size.height + sliderImage.size.height + 38)
        let canvas = NSImage(size: size)
        canvas.lockFocus()
        paper.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
        sliderImage.draw(at: CGPoint(x: (size.width - sliderImage.size.width) / 2, y: 16),
                         from: .zero, operation: .sourceOver, fraction: 1)
        controlsImage.draw(at: CGPoint(x: (size.width - controlsImage.size.width) / 2, y: sliderImage.size.height + 22),
                           from: .zero, operation: .sourceOver, fraction: 1)
        canvas.unlockFocus()
        try save(image: canvas, to: url)
    }

    private func captureSession(page: NSImage, recording: Bool, to output: URL) throws {
        let frame = CGRect(x: -4000, y: 0, width: 960, height: 700)
        let display = CaptureDisplay(id: 41, name: "Lookbook", frame: frame, scale: 1)
        let pane = CGRect(x: frame.minX + 100, y: 32, width: 760, height: 566)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let guide = ScrollContentGuide()
        let border = CaptureOutline(color: .systemRed, width: 2.5)
        defer { guide.dismiss(); border.dismiss() }
        if recording {
            border.show(pane)
        } else {
            guide.show(region: CGRect(origin: .zero, size: pane.size), sourceSize: pane.size,
                       target: .area(displayID: display.id, rect: pane),
                       catalog: CaptureCatalog(displays: [display], windows: []))
        }
        let outline = try #require(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) })
        outline.orderOut(nil)
        let controls = SessionControlsController()
        defer { controls.dismiss() }
        if recording {
            controls.show(title: "Recording", message: "00:03", stopTitle: "Stop", allowsCancel: false,
                          recordingOptions: RecordingOptions())
        } else {
            controls.show(title: "Automatic scrolling", message: "Moving area 760 × 566 · 1,030 px captured.",
                          stopTitle: "Finish", allowsManual: true)
        }
        let panel = try #require(NSApp.windows.first { $0.contentView is CaptureSurface && !before.contains(ObjectIdentifier($0)) })
        panel.orderOut(nil)
        panel.setFrameOrigin(CGPoint(x: frame.midX - panel.frame.width / 2, y: 570))
        let crop = CGRect(x: 67, y: 15, width: 826, height: 675)
        let scrollShot = try compose(page: page, overlay: nil, host: nil, toolbar: nil,
                                     display: display, crop: crop, additionalWindows: [outline, panel],
                                     scrollOffset: page.size.height > 700 ? 480 : 0)
        try save(image: scrollShot, to: output)
    }

    private func compose(page: NSImage, overlay: CALayer?, host: NSView?, toolbar: NSWindow?,
                         display: CaptureDisplay, crop: CGRect, additionalWindows: [NSWindow], scrollOffset: CGFloat = 0) throws -> NSImage {
        let snapshots = try ([toolbar].compactMap { $0 } + additionalWindows).map { window in
            (try snapshot(#require(window.contentView)), window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY))
        }
        let sizeControls = try (host?.subviews.dropFirst() ?? []).filter { !$0.isHidden }.map { (try snapshot($0), $0.frame) }
        let result = NSImage(size: crop.size)
        result.lockFocus()
        defer { result.unlockFocus() }
        let context = try #require(NSGraphicsContext.current?.cgContext)
        context.translateBy(x: -crop.minX, y: -crop.minY)
        let bounds = CGRect(origin: .zero, size: display.frame.size)
        paper.setFill()
        NSBezierPath(rect: bounds).fill()
        page.draw(in: CGRect(x: 0, y: bounds.height - page.size.height + scrollOffset, width: bounds.width, height: page.size.height))
        overlay?.render(in: context)
        for (image, frame) in sizeControls + snapshots { image.draw(in: frame) }
        return result
    }

    private var paper: NSColor { AppearancePreference.lightSurfaceColor }

    private func views(in root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views(in:)) }

    private func snapshot(_ view: NSView) throws -> NSImage {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    private func save(snapshot view: NSView, to url: URL) throws {
        let image = try snapshot(view)
        let canvas = NSImage(size: image.size)
        canvas.lockFocus()
        paper.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: image.size)).fill()
        image.draw(in: CGRect(origin: .zero, size: image.size))
        canvas.unlockFocus()
        try save(image: canvas, to: url)
    }

    private func save(image: NSImage, to url: URL) throws {
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    private final class RecordingShot {
        var result: Result<Void, Error>?
    }
}
