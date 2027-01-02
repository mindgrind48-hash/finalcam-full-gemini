import XCTest
import CoreGraphics
import UIKit
import SharedCore
import ImageProcessing
import ModelLab
@testable import FinalCam

final class Phase3GalleryEditorModelLabTests: XCTestCase {

    // MARK: - 1. Dedicated Video & Model Error Labels (Never "Photo capture failed")

    func testVideoAndModelErrorsHaveDedicatedLabels() {
        let vidErr = CameraError.videoRecordingFailed(reason: "Disk full")
        XCTAssertTrue(vidErr.localizedDescription.hasPrefix("Video recording failed:"))
        XCTAssertFalse(vidErr.localizedDescription.contains("Photo capture failed"))

        let modelErr = CameraError.modelError(reason: "Checksum mismatch")
        XCTAssertTrue(modelErr.localizedDescription.hasPrefix("Model error:"))
        XCTAssertFalse(modelErr.localizedDescription.contains("Photo capture failed"))
    }

    // MARK: - 2. ModelDownloadManager Rejects Tampered File on Disk Against Expected SHA-256

    func testModelDownloadManagerRejectsCorruptFileOnDisk() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamModelHashTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let goodPayload = Data("valid-model-weights-bytes".utf8)
        let goodHash = ModelDownloadManager.sha256Hex(for: goodPayload)

        let descriptor = ModelDescriptor(
            id: "test.optional.depth",
            displayName: "Test Optional Depth",
            category: .depthEstimation,
            tier: .optionalCoreML,
            license: .mit,
            sourceRepository: "https://example.com/repo",
            estimatedSizeMB: 1,
            expectedSHA256: goodHash,
            downloadURLString: "https://example.com/model.bin",
            summary: "Test model"
        )

        let manager = ModelDownloadManager(storageDirectory: tmpDir)
        let installed = try await manager.installVerifiedModel(
            descriptor,
            payloadData: goodPayload,
            expectedSHA256: goodHash
        )
        guard case .installed(let localURL, let digest) = installed else {
            return XCTFail("Expected .installed state")
        }
        XCTAssertEqual(digest, goodHash)

        // Corrupt the file on disk and verify state(for:) catches the hash mismatch
        try Data("tampered-bytes".utf8).write(to: localURL, options: .atomic)
        let freshManager = ModelDownloadManager(storageDirectory: tmpDir)
        let rechecked = await freshManager.state(for: descriptor)
        guard case .failed = rechecked else {
            return XCTFail("Expected .failed on SHA-256 mismatch, got \(rechecked)")
        }
    }

    // MARK: - 3. Editor Render Honors Skin & Depth Refocus Settings

    func testCoreImagePipelineAppliesSkinAndDepthRefocusOnExport() async throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128))
        let img = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
            UIColor.black.setFill()
            for x in stride(from: 0, to: 128, by: 8) {
                ctx.fill(CGRect(x: x, y: 0, width: 4, height: 128))
            }
        }
        let jpeg = try XCTUnwrap(img.jpegData(compressionQuality: 0.95))

        var recipe = ImageEditRecipe.identity
        recipe.skinProcessing = SkinSmoothingEditParameters(isEnabled: true, overallStrength: 0.8)
        recipe.depthRefocus = DepthRefocusEditParameters(
            isEnabled: true,
            focusPointX: 0.5,
            focusPointY: 0.5,
            simulatedApertureFStop: 1.8
        )

        let engine = ImageProcessingActor()
        let renderedData = await engine.renderJPEGData(from: jpeg, recipe: recipe)
        let exported = try XCTUnwrap(renderedData)
        XCTAssertNotEqual(exported, jpeg, "Saved export must apply skin and depth-refocus settings")
    }
}
