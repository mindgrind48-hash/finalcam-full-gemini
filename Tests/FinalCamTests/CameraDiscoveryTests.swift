import CameraEngine
import XCTest

final class CameraDiscoveryTests: XCTestCase {
    func testTripleCameraProMax48MPGenerates05x1x2x4x8xPresets() {
        // iPhone 17 Pro Max triple virtual camera profile:
        // 1.0 = Ultra Wide (0.5x), 2.0 = Main (1x), 8.0 = 4x Telephoto, max >= 16.0 (8x crop)
        let (baseWide, presets) = CameraDiscoveryService.buildZoomPresets(
            minDeviceZoom: 1.0,
            maxDeviceZoom: 40.0,
            switchOverFactors: [2.0, 8.0],
            startsWithUltraWide: true,
            supportsHighResSensorCrop: true,
            position: .back
        )

        XCTAssertEqual(baseWide, 2.0, accuracy: 0.001)
        XCTAssertEqual(presets.map(\.displayLabel), ["0.5×", "1×", "2×", "4×", "8×"])
        XCTAssertEqual(presets.map(\.deviceZoomFactor), [1.0, 2.0, 4.0, 8.0, 16.0])
    }

    func testDualWideCameraWithout48MPGenerates05xAnd1xOnly() {
        let (baseWide, presets) = CameraDiscoveryService.buildZoomPresets(
            minDeviceZoom: 1.0,
            maxDeviceZoom: 10.0,
            switchOverFactors: [2.0],
            startsWithUltraWide: true,
            supportsHighResSensorCrop: false,
            position: .back
        )

        XCTAssertEqual(baseWide, 2.0, accuracy: 0.001)
        XCTAssertEqual(presets.map(\.displayLabel), ["0.5×", "1×"])
    }

    func testSingleRearLensDegradesGracefully() {
        let (baseWide, presets) = CameraDiscoveryService.buildZoomPresets(
            minDeviceZoom: 1.0,
            maxDeviceZoom: 5.0,
            switchOverFactors: [],
            startsWithUltraWide: false,
            supportsHighResSensorCrop: false,
            position: .back
        )

        XCTAssertEqual(baseWide, 1.0, accuracy: 0.001)
        XCTAssertEqual(presets.map(\.displayLabel), ["1×"])
    }

    func testFrontCameraReturns1xPreset() {
        let (baseWide, presets) = CameraDiscoveryService.buildZoomPresets(
            minDeviceZoom: 1.0,
            maxDeviceZoom: 3.0,
            switchOverFactors: [],
            startsWithUltraWide: false,
            supportsHighResSensorCrop: false,
            position: .front
        )

        XCTAssertEqual(baseWide, 1.0, accuracy: 0.001)
        XCTAssertEqual(presets.count, 1)
        XCTAssertEqual(presets.first?.displayLabel, "1×")
    }

    func testCapabilitiesSnapshotDisplayMultiplierAndClamping() {
        let lens = LensDescriptor(
            id: "triple-1",
            localizedName: "Back Triple Camera",
            shortLabel: "Triple",
            position: .back,
            isVirtualDevice: true,
            physicalApertureFNumber: 1.78,
            minZoomFactor: 1.0,
            maxZoomFactor: 40.0
        )

        let snapshot = CameraCapabilitiesSnapshot(
            activeLens: lens,
            availableLenses: [lens],
            zoomPresets: [],
            baseWideZoomFactor: 2.0,
            currentDeviceZoomFactor: 8.0,
            minDeviceZoomFactor: 1.0,
            maxDeviceZoomFactor: 40.0,
            switchOverDeviceZoomFactors: [2.0, 8.0]
        )

        XCTAssertEqual(snapshot.currentDisplayZoomMultiplier, 4.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.clampedDeviceZoomFactor(0.2), 1.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.clampedDeviceZoomFactor(99.0), 40.0, accuracy: 0.001)
    }
}
