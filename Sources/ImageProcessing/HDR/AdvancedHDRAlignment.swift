import Foundation

/// Exposure-compensated coarse-to-fine spatial alignment for multi-EV HDR brackets.
public struct AdvancedHDRAlignment: Sendable {
    public init() {}

    /// Estimates integer translational alignment `(shiftX, shiftY)` between the `0 EV` reference
    /// and a differently exposed bracket by normalizing both frames into exposure-compensated
    /// log-luminance space and running a 2-level coarse-to-fine pyramid search (default `±24 px`).
    public func estimateExposureCompensatedShift(
        reference: HDRBracketFrame,
        bracket: HDRBracketFrame,
        maxSearchRadius: Int = 24
    ) -> (shiftX: Int, shiftY: Int) {
        let w = reference.width
        let h = reference.height
        let radius = min(max(0, maxSearchRadius), min(w, h) / 3)
        guard radius > 0 else { return (0, 0) }

        let refLog = Self.logLuminance(frame: reference, evCompensation: 0.0)
        let evDelta = reference.exposureBiasEV - bracket.exposureBiasEV
        let brkLog = Self.logLuminance(frame: bracket, evCompensation: evDelta)

        // Coarse-to-fine 4x pyramid when radius > 6 and image is large enough
        var centerDX = 0
        var centerDY = 0
        var fineRadius = radius

        if radius > 6, min(w, h) >= 32 {
            let cw = max(8, w / 4)
            let ch = max(8, h / 4)
            let refCoarse = Self.downsampleBox(refLog, srcW: w, srcH: h, dstW: cw, dstH: ch)
            let brkCoarse = Self.downsampleBox(brkLog, srcW: w, srcH: h, dstW: cw, dstH: ch)
            let coarseRadius = max(1, (radius + 3) / 4)
            let (cdx, cdy) = Self.searchShift(
                refLog: refCoarse,
                brkLog: brkCoarse,
                width: cw,
                height: ch,
                centerDX: 0,
                centerDY: 0,
                radius: coarseRadius,
                stride: 1
            )
            centerDX = cdx * 4
            centerDY = cdy * 4
            fineRadius = 4
        }

        let stride = max(1, min(w, h) / 64)
        let (dx, dy) = Self.searchShift(
            refLog: refLog,
            brkLog: brkLog,
            width: w,
            height: h,
            centerDX: centerDX,
            centerDY: centerDY,
            radius: fineRadius,
            stride: stride
        )
        return (
            min(max(dx, -radius), radius),
            min(max(dy, -radius), radius)
        )
    }

    private static func searchShift(
        refLog: [Float],
        brkLog: [Float],
        width w: Int,
        height h: Int,
        centerDX: Int,
        centerDY: Int,
        radius: Int,
        stride: Int
    ) -> (Int, Int) {
        var bestDX = centerDX
        var bestDY = centerDY
        var bestScore = Double.infinity

        for dy in (centerDY - radius)...(centerDY + radius) {
            for dx in (centerDX - radius)...(centerDX + radius) {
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

    private static func downsampleBox(_ src: [Float], srcW: Int, srcH: Int, dstW: Int, dstH: Int) -> [Float] {
        var out = [Float](repeating: 0.0, count: dstW * dstH)
        let scaleX = Float(srcW) / Float(dstW)
        let scaleY = Float(srcH) / Float(dstH)
        for y in 0..<dstH {
            let y0 = Int(Float(y) * scaleY)
            let y1 = min(srcH, max(y0 + 1, Int(Float(y + 1) * scaleY)))
            for x in 0..<dstW {
                let x0 = Int(Float(x) * scaleX)
                let x1 = min(srcW, max(x0 + 1, Int(Float(x + 1) * scaleX)))
                var acc: Float = 0.0
                var cnt = 0
                for sy in y0..<y1 {
                    let row = sy * srcW
                    for sx in x0..<x1 {
                        acc += src[row + sx]
                        cnt += 1
                    }
                }
                out[y * dstW + x] = cnt > 0 ? acc / Float(cnt) : 0.0
            }
        }
        return out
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
