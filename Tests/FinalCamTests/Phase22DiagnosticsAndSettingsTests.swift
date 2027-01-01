import Foundation
import SharedCore
import XCTest

final class Phase22DiagnosticsAndSettingsTests: XCTestCase {
    // MARK: - 18-Category Diagnostics Ring-Buffer & Privacy Sanitizer

    func testDiagnosticsLogCovers18CategoriesEnforcesRingBufferAndStripsPrivacy() async {
        XCTAssertEqual(DiagnosticCategory.allCases.count, 18)

        let log = CameraDiagnosticsLog(capacity: 20)
        for i in 0..<30 {
            await log.record(
                category: .capture,
                severity: .info,
                message: "Frame \(i) saved to /var/mobile/Containers/Data/Application/ABC/photo.heic at 37.7749, -122.4194",
                metadata: [
                    "latitude": "37.7749",
                    "filePath": "/Users/test/photo.dng",
                    "lens": "Main 24mm"
                ]
            )
        }

        let count = await log.totalEntryCount()
        XCTAssertEqual(count, 20)

        let json = await log.exportPrivacySafeJSONString()
        XCTAssertTrue(json.contains("<redacted-path>"))
        XCTAssertTrue(json.contains("<redacted-gps>"))
        XCTAssertTrue(json.contains("Main 24mm"))
        XCTAssertFalse(json.contains("/var/mobile/Containers"))
        XCTAssertFalse(json.contains("37.7749"))
        XCTAssertFalse(json.contains("-122.4194"))
    }

    // MARK: - AutoOrManual & SessionSettingsManager

    func testSessionSettingsSeparatesGlobalDefaultsFromTemporarySessionOverrides() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamSessionSettingsTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = SessionSettingsManager(storageDirectory: tempDir)
        let savedGlobal = GlobalCameraDefaults(
            iso: .manual(200),
            shutterSeconds: .auto,
            whiteBalanceKelvin: .manual(5600),
            geotaggingOptIn: false,
            autoDeleteLocalVaultAfterExport: true
        )
        try await manager.saveGlobalDefaults(savedGlobal)

        // Apply temporary session override for ISO and geotagging
        await manager.setSessionOverrides(
            SessionOverrideState(iso: .manual(800), geotaggingOptIn: true)
        )
        let overridden = await manager.effectiveSettings()
        XCTAssertEqual(overridden.iso, .manual(800))
        XCTAssertEqual(overridden.whiteBalanceKelvin, .manual(5600))
        XCTAssertTrue(overridden.geotaggingOptIn)
        XCTAssertTrue(overridden.hasSessionOverrides)

        // Clearing session overrides restores persisted global defaults
        await manager.clearSessionOverrides()
        let restored = await manager.effectiveSettings()
        XCTAssertEqual(restored.iso, .manual(200))
        XCTAssertFalse(restored.geotaggingOptIn)
        XCTAssertFalse(restored.hasSessionOverrides)

        // Fresh manager instance reloads only persisted global defaults
        let freshManager = SessionSettingsManager(storageDirectory: tempDir)
        let reloaded = await freshManager.loadGlobalDefaults()
        XCTAssertEqual(reloaded, savedGlobal)
        XCTAssertEqual(reloaded.iso.resolved(autoFallback: 100), 200)
        XCTAssertEqual(reloaded.shutterSeconds.resolved(autoFallback: 1.0 / 60.0), 1.0 / 60.0, accuracy: 1e-6)
    }
}
