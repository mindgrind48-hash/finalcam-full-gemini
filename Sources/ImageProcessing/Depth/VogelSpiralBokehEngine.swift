import Foundation

/// Portrait framing zoom multiplier options (`1×`, `1.4×`, `1.8×`, `2×`).
public enum BokehFramingZoom: Double, CaseIterable, Sendable, Equatable, Codable, Hashable, Identifiable {
    case x1 = 1.0
    case x1_4 = 1.4
    case x1_8 = 1.8
    case x2 = 2.0

    public var id: Double { rawValue }

    public var displayLabel: String {
        switch self {
        case .x1: return "1×"
        case .x1_4: return "1.4×"
        case .x1_8: return "1.8×"
        case .x2: return "2×"
        }
    }
}

/// Complete 12-parameter simulated optical bokeh configuration (physical aperture remains fixed).
public struct ExtendedBokehParameters: Sendable, Equatable, Codable, Hashable {
    public var simulatedApertureFNumber: Double  // 1.2 ... 16.0
    public var virtualFocalLengthMM: Double      // 24 ... 200
    public var focusDistance: Double             // 0.0 ... 1.0 (disparity plane)
    public var focusRange: Double                // 0.02 ... 0.50
    public var highlightBoost: Double            // 0.0 ... 1.0
    public var bokehRim: Double                  // 0.0 ... 1.0 (soap-bubble / spherical aberration rim)
    public var bokehSwirl: Double                // 0.0 ... 1.0 (Petzval / Biotar swirl)
    public var catEye: Double                    // 0.0 ... 1.0 (mechanical vignetting cat's-eye)
    public var colorFringe: Double               // 0.0 ... 1.0 (axial chromatic aberration)
    public var flareStrength: Double             // 0.0 ... 1.0 (subtle anamorphic/veiling flare)
    public var framingZoom: BokehFramingZoom
    public var rememberLastBokeh: Bool

    public static let defaults = ExtendedBokehParameters()

    public init(
        simulatedApertureFNumber: Double = 2.0,
        virtualFocalLengthMM: Double = 50.0,
        focusDistance: Double = 0.72,
        focusRange: Double = 0.14,
        highlightBoost: Double = 0.35,
        bokehRim: Double = 0.20,
        bokehSwirl: Double = 0.0,
        catEye: Double = 0.15,
        colorFringe: Double = 0.08,
        flareStrength: Double = 0.0,
        framingZoom: BokehFramingZoom = .x1,
        rememberLastBokeh: Bool = true
    ) {
        self.simulatedApertureFNumber = min(max(simulatedApertureFNumber.isFinite ? simulatedApertureFNumber : 2.0, 1.2), 16.0)
        self.virtualFocalLengthMM = min(max(virtualFocalLengthMM.isFinite ? virtualFocalLengthMM : 50.0, 24.0), 200.0)
        self.focusDistance = min(max(focusDistance.isFinite ? focusDistance : 0.72, 0.0), 1.0)
        self.focusRange = min(max(focusRange.isFinite ? focusRange : 0.14, 0.02), 0.50)
        self.highlightBoost = min(max(highlightBoost.isFinite ? highlightBoost : 0.35, 0.0), 1.0)
        self.bokehRim = min(max(bokehRim.isFinite ? bokehRim : 0.20, 0.0), 1.0)
        self.bokehSwirl = min(max(bokehSwirl.isFinite ? bokehSwirl : 0.0, 0.0), 1.0)
        self.catEye = min(max(catEye.isFinite ? catEye : 0.15, 0.0), 1.0)
        self.colorFringe = min(max(colorFringe.isFinite ? colorFringe : 0.08, 0.0), 1.0)
        self.flareStrength = min(max(flareStrength.isFinite ? flareStrength : 0.0, 0.0), 1.0)
        self.framingZoom = framingZoom
        self.rememberLastBokeh = rememberLastBokeh
    }
}

/// 64-tap Golden-Angle Vogel Spiral bokeh engine with Interleaved Gradient Noise (IGN) jitter
/// and half-resolution 48 MP bokeh composite decisioning.
public enum VogelSpiralBokehEngine {
    public static let goldenAngleRadians: Float = 2.39996323
    public static let defaultTapCount: Int = 64

    /// Returns `true` when the image exceeds 16 MP (e.g. 48 MP ProRAW/HEIF), triggering half-resolution
    /// bokeh synthesis composited cleanly back onto full-resolution foreground edges to protect memory.
    public static func shouldUseHalfResComposite(width: Int, height: Int) -> Bool {
        Int64(max(0, width)) * Int64(max(0, height)) >= 16_000_000
    }

    /// Interleaved Gradient Noise (Jimenez 2014) returning a deterministic pseudo-random angle in `[0, 2π)`.
    public static func interleavedGradientNoiseAngle(x: Int, y: Int) -> Float {
        let fx = Float(x)
        let fy = Float(y)
        let dot = 0.06711056 * fx + 0.00583715 * fy
        let frac = (52.9829189 * (dot - floorf(dot)))
        let u = frac - floorf(frac)
        return u * 2.0 * Float.pi
    }

    /// Generates `tapCount` (default 64) unit-disk `(dx, dy)` Golden-Angle Vogel Spiral sample offsets.
    public static func generateVogelOffsets(
        tapCount: Int = defaultTapCount,
        rotationOffsetRadians: Float = 0.0
    ) -> [(dx: Float, dy: Float)] {
        let n = max(1, tapCount)
        var offsets: [(dx: Float, dy: Float)] = []
        offsets.reserveCapacity(n)
        for i in 0..<n {
            let r = sqrtf((Float(i) + 0.5) / Float(n))
            let theta = Float(i) * goldenAngleRadians + rotationOffsetRadians
            offsets.append((r * cosf(theta), r * sinf(theta)))
        }
        return offsets
    }

    /// Renders depth-guided 64-tap Golden-Angle Vogel Spiral bokeh with IGN jitter, specular highlight boost,
    /// and rim weighting on a Float32 RGBA `[0, 1]` buffer (`count == width * height * 4`).
    public static func renderBokeh(
        rgba: [Float],
        depthDisparity: [Float],
        width: Int,
        height: Int,
        parameters: ExtendedBokehParameters,
        tapCount: Int = defaultTapCount
    ) -> [Float] {
        let count = width * height
        guard width > 0, height > 0, rgba.count == count * 4, depthDisparity.count == count else {
            return rgba
        }

        let maxRadius = Float(max(0.0, (16.0 / parameters.simulatedApertureFNumber - 1.0) * (parameters.virtualFocalLengthMM / 50.0) * 1.8))
        guard maxRadius >= 0.5 else { return rgba }

        let focusDist = Float(parameters.focusDistance)
        let focusRange = Float(parameters.focusRange)
        let boost = Float(parameters.highlightBoost)
        let rim = Float(parameters.bokehRim)

        var output = [Float](repeating: 1.0, count: count * 4)

        for y in 0..<height {
            for x in 0..<width {
                let idx = y * width + x
                let d = depthDisparity[idx]
                let cocFactor = min(max((abs(d - focusDist) - focusRange * 0.5) / max(0.05, 1.0 - focusRange), 0.0), 1.0)
                let radius = cocFactor * maxRadius

                if radius < 0.35 {
                    let b = idx * 4
                    output[b] = rgba[b]
                    output[b + 1] = rgba[b + 1]
                    output[b + 2] = rgba[b + 2]
                    output[b + 3] = rgba[b + 3]
                    continue
                }

                let ignAngle = interleavedGradientNoiseAngle(x: x, y: y)
                let taps = generateVogelOffsets(tapCount: tapCount, rotationOffsetRadians: ignAngle)

                var sumR: Float = 0.0
                var sumG: Float = 0.0
                var sumB: Float = 0.0
                var sumW: Float = 0.0

                for (dx, dy) in taps {
                    let sx = min(max(Int((Float(x) + dx * radius).rounded()), 0), width - 1)
                    let sy = min(max(Int((Float(y) + dy * radius).rounded()), 0), height - 1)
                    let sIdx = sy * width + sx
                    let sb = sIdx * 4
                    let sr = rgba[sb]
                    let sg = rgba[sb + 1]
                    let sbl = rgba[sb + 2]

                    let luma = 0.2126 * sr + 0.7152 * sg + 0.0722 * sbl
                    let radialNorm = min(1.0, sqrtf(dx * dx + dy * dy))
                    let rimWeight: Float = 1.0 + rim * (radialNorm * radialNorm * 1.4)
                    let specWeight: Float = 1.0 + boost * powf(max(0.0, luma - 0.65), 2.0) * 6.0
                    let w = rimWeight * specWeight

                    sumR += sr * w
                    sumG += sg * w
                    sumB += sbl * w
                    sumW += w
                }

                let invW = sumW > 1e-6 ? (1.0 / sumW) : 1.0
                let b = idx * 4
                output[b] = min(max(sumR * invW, 0.0), 1.0)
                output[b + 1] = min(max(sumG * invW, 0.0), 1.0)
                output[b + 2] = min(max(sumB * invW, 0.0), 1.0)
                output[b + 3] = rgba[b + 3]
            }
        }

        return output
    }
}
