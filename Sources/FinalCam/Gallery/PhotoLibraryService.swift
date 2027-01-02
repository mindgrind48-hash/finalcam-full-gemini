@preconcurrency import AVFoundation
@preconcurrency import Photos
import CameraEngine
import CoreGraphics
@preconcurrency import CoreLocation
import Foundation
import SharedCore
import UIKit

/// Sendable wrapper transferring an `AVPlayerItem` from `PhotoLibraryService` to `@MainActor` UI.
public struct SendablePlayerItemBox: @unchecked Sendable {
    public let playerItem: AVPlayerItem
    public init(_ playerItem: AVPlayerItem) {
        self.playerItem = playerItem
    }
}

/// Lightweight Sendable descriptor for a photo or video stored in the user's Photo Library.
public struct GalleryAssetItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let creationDate: Date
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isVideo: Bool

    public init(
        id: String,
        creationDate: Date,
        pixelWidth: Int,
        pixelHeight: Int,
        isVideo: Bool = false
    ) {
        self.id = id
        self.creationDate = creationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isVideo = isVideo
    }

    public var resolutionLabel: String {
        "\(pixelWidth) × \(pixelHeight)"
    }
}

/// Actor encapsulating PhotoKit reads and writes so the main thread never performs library I/O.
public actor PhotoLibraryService {
    private let albumTitle = "FinalCam"
    private var pendingFailedVideos: [RecordedVideoPayload] = []
    private let pendingQueueFileURL: URL

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.pendingQueueFileURL = appSupport.appendingPathComponent("FinalCamPendingVideos.json", isDirectory: false)
        self.pendingFailedVideos = Self.loadPendingQueue(from: self.pendingQueueFileURL)
    }

    /// Saves original captured photo bytes (HEIF, JPEG, Bayer RAW DNG, or Apple ProRAW DNG) untouched into PhotoKit.
    public func saveCapturedPhoto(_ payload: CapturedPhotoPayload, location: CLLocation? = nil) async throws -> String {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw CameraError.photoLibraryPermissionDenied
        }

        let album = try await ensureFinalCamAlbum()
        let idBox = LockedValueBox<String>("")

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            if let location {
                creationRequest.location = location
            }
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = "FinalCam_\(Int(payload.capturedAt.timeIntervalSince1970)).\(payload.fileExtension)"
            creationRequest.addResource(with: .photo, data: payload.data, options: options)

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                idBox.set(placeholder.localIdentifier)
                if let album,
                   let albumChangeRequest = PHAssetCollectionChangeRequest(for: album) {
                    albumChangeRequest.addAssets([placeholder] as NSFastEnumeration)
                }
            }
        }

        let createdLocalID = idBox.get()
        AppLogger.gallery.info("Saved \(payload.verifiedFormat.displayLabel, privacy: .public) asset \(createdLocalID, privacy: .public)")
        return createdLocalID
    }

    /// Saves a non-destructively edited JPEG copy as a new asset in the FinalCam album
    /// so the original captured photo remains completely untouched.
    public func saveEditedCopy(jpegData: Data, sourceIdentifier: String) async throws -> String {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw CameraError.photoLibraryPermissionDenied
        }

        let album = try await ensureFinalCamAlbum()
        let idBox = LockedValueBox<String>("")
        let timestamp = Int(Date().timeIntervalSince1970)

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = "FinalCam_Edited_\(timestamp).jpg"
            creationRequest.addResource(with: .photo, data: jpegData, options: options)

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                idBox.set(placeholder.localIdentifier)
                if let album,
                   let albumChangeRequest = PHAssetCollectionChangeRequest(for: album) {
                    albumChangeRequest.addAssets([placeholder] as NSFastEnumeration)
                }
            }
        }

        let createdLocalID = idBox.get()
        AppLogger.gallery.info("Saved edited copy \(createdLocalID, privacy: .public) from source \(sourceIdentifier, privacy: .public)")
        return createdLocalID
    }

    /// Saves a recorded video clip into PhotoKit, links it to the FinalCam album, and removes the temp file on success.
    /// If saving fails, preserves the clip in `pendingFailedVideos` so the user can retry or explicitly discard it.
    public func saveRecordedVideo(_ payload: RecordedVideoPayload) async throws -> String {
        do {
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else {
                throw CameraError.photoLibraryPermissionDenied
            }

            let album = try await ensureFinalCamAlbum()
            let idBox = LockedValueBox<String>("")
            let fileURL = payload.fileURL

            try await PHPhotoLibrary.shared().performChanges {
                let creationRequest = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = "FinalCam_\(Int(payload.recordedAt.timeIntervalSince1970)).mov"
                options.shouldMoveFile = false
                creationRequest.addResource(with: .video, fileURL: fileURL, options: options)

                if let placeholder = creationRequest.placeholderForCreatedAsset {
                    idBox.set(placeholder.localIdentifier)
                    if let album,
                       let albumChangeRequest = PHAssetCollectionChangeRequest(for: album) {
                        albumChangeRequest.addAssets([placeholder] as NSFastEnumeration)
                    }
                }
            }

            try? FileManager.default.removeItem(at: payload.fileURL)
            pendingFailedVideos.removeAll { $0.fileURL == payload.fileURL }
            persistPendingQueue()
            let createdLocalID = idBox.get()
            AppLogger.gallery.info("Saved video asset \(createdLocalID, privacy: .public)")
            return createdLocalID
        } catch {
            if FileManager.default.fileExists(atPath: payload.fileURL.path),
               !pendingFailedVideos.contains(where: { $0.fileURL == payload.fileURL }) {
                pendingFailedVideos.append(payload)
                persistPendingQueue()
            }
            throw error
        }
    }

    public func pendingFailedVideoCount() -> Int {
        let before = pendingFailedVideos.count
        pendingFailedVideos.removeAll { !FileManager.default.fileExists(atPath: $0.fileURL.path) }
        if pendingFailedVideos.count != before {
            persistPendingQueue()
        }
        return pendingFailedVideos.count
    }

    @discardableResult
    public func retryPendingVideoSaves() async -> (saved: Int, remaining: Int) {
        let queue = pendingFailedVideos
        var saved = 0
        for item in queue {
            if (try? await saveRecordedVideo(item)) != nil {
                saved += 1
            }
        }
        persistPendingQueue()
        return (saved, pendingFailedVideos.count)
    }

    public func discardPendingVideoSaves() {
        for item in pendingFailedVideos {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        pendingFailedVideos.removeAll()
        persistPendingQueue()
    }

    private func persistPendingQueue() {
        let records = pendingFailedVideos.map { item in
            PersistedPendingVideo(
                filePath: item.fileURL.path,
                durationSeconds: item.durationSeconds,
                recordedAt: item.recordedAt,
                resolutionRaw: item.resolution.rawValue,
                frameRateRaw: item.frameRate.rawValue,
                codecRaw: item.codec.rawValue
            )
        }
        let dir = pendingQueueFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: pendingQueueFileURL, options: [.atomic])
        }
    }

    private static func loadPendingQueue(from url: URL) -> [RecordedVideoPayload] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([PersistedPendingVideo].self, from: data) else {
            return []
        }
        return records.compactMap { rec in
            guard FileManager.default.fileExists(atPath: rec.filePath) else { return nil }
            return RecordedVideoPayload(
                fileURL: URL(fileURLWithPath: rec.filePath),
                durationSeconds: rec.durationSeconds,
                recordedAt: rec.recordedAt,
                resolution: VideoResolutionPreset(rawValue: rec.resolutionRaw) ?? .hd1080p,
                frameRate: VideoFrameRate(rawValue: rec.frameRateRaw) ?? .fps30,
                codec: VideoCodecOption(rawValue: rec.codecRaw) ?? .hevc
            )
        }
    }

    /// Fetches the most recent photos and videos from the FinalCam album (falling back to recent library media).
    public func fetchRecentAssets(limit: Int = 60) -> [GalleryAssetItem] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return [] }

        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        fetchOptions.fetchLimit = limit
        fetchOptions.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )

        guard let album = findFinalCamAlbum() else {
            return []
        }
        let result = PHAsset.fetchAssets(in: album, options: fetchOptions)

        var items: [GalleryAssetItem] = []
        items.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            items.append(
                GalleryAssetItem(
                    id: asset.localIdentifier,
                    creationDate: asset.creationDate ?? .distantPast,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    isVideo: asset.mediaType == .video
                )
            )
        }
        return items
    }

    /// Loads a UIImage thumbnail or display-sized image for a given `PHAsset.localIdentifier`.
    public func loadImage(for localIdentifier: String, targetSize: CGSize) async -> UIImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = assets.firstObject else { return nil }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        return await withCheckedContinuation { continuation in
            let guardBox = OnceContinuationBox<UIImage?>(continuation: continuation)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let hasError = info?[PHImageErrorKey] != nil
                if isDegraded && !isCancelled && !hasError {
                    return
                }
                guardBox.resume(returning: isCancelled ? nil : image)
            }
        }
    }

    /// Loads an `AVPlayerItem` wrapped in a Sendable box for in-gallery video playback.
    public func loadVideoPlayerItem(for localIdentifier: String) async -> SendablePlayerItemBox? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = assets.firstObject, asset.mediaType == .video else { return nil }

        let options = PHVideoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        return await withCheckedContinuation { continuation in
            let guardBox = OnceContinuationBox<SendablePlayerItemBox?>(continuation: continuation)
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                guardBox.resume(returning: item.map(SendablePlayerItemBox.init))
            }
        }
    }

    /// Loads the original full-resolution photo bytes for non-destructive editing without mutating the asset.
    public func loadOriginalPhotoData(for localIdentifier: String) async -> Data? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = assets.firstObject, asset.mediaType == .image else { return nil }

        let options = PHImageRequestOptions()
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        return await withCheckedContinuation { continuation in
            let guardBox = OnceContinuationBox<Data?>(continuation: continuation)
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                guardBox.resume(returning: data)
            }
        }
    }

    private func findFinalCamAlbum() -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", albumTitle)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
    }

    private func ensureFinalCamAlbum() async throws -> PHAssetCollection? {
        if let existing = findFinalCamAlbum() {
            return existing
        }

        let title = albumTitle
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
        }
        return findFinalCamAlbum()
    }
}

/// Thread-safe value container for capturing values across PhotoKit `@Sendable` change blocks.
private final class LockedValueBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initialValue: T) {
        self.value = initialValue
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Ensures PhotoKit image request callbacks resume a `CheckedContinuation` at most once
/// while satisfying Swift 6 region-isolation (`sending`) rules.
private final class OnceContinuationBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let active = continuation
        continuation = nil
        lock.unlock()
        active?.resume(returning: value)
    }
}


private struct PersistedPendingVideo: Codable, Sendable {
    let filePath: String
    let durationSeconds: TimeInterval
    let recordedAt: Date
    let resolutionRaw: String
    let frameRateRaw: Int
    let codecRaw: String
}
