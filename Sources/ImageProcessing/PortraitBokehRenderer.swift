import CoreGraphics
@preconcurrency import CoreImage
@preconcurrency import CoreImage.CIFilterBuiltins
import Foundation
@preconcurrency import ImageIO
import Metal
import SharedCore

/// Actor rendering physically inspired disc bokeh with hair-edge protection and specular
/// highlight preservation off the main thread in Display P3 working color space.
public actor PortraitBokehActor {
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

    /// Renders simulated depth-of-field bokeh on `imageData` without mutating the original bytes.
    /// If no foreground subject is detected, returns the original image cleanly encoded with
    /// `didDetectForegroundSubject = false`.
    public func renderPortrait(
        from imageData: Data,
        config: PortraitRenderConfig,
        compressionQuality: Double = 0.92
    ) -> PortraitRenderOutput? {
        let start = ContinuousClock.now
        guard let sourceImage = CIImage(data: imageData, options: [.applyOrientationProperty: true]) else {
            return nil
        }
        let extent = sourceImage.extent

        let matte = VisionPortraitMattingEngine.generatePersonMatte(
            for: sourceImage,
            hairEdgeProtection: config.hairEdgeProtection
        )

        let outputImage: CIImage
        let didDetectSubject: Bool

        if let foregroundMask = matte {
            didDetectSubject = true
            var background = sourceImage

            // Physically inspired disc bokeh on background layer.
            let disc = CIFilter.discBlur()
            disc.inputImage = background.clampedToExtent()
            disc.radius = Float(config.blurRadiusPixels)
            if let blurred = disc.outputImage?.cropped(to: extent) {
                background = blurred
            }

            // Preserve specular bokeh highlights gently without synthetic neon clipping.
            if config.specularHighlightBoost >= 0.01 {
                let bloom = CIFilter.bloom()
                bloom.inputImage = background.clampedToExtent()
                bloom.radius = Float(Swift.min(config.blurRadiusPixels * 0.65, 18.0))
                bloom.intensity = Float(config.specularHighlightBoost * 0.25)
                if let bloomed = bloom.outputImage?.cropped(to: extent) {
                    background = bloomed
                }
            }

            let composite = CIFilter.blendWithMask()
            composite.inputImage = sourceImage
            composite.backgroundImage = background
            composite.maskImage = foregroundMask
            outputImage = composite.outputImage?.cropped(to: extent) ?? sourceImage
        } else {
            didDetectSubject = false
            outputImage = sourceImage
        }

        let quality = Swift.min(Swift.max(compressionQuality, 0.5), 1.0)
        guard let jpegData = ciContext.jpegRepresentation(
            of: outputImage,
            colorSpace: displayP3ColorSpace,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        ) else {
            return nil
        }

        let elapsed = start.duration(to: ContinuousClock.now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        return PortraitRenderOutput(
            jpegData: jpegData,
            depthSource: .appleVisionFallback,
            simulatedApertureFNumber: config.simulatedApertureFNumber,
            didDetectForegroundSubject: didDetectSubject,
            measuredProcessingMilliseconds: elapsedMs
        )
    }
}
