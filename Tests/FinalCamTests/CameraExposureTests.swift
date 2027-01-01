@testable import CameraEngine
import XCTest

final class CameraExposureTests: XCTestCase {
    func testClampedEVHandlesBoundsAndNonFinite() {
        XCTAssertEqual(ExposureController.clampedEV(12.0, minEV: -8.0, maxEV: 8.0), 8.0, accuracy: 0.001)
        XCTAssertEqual(ExposureController.clampedEV(-10.0, minEV: -8.0, maxEV: 8.0), -8.0, accuracy: 0.001)
        XCTAssertEqual(ExposureController.clampedEV(.nan, minEV: -8.0, maxEV: 8.0), 0.0, accuracy: 0.001)
    }

    func testISOLogarithmicSliderRoundTrip() {
        let minISO: Float = 50.0
        let maxISO: Float = 3200.0
        let progress = ExposureController.sliderProgress(forISO: 400.0, minISO: minISO, maxISO: maxISO)
        XCTAssertEqual(progress, 0.5, accuracy: 0.001)

        let recovered = ExposureController.iso(forSliderProgress: progress, minISO: minISO, maxISO: maxISO)
        XCTAssertEqual(recovered, 400.0, accuracy: 0.5)
    }

    func testShutterLogarithmicSliderRoundTrip() {
        let minDur = 1.0 / 8000.0
        let maxDur = 1.0
        let target = 1.0 / 125.0
        let progress = ExposureController.sliderProgress(forDuration: target, minSeconds: minDur, maxSeconds: maxDur)
        let recovered = ExposureController.duration(forSliderProgress: progress, minSeconds: minDur, maxSeconds: maxDur)
        XCTAssertEqual(recovered, target, accuracy: 0.0001)
    }

    func testWhiteBalanceGainsClampingPreventsExceptions() {
        let safe = ExposureController.clampedGains(red: 0.4, green: 6.2, blue: .nan, maxGain: 4.0)
        XCTAssertEqual(safe.red, 1.0, accuracy: 0.001)
        XCTAssertEqual(safe.green, 4.0, accuracy: 0.001)
        XCTAssertEqual(safe.blue, 1.0, accuracy: 0.001)
    }

    func testFormattingHelpers() {
        XCTAssertEqual(ExposureController.formatEV(0.01), "0.0 EV")
        XCTAssertEqual(ExposureController.formatEV(1.3), "+1.3 EV")
        XCTAssertEqual(ExposureController.formatEV(-0.7), "-0.7 EV")
        XCTAssertEqual(ExposureController.formatISO(199.6), "ISO 200")
        XCTAssertEqual(ExposureController.formatShutterSpeed(1.0 / 1000.0), "1/1000s")
        XCTAssertEqual(ExposureController.formatShutterSpeed(0.5), "0.5s")
        XCTAssertEqual(ExposureController.formatKelvin(5210.0), "5200K")
    }
}
