import Foundation
import SharedCore
import XCTest

final class SettingsAndDiagnosticsTests: XCTestCase {
    func testSettingsStorePersistsReloadsClampsAndRecoversFromCorruptJSON() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamSettingsTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppSettingsStore(storageDirectory: tempDir)
        let initial = await store.load()
        XCTAssertEqual(initial, .defaults)

        let custom = FinalCamSettings(
            showLiveHistogramByDefault: false,
            showHorizonLevelByDefault: true,
            showZebraStripesByDefault: true,
            zebraThreshold: 1.5, // Clamped to 1.0
            showFocusPeakingByDefault: true,
            protectSkinUndertonesByDefault: false,
            modelStorageQuotaMB: 4096, // Clamped to 2048
            abortExportsOnCriticalThermal: true
        )
        XCTAssertEqual(custom.zebraThreshold, 1.0, accuracy: 1e-6)
        XCTAssertEqual(custom.modelStorageQuotaMB, 2048)

        try await store.save(custom)

        // Fresh store instance reloads persisted JSON cleanly
        let reloadedStore = AppSettingsStore(storageDirectory: tempDir)
        let reloaded = await reloadedStore.load()
        XCTAssertEqual(reloaded, custom)

        // Reset restores defaults
        let reset = try await reloadedStore.resetToDefaults()
        XCTAssertEqual(reset, .defaults)

        // Corrupt JSON recovers safely to defaults without crashing
        let settingsFile = tempDir.appendingPathComponent("settings.json")
        try Data("{corrupt-json".utf8).write(to: settingsFile)
        let recoveryStore = AppSettingsStore(storageDirectory: tempDir)
        let recovered = await recoveryStore.load()
        XCTAssertEqual(recovered, .defaults)
    }

    func testRuntimeDiagnosticsSnapshotReportsRealSystemTelemetry() {
        let snapshot = RuntimeDiagnosticsSnapshot.capture()
        XCTAssertGreaterThanOrEqual(snapshot.processorCount, 1)
        XCTAssertGreaterThan(snapshot.physicalMemoryBytes, 0)
        XCTAssertGreaterThanOrEqual(snapshot.availableJetsamHeadroomBytes, 0)
        XCTAssertFalse(snapshot.thermalStateLabel.isEmpty)

        let report = snapshot.formattedDiagnosticReport()
        XCTAssertTrue(report.contains("FinalCam Diagnostics Report"))
        XCTAssertTrue(report.contains("Thermal State:"))
        XCTAssertTrue(report.contains("Jetsam Memory Headroom:"))
    }
}
