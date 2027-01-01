import CameraEngine
import Foundation
import ImageProcessing
import XCTest

final class NativeDepthCaptureTests: XCTestCase {
    func testUnsupportedDepthCapabilitiesReportsHonestReason() {
        let caps = DepthCaptureCapabilities.detect(device: nil, photoOutput: nil)
        XCTAssertFalse(caps.canCaptureNativeDepth)
        XCTAssertFalse(caps.supportsDepthDataDelivery)
        XCTAssertFalse(caps.supportsPortraitEffectsMatte)
        XCTAssertTrue(caps.supportedSemanticMattes.isEmpty)
        XCTAssertNotNil(caps.unavailableReason)
    }

    func testCapturedDepthMapComputesFiniteMinMaxSafely() {
        let map = CapturedDepthMap(
            width: 2,
            height: 2,
            isDisparity: true,
            isFiltered: true,
            isAbsoluteAccuracy: true,
            values: [0.25, 1.5, 0.75, 2.0]
        )
        XCTAssertEqual(map.minFiniteValue, 0.25, accuracy: 0.0001)
        XCTAssertEqual(map.maxFiniteValue, 2.0, accuracy: 0.0001)
        XCTAssertTrue(map.isDisparity)
    }

    func testLosslessDepthAndMatteSidecarRoundTripsBitForBit() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamDepthSidecarTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = DepthSidecarStore(rootDirectory: tempDir)
        let assetID = "PHASSET/9988-DEPTH-01"
        let depthValues: [Float] = [0.125, 0.5, 1.25, 2.75, 0.33333334, 4.0]
        let portraitBytes: [UInt8] = [0, 64, 128, 192, 255, 255]
        let hairBytes: [UInt8] = [0, 0, 200, 255, 180, 0]

        let savedManifest = try await store.saveSidecar(
            assetIdentifier: assetID,
            depthWidth: 3,
            depthHeight: 2,
            isDisparity: true,
            isFiltered: true,
            isAbsoluteAccuracy: true,
            depthValues: depthValues,
            mattes: [
                (kindName: "portraitEffects", width: 3, height: 2, bytes: portraitBytes),
                (kindName: "hair", width: 3, height: 2, bytes: hairBytes)
            ]
        )
        XCTAssertEqual(savedManifest.depthWidth, 3)
        XCTAssertEqual(savedManifest.depthHeight, 2)
        XCTAssertEqual(savedManifest.mattes.count, 2)

        let loaded = try await store.loadSidecar(for: assetID)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.depthValues, depthValues)
        XCTAssertEqual(loaded?.mattePlanes["portraitEffects"]?.bytes, portraitBytes)
        XCTAssertEqual(loaded?.mattePlanes["hair"]?.bytes, hairBytes)

        try await store.deleteSidecar(for: assetID)
        let afterDelete = try await store.loadSidecar(for: assetID)
        XCTAssertNil(afterDelete)
    }
}
