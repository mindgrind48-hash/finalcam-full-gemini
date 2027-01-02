@preconcurrency import CoreImage
@preconcurrency import CoreImage.CIFilterBuiltins
import CoreGraphics
import Foundation
@preconcurrency import ImageIO
import Metal
import SharedCore

/// Actor encapsulating a Metal-backed Core Image rendering pipeline for non-destructive
/// natural color, tone, sharpening, noise reduction, film grain, and texture-protected skin smoothing.
public actor ImageProcessingActor {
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

    /// Applies a non-destructive `ImageEditRecipe` filter graph to a `CIImage` without mutating the source.
    public func apply(
        recipe rawRecipe: ImageEditRecipe,
        to sourceImage: CIImage,
        customLUT: ParsedCubeLUT? = nil
    ) -> CIImage {
        let recipe = rawRecipe.clamped()
        if recipe.isIdentity && customLUT == nil {
            return sourceImage
        }

        let extent = sourceImage.extent
        let longestEdge = max(extent.width, extent.height)
        // Scale spatial filter radii proportionally to image size so 1400 px preview matches 12-48 MP export.
        let resolutionScale = Float(min(max(longestEdge / 2048.0, 0.25), 4.0))
        var image = sourceImage

        // 1. Exposure adjustment
        if abs(recipe.exposureEV) >= 0.001 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = image
            exposure.ev = Float(recipe.exposureEV)
            if let out = exposure.outputImage { image = out }
        }

        // 2. Highlights & Shadows recovery (supports both negative recovery and positive highlight lift)
        if abs(recipe.highlights) >= 0.001 || abs(recipe.shadows) >= 0.001 {
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = image
            // Core Image highlightAmount: 1.0 = neutral, lower values recover highlights.
            let mappedHighlight = max(0.0, min(1.0, 1.0 + min(0.0, recipe.highlights * 0.75)))
            hs.highlightAmount = Float(mappedHighlight)
            hs.shadowAmount = Float(recipe.shadows * 0.65)
            if let out = hs.outputImage { image = out }

            // Positive highlights (> 0) gently lift upper tonal curve without clipping midtones.
            if recipe.highlights > 0.001 {
                let lift = CGFloat(min(recipe.highlights, 1.0) * 0.14)
                let curve = CIFilter.toneCurve()
                curve.inputImage = image
                curve.point0 = CGPoint(x: 0.0, y: 0.0)
                curve.point1 = CGPoint(x: 0.25, y: 0.25)
                curve.point2 = CGPoint(x: 0.50, y: 0.50 + lift * 0.25)
                curve.point3 = CGPoint(x: 0.75, y: min(0.98, 0.75 + lift))
                curve.point4 = CGPoint(x: 1.0, y: 1.0)
                if let out = curve.outputImage { image = out }
            }
        }

        // 3. Natural White Balance (Temperature & Tint)
        if abs(recipe.warmthKelvinShift) >= 0.5 || abs(recipe.tintShift) >= 0.05 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = image
            temp.neutral = CIVector(x: 6500.0, y: 0.0)
            temp.targetNeutral = CIVector(
                x: CGFloat(6500.0 - recipe.warmthKelvinShift),
                y: CGFloat(-recipe.tintShift)
            )
            if let out = temp.outputImage { image = out }
        }

        // 4. Contrast & Skin-Safe Vibrance
        if abs(recipe.contrast - 1.0) >= 0.001 {
            let controls = CIFilter.colorControls()
            controls.inputImage = image
            controls.contrast = Float(recipe.contrast)
            if let out = controls.outputImage { image = out }
        }

        if abs(recipe.vibrance) >= 0.001 {
            let vib = CIFilter.vibrance()
            vib.inputImage = image
            vib.amount = Float(recipe.vibrance * 0.8)
            if let out = vib.outputImage { image = out }
        }

        // 5. Luminance Noise Reduction (before sharpening)
        if recipe.noiseReduction >= 0.001 {
            let nr = CIFilter.noiseReduction()
            nr.inputImage = image
            nr.noiseLevel = Float(recipe.noiseReduction * 0.04)
            nr.sharpness = 0.45
            if let out = nr.outputImage { image = out }
        }

        // 6. Texture-Protected Skin Smoothing (honors both legacy slider and Pro Lab skinProcessing parameters)
        let proSkin = recipe.skinProcessing
        let effectiveSkinStrength: Double = {
            if let proSkin, proSkin.isEffectivelyActive {
                return max(recipe.skinSmoothing, proSkin.overallStrength * (0.45 * proSkin.baseSmoothing + 0.55 * proSkin.blemishReduction))
            }
            return recipe.skinSmoothing
        }()
        let effectiveTextureProtection: Double = {
            if let proSkin, proSkin.isEffectivelyActive {
                return min(max(proSkin.poreRetention, 0.0), 1.0)
            }
            return recipe.textureProtection
        }()
        if effectiveSkinStrength >= 0.001 {
            let effectiveBlend = effectiveSkinStrength * (1.0 - effectiveTextureProtection * 0.72)
            if effectiveBlend > 0.005 {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = image.clampedToExtent()
                blur.radius = Float(1.5 + effectiveSkinStrength * 3.5) * resolutionScale
                if let softened = blur.outputImage?.cropped(to: extent) {
                    let dissolve = CIFilter.dissolveTransition()
                    dissolve.inputImage = image
                    dissolve.targetImage = softened
                    dissolve.time = Float(min(max(effectiveBlend, 0.0), 0.45))
                    if let blended = dissolve.outputImage?.cropped(to: extent) {
                        image = blended
                    }
                }
            }
        }

        // 6b. Photographic Style (all 9 presets + Tone & Color Palette Pad)
        if let style = recipe.photographicStyle, style.isEffectivelyActive {
            let intensity = min(max(style.paletteIntensity, 0.0), 1.0)
            var styled = image

            var contrastDelta = -style.tone * 0.12
            var satDelta = style.color * 0.25
            var warmthShift = style.color * 300.0
            switch style.preset {
            case .standard:
                break
            case .naturalWarm:
                warmthShift += 450.0
            case .crispCool:
                warmthShift -= 450.0
            case .richContrast:
                contrastDelta += 0.14
            case .luminousPortrait:
                warmthShift += 200.0
            case .softFilm:
                contrastDelta -= 0.10
            case .vibrantEditorial:
                satDelta += 0.18
            case .monochromeSilver:
                break
            case .monochromeNoir:
                contrastDelta += 0.24
            }

            let controls = CIFilter.colorControls()
            controls.inputImage = styled
            controls.brightness = Float(style.tone * 0.08)
            controls.contrast = Float(max(0.5, 1.0 + contrastDelta))
            if style.preset == .monochromeSilver || style.preset == .monochromeNoir {
                controls.saturation = 0.0
            } else {
                controls.saturation = Float(max(0.0, 1.0 + satDelta))
            }
            if let out = controls.outputImage { styled = out }

            if style.preset != .monochromeSilver && style.preset != .monochromeNoir && abs(warmthShift) >= 5.0 {
                let temp = CIFilter.temperatureAndTint()
                temp.inputImage = styled
                temp.neutral = CIVector(x: 6500.0, y: 0.0)
                temp.targetNeutral = CIVector(x: CGFloat(6500.0 - warmthShift), y: 0.0)
                if let out = temp.outputImage { styled = out }
            }

            if style.preset == .softFilm {
                let lift = CIFilter.colorMatrix()
                lift.inputImage = styled
                lift.rVector = CIVector(x: 0.96, y: 0, z: 0, w: 0)
                lift.gVector = CIVector(x: 0, y: 0.96, z: 0, w: 0)
                lift.bVector = CIVector(x: 0, y: 0, z: 0.96, w: 0)
                lift.biasVector = CIVector(x: 0.025, y: 0.025, z: 0.025, w: 0)
                if let out = lift.outputImage { styled = out }
            }

            if intensity >= 0.999 {
                image = styled.cropped(to: extent)
            } else {
                let dissolve = CIFilter.dissolveTransition()
                dissolve.inputImage = image
                dissolve.targetImage = styled
                dissolve.time = Float(intensity)
                if let blended = dissolve.outputImage?.cropped(to: extent) {
                    image = blended
                }
            }
        }

        // 6c. Depth Refocus / Simulated Aperture Bokeh (focus-point radial or matte-guided blur)
        if let refocus = recipe.depthRefocus, refocus.isEnabled {
            let fStop = max(1.4, min(refocus.simulatedApertureFStop, 16.0))
            let blurStrength = max(0.0, (16.0 - fStop) / 14.6)
            if blurStrength > 0.02 {
                let blurRadius = Float(4.0 + blurStrength * 26.0) * resolutionScale
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = image.clampedToExtent()
                blur.radius = blurRadius
                if let blurred = blur.outputImage?.cropped(to: extent) {
                    // Build a radial focus mask centered at the user's focus point
                    let cx = extent.minX + CGFloat(refocus.focusPointX) * extent.width
                    let cy = extent.minY + CGFloat(1.0 - refocus.focusPointY) * extent.height
                    let minDim = min(extent.width, extent.height)
                    let innerR = minDim * CGFloat(max(0.12, Double(refocus.focusTransitionWidth)))
                    let outerR = minDim * CGFloat(min(0.65, Double(refocus.focusTransitionWidth) + 0.35))
                    let grad = CIFilter.radialGradient()
                    grad.center = CGPoint(x: cx, y: cy)
                    grad.radius0 = Float(innerR)
                    grad.radius1 = Float(outerR)
                    grad.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
                    grad.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
                    if let focusMask = grad.outputImage?.cropped(to: extent) {
                        let blend = CIFilter.blendWithMask()
                        blend.inputImage = image
                        blend.backgroundImage = blurred
                        blend.maskImage = focusMask
                        if let out = blend.outputImage?.cropped(to: extent) {
                            image = out
                        }
                    }
                }
            }
        }

        // 7. Restrained Natural Sharpening (resolution-scaled radius to match preview and export)
        if recipe.sharpening >= 0.001 {
            let sharp = CIFilter.unsharpMask()
            sharp.inputImage = image
            sharp.radius = max(0.5, 1.2 * resolutionScale)
            sharp.intensity = Float(recipe.sharpening * 0.55)
            if let out = sharp.outputImage { image = out }
        }

        // 8. Film Look 3D LUT & Warm Highlight Halation (Phase 20 + custom .cube LUT)
        if let filmLook = recipe.filmLook, filmLook.isEffectivelyActive {
            image = FilmLookEngine.apply(to: image, parameters: filmLook, customLUT: customLUT)
        }

        // 9. Subtle Organic Film Grain
        if recipe.filmGrain >= 0.001 {
            image = applyOrganicFilmGrain(to: image, extent: extent, amount: recipe.filmGrain, resolutionScale: CGFloat(resolutionScale))
        }

        // 10. Geometry: Straighten, Perspective Correction & Crop (Phase 20)
        if let geometry = recipe.geometry, !geometry.isIdentity {
            image = GeometryTransformEngine.apply(to: image, parameters: geometry)
            return image
        }

        return image.cropped(to: extent)
    }

    /// Renders a processed `CGImage` off the main thread, optionally downscaling to `maxDimension` for fast preview.
    public func renderCGImage(
        from imageData: Data,
        recipe: ImageEditRecipe,
        maxDimension: CGFloat? = nil,
        customLUT: ParsedCubeLUT? = nil
    ) -> CGImage? {
        let decoded = LinearRAWDecoder.decode(data: imageData, useLinearRAW: recipe.useLinearRAWSource)
        guard var ciImage = decoded.image else {
            return nil
        }

        if let maxDimension, maxDimension > 0 {
            let longest = max(ciImage.extent.width, ciImage.extent.height)
            if longest > maxDimension {
                let scale = maxDimension / longest
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }

        let processed = apply(recipe: recipe, to: ciImage, customLUT: customLUT)
        return ciContext.createCGImage(processed, from: processed.extent)
    }

    /// Exports non-destructively processed JPEG bytes from original photo data without modifying the original,
    /// preserving EXIF/TIFF metadata (and optionally stripping GPS for privacy).
    public func renderJPEGData(
        from imageData: Data,
        recipe: ImageEditRecipe,
        compressionQuality: Double = 0.92,
        customLUT: ParsedCubeLUT? = nil,
        preserveMetadata: Bool = true,
        stripGPS: Bool = false
    ) -> Data? {
        let decoded = LinearRAWDecoder.decode(data: imageData, useLinearRAW: recipe.useLinearRAWSource)
        guard let ciImage = decoded.image else {
            return nil
        }
        let processed = apply(recipe: recipe, to: ciImage, customLUT: customLUT)
        let quality = min(max(compressionQuality, 0.5), 1.0)
        guard let rendered = ciContext.jpegRepresentation(
            of: processed,
            colorSpace: displayP3ColorSpace,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        ) else {
            return nil
        }

        guard preserveMetadata else {
            return rendered
        }

        let sourceMetadata = MetadataPreservationManager.extractMetadata(from: imageData)
        if sourceMetadata.isEmpty {
            return rendered
        }
        return MetadataPreservationManager.embedMetadata(
            into: rendered,
            sourceMetadata: sourceMetadata,
            stripGPS: stripGPS
        ) ?? rendered
    }

    private func applyOrganicFilmGrain(to image: CIImage, extent: CGRect, amount: Double, resolutionScale: CGFloat = 1.0) -> CIImage {
        let noise = CIFilter.randomGenerator()
        let grainScale = max(0.5, resolutionScale)
        guard let rawNoise = noise.outputImage?
            .transformed(by: CGAffineTransform(scaleX: grainScale, y: grainScale))
            .cropped(to: extent) else {
            return image
        }

        let mono = CIFilter.colorControls()
        mono.inputImage = rawNoise
        mono.saturation = 0.0
        mono.contrast = 1.15
        guard let monoNoise = mono.outputImage else {
            return image
        }

        let alpha = CGFloat(min(max(amount * 0.09, 0.0), 0.12))
        let alphaMatrix = CIFilter.colorMatrix()
        alphaMatrix.inputImage = monoNoise
        alphaMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: alpha)
        guard let translucentGrain = alphaMatrix.outputImage else {
            return image
        }

        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = translucentGrain
        blend.backgroundImage = image
        return blend.outputImage?.cropped(to: extent) ?? image
    }
}
