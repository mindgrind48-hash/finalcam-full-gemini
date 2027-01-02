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

            guard Self.hasForegroundPerson(in: observation.pixelBuffer, minCoverageFraction: 0.015) else {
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

    /// Verifies that the segmentation matte actually contains foreground person pixels
    /// instead of an empty/all-black mask (which Vision still returns when no person is present).
    internal static func hasForegroundPerson(
        in pixelBuffer: CVPixelBuffer,
        minCoverageFraction: Double = 0.015
    ) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return false
        }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let strideStep = max(1, min(width, height) / 128)
        var sampledTotal = 0
        var foregroundHits = 0

        var y = 0
        while y < height {
            let row = ptr.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                sampledTotal += 1
                if row[x] >= 128 {
                    foregroundHits += 1
                }
                x += strideStep
            }
            y += strideStep
        }

        guard sampledTotal > 0 else { return false }
        return (Double(foregroundHits) / Double(sampledTotal)) >= minCoverageFraction
    }
}
