import Foundation

/// Exposure-compensated spatial alignment for multi-EV HDR brackets.
public struct AdvancedHDRAlignment: Sendable {
    public init() {}

    /// Estimates integer translational alignment `(shiftX, shiftY)` between the `0 EV` reference
    /// and a differently exposed bracket by normalizing both frames into exposure-compensated
    /// log-luminance space before matching.
    public func estimateExposureCompensatedShift(
        reference: HDRBracketFrame,
        bracket: HDRBracketFrame,
        maxSearchRadius: Int = 4
    ) -> (shiftX: Int, shiftY: Int) {
        let w = reference.width
        let h = reference.height
        let radius = min(max(0, maxSearchRadius), min(w, h) / 3)
        guard radius > 0 else { return (0, 0) }

        let refLog = Self.logLuminance(frame: reference, evCompensation: 0.0)
        let evDelta = reference.exposureBiasEV - bracket.exposureBiasEV
        let brkLog = Self.logLuminance(frame: bracket, evCompensation: evDelta)

        var bestDX = 0
        var bestDY = 0
        var bestScore = Double.infinity
        let stride = max(1, min(w, h) / 48)

        for dy in -radius...radius {
            for dx in -radius...radius {
                let startX = max(0, -dx)
                let endX = min(w, w - dx)
                let startY = max(0, -dy)
                let endY = min(h, h - dy)
                guard endX > startX, endY > startY else { continue }

                var sum = 0.0
                var count = 0
                var y = startY
                while y < endY {
                    var x = startX
                    while x < endX {
                        let rIdx = y * w + x
                        let bIdx = (y + dy) * w + (x + dx)
                        sum += Double(abs(refLog[rIdx] - brkLog[bIdx]))
                        count += 1
                        x += stride
                    }
                    y += stride
                }
                let mean = count > 0 ? sum / Double(count) : Double.infinity
                if mean < bestScore {
                    bestScore = mean
                    bestDX = dx
                    bestDY = dy
                }
            }
        }
        return (bestDX, bestDY)
    }

    private static func logLuminance(frame: HDRBracketFrame, evCompensation: Float) -> [Float] {
        let count = frame.width * frame.height
        let gain = pow(2.0, evCompensation)
        var out = [Float](repeating: 0, count: count)
        for idx in 0..<count {
            let base = idx * 4
            let r = srgbToLinear(Float(frame.rgbaBytes[base]) / 255.0)
            let g = srgbToLinear(Float(frame.rgbaBytes[base + 1]) / 255.0)
            let b = srgbToLinear(Float(frame.rgbaBytes[base + 2]) / 255.0)
            let luma = max(0.2126 * r + 0.7152 * g + 0.0722 * b, 1e-4) * gain
            out[idx] = log2(luma)
        }
        return out
    }

    static func srgbToLinear(_ v: Float) -> Float {
        let c = min(max(v, 0.0), 1.0)
        return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    static func linearToSRGB(_ v: Float) -> Float {
        let c = min(max(v, 0.0), 1.0)
        return c <= 0.0031308 ? (c * 12.92) : (1.055 * pow(c, 1.0 / 2.4) - 0.055)
    }
}
