import Foundation

/// Explicit Auto-vs-Manual setting wrapper separating automatic hardware control from user-locked values.
public enum AutoOrManual<Value: Sendable & Equatable & Codable>: Sendable, Equatable, Codable {
    case auto
    case manual(Value)

    public var isAuto: Bool {
        if case .auto = self { return true }
        return false
    }

    public var manualValue: Value? {
        if case .manual(let value) = self { return value }
        return nil
    }

    public func resolved(autoFallback: Value) -> Value {
        switch self {
        case .auto: return autoFallback
        case .manual(let value): return value
        }
    }
}

/// Persisted global camera defaults saved across app launches.
public struct GlobalCameraDefaults: Sendable, Equatable, Codable {
    public var iso: AutoOrManual<Float>
    public var shutterSeconds: AutoOrManual<Double>
    public var whiteBalanceKelvin: AutoOrManual<Float>
    public var geotaggingOptIn: Bool
    public var autoDeleteLocalVaultAfterExport: Bool

    public static let defaults = GlobalCameraDefaults()

    public init(
        iso: AutoOrManual<Float> = .auto,
        shutterSeconds: AutoOrManual<Double> = .auto,
        whiteBalanceKelvin: AutoOrManual<Float> = .auto,
        geotaggingOptIn: Bool = false,
        autoDeleteLocalVaultAfterExport: Bool = false
    ) {
        self.iso = iso
        self.shutterSeconds = shutterSeconds
        self.whiteBalanceKelvin = whiteBalanceKelvin
        self.geotaggingOptIn = geotaggingOptIn
        self.autoDeleteLocalVaultAfterExport = autoDeleteLocalVaultAfterExport
    }
}

/// Temporary in-memory session overrides that supersede `GlobalCameraDefaults` only for the active session.
public struct SessionOverrideState: Sendable, Equatable {
    public var iso: AutoOrManual<Float>?
    public var shutterSeconds: AutoOrManual<Double>?
    public var whiteBalanceKelvin: AutoOrManual<Float>?
    public var geotaggingOptIn: Bool?

    public static let empty = SessionOverrideState()

    public init(
        iso: AutoOrManual<Float>? = nil,
        shutterSeconds: AutoOrManual<Double>? = nil,
        whiteBalanceKelvin: AutoOrManual<Float>? = nil,
        geotaggingOptIn: Bool? = nil
    ) {
        self.iso = iso
        self.shutterSeconds = shutterSeconds
        self.whiteBalanceKelvin = whiteBalanceKelvin
        self.geotaggingOptIn = geotaggingOptIn
    }

    public var hasActiveOverrides: Bool {
        iso != nil || shutterSeconds != nil || whiteBalanceKelvin != nil || geotaggingOptIn != nil
    }
}

/// Resolved effective settings combining persisted `GlobalCameraDefaults` with temporary `SessionOverrideState`.
public struct ResolvedSessionSettings: Sendable, Equatable {
    public let iso: AutoOrManual<Float>
    public let shutterSeconds: AutoOrManual<Double>
    public let whiteBalanceKelvin: AutoOrManual<Float>
    public let geotaggingOptIn: Bool
    public let autoDeleteLocalVaultAfterExport: Bool
    public let hasSessionOverrides: Bool
}

/// Actor managing persisted `GlobalCameraDefaults` separately from ephemeral `SessionOverrideState`.
public actor SessionSettingsManager {
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var globalDefaults: GlobalCameraDefaults = .defaults
    private var sessionOverrides: SessionOverrideState = .empty

    public init(storageDirectory: URL? = nil) {
        let base = storageDirectory
            ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("FinalCamSessionSettings", isDirectory: true)
        self.fileURL = base.appendingPathComponent("global_defaults.json")

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public func loadGlobalDefaults() -> GlobalCameraDefaults {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? decoder.decode(GlobalCameraDefaults.self, from: data) {
            globalDefaults = decoded
        } else {
            globalDefaults = .defaults
        }
        return globalDefaults
    }

    public func saveGlobalDefaults(_ defaults: GlobalCameraDefaults) throws {
        globalDefaults = defaults
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try encoder.encode(defaults)
        try data.write(to: fileURL, options: .atomic)
    }

    public func setSessionOverrides(_ overrides: SessionOverrideState) {
        sessionOverrides = overrides
    }

    public func clearSessionOverrides() {
        sessionOverrides = .empty
    }

    public func effectiveSettings() -> ResolvedSessionSettings {
        ResolvedSessionSettings(
            iso: sessionOverrides.iso ?? globalDefaults.iso,
            shutterSeconds: sessionOverrides.shutterSeconds ?? globalDefaults.shutterSeconds,
            whiteBalanceKelvin: sessionOverrides.whiteBalanceKelvin ?? globalDefaults.whiteBalanceKelvin,
            geotaggingOptIn: sessionOverrides.geotaggingOptIn ?? globalDefaults.geotaggingOptIn,
            autoDeleteLocalVaultAfterExport: globalDefaults.autoDeleteLocalVaultAfterExport,
            hasSessionOverrides: sessionOverrides.hasActiveOverrides
        )
    }
}
