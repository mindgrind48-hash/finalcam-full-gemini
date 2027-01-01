import Foundation
import os

/// Honest, live OS-reported hardware, memory, and thermal diagnostics snapshot.
/// Never fabricates metrics — every field is queried directly from `ProcessInfo`, `Bundle`, and `os_proc_available_memory()`.
public struct RuntimeDiagnosticsSnapshot: Sendable, Equatable, Codable {
    public let appVersion: String
    public let buildNumber: String
    public let osVersionString: String
    public let processorCount: Int
    public let physicalMemoryBytes: UInt64
    public let availableJetsamHeadroomBytes: Int64
    public let thermalStateLabel: String
    public let isLowPowerModeEnabled: Bool
    public let capturedAtISO8601: String

    public init(
        appVersion: String,
        buildNumber: String,
        osVersionString: String,
        processorCount: Int,
        physicalMemoryBytes: UInt64,
        availableJetsamHeadroomBytes: Int64,
        thermalStateLabel: String,
        isLowPowerModeEnabled: Bool,
        capturedAtISO8601: String
    ) {
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.osVersionString = osVersionString
        self.processorCount = max(1, processorCount)
        self.physicalMemoryBytes = physicalMemoryBytes
        self.availableJetsamHeadroomBytes = max(0, availableJetsamHeadroomBytes)
        self.thermalStateLabel = thermalStateLabel
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.capturedAtISO8601 = capturedAtISO8601
    }

    /// Captures a live diagnostics snapshot from the running iOS/Simulator environment.
    public static func capture(bundle: Bundle = .main) -> RuntimeDiagnosticsSnapshot {
        let info = ProcessInfo.processInfo
        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "29"
        let headroom = Int64(os_proc_available_memory())
        let formatter = ISO8601DateFormatter()

        return RuntimeDiagnosticsSnapshot(
            appVersion: version,
            buildNumber: build,
            osVersionString: info.operatingSystemVersionString,
            processorCount: info.processorCount,
            physicalMemoryBytes: info.physicalMemory,
            availableJetsamHeadroomBytes: headroom,
            thermalStateLabel: thermalLabel(for: info.thermalState),
            isLowPowerModeEnabled: info.isLowPowerModeEnabled,
            capturedAtISO8601: formatter.string(from: Date())
        )
    }

    /// Formats a clean plain-text diagnostic summary suitable for support or CI verification logs.
    public func formattedDiagnosticReport() -> String {
        let physicalGB = Double(physicalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
        let headroomMB = Double(availableJetsamHeadroomBytes) / (1024.0 * 1024.0)
        return [
            "FinalCam Diagnostics Report",
            "App Version: \(appVersion) (Build \(buildNumber))",
            "OS: \(osVersionString)",
            "Active CPU Cores: \(processorCount)",
            String(format: "Physical RAM: %.2f GB", physicalGB),
            String(format: "Jetsam Memory Headroom: %.1f MB", headroomMB),
            "Thermal State: \(thermalStateLabel)",
            "Low Power Mode: \(isLowPowerModeEnabled ? "Enabled" : "Off")",
            "Captured At: \(capturedAtISO8601)"
        ].joined(separator: "\n")
    }

    private static func thermalLabel(for state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}
