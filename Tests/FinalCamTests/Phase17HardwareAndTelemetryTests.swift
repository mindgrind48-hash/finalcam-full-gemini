import CameraEngine
import Foundation
import ImageIO
import XCTest

final class Phase17HardwareAndTelemetryTests: XCTestCase {
    // MARK: - Closed-Loop Tv / Sv Exposure Priority Math

    func testShutterPriorityIncreasesISOWhenUnderexposed() {
        let step = ExposurePriorityMath.stepPriorityExposure(
            mode: .shutterPriority,
            exposureTargetOffset: -1.0, // underexposed by 1 stop
            currentISO: 200,
            currentDurationSeconds: 1.0 / 250.0,
            lockedShutterSeconds: 1.0 / 250.0,
            lockedISO: 100,
            minISO: 50,
            maxISO: 3200,
            minDurationSeconds: 1.0 / 8000.0,
            maxDurationSeconds: 1.0,
            damping: 0.5
        )
        XCTAssertTrue(step.shouldApply)
        XCTAssertFalse(step.clampedAtHardwareLimit)
        XCTAssertEqual(step.targetDurationSeconds, 1.0 / 250.0, accuracy: 1e-6)
        // +0.5 EV => ISO * sqrt(2) ~= 282.84
        XCTAssertEqual(step.targetISO, 200.0 * sqrt(2.0), accuracy: 1.0)
    }

    func testShutterPriorityClampsAtHardwareMaxISO() {
        let step = ExposurePriorityMath.stepPriorityExposure(
            mode: .shutterPriority,
            exposureTargetOffset: -3.0,
            currentISO: 2400,
            currentDurationSeconds: 1.0 / 500.0,
            lockedShutterSeconds: 1.0 / 500.0,
            lockedISO: 100,
            minISO: 50,
            maxISO: 3200,
            minDurationSeconds: 1.0 / 8000.0,
            maxDurationSeconds: 1.0,
            damping: 1.0
        )
        XCTAssertTrue(step.shouldApply)
        XCTAssertTrue(step.clampedAtHardwareLimit)
        XCTAssertEqual(step.targetISO, 3200, accuracy: 0.01)
    }

    func testISOPriorityShortensShutterWhenOverexposed() {
        let step = ExposurePriorityMath.stepPriorityExposure(
            mode: .isoPriority,
            exposureTargetOffset: 2.0, // overexposed by 2 stops
            currentISO: 100,
            currentDurationSeconds: 1.0 / 60.0,
            lockedShutterSeconds: 1.0 / 60.0,
            lockedISO: 100,
            minISO: 50,
            maxISO: 3200,
            minDurationSeconds: 1.0 / 8000.0,
            maxDurationSeconds: 1.0,
            damping: 0.5
        )
        XCTAssertTrue(step.shouldApply)
        XCTAssertFalse(step.clampedAtHardwareLimit)
        XCTAssertEqual(step.targetISO, 100, accuracy: 0.01)
        // -1.0 EV => half duration = 1/120s
        XCTAssertEqual(step.targetDurationSeconds, 1.0 / 120.0, accuracy: 1e-5)
    }

    func testPriorityDeadzonePreventsHunting() {
        let step = ExposurePriorityMath.stepPriorityExposure(
            mode: .shutterPriority,
            exposureTargetOffset: 0.03,
            currentISO: 200,
            currentDurationSeconds: 1.0 / 125.0,
            lockedShutterSeconds: 1.0 / 125.0,
            lockedISO: 200,
            minISO: 50,
            maxISO: 3200,
            minDurationSeconds: 1.0 / 8000.0,
            maxDurationSeconds: 1.0
        )
        XCTAssertFalse(step.shouldApply)
    }

    // MARK: - Torch State

    func testTorchStateClampsAndRespectsHardwareSupport() {
        let unsupported = TorchState(isSupported: false, isEnabled: true, level: 0.9)
        XCTAssertFalse(unsupported.isEnabled)
        XCTAssertEqual(unsupported.level, 0.0, accuracy: 1e-6)

        let supportedLow = TorchState(isSupported: true, isEnabled: true, level: 0.01)
        XCTAssertTrue(supportedLow.isEnabled)
        XCTAssertEqual(supportedLow.level, 0.05, accuracy: 1e-6)

        let supportedHigh = TorchState(isSupported: true, isEnabled: true, level: 2.5)
        XCTAssertEqual(supportedHigh.level, 1.0, accuracy: 1e-6)
    }

    // MARK: - MotionMeterMath

    func testMotionMeterClassifiesStabilityAndHUDRotation() {
        XCTAssertEqual(MotionMeterMath.classifyStability(gyroMagnitudeRadPerSec: 0.01), .tripodSteady)
        XCTAssertEqual(MotionMeterMath.classifyStability(gyroMagnitudeRadPerSec: 0.08), .handheldSteady)
        XCTAssertEqual(MotionMeterMath.classifyStability(gyroMagnitudeRadPerSec: 0.25), .slightShake)
        XCTAssertEqual(MotionMeterMath.classifyStability(gyroMagnitudeRadPerSec: 0.90), .highMotion)

        // Portrait upright: gravity (0, -1, 0) -> 0 deg
        XCTAssertEqual(
            MotionMeterMath.hudRotationDegrees(gravityX: 0, gravityY: -1, gravityZ: 0, previousRotationDegrees: 90),
            0.0,
            accuracy: 1e-6
        )
        // Landscape left: gravity (-1, 0, 0) -> 90 deg
        XCTAssertEqual(
            MotionMeterMath.hudRotationDegrees(gravityX: -1, gravityY: 0, gravityZ: 0, previousRotationDegrees: 0),
            90.0,
            accuracy: 1e-6
        )
        // Held flat face-up: preserves previous rotation without jitter
        XCTAssertEqual(
            MotionMeterMath.hudRotationDegrees(gravityX: 0.1, gravityY: 0.1, gravityZ: -0.98, previousRotationDegrees: 90),
            90.0,
            accuracy: 1e-6
        )

        let snapshot = MotionMeterMath.evaluate(
            gravityX: 0.0,
            gravityY: -1.0,
            gravityZ: 0.0,
            gyroX: 0.01,
            gyroY: 0.0,
            gyroZ: 0.0
        )
        XCTAssertTrue(snapshot.horizonLevel.isLevel)
        XCTAssertTrue(snapshot.isSteadyForCapture)
        XCTAssertEqual(snapshot.stability, .tripodSteady)
    }

    // MARK: - ViewfinderFrameSampler Downsample

    func testDownsampleBGRAtoRGBAConvertsChannelOrder() {
        // 2x2 BGRA image where every pixel is (B=10, G=120, R=240, A=255)
        let bgra: [UInt8] = [
            10, 120, 240, 255,   10, 120, 240, 255,
            10, 120, 240, 255,   10, 120, 240, 255
        ]
        let rgba = bgra.withUnsafeBufferPointer { ptr in
            ViewfinderFrameSampler.downsampleBGRAtoRGBA(
                sourceBaseAddress: ptr.baseAddress!,
                sourceWidth: 2,
                sourceHeight: 2,
                bytesPerRow: 8,
                outWidth: 1,
                outHeight: 1
            )
        }
        XCTAssertEqual(rgba, [240, 120, 10, 255])
    }

    // MARK: - GPS EXIF Metadata Builder & Privacy Stripping

    func testGPSExifBuilderFormatsSouthernWesternAndStripsPrivacy() {
        let coord = GeoCoordinateSnapshot(
            latitude: -33.8688,
            longitude: -151.2093,
            altitudeMeters: -5.0,
            horizontalAccuracyMeters: 8.0,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let gps = GPSExifMetadataBuilder.makeGPSDictionary(for: coord)
        XCTAssertEqual(gps[kCGImagePropertyGPSLatitudeRef as String] as? String, "S")
        XCTAssertEqual(gps[kCGImagePropertyGPSLongitudeRef as String] as? String, "W")
        XCTAssertEqual(gps[kCGImagePropertyGPSAltitudeRef as String] as? Int, 1)
        XCTAssertEqual((gps[kCGImagePropertyGPSLatitude as String] as? Double) ?? 0.0, 33.8688, accuracy: 1e-4)

        let combined: [String: Any] = [
            kCGImagePropertyGPSDictionary as String: gps,
            "{GPS}": gps,
            "Make": "Apple"
        ]
        let stripped = GPSExifMetadataBuilder.strippingGPS(from: combined)
        XCTAssertNil(stripped[kCGImagePropertyGPSDictionary as String])
        XCTAssertNil(stripped["{GPS}"])
        XCTAssertEqual(stripped["Make"] as? String, "Apple")
    }
}
