import Foundation

/// Persistent, versioned user preferences for FinalCam viewfinder HUD, Model Lab storage,
/// and thermal-safety defaults.
public struct FinalCamSettings: Sendable, Equatable, Codable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var showLiveHistogramByDefault: Bool
    public var showHorizonLevelByDefault: Bool
    public var showZebraStripesByDefault: Bool
    public var zebraThreshold: Double
    public var showFocusPeakingByDefault: Bool
    public var protectSkinUndertonesByDefault: Bool
    public var modelStorageQuotaMB: Int
    public var abortExportsOnCriticalThermal: Bool

    public init(
        schemaVersion: Int = FinalCamSettings.currentSchemaVersion,
        showLiveHistogramByDefault: Bool = true,
        showHorizonLevelByDefault: Bool = true,
        showZebraStripesByDefault: Bool = false,
        zebraThreshold: Double = 0.95,
        showFocusPeakingByDefault: Bool = false,
        protectSkinUndertonesByDefault: Bool = true,
        modelStorageQuotaMB: Int = 512,
        abortExportsOnCriticalThermal: Bool = true
    ) {
        self.schemaVersion = max(1, schemaVersion)
        self.showLiveHistogramByDefault = showLiveHistogramByDefault
        self.showHorizonLevelByDefault = showHorizonLevelByDefault
        self.showZebraStripesByDefault = showZebraStripesByDefault
        self.zebraThreshold = Self.clamp(zebraThreshold, 0.75, 1.0, fallback: 0.95)
        self.showFocusPeakingByDefault = showFocusPeakingByDefault
        self.protectSkinUndertonesByDefault = protectSkinUndertonesByDefault
        self.modelStorageQuotaMB = min(max(modelStorageQuotaMB, 128), 2048)
        self.abortExportsOnCriticalThermal = abortExportsOnCriticalThermal
    }

    public static let defaults = FinalCamSettings()

    public var modelStorageQuotaBytes: Int64 {
        Int64(modelStorageQuotaMB) * 1024 * 1024
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, lo), hi)
    }
}

/// Actor persisting `FinalCamSettings` atomically as JSON with graceful fallback on missing or corrupt files.
public actor AppSettingsStore {
    private let fileURL: URL
    private var cached: FinalCamSettings?

    public init(storageDirectory: URL? = nil) {
        let dir: URL
        if let storageDirectory {
            dir = storageDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = support.appendingPathComponent("FinalCamSettings", isDirectory: true)
        }
        self.fileURL = dir.appendingPathComponent("settings.json")
    }

    /// Loads persisted settings from disk, returning `.defaults` if absent or unreadable.
    public func load() -> FinalCamSettings {
        if let cached {
            return cached
        }
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(FinalCamSettings.self, from: data) else {
            cached = .defaults
            return .defaults
        }
        // Re-pass through initializer to guarantee bounds clamping
        let sanitized = FinalCamSettings(
            schemaVersion: decoded.schemaVersion,
            showLiveHistogramByDefault: decoded.showLiveHistogramByDefault,
            showHorizonLevelByDefault: decoded.showHorizonLevelByDefault,
            showZebraStripesByDefault: decoded.showZebraStripesByDefault,
            zebraThreshold: decoded.zebraThreshold,
            showFocusPeakingByDefault: decoded.showFocusPeakingByDefault,
            protectSkinUndertonesByDefault: decoded.protectSkinUndertonesByDefault,
            modelStorageQuotaMB: decoded.modelStorageQuotaMB,
            abortExportsOnCriticalThermal: decoded.abortExportsOnCriticalThermal
        )
        cached = sanitized
        return sanitized
    }

    /// Atomically saves settings to disk.
    public func save(_ settings: FinalCamSettings) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: fileURL, options: .atomic)
        cached = settings
    }

    /// Resets persisted preferences back to `.defaults`.
    @discardableResult
    public func resetToDefaults() throws -> FinalCamSettings {
        try save(.defaults)
        return .defaults
    }
}
