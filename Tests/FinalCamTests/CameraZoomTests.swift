import CameraEngine
import XCTest

final class CameraZoomTests: XCTestCase {
    func testPinchTargetDeviceZoomScalesAndClampsSafely() {
        XCTAssertEqual(
            ZoomController.pinchTargetDeviceZoom(
                startDeviceZoom: 2.0,
                magnification: 2.5,
                minDeviceZoom: 1.0,
                maxDeviceZoom: 40.0
            ),
            5.0,
            accuracy: 0.001
        )

        // Clamps to min bound
        XCTAssertEqual(
            ZoomController.pinchTargetDeviceZoom(
                startDeviceZoom: 2.0,
                magnification: 0.1,
                minDeviceZoom: 1.0,
                maxDeviceZoom: 40.0
            ),
            1.0,
            accuracy: 0.001
        )

        // Clamps to max bound
        XCTAssertEqual(
            ZoomController.pinchTargetDeviceZoom(
                startDeviceZoom: 10.0,
                magnification: 6.0,
                minDeviceZoom: 1.0,
                maxDeviceZoom: 40.0
            ),
            40.0,
            accuracy: 0.001
        )
    }

    func testLogarithmicSliderRoundTrip() {
        let minZoom = 1.0
        let maxZoom = 40.0
        let testZooms = [1.0, 2.0, 4.0, 8.0, 16.0, 40.0]

        for zoom in testZooms {
            let progress = ZoomController.sliderProgress(
                forDeviceZoom: zoom,
                minDeviceZoom: minZoom,
                maxDeviceZoom: maxZoom
            )
            let reconstructed = ZoomController.deviceZoom(
                forSliderProgress: progress,
                minDeviceZoom: minZoom,
                maxDeviceZoom: maxZoom
            )
            XCTAssertEqual(reconstructed, zoom, accuracy: 0.001)
        }
    }

    func testRampRateClamping() {
        XCTAssertEqual(ZoomController.clampedRampRate(-5.0), ZoomController.minRampRate)
        XCTAssertEqual(ZoomController.clampedRampRate(100.0), ZoomController.maxRampRate)
        XCTAssertEqual(ZoomController.clampedRampRate(6.0), 6.0)
    }
}
