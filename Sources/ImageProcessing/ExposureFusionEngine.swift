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
                // Underexposed bracket frame: blend ONLY into bright highlights via luminance mask,
                // keeping midtones and shadows anchored to the 0 EV base frame.
                if let highlightMask = Self.makeLuminanceZoneMask(from: baseFrame, forHighlights: true, extent: extent) {
                    let blend = CIFilter.blendWithMask()
                    blend.inputImage = aligned
                    blend.backgroundImage = fused
                    blend.maskImage = highlightMask
                    if let blended = blend.outputImage?.cropped(to: extent) {
                        fused = blended
                    }
                }
            } else {
                // Overexposed bracket frame: blend ONLY into deep shadows via inverted luminance mask,
                // keeping midtones and highlights untouched.
                if let shadowMask = Self.makeLuminanceZoneMask(from: baseFrame, forHighlights: false, extent: extent) {
                    let blend = CIFilter.blendWithMask()
                    blend.inputImage = aligned
                    blend.backgroundImage = fused
                    blend.maskImage = shadowMask
                    if let blended = blend.outputImage?.cropped(to: extent) {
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

    /// Builds a smooth, feather-blurred luminance mask isolating either bright highlights (`> 0.65`)
    /// or deep shadows (`< 0.35`) so midtones remain completely unshifted during HDR fusion.
    private static func makeLuminanceZoneMask(
        from baseFrame: CIImage,
        forHighlights: Bool,
        extent: CGRect
    ) -> CIImage? {
        let lumaMatrix = CIFilter.colorMatrix()
        lumaMatrix.inputImage = baseFrame
        let lumaVec = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0.0)
        lumaMatrix.rVector = lumaVec
        lumaMatrix.gVector = lumaVec
        lumaMatrix.bVector = lumaVec
        lumaMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        guard let lumaImage = lumaMatrix.outputImage else { return nil }

        let curve = CIFilter.toneCurve()
        curve.inputImage = lumaImage
        if forHighlights {
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            curve.point1 = CGPoint(x: 0.55, y: 0.0)
            curve.point2 = CGPoint(x: 0.72, y: 0.18)
            curve.point3 = CGPoint(x: 0.88, y: 0.72)
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
        } else {
            curve.point0 = CGPoint(x: 0.0, y: 0.82)
            curve.point1 = CGPoint(x: 0.15, y: 0.50)
            curve.point2 = CGPoint(x: 0.30, y: 0.12)
            curve.point3 = CGPoint(x: 0.45, y: 0.0)
            curve.point4 = CGPoint(x: 1.0, y: 0.0)
        }
        guard let shaped = curve.outputImage else { return nil }

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = shaped.clampedToExtent()
        blur.radius = 6.0
        return blur.outputImage?.cropped(to: extent)
    }
}
