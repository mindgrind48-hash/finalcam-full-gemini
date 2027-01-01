import Foundation
import ImageProcessing
import XCTest

final class HDRVaultAndRoutingTests: XCTestCase {
    func testISO21496GainMapGenerationReconstructionAndValidation() throws {
        let w = 4
        let h = 2
        // Left half: 4.0 linear HDR highlight; Right half: 0.2 linear midtone
        var linearHDR = [Float](repeating: 0.0, count: w * h * 3)
        var sdrBytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if x < 2 {
                    linearHDR[i * 3] = 4.0; linearHDR[i * 3 + 1] = 4.0; linearHDR[i * 3 + 2] = 4.0
                    sdrBytes[i * 4] = 240; sdrBytes[i * 4 + 1] = 240; sdrBytes[i * 4 + 2] = 240
                } else {
                    linearHDR[i * 3] = 0.2; linearHDR[i * 3 + 1] = 0.2; linearHDR[i * 3 + 2] = 0.2
                    sdrBytes[i * 4] = 124; sdrBytes[i * 4 + 1] = 124; sdrBytes[i * 4 + 2] = 124
                }
            }
        }

        let exporter = ISO21496GainMapExporter()
        let payload = try exporter.generateGainMap(
            linearHDRRGB: linearHDR,
            sdrRGBABytes: sdrBytes,
            width: w,
            height: h
        )
        XCTAssertGreaterThan(payload.metadata.hdrCapacityMax, 1.5)
        XCTAssertEqual(payload.gainMapBytes.count, w * h)

        // Verify HDR luminance reconstruction accuracy on highlight pixel
        let reconstructed = exporter.reconstructHDRLuminance(sdrRGBABytes: sdrBytes, payload: payload, headroomWeight: 1.0)
        XCTAssertEqual(reconstructed[0], 4.0, accuracy: 0.15)
        XCTAssertEqual(reconstructed[2], 0.2, accuracy: 0.05)

        let container = exporter.exportContainerWithGainMap(sdrRGBABytes: sdrBytes, payload: payload, preferHEIC: false)
        XCTAssertNotNil(container)
        let report = exporter.validate(payload: payload, exportedContainer: container)
        XCTAssertTrue(report.isValid)
        XCTAssertLessThan(report.maxReconstructionErrorStops, 0.05)
    }

    func testAISceneRouterSelectsExpectedRoutesAcrossConditions() {
        let router = AISceneRouter()

        let highDR = router.selectRoute(for: SceneAnalysisTelemetry(
            estimatedDynamicRangeEV: 12.5,
            highlightClipFraction: 0.08,
            shadowCrushFraction: 0.15,
            motionMagnitude: 0.1
        ))
        XCTAssertEqual(highDR.route, .twoStageAuraHDR5Frame)
        XCTAssertTrue(highDR.enableGainMapExport)

        let proRAW = router.selectRoute(for: SceneAnalysisTelemetry(
            estimatedDynamicRangeEV: 11.2,
            highlightClipFraction: 0.06,
            shadowCrushFraction: 0.05,
            isProRAWSupported: true,
            isProRAWSelected: true
        ))
        XCTAssertEqual(proRAW.route, .proRAWMinus2_5Rescue)

        let zoomed = router.selectRoute(for: SceneAnalysisTelemetry(
            estimatedDynamicRangeEV: 7.5,
            highlightClipFraction: 0.0,
            shadowCrushFraction: 0.0,
            motionMagnitude: 0.1,
            iso: 100,
            zoomFactor: 2.0
        ))
        XCTAssertEqual(zoomed.route, .mfsrSuperResolution)

        let criticalThermal = router.selectRoute(for: SceneAnalysisTelemetry(
            estimatedDynamicRangeEV: 13.0,
            highlightClipFraction: 0.2,
            shadowCrushFraction: 0.2,
            thermalState: .critical
        ))
        XCTAssertEqual(criticalThermal.route, .singleFrameStandard)
        XCTAssertTrue(criticalThermal.isThermallyDegraded)
    }

    func testCaptureFirstVaultPersistsRecoversSelectsReferenceAndMerges() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamVaultTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = CaptureFirstVaultStore(rootDirectory: tempDir)
        let bundle = try await vault.createBundle(id: "CAPTURE-001", route: .twoStageAuraHDR5Frame)
        XCTAssertEqual(bundle.status, .capturedPendingMerge)

        try await vault.storeAsset(bundleID: bundle.id, role: .primaryHEIC, filename: "base.heic", data: Data([0x01, 0x02]))
        try await vault.storeAsset(bundleID: bundle.id, role: .primaryDNG, filename: "raw.dng", data: Data([0x03, 0x04]))
        try await vault.storeAsset(bundleID: bundle.id, role: .burstFrame, filename: "f0.raw", data: Data([0x10]), exposureBiasEV: -2.0, iso: 100, sharpnessScore: 0.85, clippedHighlightFraction: 0.0)
        try await vault.storeAsset(bundleID: bundle.id, role: .burstFrame, filename: "f1.raw", data: Data([0x20]), exposureBiasEV: 0.0, iso: 100, sharpnessScore: 0.96, clippedHighlightFraction: 0.01)
        try await vault.storeAsset(bundleID: bundle.id, role: .burstFrame, filename: "f2.raw", data: Data([0x30]), exposureBiasEV: 2.0, iso: 400, sharpnessScore: 0.70, clippedHighlightFraction: 0.35)

        // Reference selection must pick sharpest near-0 EV frame (f1.raw)
        let bestRef = try await vault.selectBestBurstReferenceFrame(bundleID: bundle.id)
        XCTAssertEqual(bestRef?.relativeFilename, "f1.raw")

        // Simulate crash mid-merge and verify startup recovery resets status to .capturedPendingMerge
        _ = try await vault.updateStatus(bundleID: bundle.id, status: .merging)
        let recovered = try await vault.recoverIncompleteMerges()
        XCTAssertEqual(recovered, ["CAPTURE-001"])
        let afterRecovery = try await vault.loadManifest(bundleID: bundle.id)
        XCTAssertEqual(afterRecovery.status, .capturedPendingMerge)

        // Background merge transitions cleanly to .mergedReady and persists merged_output.heic
        let finalManifest = try await vault.runBackgroundMerge(bundleID: bundle.id) { _ in
            return Data("MERGED-HDR-OUTPUT".utf8)
        }
        XCTAssertEqual(finalManifest.status, .mergedReady)
        let mergedBytes = try await vault.loadAssetData(bundleID: bundle.id, relativeFilename: "merged_output.heic")
        XCTAssertEqual(String(data: mergedBytes, encoding: .utf8), "MERGED-HDR-OUTPUT")
    }
}
