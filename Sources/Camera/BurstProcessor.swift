import AVFoundation

/// Collects every frame of one multi-frame shot, across as many bracket requests as needed.
final class BurstProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private var pending: [[Float]]
    private var frames: [Data] = []
    private var exposures: [Float] = []
    private let request: ([Float], BurstProcessor) -> Void
    private let completed: ([Data], [Float]) -> Void

    init(chunks: [[Float]],
         request: @escaping ([Float], BurstProcessor) -> Void,
         completed: @escaping ([Data], [Float]) -> Void) {
        pending = chunks
        self.request = request
        self.completed = completed
    }

    func next() {
        guard !pending.isEmpty else {
            completed(frames, exposures)
            return
        }
        request(pending.removeFirst(), self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        let bias = (photo.bracketSettings as? AVCaptureAutoExposureBracketedStillImageSettings)?.exposureTargetBias
        frames.append(data)
        exposures.append(bias ?? 0)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if error != nil { pending.removeAll() }
        next()
    }
}
