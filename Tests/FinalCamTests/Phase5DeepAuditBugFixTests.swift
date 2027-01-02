import CameraEngine
import CoreImage
import Foundation
import ImageProcessing
import ModelLab
import SharedCore
import XCTest

final class Phase5DeepAuditBugFixTests: XCTestCase {
    func testCapturedDepthMapConvertsDisparityToMeters() {
        let dispMap = CapturedDepthMap(
            width: 2,
            height: 2,
            isDisparity: true,
            isFiltered: true,
            isAbsoluteAccuracy: true,
            values: [0.5, 2.0, 0.0, .nan]
        )
        let meters = dispMap.depthValuesInMeters()
        XCTAssertEqual(meters.count, 4)
        XCTAssertEqual(meters[0], 2.0, accuracy: 1e-4)
        XCTAssertEqual(meters[1], 0.5, accuracy: 1e-4)
        XCTAssertEqual(meters[2], 0.0, accuracy: 1e-4)
        XCTAssertEqual(meters[3], 0.0, accuracy: 1e-4)

        let depthMap = CapturedDepthMap(
            width: 2,
            height: 1,
            isDisparity: false,
            isFiltered: true,
            isAbsoluteAccuracy: true,
            values: [1.5, 3.25]
        )
        XCTAssertEqual(depthMap.depthValuesInMeters(), [1.5, 3.25])
    }

    func testVaultPrunesOldCompletedBundlesAndPreservesActiveMerges() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamVaultPruneTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CaptureFirstVaultStore(rootDirectory: tempDir)
        for idx in 0..<5 {
            let bundle = try await store.createBundle(id: "done_\(idx)", route: .twoStageAuraHDR5Frame)
            _ = try await store.updateStatus(bundleID: bundle.id, status: .mergedReady)
        }
        let active = try await store.createBundle(id: "active_merge", route: .nightMultiFrameBurst)
        _ = try await store.updateStatus(bundleID: active.id, status: .merging)

        let removed = await store.pruneOldBundles(keepingMostRecent: 2)
        XCTAssertEqual(removed, 3)

        let activeManifest = try await store.loadManifest(bundleID: "active_merge")
        XCTAssertEqual(activeManifest.status, .merging)
    }

    func testCoreImagePipelineAppliesPositiveHighlightsAndMonochromeStyle() async {
        let actor = ImageProcessingActor()
        let src = CIImage(color: CIColor(red: 0.75, green: 0.45, blue: 0.25, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))

        var highlightRecipe = ImageEditRecipe()
        highlightRecipe.highlights = 0.85
        let lifted = await actor.apply(recipe: highlightRecipe, to: src)
        XCTAssertEqual(lifted.extent, src.extent)

        var monoRecipe = ImageEditRecipe()
        monoRecipe.photographicStyle = PhotographicStyleParameters(
            preset: .monochromeNoir,
            tone: 0.0,
            color: 0.0,
            paletteIntensity: 1.0
        )
        let mono = await actor.apply(recipe: monoRecipe, to: src)
        let ctx = CIContext()
        var rgba = [UInt8](repeating: 0, count: 4)
        ctx.render(
            mono,
            toBitmap: &rgba,
            rowBytes: 4,
            bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        XCTAssertEqual(Int(rgba[0]), Int(rgba[1]), accuracy: 2)
        XCTAssertEqual(Int(rgba[1]), Int(rgba[2]), accuracy: 2)
    }

    func testModelManifestHasNoUnverifiedHTMLDownloadURLs() {
        for model in ModelManifest.allModels where model.requiresDownload {
            if model.expectedSHA256 == nil {
                XCTAssertNil(
                    model.downloadURLString,
                    "Optional model \(model.id) should not advertise a download URL without a pinned SHA-256."
                )
            }
        }
    }
}
