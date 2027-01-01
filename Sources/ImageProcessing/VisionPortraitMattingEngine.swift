import CoreGraphics
import CoreVideo
@preconcurrency import CoreImage
@preconcurrency import CoreImage.CIFilterBuiltins
import Foundation
@preconcurrency import Vision

/// Generates a hair-edge-protected foreground person matte using Apple Vision's
/// `VNGeneratePersonSegmentationRequest` as a zero-dependency on-device fallback.
internal enum VisionPortraitMattingEngine {
    static func generatePersonMatte(
        for sourceImage: CIImage,
        hairEdgeProtection: Double
    ) -> CIImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(ciImage: sourceImage, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else {
                return nil
            }

            let rawMask = CIImage(cvPixelBuffer: observation.pixelBuffer)
            let targetExtent = sourceImage.extent
            guard rawMask.extent.width > 0, rawMask.extent.height > 0 else {
                return nil
            }

            let scaleX = targetExtent.width / rawMask.extent.width
            let scaleY = targetExtent.height / rawMask.extent.height
            let alignTransform = CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y)
                .scaledBy(x: scaleX, y: scaleY)
            var scaledMask = rawMask
                .transformed(by: alignTransform)
                .cropped(to: targetExtent)

            // Subtle hair-edge feathering prevents harsh binary cutout halos around fine hair strands.
            let featherRadius = Float(0.6 + Swift.min(Swift.max(hairEdgeProtection, 0.0), 1.0) * 1.4)
            let feather = CIFilter.gaussianBlur()
            feather.inputImage = scaledMask.clampedToExtent()
            feather.radius = featherRadius
            if let feathered = feather.outputImage?.cropped(to: targetExtent) {
                scaledMask = feathered
            }

            return scaledMask
        } catch {
            return nil
        }
    }
}
