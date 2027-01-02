import AVFoundation
import Photos

/// One object per shutter press, so callbacks from different shots cannot mix.
final class PhotoProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private let report: (String) -> Void
    private let finished: () -> Void

    init(report: @escaping (String) -> Void, finished: @escaping () -> Void) {
        self.report = report
        self.finished = finished
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            report("Capture failed: \(error.localizedDescription)")
            return
        }
        // Written exactly as delivered: no re-encoding, no extra processing.
        guard let data = photo.fileDataRepresentation() else {
            report("Capture produced no data")
            return
        }
        let report = self.report
        PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        } completionHandler: { saved, error in
            report(saved ? "Saved to Photos" : "Save failed: \(error?.localizedDescription ?? "permission denied")")
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        finished()
    }
}
