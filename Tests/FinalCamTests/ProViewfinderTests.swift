import CameraEngine
import Foundation
import XCTest

final class ProViewfinderTests: XCTestCase {
    func testHistogramNormalizesBinsAndDetectsShadowAndHighlightClipping() {
        let analyzer = ViewfinderTelemetryAnalyzer()
        // 4 pixels: 1 pure black, 2 mid-gray (128), 1 pure white (255)
        let rgba: [UInt8] = [
            0, 0, 0, 255,
            128, 128, 128, 255,
            128, 128, 128, 255,
            255, 255, 255, 255
        ]
        let snapshot = analyzer.analyzeHistogram(rgbaBytes: rgba, width: 2, height: 2, zebraThreshold: 0.95)
        XCTAssertEqual(snapshot.luminanceBins.count, 64)
        let binSum = snapshot.luminanceBins.reduce(0, +)
        XCTAssertEqual(binSum, 1.0, accuracy: 1e-5)
        XCTAssertEqual(snapshot.shadowClippedFraction, 0.25, accuracy: 1e-5)
        XCTAssertEqual(snapshot.highlightClippedFraction, 0.25, accuracy: 1e-5)
        XCTAssertGreaterThan(snapshot.meanLuminance, 0.45)
        XCTAssertLessThan(snapshot.meanLuminance, 0.55)
    }

    func testFocusPeakingRespondsToSharpEdgeOverUniformField() {
        let analyzer = ViewfinderTelemetryAnalyzer()
        let width = 8
        let height = 8

        let flat = [UInt8](repeating: 120, count: width * height * 4)
        var sharpEdge = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = x < 4 ? 10 : 245
                let base = (y * width + x) * 4
                sharpEdge[base] = v
                sharpEdge[base + 1] = v
                sharpEdge[base + 2] = v
                sharpEdge[base + 3] = 255
            }
        }

        let flatResult = analyzer.computeFocusPeaking(rgbaBytes: flat, width: width, height: height, threshold: 0.25)
        let edgeResult = analyzer.computeFocusPeaking(rgbaBytes: sharpEdge, width: width, height: height, threshold: 0.25)

        XCTAssertEqual(flatResult.peakEdgeFraction, 0.0, accuracy: 1e-6)
        XCTAssertGreaterThan(edgeResult.peakEdgeFraction, 0.15)
    }

    func testHorizonLevelStateFromGravityDetectsLevelTiltedAndFlat() {
        // Portrait upright: gravity = (0, -1, 0)
        let upright = HorizonLevelState.fromGravity(x: 0.0, y: -1.0, z: 0.0)
        XCTAssertTrue(upright.isLevel)
        XCTAssertFalse(upright.isFacingFlat)
        XCTAssertEqual(upright.rollDegrees, 0.0, accuracy: 1e-4)

        // Tilted 15 degrees in XY plane
        let rad = 15.0 * Double.pi / 180.0
        let tilted = HorizonLevelState.fromGravity(x: sin(rad), y: -cos(rad), z: 0.0)
        XCTAssertFalse(tilted.isLevel)
        XCTAssertEqual(tilted.rollDegrees, 15.0, accuracy: 0.05)

        // Flat overhead: gravity = (0, 0, -1)
        let flat = HorizonLevelState.fromGravity(x: 0.0, y: 0.0, z: -1.0)
        XCTAssertTrue(flat.isFacingFlat)
        XCTAssertFalse(flat.isLevel)
    }

    func testProCaptureGuardEnforcesQueueDepthAndThermalThrottling() {
        let controller = ProCaptureGuardController(
            budget: ProCaptureHardwareBudget(maxInFlightBuffers: 3, nominalHistogramHz: 15, seriousThermalHistogramHz: 5)
        )

        let nominal = controller.evaluate(thermalState: .nominal, inFlightCaptureCount: 1, isMultiFrameBurst: true)
        XCTAssertTrue(nominal.canStartCapture)
        XCTAssertEqual(nominal.recommendedHistogramHz, 15)
        XCTAssertTrue(nominal.allowFocusPeakingOverlay)
        XCTAssertNil(nominal.warningBanner)

        let fullQueue = controller.evaluate(thermalState: .nominal, inFlightCaptureCount: 3, isMultiFrameBurst: false)
        XCTAssertFalse(fullQueue.canStartCapture)
        XCTAssertNotNil(fullQueue.warningBanner)

        let seriousBurst = controller.evaluate(thermalState: .serious, inFlightCaptureCount: 0, isMultiFrameBurst: true)
        XCTAssertFalse(seriousBurst.canStartCapture)
        XCTAssertEqual(seriousBurst.recommendedHistogramHz, 5)
        XCTAssertFalse(seriousBurst.allowFocusPeakingOverlay)

        let critical = controller.evaluate(thermalState: .critical, inFlightCaptureCount: 0, isMultiFrameBurst: false)
        XCTAssertFalse(critical.canStartCapture)
        XCTAssertEqual(critical.recommendedHistogramHz, 0)
        XCTAssertNotNil(critical.warningBanner)
    }
}
