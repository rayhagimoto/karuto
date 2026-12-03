import AppKit
import QuartzCore

/// A capture boundary that leaves the target's input and focus alone.
@MainActor
final class CaptureOutline {
    private let border = CAShapeLayer()
    private var panel: CapturePanel?

    init(color: NSColor, width: CGFloat, dash: [NSNumber]? = nil) {
        border.fillColor = nil
        border.strokeColor = color.cgColor
        border.lineWidth = width
        border.lineDashPattern = dash
    }

    func show(_ rect: CGRect) {
        guard panel?.frame != rect || panel?.isVisible != true else { return }
        let bounds = CGRect(origin: .zero, size: rect.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.frame = bounds
        border.path = CGPath(rect: bounds.insetBy(dx: border.lineWidth / 2, dy: border.lineWidth / 2), transform: nil)
        if let panel {
            if panel.frame != rect { panel.setFrame(rect, display: true) }
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else {
            let panel = CapturePanel(contentRect: rect, level: .statusBar)
            panel.contentMinSize = .zero
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            let view = NSView(frame: bounds)
            view.layer = border
            view.wantsLayer = true
            view.setAccessibilityElement(false)
            panel.contentView = view
            self.panel = panel
            panel.orderFrontRegardless()
        }
        CATransaction.commit()
    }

    func dismiss() {
        panel?.orderOut(nil)
    }
}
