import Foundation

/// Non-destructive, serializable photo adjustment recipe designed for natural,
/// DSLR-like image rendering without altering original captured files.
public struct ImageEditRecipe: Sendable, Equatable, Codable, Hashable {
    public var exposureEV: Double           // -2.0 ... 2.0
    public var highlights: Double           // -1.0 ... 1.0 (negative recovers bright highlights)
    public var shadows: Double              // -1.0 ... 1.0 (positive lifts shadow detail)
    public var contrast: Double             // 0.75 ... 1.35 (1.0 = neutral)
    public var vibrance: Double             // -1.0 ... 1.0 (0.0 = neutral)
    public var warmthKelvinShift: Double    // -1500.0 ... 1500.0 (0.0 = neutral)
    public var tintShift: Double            // -50.0 ... 50.0 (0.0 = neutral)
    public var sharpening: Double           // 0.0 ... 1.0
    public var noiseReduction: Double       // 0.0 ... 1.0
    public var filmGrain: Double            // 0.0 ... 1.0
    public var skinSmoothing: Double        // 0.0 ... 1.0
    public var textureProtection: Double    // 0.0 ... 1.0 (higher preserves pores and fine hair detail)
    public var depthRefocus: DepthRefocusEditParameters?
    public var skinProcessing: SkinSmoothingEditParameters?
    public var photographicStyle: PhotographicStyleParameters?
    public var filmLook: FilmLookParameters?
    public var geometry: GeometryEditParameters?
    public var useLinearRAWSource: Bool

    public static let identity = ImageEditRecipe()

    public init(
        exposureEV: Double = 0.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        contrast: Double = 1.0,
        vibrance: Double = 0.0,
        warmthKelvinShift: Double = 0.0,
        tintShift: Double = 0.0,
        sharpening: Double = 0.0,
        noiseReduction: Double = 0.0,
        filmGrain: Double = 0.0,
        skinSmoothing: Double = 0.0,
        textureProtection: Double = 0.75,
        depthRefocus: DepthRefocusEditParameters? = nil,
        skinProcessing: SkinSmoothingEditParameters? = nil,
        photographicStyle: PhotographicStyleParameters? = nil,
        filmLook: FilmLookParameters? = nil,
        geometry: GeometryEditParameters? = nil,
        useLinearRAWSource: Bool = false
    ) {
        self.exposureEV = Self.clamp(exposureEV, -2.0, 2.0, fallback: 0.0)
        self.highlights = Self.clamp(highlights, -1.0, 1.0, fallback: 0.0)
        self.shadows = Self.clamp(shadows, -1.0, 1.0, fallback: 0.0)
        self.contrast = Self.clamp(contrast, 0.75, 1.35, fallback: 1.0)
        self.vibrance = Self.clamp(vibrance, -1.0, 1.0, fallback: 0.0)
        self.warmthKelvinShift = Self.clamp(warmthKelvinShift, -1500.0, 1500.0, fallback: 0.0)
        self.tintShift = Self.clamp(tintShift, -50.0, 50.0, fallback: 0.0)
        self.sharpening = Self.clamp(sharpening, 0.0, 1.0, fallback: 0.0)
        self.noiseReduction = Self.clamp(noiseReduction, 0.0, 1.0, fallback: 0.0)
        self.filmGrain = Self.clamp(filmGrain, 0.0, 1.0, fallback: 0.0)
        self.skinSmoothing = Self.clamp(skinSmoothing, 0.0, 1.0, fallback: 0.0)
        self.textureProtection = Self.clamp(textureProtection, 0.0, 1.0, fallback: 0.75)
        self.depthRefocus = depthRefocus
        self.skinProcessing = skinProcessing
        self.photographicStyle = photographicStyle
        self.filmLook = filmLook
        self.geometry = geometry
        self.useLinearRAWSource = useLinearRAWSource
    }

    /// Returns `true` when all active adjustment parameters are at neutral identity values.
    public var isIdentity: Bool {
        abs(exposureEV) < 0.001
        && abs(highlights) < 0.001
        && abs(shadows) < 0.001
        && abs(contrast - 1.0) < 0.001
        && abs(vibrance) < 0.001
        && abs(warmthKelvinShift) < 0.5
        && abs(tintShift) < 0.05
        && sharpening < 0.001
        && noiseReduction < 0.001
        && filmGrain < 0.001
        && skinSmoothing < 0.001
        && (depthRefocus == nil || depthRefocus?.isEnabled == false)
        && (skinProcessing == nil || skinProcessing?.isEffectivelyActive == false)
        && (photographicStyle == nil || photographicStyle?.isEffectivelyActive == false)
        && (filmLook == nil || filmLook?.isEffectivelyActive == false)
        && (geometry == nil || geometry?.isIdentity == true)
        && !useLinearRAWSource
    }

    /// Returns a copy with every field strictly clamped to its safe operating range.
    public func clamped() -> ImageEditRecipe {
        ImageEditRecipe(
            exposureEV: exposureEV,
            highlights: highlights,
            shadows: shadows,
            contrast: contrast,
            vibrance: vibrance,
            warmthKelvinShift: warmthKelvinShift,
            tintShift: tintShift,
            sharpening: sharpening,
            noiseReduction: noiseReduction,
            filmGrain: filmGrain,
            skinSmoothing: skinSmoothing,
            textureProtection: textureProtection,
            depthRefocus: depthRefocus,
            skinProcessing: skinProcessing,
            photographicStyle: photographicStyle,
            filmLook: filmLook,
            geometry: geometry,
            useLinearRAWSource: useLinearRAWSource
        )
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, low), high)
    }
}
