import Foundation
import ModelLab
import XCTest

final class ModelLabTests: XCTestCase {
    func testLicenseGuardPermitsOnlyCommercialSafeOpenLicenses() {
        XCTAssertTrue(ModelLicenseGuard.isPermitted(licenseIdentifier: "MIT"))
        XCTAssertTrue(ModelLicenseGuard.isPermitted(licenseIdentifier: "Apache-2.0"))
        XCTAssertTrue(ModelLicenseGuard.isPermitted(licenseIdentifier: "BSD-3-Clause"))
        XCTAssertTrue(ModelLicenseGuard.isPermitted(licenseIdentifier: "Apple System Framework"))

        // Non-commercial, copyleft, and research-only licenses must always be rejected.
        XCTAssertFalse(ModelLicenseGuard.isPermitted(licenseIdentifier: "NonCommercial-1.0"))
        XCTAssertFalse(ModelLicenseGuard.isPermitted(licenseIdentifier: "CC-BY-NC-4.0"))
        XCTAssertFalse(ModelLicenseGuard.isPermitted(licenseIdentifier: "Apple AMLR"))
        XCTAssertFalse(ModelLicenseGuard.isPermitted(licenseIdentifier: "GPL-3.0"))
        XCTAssertFalse(ModelLicenseGuard.isPermitted(licenseIdentifier: "Proprietary"))
    }

    func testCatalogContainsOnlyPermittedModelsAndNoForbiddenEntries() {
        XCTAssertFalse(ModelCatalog.allModels.isEmpty)
        for model in ModelCatalog.allModels {
            XCTAssertTrue(ModelLicenseGuard.isPermitted(licenseIdentifier: model.license.rawValue))
            XCTAssertFalse(model.displayName.contains("Base"))
            XCTAssertFalse(model.displayName.contains("Large"))
            XCTAssertFalse(model.displayName.contains("Giant"))
            XCTAssertFalse(model.id.lowercased().contains("noncommercial"))
        }
    }

    func testDownloadManagerVerifiesSHA256InstallsAndDeletesCleanly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamModelLabTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = ModelDownloadManager(storageDirectory: tempDir)
        let sampleModel = try XCTUnwrap(ModelCatalog.allModels.first(where: { $0.requiresDownload }))
        let payload = Data("FinalCam-Verified-CoreML-Fixture".utf8)
        let validHash = ModelDownloadManager.sha256Hex(for: payload)

        // Wrong checksum must fail
        do {
            _ = try await manager.installVerifiedModel(
                sampleModel,
                payloadData: payload,
                expectedSHA256: String(repeating: "0", count: 64)
            )
            XCTFail("Expected SHA-256 mismatch to throw.")
        } catch {
            // Expected
        }

        // Valid checksum installs cleanly
        let installed = try await manager.installVerifiedModel(
            sampleModel,
            payloadData: payload,
            expectedSHA256: validHash
        )
        if case .installed(let url, let verifiedHash) = installed {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            XCTAssertEqual(verifiedHash, validHash)
        } else {
            XCTFail("Expected .installed state.")
        }

        // Delete removes file and resets state
        try await manager.deleteModel(sampleModel)
        let postDeleteState = await manager.state(for: sampleModel)
        XCTAssertEqual(postDeleteState, .notInstalled)
    }

    func testSequentialRunnerMeasuresLatencyAndBlocksCriticalThermalState() async throws {
        let runner = SequentialModelRunner()
        let model = try XCTUnwrap(ModelCatalog.allModels.first)

        let (output, telemetry) = try await runner.runSequentially(model: model, thermalState: .nominal) {
            return 42
        }
        XCTAssertEqual(output, 42)
        XCTAssertEqual(telemetry.modelID, model.id)
        XCTAssertTrue(telemetry.succeeded)
        XCTAssertGreaterThanOrEqual(telemetry.measuredLatencyMilliseconds, 0.0)
        let busyAfter = await runner.isBusy
        XCTAssertFalse(busyAfter)

        do {
            _ = try await runner.runSequentially(model: model, thermalState: .critical) {
                return 0
            }
            XCTFail("Expected critical thermal state to abort inference.")
        } catch {
            // Expected
        }
    }
}
