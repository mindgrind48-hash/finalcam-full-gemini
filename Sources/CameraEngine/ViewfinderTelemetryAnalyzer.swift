import Foundation

/// Real-time exposure and clipping telemetry computed from a downsampled viewfinder frame.
public struct ViewfinderHistogramSnapshot: Sendable, Equatable, Codable {
    /// 64 normalized luminance bins summing to ~1.0 (or all zeros if empty).
    public let luminanceBins: [Float]
    /// Fraction of pixels at or below near-black shadow clipping (`luma <= 0.02`).
    public let shadowClippedFraction: Float
    /// Fraction of pixels at or above the zebra/highlight clipping threshold.
    public let highlightClippedFraction: Float
    /// Mean Rec.709 luminance in `[0.0, 1.0]`.
    public let meanLuminance: Float
    /// Active zebra overexposure threshold in `[0.75, 1.0]`.
    public let zebraThreshold: Float

    public init(
        luminanceBins: [Float],
        shadowClippedFraction: Float,
        highlightClippedFraction: Float,
        meanLuminance: Float,
        zebraThreshold: Float
    ) {
        self.luminanceBins = luminanceBins
        self.shadowClippedFraction = min(max(shadowClippedFraction, 0.0), 1.0)
        self.highlightClippedFraction = min(max(highlightClippedFraction, 0.0), 1.0)
        self.meanLuminance = min(max(meanLuminance, 0.0), 1.0)
        self.zebraThreshold = min(max(zebraThreshold, 0.75), 1.0)
    }

    public static let empty = ViewfinderHistogramSnapshot(
        luminanceBins: [Float](repeating: 0.0, count: 64),
        shadowClippedFraction: 0.0,
        highlightClippedFraction: 0.0,
        meanLuminance: 0.0,
        zebraThreshold: 0.95
    )
}

/// Focus-peaking edge-energy result computed from a viewfinder luminance buffer.
public struct FocusPeakingMapResult: Sendable, Equatable {
    public let edgeEnergy: [Float]
    public let width: Int
    public let height: Int
    public let peakEdgeFraction: Float

    public init(edgeEnergy: [Float], width: Int, height: Int, peakEdgeFraction: Float) {
        self.edgeEnergy = edgeEnergy
        self.width = width
        self.height = height
        self.peakEdgeFraction = min(max(peakEdgeFraction, 0.0), 1.0)
    }
}

/// Deterministic viewfinder analyzer computing 64-bin luminance histograms, zebra clipping stats,
/// and Sobel edge-magnitude focus-peaking maps from downsampled preview frames.
public struct ViewfinderTelemetryAnalyzer: Sendable {
    public init() {}

    /// Computes a 64-bin normalized luminance histogram and shadow/highlight clipping fractions
    /// from an interleaved RGBA8 preview buffer (`count == width * height * 4`).
    public func analyzeHistogram(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        zebraThreshold: Float = 0.95
    ) -> ViewfinderHistogramSnapshot {
        let pixelCount = width * height
        guard width > 0, height > 0, rgbaBytes.count == pixelCount * 4 else {
            return .empty
        }

        let clampedZebra = min(max(zebraThreshold.isFinite ? zebraThreshold : 0.95, 0.75), 1.0)
        var counts = [Int](repeating: 0, count: 64)
        var shadowClipped = 0
        var highlightClipped = 0
        var lumaSum: Double = 0.0
        let inv255: Float = 1.0 / 255.0

        for i in 0..<pixelCount {
            let base = i * 4
            let r = Float(rgbaBytes[base]) * inv255
            let g = Float(rgbaBytes[base + 1]) * inv255
            let b = Float(rgbaBytes[base + 2]) * inv255
            let luma = min(max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0.0), 1.0)
            lumaSum += Double(luma)

            let bin = min(max(Int(luma * 63.0 + 0.5), 0), 63)
            counts[bin] += 1
            if luma <= 0.02 {
                shadowClipped += 1
            }
            if luma >= clampedZebra {
                highlightClipped += 1
            }
        }

        let invPixels = 1.0 / Float(pixelCount)
        let bins = counts.map { Float($0) * invPixels }
        return ViewfinderHistogramSnapshot(
            luminanceBins: bins,
            shadowClippedFraction: Float(shadowClipped) * invPixels,
            highlightClippedFraction: Float(highlightClipped) * invPixels,
            meanLuminance: Float(lumaSum / Double(pixelCount)),
            zebraThreshold: clampedZebra
        )
    }

    /// Computes a normalized `[0, 1]` Sobel edge-magnitude map for focus-peaking overlays.
    public func computeFocusPeaking(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        threshold: Float = 0.25
    ) -> FocusPeakingMapResult {
        let pixelCount = width * height
        guard width >= 3, height >= 3, rgbaBytes.count == pixelCount * 4 else {
            return FocusPeakingMapResult(edgeEnergy: [], width: width, height: height, peakEdgeFraction: 0.0)
        }

        let inv255: Float = 1.0 / 255.0
        var luma = [Float](repeating: 0.0, count: pixelCount)
        for i in 0..<pixelCount {
            let base = i * 4
            luma[i] = 0.2126 * Float(rgbaBytes[base]) * inv255
                + 0.7152 * Float(rgbaBytes[base + 1]) * inv255
                + 0.0722 * Float(rgbaBytes[base + 2]) * inv255
        }

        let clampedThresh = min(max(threshold.isFinite ? threshold : 0.25, 0.05), 0.95)
        var energy = [Float](repeating: 0.0, count: pixelCount)
        var peakingPixels = 0

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let tl = luma[(y - 1) * width + (x - 1)]
                let tc = luma[(y - 1) * width + x]
                let tr = luma[(y - 1) * width + (x + 1)]
                let ml = luma[y * width + (x - 1)]
                let mr = luma[y * width + (x + 1)]
                let bl = luma[(y + 1) * width + (x - 1)]
                let bc = luma[(y + 1) * width + x]
                let br = luma[(y + 1) * width + (x + 1)]

                let gx = -tl + tr - 2.0 * ml + 2.0 * mr - bl + br
                let gy = -tl - 2.0 * tc - tr + bl + 2.0 * bc + br
                let mag = min(sqrt(gx * gx + gy * gy) * 0.25, 1.0)
                energy[y * width + x] = mag
                if mag >= clampedThresh {
                    peakingPixels += 1
                }
            }
        }

        return FocusPeakingMapResult(
            edgeEnergy: energy,
            width: width,
            height: height,
            peakEdgeFraction: Float(peakingPixels) / Float(pixelCount)
        )
    }
}
