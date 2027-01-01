import CameraEngine
import XCTest

final class CameraFocusTests: XCTestCase {
    func testNormalizedPointClampsToUnitSquare() {
        let low = NormalizedPoint(x: -0.4, y: -2.0)
        XCTAssertEqual(low.x, 0.0, accuracy: 0.0001)
        XCTAssertEqual(low.y, 0.0, accuracy: 0.0001)

        let high = NormalizedPoint(x: 1.5, y: 3.0)
        XCTAssertEqual(high.x, 1.0, accuracy: 0.0001)
        XCTAssertEqual(high.y, 1.0, accuracy: 0.0001)

        let valid = NormalizedPoint(x: 0.35, y: 0.72)
        XCTAssertEqual(valid.x, 0.35, accuracy: 0.0001)
        XCTAssertEqual(valid.y, 0.72, accuracy: 0.0001)
    }

    func testFocusControllerClampsAndFormatsLensPosition() {
        XCTAssertEqual(FocusController.clampedLensPosition(-0.2), 0.0, accuracy: 0.0001)
        XCTAssertEqual(FocusController.clampedLensPosition(1.8), 1.0, accuracy: 0.0001)
        XCTAssertEqual(FocusController.formatLensPosition(0.0), "Near")
        XCTAssertEqual(FocusController.formatLensPosition(1.0), "∞")
        XCTAssertEqual(FocusController.formatLensPosition(0.5), "0.50")
    }

    func testFocusModeDisplayBadges() {
        XCTAssertNil(FocusModeState.continuousAuto.displayBadge)
        XCTAssertNil(FocusModeState.autoPoint.displayBadge)
        XCTAssertEqual(FocusModeState.lockedAuto.displayBadge, "AF/AE LOCK")
        XCTAssertEqual(FocusModeState.manual.displayBadge, "MF")
    }
}
