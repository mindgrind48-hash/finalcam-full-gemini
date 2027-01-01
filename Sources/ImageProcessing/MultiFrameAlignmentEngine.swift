import CoreGraphics
@preconcurrency import CoreImage
import Foundation
@preconcurrency import Vision

/// Result of aligning a candidate burst frame against a reference frame.
internal struct FrameAlignmentOutcome {
    let alignedImage: CIImage?
    let shiftDistancePixels: Double
    let wasRejectedForMotion: Bool
}

/// Aligns handheld burst frames to a reference frame using Apple Vision's
/// `VNTranslationalImageRegistrationRequest` and rejects frames exceeding motion thresholds.
internal enum MultiFrameAlignmentEngine {
    static func align(
        candidate: CIImage,
        to reference: CIImage,
        maxAllowedShiftPixels: Double
    ) -> FrameAlignmentOutcome {
        let request = VNTranslationalImageRegistrationRequest(targetedCIImage: reference)
        let handler = VNImageRequestHandler(ciImage: candidate, options: [:])

        do {
            try handler.perform([request])
            guard let observation = request.results?.first as? VNImageTranslationAlignmentObservation else {
                // Uniform or featureless synthetic frames may yield no observation; keep unshifted.
                return FrameAlignmentOutcome(
                    alignedImage: candidate.cropped(to: reference.extent),
                    shiftDistancePixels: 0.0,
                    wasRejectedForMotion: false
                )
            }

            let transform = observation.alignmentTransform
            let shift = hypot(Double(transform.tx), Double(transform.ty))

            if shift > maxAllowedShiftPixels {
                return FrameAlignmentOutcome(
                    alignedImage: nil,
                    shiftDistancePixels: shift,
                    wasRejectedForMotion: true
                )
            }

            let warped = candidate
                .transformed(by: transform)
                .cropped(to: reference.extent)

            return FrameAlignmentOutcome(
                alignedImage: warped,
                shiftDistancePixels: shift,
                wasRejectedForMotion: false
            )
        } catch {
            // If registration fails on an atypical frame, reject it safely rather than ghosting.
            return FrameAlignmentOutcome(
                alignedImage: nil,
                shiftDistancePixels: Double.greatestFiniteMagnitude,
                wasRejectedForMotion: true
            )
        }
    }
}
