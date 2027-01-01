@testable import CameraEngine
import CoreGraphics
import XCTest

final class CameraCaptureOptionsTests: XCTestCase {
    func testFlashPreferenceCyclesCleanly() {
        XCTAssertEqual(FlashPreference.off.next(), .auto)
        XCTAssertEqual(FlashPreference.auto.next(), .on)
        XCTAssertEqual(FlashPreference.on.next(), .off)
    }

    func testShutterTimerCyclesCleanly() {
        XCTAssertEqual(ShutterTimerOption.off.seconds, 0)
        XCTAssertEqual(ShutterTimerOption.off.next(), .threeSeconds)
        XCTAssertEqual(ShutterTimerOption.threeSeconds.next(), .tenSeconds)
        XCTAssertEqual(ShutterTimerOption.tenSeconds.next(), .off)
    }

    func testCropAspectRatioFramingRect() {
        let portrait = CGSize(width: 400, height: 800)
        let squareRect = CropAspectRatio.square.framingRect(in: portrait)
        XCTAssertEqual(squareRect.width, 400, accuracy: 0.5)
        XCTAssertEqual(squareRect.height, 400, accuracy: 0.5)
        XCTAssertEqual(squareRect.minY, 200, accuracy: 0.5)

        let sixteenNine = CropAspectRatio.sixteenByNine.framingRect(in: portrait)
        XCTAssertEqual(sixteenNine.width / sixteenNine.height, 9.0 / 16.0, accuracy: 0.001)
    }

    func testGridOverlayLinePositions() {
        XCTAssertTrue(GridOverlayMode.off.normalizedLinePositions.isEmpty)
        XCTAssertEqual(GridOverlayMode.ruleOfThirds.normalizedLinePositions.count, 2)
        XCTAssertEqual(GridOverlayMode.goldenRatio.normalizedLinePositions[0], 0.382, accuracy: 0.001)
        XCTAssertEqual(GridOverlayMode.goldenRatio.normalizedLinePositions[1], 0.618, accuracy: 0.001)
    }

    func testCaptureOrientationFromRotationAngle() {
        XCTAssertEqual(CaptureOrientation.from(rotationAngle: 90), .portrait)
        XCTAssertEqual(CaptureOrientation.from(rotationAngle: 270), .portraitUpsideDown)
        XCTAssertEqual(CaptureOrientation.from(rotationAngle: 0), .landscapeLeft)
        XCTAssertEqual(CaptureOrientation.from(rotationAngle: 180), .landscapeRight)
    }
}
