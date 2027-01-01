import Foundation

/// Conservative, luminance-preserving skin redness reduction parameters.
public struct SkinRednessParameters: Sendable, Equatable, Codable, Hashable {
    /// User-facing adjustment strength (`0.0 = off`, `1.0 = maximum conservative correction`).
    public var strength: Float
    /// Minimum normalized excess redness before correction begins (avoids shifting healthy skin warmth).
    public var rednessThreshold: Float
    /// Hard upper bound on per-channel chroma shift to prevent unnatural green/gray color casts.
    public var maxChromaShift: Float

    public init(
        strength: Float = 0.35,
        rednessThreshold: Float = 0.06,
        maxChromaShift: Float = 0.10
    ) {
        self.strength = min(max(strength.isFinite ? strength : 0.35, 0.0), 1.0)
        self.rednessThreshold = min(max(rednessThreshold.isFinite ? rednessThreshold : 0.06, 0.01), 0.30)
        self.maxChromaShift = min(max(maxChromaShift.isFinite ? maxChromaShift : 0.10, 0.01), 0.14)
    }
}

/// Output of conservative skin redness reduction.
public struct SkinRednessReductionResult: Sendable, Equatable {
    public let rgbaFloat: [Float]
    public let width: Int
    public let height: Int
    public let affectedPixelCount: Int
    public let maxAppliedRedShift: Float
}

/// Applies conservative, luminance-preserving skin redness reduction modulated by facial protection masks.
/// Preserves Rec.709 luminance so skin highlights and shadows remain natural across daylight, warm, and dim lighting.
public struct SkinRednessReducer: Sendable {
    public init() {}

    public func reduceRedness(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: SkinRednessParameters = SkinRednessParameters(),
        protectionMask: [Float]? = nil
    ) -> SkinRednessReductionResult {
        let pixelCount = width * height
        guard width > 0, height > 0, rgbaFloat.count == pixelCount * 4, parameters.strength > 1e-4 else {
            return SkinRednessReductionResult(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                affectedPixelCount: 0,
                maxAppliedRedShift: 0.0
            )
        }

        let validMask = (protectionMask?.count == pixelCount) ? protectionMask : nil
        var out = rgbaFloat
        var affected = 0
        var maxShift: Float = 0.0

        for i in 0..<pixelCount {
            let allow = validMask.map { min(max($0[i], 0.0), 1.0) } ?? 1.0
            if allow <= 1e-4 { continue }

            let idx = i * 4
            let r = max(rgbaFloat[idx], 0.0)
            let g = max(rgbaFloat[idx + 1], 0.0)
            let b = max(rgbaFloat[idx + 2], 0.0)

            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            guard luma > 0.03 else { continue }

            // Require red-dominant skin-like hue (r > g and r > b) so cool/green/blue backgrounds are untouched
            guard r > g, r > b else { continue }

            // Opponent redness excess normalized by luminance for lighting-invariant behavior
            let opponentRef = max(g, 0.5 * (g + b))
            let excessRed = (r - opponentRef) / max(luma, 0.15)
            guard excessRed > parameters.rednessThreshold else { continue }

            // Smoothly ramp correction and strictly clamp to conservative maxChromaShift
            let excessOverThreshold = excessRed - parameters.rednessThreshold
            let rawDeltaR = min(
                excessOverThreshold * luma * parameters.strength * 0.45 * allow,
                parameters.maxChromaShift * allow
            )
            guard rawDeltaR > 1e-5 else { continue }

            // Redistribute luminance lost from red into green + subtle blue to preserve exact Rec.709 luminance:
            // 0.2126 * (-dR) + 0.7152 * dG + 0.0722 * dB == 0
            // Split 85% of compensation to G and 15% to B for warm-neutral skin balance
            let lumaToRestore = 0.2126 * rawDeltaR
            let dG = (lumaToRestore * 0.85) / 0.7152
            let dB = (lumaToRestore * 0.15) / 0.0722

            out[idx] = max(r - rawDeltaR, 0.0)
            out[idx + 1] = g + dG
            out[idx + 2] = b + dB
            affected += 1
            maxShift = max(maxShift, rawDeltaR)
        }

        return SkinRednessReductionResult(
            rgbaFloat: out,
            width: width,
            height: height,
            affectedPixelCount: affected,
            maxAppliedRedShift: maxShift
        )
    }
}
