import Foundation

/// Independent three-band skin texture processing parameters (Base, Blemish, Pore)
/// with resolution-independent physical spatial fractions so preview matches 48 MP export.
public struct SkinThreeBandParameters: Sendable, Equatable, Codable, Hashable {
    /// Subtle low-frequency tone evening (0.0 ... 1.0).
    public var baseSmoothing: Float
    /// Mid-frequency blemish/blotch attenuation (0.0 ... 1.0).
    public var blemishReduction: Float
    /// High-frequency pore/micro-texture retention (0.0 ... 1.25; 1.0 retains 100% natural pores).
    public var poreRetention: Float
    /// Master effect strength (0.0 ... 1.0).
    public var overallStrength: Float
    /// Fine guided filter radius as a fraction of `min(width, height)` (separates Pore from Blemish).
    public var fineRadiusFraction: Float
    /// Coarse guided filter radius as a fraction of `min(width, height)` (separates Blemish from Base).
    public var coarseRadiusFraction: Float
    /// Edge-preservation regularization for fine band (smaller preserves finer edges).
    public var fineEpsilon: Float
    /// Edge-preservation regularization for coarse band.
    public var coarseEpsilon: Float

    public init(
        baseSmoothing: Float = 0.25,
        blemishReduction: Float = 0.55,
        poreRetention: Float = 0.90,
        overallStrength: Float = 0.65,
        fineRadiusFraction: Float = 0.0045,
        coarseRadiusFraction: Float = 0.0180,
        fineEpsilon: Float = 0.0025,
        coarseEpsilon: Float = 0.0160
    ) {
        self.baseSmoothing = Self.clamp(baseSmoothing, 0.0, 1.0, fallback: 0.25)
        self.blemishReduction = Self.clamp(blemishReduction, 0.0, 1.0, fallback: 0.55)
        self.poreRetention = Self.clamp(poreRetention, 0.0, 1.25, fallback: 0.90)
        self.overallStrength = Self.clamp(overallStrength, 0.0, 1.0, fallback: 0.65)
        self.fineRadiusFraction = Self.clamp(fineRadiusFraction, 0.001, 0.025, fallback: 0.0045)
        self.coarseRadiusFraction = Self.clamp(
            max(coarseRadiusFraction, self.fineRadiusFraction * 2.0),
            0.004,
            0.080,
            fallback: 0.0180
        )
        self.fineEpsilon = Self.clamp(fineEpsilon, 0.0002, 0.05, fallback: 0.0025)
        self.coarseEpsilon = Self.clamp(coarseEpsilon, 0.001, 0.15, fallback: 0.0160)
    }

    private static func clamp(_ value: Float, _ lo: Float, _ hi: Float, fallback: Float) -> Float {
        guard value.isFinite else { return fallback }
        return min(max(value, lo), hi)
    }
}

/// Concrete Fast Guided Filter pixel radii and subsampling factors resolved for a specific image resolution.
public struct SkinResolutionProfile: Sendable, Equatable, Codable {
    public let width: Int
    public let height: Int
    public let fineRadiusPixels: Int
    public let fineSubsampleFactor: Int
    public let fineSubsampledRadius: Int
    public let coarseRadiusPixels: Int
    public let coarseSubsampleFactor: Int
    public let coarseSubsampledRadius: Int

    /// Effective physical fine radius relative to `min(width, height)`.
    public var effectiveFineFraction: Float {
        let minDim = Float(max(min(width, height), 1))
        return Float(fineSubsampledRadius * fineSubsampleFactor) / minDim
    }

    /// Effective physical coarse radius relative to `min(width, height)`.
    public var effectiveCoarseFraction: Float {
        let minDim = Float(max(min(width, height), 1))
        return Float(coarseSubsampledRadius * coarseSubsampleFactor) / minDim
    }
}

/// Maps physical spatial fractions to Fast Guided Filter pixel radii and subsampling strides
/// so preview rendering and 48 MP export share identical spatial frequency cutoffs.
public struct SkinResolutionScaleMapper: Sendable {
    public init() {}

    public func resolve(
        width: Int,
        height: Int,
        parameters: SkinThreeBandParameters
    ) -> SkinResolutionProfile {
        let minDim = Float(max(min(width, height), 1))
        let finePx = max(1, Int((parameters.fineRadiusFraction * minDim).rounded()))
        let coarsePx = max(finePx * 2, Int((parameters.coarseRadiusFraction * minDim).rounded()))

        // Fast Guided Filter subsampling keeps compute O(N) and bounded even at 48 MP (8064x6048)
        let fineSub = chooseSubsampleFactor(radiusPixels: finePx, targetSubsampledRadius: 4)
        let coarseSub = chooseSubsampleFactor(radiusPixels: coarsePx, targetSubsampledRadius: 6)

        let fineSubR = max(1, Int((Float(finePx) / Float(fineSub)).rounded()))
        let coarseSubR = max(1, Int((Float(coarsePx) / Float(coarseSub)).rounded()))

        return SkinResolutionProfile(
            width: width,
            height: height,
            fineRadiusPixels: finePx,
            fineSubsampleFactor: fineSub,
            fineSubsampledRadius: fineSubR,
            coarseRadiusPixels: coarsePx,
            coarseSubsampleFactor: coarseSub,
            coarseSubsampledRadius: coarseSubR
        )
    }

    private func chooseSubsampleFactor(radiusPixels: Int, targetSubsampledRadius: Int) -> Int {
        guard radiusPixels > targetSubsampledRadius else { return 1 }
        let ideal = max(1, radiusPixels / max(targetSubsampledRadius, 1))
        // Clamp to power-of-two / clean integer strides up to 16 for 48 MP export
        if ideal >= 16 { return 16 }
        if ideal >= 8 { return 8 }
        if ideal >= 4 { return 4 }
        if ideal >= 2 { return 2 }
        return 1
    }
}

/// Explicit 3-band image separation (`Base + Blemish + Pore == Input` per RGB channel).
public struct SkinThreeBandDecomposition: Sendable, Equatable {
    public let baseBand: [Float]
    public let blemishBand: [Float]
    public let poreBand: [Float]
    public let width: Int
    public let height: Int
    public let resolvedProfile: SkinResolutionProfile
    public let executionPath: MetalExecutionPath
}

/// Output of three-band guided skin texture filtering.
public struct SkinGuidedFilterResult: Sendable, Equatable {
    public let rgbaFloat: [Float]
    public let width: Int
    public let height: Int
    public let resolvedProfile: SkinResolutionProfile
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double
}
