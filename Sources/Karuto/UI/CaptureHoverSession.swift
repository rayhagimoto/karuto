import AppKit
import ApplicationServices
import Darwin

/// Holds the desktop pointer over the source app while Karuto draws its own pointer.
@MainActor
final class CaptureHoverSession {
    enum Input {
        case moved, pressed(clickCount: Int), dragged, released, scrolled(CGFloat)
        case shortcut(ShortcutAction)
    }

    var onInput: ((Input, CGPoint) -> Void)?
    var onInterruption: (() -> Void)?
    private(set) var point: CGPoint?
    private var motionPoint = CGPoint.zero
    private var displays: [CGRect] = []
    private var bounds = CGRect.zero
    private var frontProcess: pid_t?
    private var bindings: KeymapConfiguration?
    private var pressedKeys: Set<Int64> = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pointerPanel: CapturePanel?
    private var pointerImage: NSImageView?
    private var cursor: NSCursor?

    // Cursor hiding can report success without taking effect while the source
    // app is active. Resolve WindowServer support at runtime so native input
    // remains available on systems that do not provide it.
    private static let setBackgroundCursorControl: ((Bool) -> Bool)? = {
        typealias ConnectionID = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFBoolean) -> Int32
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return nil }
        guard let connectionSymbol = dlsym(library, "CGSMainConnectionID"),
              let propertySymbol = dlsym(library, "CGSSetConnectionProperty") else {
            dlclose(library)
            return nil
        }
        let connectionID = unsafeBitCast(connectionSymbol, to: ConnectionID.self)
        let setProperty = unsafeBitCast(propertySymbol, to: SetProperty.self)
        return { enabled in
            let connection = connectionID()
            return setProperty(connection, connection, "SetsCursorInBackground" as CFString,
                               enabled ? kCFBooleanTrue : kCFBooleanFalse) == 0
        }
    }()

    var isActive: Bool { tap != nil }

    func start(at anchor: CGPoint, displays: [CGRect], frontApp: NSRunningApplication?,
               bindings: KeymapConfiguration) -> Bool {
        guard !isActive, let frontApp, frontApp.isActive, frontApp.processIdentifier != getpid(),
              CGPreflightListenEventAccess() || AXIsProcessTrusted() else { return false }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: Self.filter,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        var started = false
        defer { if !started { CFMachPortInvalidate(tap) } }
        guard CGAssociateMouseAndMouseCursorPosition(0) == .success else { return false }
        defer {
            if !started { _ = CGAssociateMouseAndMouseCursorPosition(1) }
        }
        guard Self.setBackgroundCursorControl?(true) == true else { return false }
        defer {
            if !started { _ = Self.setBackgroundCursorControl?(false) }
        }
        // Disconnecting the mouse leaves the system cursor drawn at the hover point.
        guard CGDisplayHideCursor(CGMainDisplayID()) == .success else { return false }
        started = true
        self.tap = tap
        self.source = source
        self.bindings = bindings
        self.displays = displays
        bounds = displays.reduce(.null) { $0.union($1) }
        point = anchor
        motionPoint = anchor
        frontProcess = frontApp.processIdentifier
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.didActivateApplicationNotification, on: workspace) { [weak self] in
            guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier != frontProcess else { return }
            interrupt()
        }
        observe(NSWorkspace.sessionDidResignActiveNotification, on: workspace) { [weak self] in self?.interrupt() }
        observe(NSWorkspace.willSleepNotification, on: workspace) { [weak self] in self?.interrupt() }
        observe(NSApplication.didChangeScreenParametersNotification, on: .default) { [weak self] in self?.interrupt() }
        return true
    }

    func stop() {
        guard let tap else { return }
        self.tap = nil
        hidePointer()
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        self.source = nil
        CFMachPortInvalidate(tap)
        _ = CGAssociateMouseAndMouseCursorPosition(1)
        _ = CGDisplayShowCursor(CGMainDisplayID())
        _ = Self.setBackgroundCursorControl?(false)
        point = nil
        pressedKeys.removeAll()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        pointerPanel = nil
        pointerImage = nil
        cursor = nil
    }

    isolated deinit { stop() }

    func hidePointer() { pointerPanel?.orderOut(nil) }

    func showPointer(_ shape: NSCursor) {
        guard let point else { return }
        if pointerPanel == nil {
            let image = NSImageView(frame: .zero)
            let level = NSWindow.Level(rawValue: CapturePanel.annotationFormattingLevel.rawValue + 1)
            let panel = CapturePanel(contentRect: .zero, level: level)
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.contentView = image
            pointerPanel = panel
            pointerImage = image
        }
        if cursor !== shape {
            cursor = shape
            pointerImage?.image = shape.image
            pointerPanel?.setContentSize(shape.image.size)
        }
        let origin = CGPoint(x: point.x - shape.hotSpot.x, y: point.y + shape.hotSpot.y - shape.image.size.height)
        pointerPanel?.setFrameOrigin(origin)
        if pointerPanel?.isVisible == false { pointerPanel?.orderFrontRegardless() }
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter, action: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, token))
    }

    private func interrupt() {
        guard isActive else { return }
        stop()
        onInterruption?()
    }

    private nonisolated static let filter: CGEventTapCallBack = { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let session = Unmanaged<CaptureHoverSession>.fromOpaque(context).takeUnretainedValue()
        let data = EventData(type: type, event: event)
        let consumed = MainActor.assumeIsolated { session.filter(type, data: data) }
        return consumed ? nil : Unmanaged.passUnretained(event)
    }

    private struct EventData: Sendable {
        var delta = CGPoint.zero
        var clickCount = 0
        var keyCode: Int64 = 0
        var binding: ShortcutBinding?
        var isRepeat = false

        init(type: CGEventType, event: CGEvent) {
            switch type {
            case .mouseMoved, .leftMouseDragged:
                delta.x = event.getDoubleValueField(.mouseEventDeltaX)
                delta.y = event.getDoubleValueField(.mouseEventDeltaY)
            case .leftMouseDown:
                clickCount = Int(event.getIntegerValueField(.mouseEventClickState))
            case .scrollWheel:
                delta.y = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            case .keyDown, .keyUp:
                keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                if type == .keyDown && !isRepeat, let native = NSEvent(cgEvent: event) {
                    binding = ShortcutBinding(event: native)
                }
            default: break
            }
        }
    }

    private func filter(_ type: CGEventType, data: EventData) -> Bool {
        guard let tap else { return false }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tap === tap else { return }
                interrupt()
            }
            return false
        }

        let input: Input
        switch type {
        case .mouseMoved, .leftMouseDragged:
            motionPoint.x += data.delta.x
            motionPoint.y -= data.delta.y
            motionPoint = Self.clamp(motionPoint, to: bounds)
            point = Self.visiblePoint(motionPoint, in: displays)
            input = type == .mouseMoved ? .moved : .dragged
        case .leftMouseDown:
            input = .pressed(clickCount: data.clickCount)
        case .leftMouseUp:
            input = .released
        case .scrollWheel:
            input = .scrolled(data.delta.y)
        case .keyDown, .keyUp:
            if type == .keyUp { return pressedKeys.remove(data.keyCode) != nil }
            if data.isRepeat { return pressedKeys.contains(data.keyCode) }
            guard let binding = data.binding,
                  let action = bindings?.action(for: binding, in: .overlay)
                    ?? bindings?.action(for: binding, in: .application) else { return false }
            pressedKeys.insert(data.keyCode)
            input = .shortcut(action)
        default:
            // Selection never forwards mouse buttons or secondary drags to the source.
            return true
        }
        guard let point else { return true }
        // AppKit actions can enter a nested run loop. Never run them inside the tap callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tap === tap else { return }
            onInput?(input, point)
        }
        return true
    }

    static func visiblePoint(_ point: CGPoint, in displays: [CGRect]) -> CGPoint {
        let candidates = displays.map { clamp(point, to: $0) }
        return candidates.min { lhs, rhs in
            hypot(lhs.x - point.x, lhs.y - point.y) < hypot(rhs.x - point.x, rhs.y - point.y)
        } ?? point
    }

    private static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX - 1),
                y: min(max(point.y, bounds.minY), bounds.maxY - 1))
    }
}
