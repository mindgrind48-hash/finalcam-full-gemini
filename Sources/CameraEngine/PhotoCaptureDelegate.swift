@preconcurrency import AVFoundation
import Foundation
import SharedCore

/// Thread-safe one-shot delegate bridging `AVCapturePhotoOutput` callbacks to async/await
/// with byte-level container format verification.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CapturedPhotoPayload, Error>?
    private let isMirrored: Bool
    private let requestedFormat: PhotoFormatOption
    private let onComplete: @Sendable (Int64) -> Void

    init(
        isMirrored: Bool,
        requestedFormat: PhotoFormatOption,
        continuation: CheckedContinuation<CapturedPhotoPayload, Error>,
        onComplete: @escaping @Sendable (Int64) -> Void
    ) {
        self.isMirrored = isMirrored
        self.requestedFormat = requestedFormat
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
            resume(with: .failure(CameraError.captureFailed(reason: error.localizedDescription)))
            return
        }

        guard let data = photo.fileDataRepresentation(), !data.isEmpty else {
            resume(with: .failure(CameraError.captureFailed(reason: "Empty photo data returned by AVFoundation.")))
            return
        }

        let verified = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: data,
            isRawPhotoFlag: photo.isRawPhoto,
            wasProRAWRequested: requestedFormat == .appleProRAW,
            fallback: requestedFormat
        )

        let extractedDepth = DepthCaptureExtractor().extract(from: photo)
        let payload = CapturedPhotoPayload(
            data: data,
            fileExtension: verified.fileExtension,
            isMirrored: isMirrored,
            verifiedFormat: verified,
            isRawPhoto: verified.isRawContainer,
            depthPayload: extractedDepth.isEmpty ? nil : extractedDepth
        )
        resume(with: .success(payload))
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        if let error {
            resume(with: .failure(CameraError.captureFailed(reason: error.localizedDescription)))
        } else {
            resume(with: .failure(CameraError.captureFailed(reason: "Capture ended without image payload.")))
        }
        onComplete(resolvedSettings.uniqueID)
    }

    private func resume(with result: Result<CapturedPhotoPayload, Error>) {
        lock.lock()
        let activeContinuation = continuation
        continuation = nil
        lock.unlock()

        activeContinuation?.resume(with: result)
    }
}
