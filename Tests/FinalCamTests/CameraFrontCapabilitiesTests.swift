@testable import CameraEngine
import XCTest

final class CameraFrontCapabilitiesTests: XCTestCase {
    func testEighteenMegapixelFrontSensorFormatting() {
        let caps = FrontCameraCapabilities(
            supportsCenterStage: true,
            isCenterStageEnabled: true,
            isCenterStageActive: true,
            supportsAutofocus: true,
            maxPhotoWidth: 4896,
            maxPhotoHeight: 3672,
            isMirrorFrontPhotosEnabled: true
        )
        XCTAssertEqual(caps.maxMegapixels, 17.978112, accuracy: 0.01)
        XCTAssertEqual(caps.formattedMaxResolution, "18 MP")
        XCTAssertFalse(caps.isNearSquareMaxDimension)
    }

    func testSquareSensorDimensionDetection() {
        let squareCaps = FrontCameraCapabilities(
            maxPhotoWidth: 4240,
            maxPhotoHeight: 4240
        )
        XCTAssertEqual(squareCaps.formattedMaxResolution, "18 MP")
        XCTAssertTrue(squareCaps.isNearSquareMaxDimension)
    }

    func testZeroDimensionsReturnNilBadge() {
        let empty = FrontCameraCapabilities()
        XCTAssertEqual(empty.maxMegapixels, 0.0)
        XCTAssertNil(empty.formattedMaxResolution)
        XCTAssertFalse(empty.isNearSquareMaxDimension)
    }
}
