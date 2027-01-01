@preconcurrency import CoreML
import Foundation
import ModelLab
import XCTest

private struct MockModelDownloadTransport: ModelDownloadTransport {
    let payload: Data
    let chunkSize: Int
    let simulateDelayNanoseconds: UInt64

    init(payload: Data, chunkSize: Int = 1024, simulateDelayNanoseconds: UInt64 = 0) {
        self.payload = payload
        self.chunkSize = max(1, chunkSize)
        self.simulateDelayNanoseconds = simulateDelayNanoseconds
    }

    func download(
        from url: URL,
        to stagingFileURL: URL,
        onProgress: @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64 {
        FileManager.default.createFile(atPath: stagingFileURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: stagingFileURL)
        defer { try? handle.close() }

        var offset = 0
        let total = Int64(payload.count)
        while offset < payload.count {
            try Task.checkCancellation()
            if simulateDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: simulateDelayNanoseconds)
            }
            let end = min(offset + chunkSize, payload.count)
            let slice = payload.subdata(in: offset..<end)
            try handle.write(contentsOf: slice)
            offset = end
            await onProgress(Int64(offset), total)
        }
        return total
    }
}

private actor ProgressRecorder {
    private(set) var snapshots: [ModelDownloadProgress] = []
    func append(_ snapshot: ModelDownloadProgress) {
        snapshots.append(snapshot)
    }
}

final class OnDemandModelDownloadTests: XCTestCase {
    func testManifestFeedDecodesValidJSONAndRejectsRestrictedOrInsecureEntries() throws {
        let validSHA = String(repeating: "a", count: 64)
        let validJSON = """
        {
            "schemaVersion": 1,
            "publishedAtISO8601": "2027-01-02T00:00:00Z",
            "artifacts": [
                {
                    "id": "depth-v2-small-1.0",
                    "modelID": "apple.coreml.depth_anything_v2_small",
                    "version": "1.0.0",
                    "licenseIdentifier": "Apache-2.0",
                    "downloadURLString": "https://example.com/models/depth_anything_v2_small.mlpackage.zip",
                    "expectedByteCount": 49000000,
                    "expectedSHA256": "\(validSHA)",
                    "format": "mlpackage_zip",
                    "preferredComputeUnits": "cpu_and_neural_engine",
                    "minimumIOSVersion": "18.0"
                }
            ]
        }
        """

        let feed = try ModelManifestFeed.decodeAndValidate(from: Data(validJSON.utf8))
        XCTAssertEqual(feed.artifacts.count, 1)
        XCTAssertEqual(feed.artifacts[0].modelID, "apple.coreml.depth_anything_v2_small")

        // Reject non-commercial license
        let restrictedArtifact = ModelPackageArtifact(
            id: "bad-license",
            modelID: "restricted.depth",
            version: "1.0.0",
            licenseIdentifier: "CC-BY-NC-4.0",
            downloadURLString: "https://example.com/model.zip",
            expectedByteCount: 1024,
            expectedSHA256: validSHA
        )
        XCTAssertThrowsError(try ModelManifestFeed.validateArtifact(restrictedArtifact)) { error in
            XCTAssertEqual(
                error as? ModelManifestValidationError,
                .unpermittedLicense(modelID: "restricted.depth", license: "CC-BY-NC-4.0")
            )
        }

        // Reject non-HTTPS download URL
        let insecureArtifact = ModelPackageArtifact(
            id: "bad-url",
            modelID: "insecure.model",
            version: "1.0.0",
            licenseIdentifier: "MIT",
            downloadURLString: "http://example.com/model.zip",
            expectedByteCount: 1024,
            expectedSHA256: validSHA
        )
        XCTAssertThrowsError(try ModelManifestFeed.validateArtifact(insecureArtifact)) { error in
            XCTAssertEqual(
                error as? ModelManifestValidationError,
                .insecureDownloadURL(modelID: "insecure.model", urlString: "http://example.com/model.zip")
            )
        }
    }

    func testOnDemandDownloaderVerifiesStreamingSHA256ReportsProgressAndCleansStaging() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamOnDemandTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data(repeating: 0x5A, count: 4096)
        let validHash = ModelDownloadManager.sha256Hex(for: payload)

        let artifact = ModelPackageArtifact(
            id: "modnet-1.0",
            modelID: "modnet.portrait_matting",
            version: "1.0.0",
            licenseIdentifier: "Apache-2.0",
            downloadURLString: "https://example.com/modnet.mlpackage.zip",
            expectedByteCount: Int64(payload.count),
            expectedSHA256: validHash
        )

        let transport = MockModelDownloadTransport(payload: payload, chunkSize: 1024)
        let downloader = OnDemandModelDownloader(
            storageDirectory: tempDir,
            quota: ModelStorageQuota(maxTotalBytes: 2 * 1024 * 1024),
            transport: transport
        )

        let recorder = ProgressRecorder()
        let record = try await downloader.downloadAndInstall(artifact: artifact) { progress in
            await recorder.append(progress)
        }

        XCTAssertEqual(record.modelID, artifact.modelID)
        XCTAssertEqual(record.verifiedSHA256, validHash)
        XCTAssertEqual(record.byteCount, Int64(payload.count))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.localFileURL.path))

        let recorded = await recorder.snapshots
        XCTAssertEqual(recorded.count, 4)
        XCTAssertEqual(recorded.last?.fractionCompleted ?? 0.0, 1.0, accuracy: 1e-6)

        // Checksum mismatch must fail and leave zero .part staging files behind
        let badArtifact = ModelPackageArtifact(
            id: "modnet-bad",
            modelID: "nafnet.denoise",
            version: "1.0.0",
            licenseIdentifier: "MIT",
            downloadURLString: "https://example.com/nafnet.mlpackage.zip",
            expectedByteCount: Int64(payload.count),
            expectedSHA256: String(repeating: "f", count: 64)
        )
        do {
            _ = try await downloader.downloadAndInstall(artifact: badArtifact)
            XCTFail("Expected checksum mismatch to throw.")
        } catch let err as OnDemandModelDownloadError {
            if case .checksumMismatch(let id, _, _) = err {
                XCTAssertEqual(id, "nafnet.denoise")
            } else {
                XCTFail("Unexpected error case: \(err)")
            }
        }

        let inventory = ModelStorageInventory(storageDirectory: tempDir)
        let summary = await inventory.scan()
        XCTAssertEqual(summary.orphanedStagingFileCount, 0)
        XCTAssertEqual(summary.installedEntries.count, 1)
        XCTAssertEqual(summary.totalInstalledBytes, Int64(payload.count))
    }

    func testStorageInventoryPrunesOrphanedPartFilesAndPurgesCleanly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamStorageInventoryTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let installedURL = tempDir.appendingPathComponent("birefnet.portrait_matting.mlpackage.bin")
        let orphanURL = tempDir.appendingPathComponent("interrupted.mlpackage.bin.part")
        try Data(repeating: 0x11, count: 2048).write(to: installedURL)
        try Data(repeating: 0x22, count: 512).write(to: orphanURL)

        let inventory = ModelStorageInventory(storageDirectory: tempDir)
        let before = await inventory.scan()
        XCTAssertEqual(before.installedEntries.count, 1)
        XCTAssertEqual(before.totalInstalledBytes, 2048)
        XCTAssertEqual(before.orphanedStagingFileCount, 1)
        XCTAssertEqual(before.orphanedStagingBytes, 512)

        let reclaimedOrphans = await inventory.pruneOrphanedStagingFiles()
        XCTAssertEqual(reclaimedOrphans, 512)

        let afterPrune = await inventory.scan()
        XCTAssertEqual(afterPrune.orphanedStagingFileCount, 0)
        XCTAssertEqual(afterPrune.installedEntries.count, 1)

        let purgedBytes = try await inventory.purgeAllOptionalModels()
        XCTAssertEqual(purgedBytes, 2048)
        let finalSummary = await inventory.scan()
        XCTAssertEqual(finalSummary.installedEntries.count, 0)
        XCTAssertEqual(finalSummary.totalInstalledBytes, 0)
    }

    func testCoreMLModelLoaderValidatesTensorSchemasAndComputeUnits() throws {
        XCTAssertEqual(CoreMLModelLoader.mlComputeUnits(for: .cpuAndNeuralEngine), .cpuAndNeuralEngine)
        XCTAssertEqual(CoreMLModelLoader.mlComputeUnits(for: .cpuAndGPU), .cpuAndGPU)
        XCTAssertEqual(CoreMLModelLoader.mlComputeUnits(for: .all), .all)
        XCTAssertEqual(CoreMLModelLoader.mlComputeUnits(for: .cpuOnly), .cpuOnly)

        let schema = CoreMLModelSchemaSnapshot(
            inputShapes: ["image": [1, 3, 518, 518]],
            outputShapes: ["depth": [1, 1, 518, 518]]
        )

        // Exact + dynamic batch axis (-1) passes
        try CoreMLModelLoader.validateSchema(
            schema,
            expectedInputs: [CoreMLTensorSpec(featureName: "image", expectedShape: [-1, 3, 518, 518])],
            expectedOutputs: [CoreMLTensorSpec(featureName: "depth", expectedShape: [1, 1, 518, 518])]
        )

        // Mismatched channel count fails cleanly
        XCTAssertThrowsError(
            try CoreMLModelLoader.validateSchema(
                schema,
                expectedInputs: [CoreMLTensorSpec(featureName: "image", expectedShape: [1, 4, 518, 518])],
                expectedOutputs: []
            )
        ) { error in
            XCTAssertEqual(
                error as? CoreMLModelLoadError,
                .tensorShapeMismatch(featureName: "image", expected: [1, 4, 518, 518], actual: [1, 3, 518, 518])
            )
        }
    }
}
