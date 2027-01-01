import Foundation

/// Sub-pixel translational burst alignment and motion-rejection estimator for Wronski-style MFSR.
public struct MFSRAlignmentEngine: Sendable {
    public init() {}

    /// Selects the sharpest, lowest-ISO reference frame from burst capture metadata.
    public func selectReferenceFrameIndex(in frames: [MFSRBurstFrame]) -> Int {
        guard !frames.isEmpty else { return 0 }
        var bestIdx = 0
        var bestScore = -Double.infinity
        for (idx, frame) in frames.enumerated() {
            // Favor higher sharpness, lower ISO noise, and near-zero EV bias
            let isoPenalty = log2(max(frame.metadata.iso, 1.0) / 50.0) * 0.05
            let evPenalty = Double(abs(frame.metadata.exposureBiasEV)) * 0.1
            let score = frame.metadata.sharpnessScore - isoPenalty - evPenalty
            if score > bestScore {
                bestScore = score
                bestIdx = idx
            }
        }
        return bestIdx
    }

    /// Estimates sub-pixel translation `(shiftX, shiftY)` from `reference` to `target` using
    /// integer search with parabolic sub-pixel refinement on luminance, then computes L1 photometric residual.
    public func estimateAlignment(
        reference: MFSRBurstFrame,
        target: MFSRBurstFrame,
        config: MFSRConfiguration
    ) -> MFSRAlignmentVector {
        let w = reference.metadata.width
        let h = reference.metadata.height
        let refLuma = Self.extractLuma(rgba: reference.rgbaBytes, width: w, height: h)
        let tgtLuma = Self.extractLuma(rgba: target.rgbaBytes, width: w, height: h)

        let searchRadius = min(max(1, Int(config.maxAllowedMotionPixels.rounded(.down))), min(w, h) / 2)

        var bestDX = 0
        var bestDY = 0
        var bestSAD = Double.infinity

        for dy in -searchRadius...searchRadius {
            for dx in -searchRadius...searchRadius {
                let sad = Self.meanAbsoluteDiff(
                    ref: refLuma,
                    tgt: tgtLuma,
                    width: w,
                    height: h,
                    dx: dx,
                    dy: dy
                )
                if sad < bestSAD {
                    bestSAD = sad
                    bestDX = dx
                    bestDY = dy
                }
            }
        }

        // Parabolic sub-pixel refinement along X and Y around integer minimum
        let subDX = Self.parabolicOffset(
            left: Self.meanAbsoluteDiff(ref: refLuma, tgt: tgtLuma, width: w, height: h, dx: bestDX - 1, dy: bestDY),
            center: bestSAD,
            right: Self.meanAbsoluteDiff(ref: refLuma, tgt: tgtLuma, width: w, height: h, dx: bestDX + 1, dy: bestDY)
        )
        let subDY = Self.parabolicOffset(
            left: Self.meanAbsoluteDiff(ref: refLuma, tgt: tgtLuma, width: w, height: h, dx: bestDX, dy: bestDY - 1),
            center: bestSAD,
            right: Self.meanAbsoluteDiff(ref: refLuma, tgt: tgtLuma, width: w, height: h, dx: bestDX, dy: bestDY + 1)
        )

        let finalDX = Double(bestDX) + subDX
        let finalDY = Double(bestDY) + subDY
        let shiftMag = hypot(finalDX, finalDY)
        let rejected = shiftMag > config.maxAllowedMotionPixels || bestSAD > config.maxAllowedPhotometricResidual

        return MFSRAlignmentVector(
            frameIndex: target.metadata.frameIndex,
            shiftX: finalDX,
            shiftY: finalDY,
            photometricResidual: bestSAD,
            isRejectedForMotion: rejected
        )
    }

    // MARK: - Private Helpers

    private static func extractLuma(rgba: [UInt8], width: Int, height: Int) -> [Float] {
        let count = width * height
        var luma = [Float](repeating: 0, count: count)
        for idx in 0..<count {
            let base = idx * 4
            let r = Float(rgba[base]) / 255.0
            let g = Float(rgba[base + 1]) / 255.0
            let b = Float(rgba[base + 2]) / 255.0
            luma[idx] = 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return luma
    }

    private static func meanAbsoluteDiff(
        ref: [Float],
        tgt: [Float],
        width: Int,
        height: Int,
        dx: Int,
        dy: Int
    ) -> Double {
        let startX = max(0, -dx)
        let endX = min(width, width - dx)
        let startY = max(0, -dy)
        let endY = min(height, height - dy)
        guard endX > startX, endY > startY else {
            return 1.0
        }

        // Subsample stride for large frames while remaining exact on small fixtures
        let stride = max(1, min(width, height) / 64)
        var sum = 0.0
        var count = 0
        var y = startY
        while y < endY {
            var x = startX
            while x < endX {
                let rVal = ref[y * width + x]
                let tVal = tgt[(y + dy) * width + (x + dx)]
                sum += Double(abs(rVal - tVal))
                count += 1
                x += stride
            }
            y += stride
        }
        return count > 0 ? sum / Double(count) : 1.0
    }

    private static func parabolicOffset(left: Double, center: Double, right: Double) -> Double {
        let denom = left - 2.0 * center + right
        guard abs(denom) > 1e-6 else { return 0.0 }
        let offset = 0.5 * (left - right) / denom
        return min(max(offset, -0.5), 0.5)
    }
}
