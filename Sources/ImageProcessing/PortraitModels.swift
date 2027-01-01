import Foundation

/// Source of depth or foreground segmentation used for Portrait background blur.
public enum PortraitDepthSource: String, Sendable, Equatable, Codable {
    case hardwareDepth
    case appleVisionFallback
    case optionalAIModel

    public var displayName: String {
        switch self {
        case .hardwareDepth: return "Hardware Depth"
        case .appleVisionFallback: return "Apple Vision Matte"
        case .optionalAIModel: return "Optional AI Model"
        }
    }
}

/// Configuration for simulated depth-of-field bokeh rendering.
/// Note: iPhone lenses have fixed physical apertures; `simulatedApertureFNumber` controls
/// software bokeh strength only and is always explicitly labeled as simulated.
public struct PortraitRenderConfig: Sendable, Equatable, Codable, Hashable {
    public static let minSimulatedFNumber: Double = 1.4
    public static let maxSimulatedFNumber: Double = 16.0

    public var simulatedApertureFNumber: Double
    public var hairEdgeProtection: Double
    public var specularHighlightBoost: Double

    public init(
        simulatedApertureFNumber: Double = 2.8,
        hairEdgeProtection: Double = 0.80,
        specularHighlightBoost: Double = 0.25
    ) {
        self.simulatedApertureFNumber = Self.clamp(
            simulatedApertureFNumber,
            Self.minSimulatedFNumber,
            Self.maxSimulatedFNumber,
            fallback: 2.8
        )
        self.hairEdgeProtection = Self.clamp(hairEdgeProtection, 0.0, 1.0, fallback: 0.80)
        self.specularHighlightBoost = Self.clamp(specularHighlightBoost, 0.0, 1.0, fallback: 0.25)
    }

    /// Explicitly labeled simulated aperture string (never confused with physical lens aperture).
    public var formattedSimulatedAperture: String {
        String(format: "Sim ƒ/%.1f", simulatedApertureFNumber)
    }

    /// Computes a physically inspired disc-blur radius (in points) inversely proportional to the simulated f-number.
    /// Smaller f-number (e.g. f/1.4) yields stronger blur; f/16 yields minimal blur.
    public var blurRadiusPixels: Double {
        let clampedF = Self.clamp(simulatedApertureFNumber, Self.minSimulatedFNumber, Self.maxSimulatedFNumber, fallback: 2.8)
        let normalized = (Self.maxSimulatedFNumber - clampedF) / (Self.maxSimulatedFNumber - Self.minSimulatedFNumber)
        // Quadratic falloff mimics optical circle-of-confusion growth at wide apertures.
        return 1.5 + (normalized * normalized) * 26.0
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, low), high)
    }
}

/// Output of a Portrait bokeh render pass with honest source attribution and measured latency.
public struct PortraitRenderOutput: Sendable, Equatable {
    public let jpegData: Data
    public let depthSource: PortraitDepthSource
    public let simulatedApertureFNumber: Double
    public let didDetectForegroundSubject: Bool
    public let measuredProcessingMilliseconds: Double

    public init(
        jpegData: Data,
        depthSource: PortraitDepthSource,
        simulatedApertureFNumber: Double,
        didDetectForegroundSubject: Bool,
        measuredProcessingMilliseconds: Double
    ) {
        self.jpegData = jpegData
        self.depthSource = depthSource
        self.simulatedApertureFNumber = simulatedApertureFNumber
        self.didDetectForegroundSubject = didDetectForegroundSubject
        self.measuredProcessingMilliseconds = measuredProcessingMilliseconds
    }
}
