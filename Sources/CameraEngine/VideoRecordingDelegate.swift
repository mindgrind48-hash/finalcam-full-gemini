@preconcurrency import AVFoundation
import Foundation
import SharedCore

/// Thread-safe Swift 6 delegate bridging `AVCaptureMovieFileOutput` recording start and completion
/// cleanly, including autonomous stops (e.g. full disk or session interruption) before `stopVideoRecording()`.
final class VideoRecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var intentionalStopRequested: Bool = false
    private let onStart: @Sendable () -> Void
    private let onComplete: @Sendable (Result<URL, Error>, Bool) -> Void

    init(
        onStart: @escaping @Sendable () -> Void = {},
        onComplete: @escaping @Sendable (Result<URL, Error>, Bool) -> Void
    ) {
        self.onStart = onStart
        self.onComplete = onComplete
    }

    /// Marks that `stopVideoRecording()` was explicitly invoked before calling `movieFileOutput.stopRecording()`,
    /// preventing a race where `didFinishRecordingTo` fires before `waitForCompletion()` registers its continuation.
    func markIntentionalStop() {
        lock.lock()
        intentionalStopRequested = true
        lock.unlock()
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
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        onStart()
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
                finalResult = .failure(CameraError.videoRecordingFailed(reason: error.localizedDescription))
            }
        } else {
            finalResult = .success(outputFileURL)
        }

        lock.lock()
        result = finalResult
        let waiting = continuation
        continuation = nil
        let wasIntentional = intentionalStopRequested
        lock.unlock()

        let wasAutonomousStop = !wasIntentional && (waiting == nil)
        onComplete(finalResult, wasAutonomousStop)
        waiting?.resume(with: finalResult)
    }
}
