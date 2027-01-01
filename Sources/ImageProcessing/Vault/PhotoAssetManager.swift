import Foundation
import SharedCore

/// Errors thrown by `PhotoAssetManager` when enforcing immutable original protection or bundle I/O.
public enum PhotoVaultError: LocalizedError, Sendable, Equatable {
    case immutableOriginalAlreadyExists(assetID: String, filename: String)
    case bundleNotFound(assetID: String)

    public var errorDescription: String? {
        switch self {
        case .immutableOriginalAlreadyExists(let id, let file):
            return "Immutable original '\(file)' already exists for asset \(id) and cannot be overwritten."
        case .bundleNotFound(let id):
            return "Vault bundle not found for asset \(id)."
        }
    }
}

/// Unified immutable local vault actor storing untouched originals (`original.heic`/`.dng`),
/// processed bases, `aux/` depth & semantic mattes, `burst/` frames, and `edit_history.json`,
/// with editable package export and optional auto-delete after PhotoKit export.
public actor PhotoAssetManager {
    private let rootDirectory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = docs.appendingPathComponent("FinalCamVault", isDirectory: true)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public func layout(for assetID: String) -> AssetBundleLayout {
        AssetBundleLayout(rootDirectory: rootDirectory, assetID: assetID)
    }

    /// Creates a new immutable asset bundle. Refuses to overwrite existing `original.heic` or `original.dng`.
    public func createBundle(
        assetID: String = UUID().uuidString,
        originalHEIC: Data? = nil,
        originalDNG: Data? = nil,
        thumbnailJPEG: Data? = nil
    ) throws -> VaultedPhotoMetadata {
        let bundle = layout(for: assetID)
        try fileManager.createDirectory(at: bundle.bundleDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: bundle.auxDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: bundle.burstDirectory, withIntermediateDirectories: true)

        if let originalHEIC {
            if fileManager.fileExists(atPath: bundle.originalHEICURL.path) {
                throw PhotoVaultError.immutableOriginalAlreadyExists(assetID: assetID, filename: "original.heic")
            }
            try originalHEIC.write(to: bundle.originalHEICURL, options: .atomic)
        }

        if let originalDNG {
            if fileManager.fileExists(atPath: bundle.originalDNGURL.path) {
                throw PhotoVaultError.immutableOriginalAlreadyExists(assetID: assetID, filename: "original.dng")
            }
            try originalDNG.write(to: bundle.originalDNGURL, options: .atomic)
        }

        if let thumbnailJPEG {
            try thumbnailJPEG.write(to: bundle.thumbnailJPEGURL, options: .atomic)
        }

        let meta = VaultedPhotoMetadata(
            id: assetID,
            createdAt: Date(),
            hasOriginalHEIC: originalHEIC != nil || fileManager.fileExists(atPath: bundle.originalHEICURL.path),
            hasOriginalDNG: originalDNG != nil || fileManager.fileExists(atPath: bundle.originalDNGURL.path),
            hasProcessedBase: fileManager.fileExists(atPath: bundle.processedBaseHEICURL.path),
            auxSidecars: [],
            burstFrameCount: 0
        )
        try saveMetadata(meta, to: bundle)
        return meta
    }

    /// Writes an auxiliary depth or semantic matte sidecar under `aux/`.
    public func saveAuxSidecar(_ data: Data, kind: AuxSidecarKind, for assetID: String) throws -> VaultedPhotoMetadata {
        let bundle = layout(for: assetID)
        guard fileManager.fileExists(atPath: bundle.bundleDirectory.path) else {
            throw PhotoVaultError.bundleNotFound(assetID: assetID)
        }
        try fileManager.createDirectory(at: bundle.auxDirectory, withIntermediateDirectories: true)
        try data.write(to: bundle.auxURL(for: kind), options: .atomic)

        var meta = try loadMetadata(for: assetID)
        if !meta.auxSidecars.contains(kind) {
            meta.auxSidecars.append(kind)
        }
        try saveMetadata(meta, to: bundle)
        return meta
    }

    /// Reads an auxiliary sidecar from `aux/`.
    public func loadAuxSidecar(kind: AuxSidecarKind, for assetID: String) -> Data? {
        let url = layout(for: assetID).auxURL(for: kind)
        return try? Data(contentsOf: url)
    }

    /// Persists the non-destructive `ImageEditRecipe` into `edit_history.json`.
    public func saveEditRecipe(_ recipe: ImageEditRecipe, for assetID: String) throws {
        let bundle = layout(for: assetID)
        guard fileManager.fileExists(atPath: bundle.bundleDirectory.path) else {
            throw PhotoVaultError.bundleNotFound(assetID: assetID)
        }
        let data = try encoder.encode(recipe.clamped())
        try data.write(to: bundle.editHistoryJSONURL, options: .atomic)
    }

    /// Loads `edit_history.json` (falling back safely to `.identity` if not yet created).
    public func loadEditRecipe(for assetID: String) -> ImageEditRecipe {
        let url = layout(for: assetID).editHistoryJSONURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(ImageEditRecipe.self, from: data) else {
            return .identity
        }
        return decoded.clamped()
    }

    /// Marks a bundle as exported to PhotoKit and optionally deletes the local vault copy to save space.
    public func markExportedToPhotoLibrary(
        assetID: String,
        localIdentifier: String,
        autoDeleteLocalVault: Bool
    ) throws {
        let bundle = layout(for: assetID)
        guard fileManager.fileExists(atPath: bundle.bundleDirectory.path) else {
            throw PhotoVaultError.bundleNotFound(assetID: assetID)
        }
        if autoDeleteLocalVault {
            try fileManager.removeItem(at: bundle.bundleDirectory)
            return
        }
        var meta = try loadMetadata(for: assetID)
        meta.exportedToPhotoLibrary = true
        meta.photoLibraryLocalIdentifier = localIdentifier
        try saveMetadata(meta, to: bundle)
    }

    /// Exports a self-contained editable package copy of the bundle to `destinationDirectory`.
    public func exportEditablePackage(assetID: String, to destinationDirectory: URL) throws -> URL {
        let bundle = layout(for: assetID)
        guard fileManager.fileExists(atPath: bundle.bundleDirectory.path) else {
            throw PhotoVaultError.bundleNotFound(assetID: assetID)
        }
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let targetURL = destinationDirectory.appendingPathComponent("\(assetID).finalcampkg", isDirectory: true)
        if fileManager.fileExists(atPath: targetURL.path) {
            try fileManager.removeItem(at: targetURL)
        }
        try fileManager.copyItem(at: bundle.bundleDirectory, to: targetURL)
        return targetURL
    }

    public func loadMetadata(for assetID: String) throws -> VaultedPhotoMetadata {
        let bundle = layout(for: assetID)
        guard let data = try? Data(contentsOf: bundle.metadataJSONURL) else {
            throw PhotoVaultError.bundleNotFound(assetID: assetID)
        }
        return try decoder.decode(VaultedPhotoMetadata.self, from: data)
    }

    public func listAllBundles() -> [VaultedPhotoMetadata] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.compactMap { dir in
            let metaURL = dir.appendingPathComponent("metadata.json")
            guard let data = try? Data(contentsOf: metaURL) else { return nil }
            return try? decoder.decode(VaultedPhotoMetadata.self, from: data)
        }.sorted(by: { $0.createdAt > $1.createdAt })
    }

    private func saveMetadata(_ metadata: VaultedPhotoMetadata, to bundle: AssetBundleLayout) throws {
        let data = try encoder.encode(metadata)
        try data.write(to: bundle.metadataJSONURL, options: .atomic)
    }
}
