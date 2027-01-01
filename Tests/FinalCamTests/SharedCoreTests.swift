import SharedCore
import XCTest

final class SharedCoreTests: XCTestCase {
    func testThermalPolicyNominalAllowsFullPipeline() {
        let policy = ThermalPolicy(tier: .nominal)
        XCTAssertEqual(policy.maxBurstFrames, 6)
        XCTAssertTrue(policy.allowsMultiFrameHDR)
        XCTAssertTrue(policy.allowsAIModelInference)
        XCTAssertEqual(policy.previewOverlayFPSCap, 60)
        XCTAssertNil(policy.userNotice)
    }

    func testThermalPolicySeriousReducesBurstAndOverlayFPS() {
        let policy = ThermalPolicy(tier: .serious)
        XCTAssertEqual(policy.maxBurstFrames, 4)
        XCTAssertTrue(policy.allowsMultiFrameHDR)
        XCTAssertTrue(policy.allowsAIModelInference)
        XCTAssertEqual(policy.previewOverlayFPSCap, 15)
        XCTAssertNotNil(policy.userNotice)
    }

    func testThermalPolicyCriticalSuspendsHDRAndAI() {
        let policy = ThermalPolicy(tier: .critical)
        XCTAssertEqual(policy.maxBurstFrames, 1)
        XCTAssertFalse(policy.allowsMultiFrameHDR)
        XCTAssertFalse(policy.allowsAIModelInference)
        XCTAssertEqual(policy.previewOverlayFPSCap, 10)
        XCTAssertNotNil(policy.userNotice)
    }

    func testCameraErrorDescriptionsAreNonEmpty() {
        let errors: [CameraError] = [
            .cameraPermissionDenied,
            .photoLibraryPermissionDenied,
            .cameraUnavailable,
            .configurationFailed(reason: "Test"),
            .captureFailed(reason: "Test"),
            .unsupportedFormat(reason: "Test"),
            .thermalThrottled,
            .memoryPressureAbort
        ]

        for error in errors {
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        }
    }
}
