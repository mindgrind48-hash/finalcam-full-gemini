import Foundation

/// Configuration for `TrueRadianceHDREngine` (log2 edge-preserving guided filter + AgX curve + Gain Map headroom).
public struct TrueRadianceConfig: Sendable, Equatable, Codable {
    public let baseCompression: Float
    public let detailBoost: Float
    public let guidedRadius: Int
    public let guidedEpsilon: Float
    public let agxExposureEV: Float
    public let targetGainMapHeadroom: Float

    public init(
        baseCompression: Float = 0.68,
        detailBoost: Float = 1.12,
        guidedRadius: Int = 4,
        guidedEpsilon: Float = 0.04,
        agxExposureEV: Float = 0.0,
        targetGainMapHeadroom: Float = 2.0
    ) {
        self.baseCompression = min(max(baseCompression, 0.25), 1.0)
        self.detailBoost = min(max(detailBoost, 0.5), 1.8)
        self.guidedRadius = min(max(guidedRadius, 1), 16)
        self.guidedEpsilon = max(1e-4, guidedEpsilon)
        self.agxExposureEV = min(max(agxExposureEV, -3.0), 3.0)
        self.targetGainMapHeadroom = min(max(targetGainMapHeadroom, 1.0), 4.0)
    }
}

/// Output of `TrueRadianceHDREngine.processLinearRGBA(...)`.
public struct TrueRadianceOutput: Sendable, Equatable {
    public let sdrRGBA: [Float]
    public let gainMapLog2: [Float]
    public let width: Int
    public let height: Int
    public let measuredPeakHeadroomStops: Float

    public init(
        sdrRGBA: [Float],
        gainMapLog2: [Float],
        width: Int,
        height: Int,
        measuredPeakHeadroomStops: Float
    ) {
        self.sdrRGBA = sdrRGBA
        self.gainMapLog2 = gainMapLog2
        self.width = width
        self.height = height
        self.measuredPeakHeadroomStops = measuredPeakHeadroomStops
    }
}

/// Clean-room TrueRadiance HDR tone-mapping engine combining log2 edge-preserving guided-filter
/// base/detail decomposition, AgX filmic shoulder compression, and ISO 21496-1 log2 gain-map synthesis.
public struct TrueRadianceHDREngine: Sendable {
    public init() {}

    /// Processes linear RGBA Float32 pixels (`count == width * height * 4`, may exceed 1.0 in HDR highlights)
    /// into tone-mapped SDR `[0, 1]` RGBA plus a single-channel log2 gain map in `[0, 1]`.
    public func processLinearRGBA(
        linearRGBA: [Float],
        width: Int,
        height: Int,
        config: TrueRadianceConfig = TrueRadianceConfig()
    ) -> TrueRadianceOutput {
        let count = width * height
        guard width > 0, height > 0, linearRGBA.count == count * 4 else {
            return TrueRadianceOutput(sdrRGBA: [], gainMapLog2: [], width: width, height: height, measuredPeakHeadroomStops: 0.0)
        }

        let exposureGain = powf(2.0, config.agxExposureEV)
        var logLuma = [Float](repeating: 0.0, count: count)
        var origLuma = [Float](repeating: 0.0, count: count)
        var peakLuma: Float = 1.0

        for i in 0..<count {
            let b = i * 4
            let r = max(0.0, linearRGBA[b] * exposureGain)
            let g = max(0.0, linearRGBA[b + 1] * exposureGain)
            let bl = max(0.0, linearRGBA[b + 2] * exposureGain)
            let y = max(1e-5, 0.2126 * r + 0.7152 * g + 0.0722 * bl)
            origLuma[i] = y
            logLuma[i] = log2f(y)
            if y > peakLuma { peakLuma = y }
        }

        // Edge-preserving self-guided filter on log2 luminance to separate base illumination from local detail.
        let baseLog = selfGuidedFilter2D(
            input: logLuma,
            width: width,
            height: height,
            radius: config.guidedRadius,
            epsilon: config.guidedEpsilon
        )

        let maxGainStops = max(0.25, log2f(max(1.0, config.targetGainMapHeadroom)))
        var sdr = [Float](repeating: 1.0, count: count * 4)
        var gainMap = [Float](repeating: 0.0, count: count)

        for i in 0..<count {
            let detailLog = logLuma[i] - baseLog[i]
            let compressedLog = baseLog[i] * config.baseCompression + detailLog * config.detailBoost
            let targetY = max(1e-5, powf(2.0, compressedLog))
            let ratio = targetY / origLuma[i]

            let b = i * 4
            let tr = max(0.0, linearRGBA[b] * exposureGain * ratio)
            let tg = max(0.0, linearRGBA[b + 1] * exposureGain * ratio)
            let tb = max(0.0, linearRGBA[b + 2] * exposureGain * ratio)

            let agxR = agxCurve(tr)
            let agxG = agxCurve(tg)
            let agxB = agxCurve(tb)

            sdr[b] = agxR
            sdr[b + 1] = agxG
            sdr[b + 2] = agxB
            sdr[b + 3] = linearRGBA[b + 3]

            let sdrY = max(1e-4, 0.2126 * agxR + 0.7152 * agxG + 0.0722 * agxB)
            let headroomStops = max(0.0, log2f(max(origLuma[i], sdrY) / sdrY))
            gainMap[i] = min(max(headroomStops / maxGainStops, 0.0), 1.0)
        }

        let measuredPeakStops = max(0.0, log2f(max(1.0, peakLuma)))
        return TrueRadianceOutput(
            sdrRGBA: sdr,
            gainMapLog2: gainMap,
            width: width,
            height: height,
            measuredPeakHeadroomStops: measuredPeakStops
        )
    }

    /// Clean-room AgX-style sigmoid tone curve preserving highlight roll-off without hard clipping.
    private func agxCurve(_ x: Float) -> Float {
        let clamped = max(0.0, x)
        let logMin: Float = -12.47393
        let logMax: Float = 4.026069
        let l = (log2f(max(clamped, 1e-6)) - logMin) / (logMax - logMin)
        let t = min(max(l, 0.0), 1.0)
        // Smooth S-curve polynomial approximation
        let t2 = t * t
        let t3 = t2 * t
        let y = 3.0 * t2 - 2.0 * t3
        return min(max(y, 0.0), 1.0)
    }

    private func boxFilter2D(input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var temp = [Float](repeating: 0.0, count: width * height)
        var out = [Float](repeating: 0.0, count: width * height)

        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let x0 = max(0, x - radius)
                let x1 = min(width - 1, x + radius)
                var sum: Float = 0.0
                for kx in x0...x1 {
                    sum += input[row + kx]
                }
                temp[row + x] = sum / Float(x1 - x0 + 1)
            }
        }

        for y in 0..<height {
            let y0 = max(0, y - radius)
            let y1 = min(height - 1, y + radius)
            let inv = 1.0 / Float(y1 - y0 + 1)
            for x in 0..<width {
                var sum: Float = 0.0
                for ky in y0...y1 {
                    sum += temp[ky * width + x]
                }
                out[y * width + x] = sum * inv
            }
        }
        return out
    }

    private func selfGuidedFilter2D(
        input: [Float],
        width: Int,
        height: Int,
        radius: Int,
        epsilon: Float
    ) -> [Float] {
        let count = width * height
        let meanI = boxFilter2D(input: input, width: width, height: height, radius: radius)
        var ii = [Float](repeating: 0.0, count: count)
        for i in 0..<count { ii[i] = input[i] * input[i] }
        let meanII = boxFilter2D(input: ii, width: width, height: height, radius: radius)

        var a = [Float](repeating: 0.0, count: count)
        var b = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            let varI = max(0.0, meanII[i] - meanI[i] * meanI[i])
            let ai = varI / (varI + epsilon)
            a[i] = ai
            b[i] = meanI[i] - ai * meanI[i]
        }

        let meanA = boxFilter2D(input: a, width: width, height: height, radius: radius)
        let meanB = boxFilter2D(input: b, width: width, height: height, radius: radius)

        var q = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            q[i] = meanA[i] * input[i] + meanB[i]
        }
        return q
    }
}
