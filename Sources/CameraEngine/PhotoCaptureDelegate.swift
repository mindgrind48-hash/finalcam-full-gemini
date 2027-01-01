import AVFoundation
import Foundation
import SharedCore

/// Thread-safe one-shot delegate bridging `AVCapturePhotoOutput` callbacks to async/await.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CapturedPhotoPayload, Error>?
    private let isMirrored: Bool
    private let preferredExtension: String
    private let onComplete: @Sendable (Int64) -> Void

    init(
        isMirrored: Bool,
        preferredExtension: String,
        continuation: CheckedContinuation<CapturedPhotoPayload, Error>,
        onComplete: @escaping @Sendable (Int64) -> Void
    ) {
        self.isMirrored = isMirrored
        self.preferredExtension = preferredExtension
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

        let payload = CapturedPhotoPayload(
            data: data,
            fileExtension: preferredExtension,
            isMirrored: isMirrored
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
