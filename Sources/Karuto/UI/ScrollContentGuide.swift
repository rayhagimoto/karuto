import AppKit

/// Shows the verified moving crop without taking focus or intercepting scrolling.
@MainActor
final class ScrollContentGuide {
    private let outline = CaptureOutline(color: .gray, width: 1.5, dash: [5, 4])

    func show(region: CGRect, sourceSize: CGSize, target: CaptureTarget, catalog: CaptureCatalog?) {
        guard let catalog, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let source: CGRect?
        switch target {
        case .area(_, let rect): source = rect
        case .display(let id): source = catalog.displays.first { $0.id == id }?.frame
        case .window(let id): source = catalog.windows.first { $0.id == id }?.frame
        }
        guard let source else { return }
        let xScale = source.width / sourceSize.width
        let yScale = source.height / sourceSize.height
        let rect = CGRect(x: source.minX + region.minX * xScale,
                          y: source.maxY - region.maxY * yScale,
                          width: region.width * xScale, height: region.height * yScale)
        outline.show(rect.insetBy(dx: -2, dy: -2))
    }

    func dismiss() {
        outline.dismiss()
    }
}
