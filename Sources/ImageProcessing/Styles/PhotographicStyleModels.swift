import Foundation

/// Clean-room photographic style presets modeled on classical tonal curves and chromatic grading.
public enum PhotographicStylePreset: String, CaseIterable, Identifiable, Sendable, Equatable, Codable, Hashable {
    case standard = "standard"
    case naturalWarm = "natural_warm"
    case crispCool = "crisp_cool"
    case richContrast = "rich_contrast"
    case luminousPortrait = "luminous_portrait"
    case softFilm = "soft_film"
    case vibrantEditorial = "vibrant_editorial"
    case monochromeSilver = "monochrome_silver"
    case monochromeNoir = "monochrome_noir"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .naturalWarm: return "Amber"
        case .crispCool: return "Cool"
        case .richContrast: return "Rich"
        case .luminousPortrait: return "Luminous"
        case .softFilm: return "Soft Film"
        case .vibrantEditorial: return "Vibrant"
        case .monochromeSilver: return "Silver B&W"
        case .monochromeNoir: return "Noir B&W"
        }
    }

    public var isMonochrome: Bool {
        self == .monochromeSilver || self == .monochromeNoir
    }

    /// Integer preset index matching `PhotographicStyleKernels.metal`.
    public var shaderPresetIndex: UInt32 {
        switch self {
        case .standard: return 0
        case .naturalWarm: return 1
        case .crispCool: return 2
        case .richContrast: return 3
        case .luminousPortrait: return 4
        case .softFilm: return 5
        case .vibrantEditorial: return 6
        case .monochromeSilver: return 7
        case .monochromeNoir: return 8
        }
    }

    /// Default 3-axis (Tone, Color, Palette Intensity) starting point for this preset.
    public var defaultParameters: PhotographicStyleParameters {
        switch self {
        case .standard:
            return PhotographicStyleParameters(preset: .standard, tone: 0.0, color: 0.0, paletteIntensity: 0.0)
        case .naturalWarm:
            return PhotographicStyleParameters(preset: .naturalWarm, tone: 0.05, color: 0.25, paletteIntensity: 0.85)
        case .crispCool:
            return PhotographicStyleParameters(preset: .crispCool, tone: 0.0, color: -0.22, paletteIntensity: 0.85)
        case .richContrast:
            return PhotographicStyleParameters(preset: .richContrast, tone: -0.28, color: 0.18, paletteIntensity: 0.90)
        case .luminousPortrait:
            return PhotographicStyleParameters(preset: .luminousPortrait, tone: 0.22, color: 0.08, paletteIntensity: 0.85)
        case .softFilm:
            return PhotographicStyleParameters(preset: .softFilm, tone: 0.12, color: -0.10, paletteIntensity: 0.80)
        case .vibrantEditorial:
            return PhotographicStyleParameters(preset: .vibrantEditorial, tone: -0.08, color: 0.45, paletteIntensity: 0.90)
        case .monochromeSilver:
            return PhotographicStyleParameters(preset: .monochromeSilver, tone: 0.05, color: 0.0, paletteIntensity: 1.0)
        case .monochromeNoir:
            return PhotographicStyleParameters(preset: .monochromeNoir, tone: -0.35, color: 0.0, paletteIntensity: 1.0)
        }
    }
}

/// Non-destructive 3-axis photographic style parameters (Tone, Color, Palette Intensity)
/// with optional skin-undertone hue protection.
public struct PhotographicStyleParameters: Sendable, Equatable, Codable, Hashable {
    public var preset: PhotographicStylePreset
    /// Shadow/midtone tonal lift & contrast axis (`-1.0` deep/contrasty ... `+1.0` bright/luminous).
    public var tone: Double
    /// Chromatic richness & warmth axis (`-1.0` muted/cool ... `+1.0` rich/warm).
    public var color: Double
    /// Overall style blend weight (`0.0` = neutral identity, `1.0` = full preset & pad effect).
    public var paletteIntensity: Double
    /// Attenuates chromatic shift on natural human skin hues to avoid unnatural casts.
    public var protectSkinUndertones: Bool

    public init(
        preset: PhotographicStylePreset = .standard,
        tone: Double = 0.0,
        color: Double = 0.0,
        paletteIntensity: Double = 0.0,
        protectSkinUndertones: Bool = true
    ) {
        self.preset = preset
        self.tone = Self.clamp(tone, -1.0, 1.0, fallback: 0.0)
        self.color = Self.clamp(color, -1.0, 1.0, fallback: 0.0)
        self.paletteIntensity = Self.clamp(paletteIntensity, 0.0, 1.0, fallback: 0.0)
        self.protectSkinUndertones = protectSkinUndertones
    }

    public var isEffectivelyActive: Bool {
        paletteIntensity > 0.001 && (
            preset != .standard || abs(tone) > 0.001 || abs(color) > 0.001
        )
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, lo), hi)
    }
}

/// Result returned by `PhotographicStyleEngine` with honest GPU/CPU execution telemetry.
public struct PhotographicStyleRenderResult: Sendable, Equatable {
    public let rgbaFloat: [Float]
    public let width: Int
    public let height: Int
    public let parameters: PhotographicStyleParameters
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: PhotographicStyleParameters,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.rgbaFloat = rgbaFloat
        self.width = width
        self.height = height
        self.parameters = parameters
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}
