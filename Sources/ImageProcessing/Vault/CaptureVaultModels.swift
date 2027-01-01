import Foundation

/// Lifecycle state of a Capture-First Merge-Later vault bundle.
public enum VaultMergeStatus: String, Sendable, Equatable, Codable {
    case capturedPendingMerge
    case merging
    case mergedReady
    case failedRecoverable
}

/// Kind of auxiliary file stored inside a capture bundle.
public enum VaultAssetRole: String, Sendable, Equatable, Codable {
    case primaryHEIC
    case primaryDNG
    case burstFrame
    case depthSidecar
    case matteSidecar
    case gainMapMetadata
    case mergedOutput
}

/// Reference to a single persisted file inside a vault capture bundle.
public struct VaultFileEntry: Sendable, Equatable, Codable {
    public let role: VaultAssetRole
    public let relativeFilename: String
    public let byteSize: Int
    public let exposureBiasEV: Float?
    public let iso: Double?
    public let sharpnessScore: Double?
    public let clippedHighlightFraction: Float?

    public init(
        role: VaultAssetRole,
        relativeFilename: String,
        byteSize: Int,
        exposureBiasEV: Float? = nil,
        iso: Double? = nil,
        sharpnessScore: Double? = nil,
        clippedHighlightFraction: Float? = nil
    ) {
        self.role = role
        self.relativeFilename = relativeFilename
        self.byteSize = max(0, byteSize)
        self.exposureBiasEV = exposureBiasEV
        self.iso = iso
        self.sharpnessScore = sharpnessScore
        self.clippedHighlightFraction = clippedHighlightFraction
    }
}

/// Atomic JSON manifest persisted alongside every Capture-First Merge-Later bundle.
public struct CaptureVaultBundleManifest: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let createdAt: Date
    public var status: VaultMergeStatus
    public let route: SceneProcessingRoute
    public var entries: [VaultFileEntry]
    public var selectedReferenceFilename: String?
    public var lastErrorMessage: String?

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        status: VaultMergeStatus = .capturedPendingMerge,
        route: SceneProcessingRoute,
        entries: [VaultFileEntry] = [],
        selectedReferenceFilename: String? = nil,
        lastErrorMessage: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.status = status
        self.route = route
        self.entries = entries
        self.selectedReferenceFilename = selectedReferenceFilename
        self.lastErrorMessage = lastErrorMessage
    }
}
