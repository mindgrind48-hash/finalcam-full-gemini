@preconcurrency import AVFoundation
import Foundation
import SharedCore

/// Thread-safe Swift 6 delegate bridging `AVCaptureMovieFileOutput` recording completion
/// cleanly whether recording finishes before or after `waitForCompletion()` is awaited.
final class VideoRecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private let onComplete: @Sendable () -> Void

    init(onComplete: @escaping @Sendable () -> Void) {
        self.onComplete = onComplete
    }

    func waitForCompletion() async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if let existing = result {
                lock.unlock()
                cont.resume(with: existing)
            } else {
                continuation = cont
                lock.unlock()
            }
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        let finalResult: Result<URL, Error>
        if let error {
            let nsError = error as NSError
            let finishedSuccessfully = (nsError.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
            if finishedSuccessfully {
                finalResult = .success(outputFileURL)
            } else {
                finalResult = .failure(CameraError.captureFailed(reason: error.localizedDescription))
            }
        } else {
            finalResult = .success(outputFileURL)
        }

        lock.lock()
        result = finalResult
        let waiting = continuation
        continuation = nil
        lock.unlock()

        onComplete()
        waiting?.resume(with: finalResult)
    }
}
