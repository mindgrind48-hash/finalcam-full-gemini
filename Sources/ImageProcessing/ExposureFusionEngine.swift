import CoreGraphics
@preconcurrency import CoreImage
@preconcurrency import CoreImage.CIFilterBuiltins
import Foundation
@preconcurrency import ImageIO
import Metal
import SharedCore

/// Actor performing Metal-backed Display P3 multi-frame HDR exposure fusion and
/// handheld Night temporal denoising with ghost rejection and real wall-clock telemetry.
public actor HDRNightFusionActor {
    private let ciContext: CIContext
    private let displayP3ColorSpace: CGColorSpace

    public init() {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.displayP3ColorSpace = p3

        let options: [CIContextOption: Any] = [
            .workingColorSpace: p3,
            .outputColorSpace: p3,
            .cacheIntermediates: false
        ]

        if let metalDevice = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: metalDevice, options: options)
        } else {
            self.ciContext = CIContext(options: options)
        }
    }

    /// Fuses a bracketed sequence of exposures (e.g. underexposed, base, overexposed)
    /// into a natural, halo-free HDR JPEG without mutating the original frames.
    public func fuseHDR(
        framesData: [Data],
        maxShiftPixels: Double = 48.0,
        compressionQuality: Double = 0.92
    ) -> MultiFrameFusionOutput? {
        let start = ContinuousClock.now
        let decoded = framesData.compactMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
        guard !decoded.isEmpty else { return nil }

        let baseIndex = decoded.count / 2
        let baseFrame = decoded[baseIndex]
        let extent = baseFrame.extent

        var alignedCount = 1
        var rejectedCount = 0
        var fused = baseFrame

        for (index, candidate) in decoded.enumerated() where index != baseIndex {
            let outcome = MultiFrameAlignmentEngine.align(
                candidate: candidate,
                to: baseFrame,
                maxAllowedShiftPixels: maxShiftPixels
            )

            guard let aligned = outcome.alignedImage else {
                if outcome.wasRejectedForMotion {
                    rejectedCount += 1
                }
                continue
            }

            alignedCount += 1

            if index < baseIndex {
                // Underexposed bracket frame: pull down clipped highlights naturally.
                let darken = CIFilter.darkenBlendMode()
                darken.inputImage = aligned
                darken.backgroundImage = fused
                if let highlightProtected = darken.outputImage?.cropped(to: extent) {
                    let dissolve = CIFilter.dissolveTransition()
                    dissolve.inputImage = fused
                    dissolve.targetImage = highlightProtected
                    dissolve.time = 0.35
                    if let blended = dissolve.outputImage?.cropped(to: extent) {
                        fused = blended
                    }
                }
            } else {
                // Overexposed bracket frame: gently lift deep shadows without washing out midtones.
                let screen = CIFilter.screenBlendMode()
                screen.inputImage = aligned
                screen.backgroundImage = fused
                if let shadowLifted = screen.outputImage?.cropped(to: extent) {
                    let dissolve = CIFilter.dissolveTransition()
                    dissolve.inputImage = fused
                    dissolve.targetImage = shadowLifted
                    dissolve.time = 0.25
                    if let blended = dissolve.outputImage?.cropped(to: extent) {
                        fused = blended
                    }
                }
            }
        }

        // Subtle global highlight/shadow polish to maintain natural DSLR micro-contrast.
        let polish = CIFilter.highlightShadowAdjust()
        polish.inputImage = fused
        polish.highlightAmount = 0.90
        polish.shadowAmount = 0.12
        if let out = polish.outputImage?.cropped(to: extent) {
            fused = out
        }

        let quality = Swift.min(Swift.max(compressionQuality, 0.5), 1.0)
        guard let jpegData = ciContext.jpegRepresentation(
            of: fused,
            colorSpace: displayP3ColorSpace,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        ) else {
            return nil
        }

        let elapsed = start.duration(to: ContinuousClock.now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        return MultiFrameFusionOutput(
            jpegData: jpegData,
            mode: .autoHDR,
            inputFrameCount: decoded.count,
            alignedFrameCount: alignedCount,
            ghostRejectedCount: rejectedCount,
            measuredProcessingMilliseconds: elapsedMs
        )
    }

    /// Temporally averages a handheld low-light burst to reduce random sensor noise
    /// while rejecting ghosted/shaken frames and preserving natural texture.
    public func fuseNightBurst(
        framesData: [Data],
        maxShiftPixels: Double = 36.0,
        compressionQuality: Double = 0.92
    ) -> MultiFrameFusionOutput? {
        let start = ContinuousClock.now
        let decoded = framesData.compactMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
        guard let baseFrame = decoded.first else { return nil }
        let extent = baseFrame.extent

        var accumulated = baseFrame
        var alignedCount = 1
        var rejectedCount = 0

        for candidate in decoded.dropFirst() {
            let outcome = MultiFrameAlignmentEngine.align(
                candidate: candidate,
                to: baseFrame,
                maxAllowedShiftPixels: maxShiftPixels
            )

            guard let aligned = outcome.alignedImage else {
                if outcome.wasRejectedForMotion {
                    rejectedCount += 1
                }
                continue
            }

            alignedCount += 1
            // Exact running mean weight: 1 / N produces arithmetic average across aligned frames.
            let weight = Float(1.0 / Double(alignedCount))
            let dissolve = CIFilter.dissolveTransition()
            dissolve.inputImage = accumulated
            dissolve.targetImage = aligned
            dissolve.time = weight
            if let averaged = dissolve.outputImage?.cropped(to: extent) {
                accumulated = averaged
            }
        }

        // Gentle post-merge luminance noise reduction + shadow protection.
        let nr = CIFilter.noiseReduction()
        nr.inputImage = accumulated
        nr.noiseLevel = 0.015
        nr.sharpness = 0.45
        if let cleaned = nr.outputImage?.cropped(to: extent) {
            accumulated = cleaned
        }

        let quality = Swift.min(Swift.max(compressionQuality, 0.5), 1.0)
        guard let jpegData = ciContext.jpegRepresentation(
            of: accumulated,
            colorSpace: displayP3ColorSpace,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        ) else {
            return nil
        }

        let elapsed = start.duration(to: ContinuousClock.now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        return MultiFrameFusionOutput(
            jpegData: jpegData,
            mode: .night,
            inputFrameCount: decoded.count,
            alignedFrameCount: alignedCount,
            ghostRejectedCount: rejectedCount,
            measuredProcessingMilliseconds: elapsedMs
        )
    }
}
