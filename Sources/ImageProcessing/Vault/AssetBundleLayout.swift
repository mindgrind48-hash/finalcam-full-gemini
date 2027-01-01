import Foundation

/// Auxiliary segmentation/depth sidecar types stored under `aux/` in an immutable asset bundle.
public enum AuxSidecarKind: String, CaseIterable, Sendable, Equatable, Codable {
    case depthFloat32 = "depth_f32.bin"
    case portraitMatte = "portrait_matte.png"
    case skinMatte = "skin_matte.png"
    case hairMatte = "hair_matte.png"
    case teethMatte = "teeth_matte.png"
    case glassesMatte = "glasses_matte.png"
}

/// Deterministic immutable directory layout for a locally vaulted FinalCam capture.
public struct AssetBundleLayout: Sendable, Equatable {
    public let assetID: String
    public let bundleDirectory: URL

    public init(rootDirectory: URL, assetID: String) {
        self.assetID = assetID
        self.bundleDirectory = rootDirectory.appendingPathComponent(assetID, isDirectory: true)
    }

    public var originalHEICURL: URL { bundleDirectory.appendingPathComponent("original.heic") }
    public var originalDNGURL: URL { bundleDirectory.appendingPathComponent("original.dng") }
    public var processedBaseHEICURL: URL { bundleDirectory.appendingPathComponent("processed_base.heic") }
    public var renderedPreviewHEICURL: URL { bundleDirectory.appendingPathComponent("rendered_preview.heic") }
    public var thumbnailJPEGURL: URL { bundleDirectory.appendingPathComponent("thumbnail.jpg") }
    public var editHistoryJSONURL: URL { bundleDirectory.appendingPathComponent("edit_history.json") }
    public var metadataJSONURL: URL { bundleDirectory.appendingPathComponent("metadata.json") }
    public var auxDirectory: URL { bundleDirectory.appendingPathComponent("aux", isDirectory: true) }
    public var burstDirectory: URL { bundleDirectory.appendingPathComponent("burst", isDirectory: true) }

    public func auxURL(for kind: AuxSidecarKind) -> URL {
        auxDirectory.appendingPathComponent(kind.rawValue)
    }

    public func burstFrameURL(index: Int, fileExtension: String = "heic") -> URL {
        let clamped = max(0, index)
        return burstDirectory.appendingPathComponent(String(format: "frame_%03d.%@", clamped, fileExtension))
    }
}

/// Persisted metadata manifest for a vaulted local asset bundle.
public struct VaultedPhotoMetadata: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let createdAt: Date
    public var hasOriginalHEIC: Bool
    public var hasOriginalDNG: Bool
    public var hasProcessedBase: Bool
    public var auxSidecars: [AuxSidecarKind]
    public var burstFrameCount: Int
    public var exportedToPhotoLibrary: Bool
    public var photoLibraryLocalIdentifier: String?

    public init(
        id: String,
        createdAt: Date = Date(),
        hasOriginalHEIC: Bool = false,
        hasOriginalDNG: Bool = false,
        hasProcessedBase: Bool = false,
        auxSidecars: [AuxSidecarKind] = [],
        burstFrameCount: Int = 0,
        exportedToPhotoLibrary: Bool = false,
        photoLibraryLocalIdentifier: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.hasOriginalHEIC = hasOriginalHEIC
        self.hasOriginalDNG = hasOriginalDNG
        self.hasProcessedBase = hasProcessedBase
        self.auxSidecars = auxSidecars
        self.burstFrameCount = max(0, burstFrameCount)
        self.exportedToPhotoLibrary = exportedToPhotoLibrary
        self.photoLibraryLocalIdentifier = photoLibraryLocalIdentifier
    }
}
