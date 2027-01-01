import Foundation

/// Supported professional HDR tone-mapping curves.
public enum ToneMappingCurve: UInt32, CaseIterable, Sendable, Equatable, Codable {
    case agXInspired = 0
    case logLogisticSigmoid = 1

    public var displayName: String {
        switch self {
        case .agXInspired: return "AgX"
        case .logLogisticSigmoid: return "Log-Logistic"
        }
    }
}

/// Configuration for HDR tone mapping, Lanczos-2 supersampling, and damped Richardson-Lucy deconvolution.
public struct ToneMappingConfiguration: Sendable, Equatable, Codable {
    public let curve: ToneMappingCurve
    public let exposureOffsetEV: Float
    /// Mid-gray pivot for Log-Logistic Sigmoid (default 0.18 linear).
    public let midGrayPivot: Float
    /// Contrast slope exponent for Log-Logistic Sigmoid (default 1.35).
    public let contrastSlope: Float
    /// Post-tonemap saturation multiplier (default 1.0).
    public let saturation: Float
    /// Enables 48 MP -> 24 MP Lanczos-2 supersampling when source exceeds 40 MP.
    public let enable48To24MPSupersampling: Bool
    /// Enables 2-iteration damped Richardson-Lucy optical deconvolution.
    public let enableDeconvolution: Bool
    /// Damping factor for Richardson-Lucy (0...1, default 0.55 to avoid ringing).
    public let deconvolutionDamping: Float

    public init(
        curve: ToneMappingCurve = .agXInspired,
        exposureOffsetEV: Float = 0.0,
        midGrayPivot: Float = 0.18,
        contrastSlope: Float = 1.35,
        saturation: Float = 1.0,
        enable48To24MPSupersampling: Bool = true,
        enableDeconvolution: Bool = false,
        deconvolutionDamping: Float = 0.55
    ) {
        self.curve = curve
        self.exposureOffsetEV = min(max(exposureOffsetEV.isFinite ? exposureOffsetEV : 0.0, -4.0), 4.0)
        self.midGrayPivot = min(max(midGrayPivot.isFinite ? midGrayPivot : 0.18, 0.02), 0.6)
        self.contrastSlope = min(max(contrastSlope.isFinite ? contrastSlope : 1.35, 0.5), 3.0)
        self.saturation = min(max(saturation.isFinite ? saturation : 1.0, 0.0), 1.5)
        self.enable48To24MPSupersampling = enable48To24MPSupersampling
        self.enableDeconvolution = enableDeconvolution
        self.deconvolutionDamping = min(max(deconvolutionDamping.isFinite ? deconvolutionDamping : 0.55, 0.05), 1.0)
    }

    /// Computes target output dimensions for 48 MP -> 24 MP supersampling (sqrt(0.5) linear scale)
    /// when enabled and the source sensor resolution is >= 40 MP; otherwise preserves source dimensions.
    public static func resolveSupersampledDimensions(
        sourceWidth: Int,
        sourceHeight: Int,
        enable48To24MP: Bool
    ) -> (width: Int, height: Int, didSupersample: Bool) {
        let totalPixels = Int64(sourceWidth) * Int64(sourceHeight)
        guard enable48To24MP, totalPixels >= 40_000_000 else {
            return (sourceWidth, sourceHeight, false)
        }
        // 1 / sqrt(2) ~= 0.70710678 maps 8064x6048 (48.7 MP) -> 5702x4276 (~24.4 MP) cleanly even-aligned
        let scale = 1.0 / Double(2.0).squareRoot()
        let dstW = max(2, (Int((Double(sourceWidth) * scale).rounded()) / 2) * 2)
        let dstH = max(2, (Int((Double(sourceHeight) * scale).rounded()) / 2) * 2)
        return (dstW, dstH, true)
    }
}

/// Output of professional tone mapping / supersampling / deconvolution with honest telemetry.
public struct ToneMappedImageResult: Sendable, Equatable {
    public let rgbaBytes: [UInt8]
    public let width: Int
    public let height: Int
    public let curve: ToneMappingCurve
    public let didSupersample: Bool
    public let deconvolutionIterations: Int
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        curve: ToneMappingCurve,
        didSupersample: Bool,
        deconvolutionIterations: Int,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.rgbaBytes = rgbaBytes
        self.width = width
        self.height = height
        self.curve = curve
        self.didSupersample = didSupersample
        self.deconvolutionIterations = deconvolutionIterations
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}
