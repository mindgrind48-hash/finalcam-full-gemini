@preconcurrency import AVFoundation
import Foundation
import SharedCore

/// Plan for capturing an auto or manual EV-bracketed burst, including pinned reference selection.
public struct BracketCapturePlan: Sendable, Equatable, Codable {
    public let evOffsets: [Float]
    public let pinnedReferenceIndex: Int
    public let isManualEV: Bool

    public init(
        evOffsets: [Float] = [-2.0, 0.0, 1.0],
        pinnedReferenceIndex: Int? = nil,
        isManualEV: Bool = false
    ) {
        let sanitized = evOffsets.isEmpty ? [0.0] : evOffsets.map { $0.isFinite ? $0 : 0.0 }
        self.evOffsets = sanitized
        if let pinned = pinnedReferenceIndex {
            self.pinnedReferenceIndex = min(max(pinned, 0), sanitized.count - 1)
        } else {
            // Default to the frame closest to 0.0 EV as the reference frame.
            let closestIdx = sanitized.enumerated().min(by: { abs($0.element) < abs($1.element) })?.offset ?? 0
            self.pinnedReferenceIndex = closestIdx
        }
        self.isManualEV = isManualEV
    }

    public static let autoHDR3 = BracketCapturePlan(evOffsets: [-2.0, 0.0, 1.0], isManualEV: false)
    public static let wideHDR5 = BracketCapturePlan(evOffsets: [-2.5, -1.2, 0.0, 1.0, 2.0], isManualEV: false)
}

/// One frame captured inside a bracketed burst, tagged with its requested EV offset and reference flag.
public struct BracketFramePayload: Sendable {
    public let payload: CapturedPhotoPayload
    public let frameIndex: Int
    public let requestedEVOffset: Float
    public let isPinnedReference: Bool

    public init(
        payload: CapturedPhotoPayload,
        frameIndex: Int,
        requestedEVOffset: Float,
        isPinnedReference: Bool
    ) {
        self.payload = payload
        self.frameIndex = frameIndex
        self.requestedEVOffset = requestedEVOffset
        self.isPinnedReference = isPinnedReference
    }
}

/// Completed multi-chunk bracket burst result.
public struct BracketCaptureResult: Sendable {
    public let frames: [BracketFramePayload]
    public let pinnedReferenceIndex: Int
    public let chunkCount: Int

    public init(frames: [BracketFramePayload], pinnedReferenceIndex: Int, chunkCount: Int) {
        self.frames = frames
        self.pinnedReferenceIndex = pinnedReferenceIndex
        self.chunkCount = chunkCount
    }

    public var pinnedReferenceFrame: BracketFramePayload? {
        guard frames.indices.contains(pinnedReferenceIndex) else { return frames.first }
        return frames[pinnedReferenceIndex]
    }
}

/// Pure, deterministic planner that clamps EV offsets to hardware limits and splits large brackets
/// into hardware-safe chunks (`photoOutput.maxBracketedCapturePhotoCount`, typically 4 on iPhone).
public enum BracketChunkPlanner {
    public struct Chunk: Sendable, Equatable {
        public let startIndex: Int
        public let evOffsets: [Float]

        public init(startIndex: Int, evOffsets: [Float]) {
            self.startIndex = startIndex
            self.evOffsets = evOffsets
        }
    }

    public static func splitIntoChunks(
        evOffsets: [Float],
        maxPerChunk: Int,
        minEV: Float = -8.0,
        maxEV: Float = 8.0
    ) -> [Chunk] {
        let clampedChunkSize = max(1, maxPerChunk)
        let clampedOffsets = evOffsets.map { ExposureController.clampedEV($0, minEV: minEV, maxEV: maxEV) }
        guard !clampedOffsets.isEmpty else { return [] }

        var chunks: [Chunk] = []
        var idx = 0
        while idx < clampedOffsets.count {
            let end = min(idx + clampedChunkSize, clampedOffsets.count)
            chunks.append(Chunk(startIndex: idx, evOffsets: Array(clampedOffsets[idx..<end])))
            idx = end
        }
        return chunks
    }
}

/// Configuration for Process Zero (lowest-processing capture on any active lens).
public struct ProcessZeroCaptureConfig: Sendable, Equatable, Codable {
    public let isEnabled: Bool
    public let preferSpeedPrioritization: Bool
    public let disableDeferredDelivery: Bool

    public init(
        isEnabled: Bool = false,
        preferSpeedPrioritization: Bool = true,
        disableDeferredDelivery: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.preferSpeedPrioritization = preferSpeedPrioritization
        self.disableDeferredDelivery = disableDeferredDelivery
    }
}

/// Thread-safe multi-photo delegate collecting all frames from one `AVCapturePhotoBracketSettings` chunk.
final class PhotoBracketCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[BracketFramePayload], Error>?
    private var collectedFrames: [BracketFramePayload] = []
    private let isMirrored: Bool
    private let requestedFormat: PhotoFormatOption
    private let chunkStartIndex: Int
    private let evOffsets: [Float]
    private let pinnedReferenceIndex: Int
    private let onComplete: @Sendable (Int64) -> Void

    init(
        isMirrored: Bool,
        requestedFormat: PhotoFormatOption,
        chunkStartIndex: Int,
        evOffsets: [Float],
        pinnedReferenceIndex: Int,
        continuation: CheckedContinuation<[BracketFramePayload], Error>,
        onComplete: @escaping @Sendable (Int64) -> Void
    ) {
        self.isMirrored = isMirrored
        self.requestedFormat = requestedFormat
        self.chunkStartIndex = chunkStartIndex
        self.evOffsets = evOffsets
        self.pinnedReferenceIndex = pinnedReferenceIndex
        self.continuation = continuation
        self.onComplete = onComplete
        super.init()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            AppLogger.camera.warning("Bracket frame error: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let data = photo.fileDataRepresentation(), !data.isEmpty else { return }

        let verified = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: data,
            isRawPhotoFlag: photo.isRawPhoto,
            wasProRAWRequested: requestedFormat == .appleProRAW,
            fallback: requestedFormat
        )
        let payload = CapturedPhotoPayload(
            data: data,
            fileExtension: verified.fileExtension,
            isMirrored: isMirrored,
            verifiedFormat: verified,
            isRawPhoto: verified.isRawContainer
        )

        lock.lock()
        let localIdx = collectedFrames.count
        let globalIdx = chunkStartIndex + localIdx
        let ev = localIdx < evOffsets.count ? evOffsets[localIdx] : 0.0
        collectedFrames.append(
            BracketFramePayload(
                payload: payload,
                frameIndex: globalIdx,
                requestedEVOffset: ev,
                isPinnedReference: globalIdx == pinnedReferenceIndex
            )
        )
        lock.unlock()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        lock.lock()
        let activeContinuation = continuation
        continuation = nil
        let frames = collectedFrames
        lock.unlock()

        if let error, frames.isEmpty {
            activeContinuation?.resume(throwing: CameraError.captureFailed(reason: error.localizedDescription))
        } else if frames.isEmpty {
            activeContinuation?.resume(throwing: CameraError.captureFailed(reason: "Bracket capture produced no frames."))
        } else {
            activeContinuation?.resume(returning: frames)
        }
        onComplete(resolvedSettings.uniqueID)
    }
}
