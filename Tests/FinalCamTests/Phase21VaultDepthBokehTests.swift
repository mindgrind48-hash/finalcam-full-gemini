import Foundation
import ImageProcessing
import XCTest

final class Phase21VaultDepthBokehTests: XCTestCase {
    // MARK: - Immutable Local Vault (PhotoAssetManager)

    func testPhotoAssetManagerEnforcesImmutabilityAndSupportsSidecarsAndExport() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamVaultTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let manager = PhotoAssetManager(rootDirectory: tempRoot)
        let heicBytes = Data("original-heic-bytes".utf8)
        let dngBytes = Data("original-dng-bytes".utf8)

        let meta = try await manager.createBundle(
            assetID: "asset_001",
            originalHEIC: heicBytes,
            originalDNG: dngBytes
        )
        XCTAssertTrue(meta.hasOriginalHEIC)
        XCTAssertTrue(meta.hasOriginalDNG)

        // Attempting to overwrite immutable original.heic must throw
        do {
            _ = try await manager.createBundle(assetID: "asset_001", originalHEIC: Data("mutated".utf8))
            XCTFail("Expected immutableOriginalAlreadyExists error")
        } catch let err as PhotoVaultError {
            XCTAssertEqual(err, .immutableOriginalAlreadyExists(assetID: "asset_001", filename: "original.heic"))
        }

        // Aux sidecar round-trip
        let depthBytes = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let updatedMeta = try await manager.saveAuxSidecar(depthBytes, kind: .depthFloat32, for: "asset_001")
        XCTAssertTrue(updatedMeta.auxSidecars.contains(.depthFloat32))
        let loadedDepth = await manager.loadAuxSidecar(kind: .depthFloat32, for: "asset_001")
        XCTAssertEqual(loadedDepth, depthBytes)

        // Edit recipe JSON round-trip
        let recipe = ImageEditRecipe(exposureEV: 0.75, contrast: 1.15)
        try await manager.saveEditRecipe(recipe, for: "asset_001")
        let loadedRecipe = await manager.loadEditRecipe(for: "asset_001")
        XCTAssertEqual(loadedRecipe, recipe)

        // Editable package export
        let exportDest = tempRoot.appendingPathComponent("Exports", isDirectory: true)
        let pkgURL = try await manager.exportEditablePackage(assetID: "asset_001", to: exportDest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkgURL.appendingPathComponent("original.heic").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkgURL.appendingPathComponent("edit_history.json").path))

        // Auto-delete after PhotoKit export cleans up local bundle
        try await manager.markExportedToPhotoLibrary(
            assetID: "asset_001",
            localIdentifier: "PH-LOCAL-123",
            autoDeleteLocalVault: true
        )
        let remaining = await manager.listAllBundles()
        XCTAssertTrue(remaining.isEmpty)
    }

    // MARK: - Depth Hole Inpainting & AI Depth Estimator

    func testDepthHoleInpainterRepairsNaNAndZeroHoles() async {
        // 4x4 depth grid with NaN and 0.0 holes in center
        var depth = [Float](repeating: 0.8, count: 16)
        depth[5] = .nan
        depth[6] = 0.0
        depth[9] = -1.0

        let (filled, holeCount) = DepthHoleInpainter.inpaintDepthHoles(depth: depth, width: 4, height: 4)
        XCTAssertEqual(holeCount, 3)
        XCTAssertTrue(filled.allSatisfy { $0.isFinite && $0 > 0.0 })
        XCTAssertEqual(filled[5], 0.8, accuracy: 0.01)
        XCTAssertEqual(filled[6], 0.8, accuracy: 0.01)

        let estimator = AIDepthEstimator()
        let hwResult = await estimator.estimateDepth(hardwareDepth: depth, width: 4, height: 4)
        XCTAssertEqual(hwResult.source, .hardwareAVDepth)
        XCTAssertEqual(hwResult.inpaintedHoleCount, 3)

        let fallbackResult = await estimator.estimateDepth(hardwareDepth: nil, width: 8, height: 8)
        XCTAssertEqual(fallbackResult.source, .foregroundRadialFallback)
        XCTAssertEqual(fallbackResult.depthMap.count, 64)
    }

    // MARK: - 64-Tap Golden-Angle Vogel Spiral Bokeh

    func testVogelSpiralBokehOffsetsIGNHalfResAndRender() {
        XCTAssertTrue(VogelSpiralBokehEngine.shouldUseHalfResComposite(width: 8064, height: 6048)) // 48 MP
        XCTAssertFalse(VogelSpiralBokehEngine.shouldUseHalfResComposite(width: 4032, height: 3024)) // 12 MP

        let taps = VogelSpiralBokehEngine.generateVogelOffsets(tapCount: 64)
        XCTAssertEqual(taps.count, 64)
        for (dx, dy) in taps {
            XCTAssertLessThanOrEqual(sqrtf(dx * dx + dy * dy), 1.01)
        }

        let ignA = VogelSpiralBokehEngine.interleavedGradientNoiseAngle(x: 3, y: 5)
        let ignB = VogelSpiralBokehEngine.interleavedGradientNoiseAngle(x: 4, y: 5)
        XCTAssertNotEqual(ignA, ignB)

        // Render small 12x12 scene: bright specular point in background (depth 0.1), sharp foreground (depth 0.8)
        let w = 12
        let h = 12
        var rgba = [Float](repeating: 0.1, count: w * h * 4)
        var depth = [Float](repeating: 0.1, count: w * h)
        for i in 0..<(w * h) { rgba[i * 4 + 3] = 1.0 }
        // Bright specular dot at (6, 6) in out-of-focus background
        let center = (6 * w + 6) * 4
        rgba[center] = 1.0; rgba[center + 1] = 1.0; rgba[center + 2] = 1.0

        let params = ExtendedBokehParameters(
            simulatedApertureFNumber: 1.4,
            virtualFocalLengthMM: 85.0,
            focusDistance: 0.85,
            focusRange: 0.10,
            highlightBoost: 0.7,
            bokehRim: 0.35
        )
        let blurred = VogelSpiralBokehEngine.renderBokeh(
            rgba: rgba,
            depthDisparity: depth,
            width: w,
            height: h,
            parameters: params
        )
        XCTAssertEqual(blurred.count, w * h * 4)
        // Neighboring pixel (7, 6) should receive blurred energy from the specular dot at (6, 6)
        XCTAssertGreaterThan(blurred[(6 * w + 7) * 4], 0.11)
    }
}
