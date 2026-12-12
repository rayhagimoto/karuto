import CoreGraphics
import Testing
@testable import Karuto

@MainActor
struct CaptureHoverSessionTests {
    @Test func virtualPointerCanMoveOntoASecondaryDisplayWithNegativeOrigin() {
        let primary = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let secondary = CGRect(x: -500, y: 200, width: 500, height: 400)
        let point = CGPoint(x: -40, y: 300)
        #expect(CaptureHoverSession.visiblePoint(point, in: [primary, secondary]) == point)
    }

    @Test func virtualPointerStaysOnTheNearestScreenInADisplayGap() {
        let primary = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let secondary = CGRect(x: -500, y: 200, width: 500, height: 400)
        #expect(CaptureHoverSession.visiblePoint(CGPoint(x: -80, y: 180), in: [primary, secondary])
                == CGPoint(x: -80, y: 200))
        #expect(CaptureHoverSession.visiblePoint(CGPoint(x: -20, y: 80), in: [primary, secondary])
                == CGPoint(x: 0, y: 80))
    }
}
