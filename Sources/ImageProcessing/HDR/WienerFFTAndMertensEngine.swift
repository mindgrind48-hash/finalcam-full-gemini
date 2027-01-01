import Accelerate
import Foundation

/// Genuine 2D FFT (`vDSP_fft2d_zip`) frequency-domain Wiener temporal merger for burst denoising & HDR.
public enum WienerFFTTemporalMerger {
    /// Merges multiple aligned single-channel power-of-two tiles (`tileSize` must be power of 2, e.g. 16 or 32)
    /// against `tiles[0]` (reference) using per-frequency Wiener shrinkage:
    /// `W(u,v) = |D(u,v)|^2 / (|D(u,v)|^2 + c * sigma^2)`.
    public static func mergeTiles(
        tiles: [[Float]],
        tileSize: Int,
        noiseVariance: Float = 0.002,
        wienerConstant: Float = 4.0
    ) -> [Float] {
        guard let reference = tiles.first else { return [] }
        let n = tileSize
        let count = n * n
        guard n >= 4, (n & (n - 1)) == 0, reference.count == count else {
            return reference
        }
        guard tiles.count > 1 else { return reference }

        let log2n = vDSP_Length(round(log2(Double(n))))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return reference
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        let (refReal, refImag) = forward2DFFT(reference, log2n: log2n, setup: fftSetup)
        var accReal = refReal
        var accImag = refImag
        let cSigma2 = max(1e-7, wienerConstant * max(1e-7, noiseVariance) * Float(count))

        var validCount = 1
        for alt in tiles.dropFirst() where alt.count == count {
            let (altReal, altImag) = forward2DFFT(alt, log2n: log2n, setup: fftSetup)
            for k in 0..<count {
                let dr = altReal[k] - refReal[k]
                let di = altImag[k] - refImag[k]
                let diffPow2 = dr * dr + di * di
                // Wiener shrinkage weight: 0 -> trust alternate (pure noise), 1 -> fall back to reference (motion/ghost)
                let shrink = diffPow2 / (diffPow2 + cSigma2)
                let mergedR = altReal[k] + shrink * (refReal[k] - altReal[k])
                let mergedI = altImag[k] + shrink * (refImag[k] - altImag[k])
                accReal[k] += mergedR
                accImag[k] += mergedI
            }
            validCount += 1
        }

        let invCount = 1.0 / Float(validCount)
        for k in 0..<count {
            accReal[k] *= invCount
            accImag[k] *= invCount
        }

        return inverse2DFFT(real: accReal, imag: accImag, log2n: log2n, setup: fftSetup)
    }

    private static func forward2DFFT(
        _ input: [Float],
        log2n: vDSP_Length,
        setup: FFTSetup
    ) -> ([Float], [Float]) {
        var real = input
        var imag = [Float](repeating: 0.0, count: input.count)
        real.withUnsafeMutableBufferPointer { rPtr in
            imag.withUnsafeMutableBufferPointer { iPtr in
                guard let rBase = rPtr.baseAddress, let iBase = iPtr.baseAddress else { return }
                var split = DSPSplitComplex(realp: rBase, imagp: iBase)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2n, log2n, FFTDirection(kFFTDirection_Forward))
            }
        }
        return (real, imag)
    }

    private static func inverse2DFFT(
        real: [Float],
        imag: [Float],
        log2n: vDSP_Length,
        setup: FFTSetup
    ) -> [Float] {
        var r = real
        var i = imag
        let scale = 1.0 / Float(real.count)
        r.withUnsafeMutableBufferPointer { rPtr in
            i.withUnsafeMutableBufferPointer { iPtr in
                guard let rBase = rPtr.baseAddress, let iBase = iPtr.baseAddress else { return }
                var split = DSPSplitComplex(realp: rBase, imagp: iBase)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2n, log2n, FFTDirection(kFFTDirection_Inverse))
            }
        }
        var output = [Float](repeating: 0.0, count: real.count)
        var s = scale
        vDSP_vsmul(r, 1, &s, &output, 1, vDSP_Length(real.count))
        return output
    }
}

/// 5-level Gaussian & Laplacian Pyramid Mertens Exposure Fusion for seamless multi-EV blending without halos.
public enum LaplacianMertensPyramidFusion {
    /// Fuses multiple aligned Float32 RGBA frames (`[0, 1]`, `count == width * height * 4`) across up to
    /// `levels` (default 5) Laplacian pyramid scales weighted by contrast, saturation, and well-exposedness.
    public static func fuse(
        framesRGBA: [[Float]],
        width: Int,
        height: Int,
        levels: Int = 5
    ) -> [Float] {
        let count = width * height
        guard let first = framesRGBA.first, width > 0, height > 0, first.count == count * 4 else {
            return []
        }
        guard framesRGBA.count > 1 else { return first }

        let validFrames = framesRGBA.filter { $0.count == count * 4 }
        guard validFrames.count > 1 else { return first }

        // 1. Compute normalized Mertens quality weight maps (contrast * saturation * well-exposedness).
        var rawWeights = validFrames.map { computeMertensWeights(rgba: $0, width: width, height: height) }
        for idx in 0..<count {
            var sum: Float = 0.0
            for f in 0..<rawWeights.count { sum += rawWeights[f][idx] }
            if sum > 1e-6 {
                let inv = 1.0 / sum
                for f in 0..<rawWeights.count { rawWeights[f][idx] *= inv }
            } else {
                let eq = 1.0 / Float(rawWeights.count)
                for f in 0..<rawWeights.count { rawWeights[f][idx] = eq }
            }
        }

        // Determine safe pyramid depth for image dimensions (capped at requested levels, default 5).
        let maxDepth = max(1, min(levels, Int(floor(log2(Double(min(width, height)))))))

        // 2. Build Gaussian pyramids for weights and Laplacian pyramids for each RGB channel.
        var result = [Float](repeating: 1.0, count: count * 4)
        let weightPyramids = rawWeights.map { buildGaussianPyramid($0, width: width, height: height, levels: maxDepth) }

        for channel in 0..<3 {
            let channelPlanes = validFrames.map { frame -> [Float] in
                var plane = [Float](repeating: 0.0, count: count)
                for i in 0..<count { plane[i] = frame[i * 4 + channel] }
                return plane
            }
            let lapPyramids = channelPlanes.map { buildLaplacianPyramid($0, width: width, height: height, levels: maxDepth) }

            // Blend each pyramid level
            var blendedPyramid: [(data: [Float], w: Int, h: Int)] = []
            for lvl in 0..<maxDepth {
                let lw = lapPyramids[0][lvl].w
                let lh = lapPyramids[0][lvl].h
                var acc = [Float](repeating: 0.0, count: lw * lh)
                for f in 0..<validFrames.count {
                    let lap = lapPyramids[f][lvl].data
                    let wt = weightPyramids[f][lvl].data
                    for i in 0..<(lw * lh) {
                        acc[i] += lap[i] * wt[i]
                    }
                }
                blendedPyramid.append((acc, lw, lh))
            }

            let collapsed = collapseLaplacianPyramid(blendedPyramid)
            for i in 0..<count {
                result[i * 4 + channel] = min(max(collapsed[i], 0.0), 1.0)
            }
        }
        return result
    }

    private static func computeMertensWeights(rgba: [Float], width: Int, height: Int) -> [Float] {
        let count = width * height
        var luma = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            let b = i * 4
            luma[i] = 0.2126 * rgba[b] + 0.7152 * rgba[b + 1] + 0.0722 * rgba[b + 2]
        }

        var weights = [Float](repeating: 1e-4, count: count)
        let twoSigma2: Float = 2.0 * 0.2 * 0.2

        for y in 0..<height {
            let ym = max(0, y - 1)
            let yp = min(height - 1, y + 1)
            for x in 0..<width {
                let xm = max(0, x - 1)
                let xp = min(width - 1, x + 1)
                let idx = y * width + x
                let b = idx * 4
                let r = rgba[b]
                let g = rgba[b + 1]
                let bl = rgba[b + 2]

                // Contrast via 4-neighbor Laplacian magnitude
                let lap = abs(4.0 * luma[idx] - luma[ym * width + x] - luma[yp * width + x] - luma[y * width + xm] - luma[y * width + xp])
                let contrast = lap + 0.01

                // Saturation via channel standard deviation
                let mean = (r + g + bl) / 3.0
                let sat = sqrt(((r - mean) * (r - mean) + (g - mean) * (g - mean) + (bl - mean) * (bl - mean)) / 3.0) + 0.01

                // Well-exposedness Gaussian centered at 0.5
                let er = expf(-((r - 0.5) * (r - 0.5)) / twoSigma2)
                let eg = expf(-((g - 0.5) * (g - 0.5)) / twoSigma2)
                let eb = expf(-((bl - 0.5) * (bl - 0.5)) / twoSigma2)
                let exposedness = er * eg * eb + 1e-4

                weights[idx] = contrast * sat * exposedness
            }
        }
        return weights
    }

    private static func buildGaussianPyramid(_ base: [Float], width: Int, height: Int, levels: Int) -> [(data: [Float], w: Int, h: Int)] {
        var pyramid: [(data: [Float], w: Int, h: Int)] = [(base, width, height)]
        var cur = base
        var cw = width
        var ch = height
        for _ in 1..<levels {
            let nw = max(1, (cw + 1) / 2)
            let nh = max(1, (ch + 1) / 2)
            let down = downsample2x(cur, width: cw, height: ch, outW: nw, outH: nh)
            pyramid.append((down, nw, nh))
            cur = down
            cw = nw
            ch = nh
        }
        return pyramid
    }

    private static func buildLaplacianPyramid(_ base: [Float], width: Int, height: Int, levels: Int) -> [(data: [Float], w: Int, h: Int)] {
        let gauss = buildGaussianPyramid(base, width: width, height: height, levels: levels)
        var lap: [(data: [Float], w: Int, h: Int)] = []
        for i in 0..<(gauss.count - 1) {
            let cur = gauss[i]
            let next = gauss[i + 1]
            let up = upsample2x(next.data, width: next.w, height: next.h, outW: cur.w, outH: cur.h)
            var diff = [Float](repeating: 0.0, count: cur.w * cur.h)
            for k in 0..<diff.count {
                diff[k] = cur.data[k] - up[k]
            }
            lap.append((diff, cur.w, cur.h))
        }
        lap.append(gauss[gauss.count - 1])
        return lap
    }

    private static func collapseLaplacianPyramid(_ pyramid: [(data: [Float], w: Int, h: Int)]) -> [Float] {
        guard var current = pyramid.last else { return [] }
        for idx in stride(from: pyramid.count - 2, through: 0, by: -1) {
            let target = pyramid[idx]
            let up = upsample2x(current.data, width: current.w, height: current.h, outW: target.w, outH: target.h)
            var merged = [Float](repeating: 0.0, count: target.w * target.h)
            for k in 0..<merged.count {
                merged[k] = up[k] + target.data[k]
            }
            current = (merged, target.w, target.h)
        }
        return current.data
    }

    private static func downsample2x(_ src: [Float], width: Int, height: Int, outW: Int, outH: Int) -> [Float] {
        var dst = [Float](repeating: 0.0, count: outW * outH)
        for y in 0..<outH {
            let sy0 = min(y * 2, height - 1)
            let sy1 = min(y * 2 + 1, height - 1)
            for x in 0..<outW {
                let sx0 = min(x * 2, width - 1)
                let sx1 = min(x * 2 + 1, width - 1)
                let sum = src[sy0 * width + sx0] + src[sy0 * width + sx1]
                    + src[sy1 * width + sx0] + src[sy1 * width + sx1]
                dst[y * outW + x] = sum * 0.25
            }
        }
        return dst
    }

    private static func upsample2x(_ src: [Float], width: Int, height: Int, outW: Int, outH: Int) -> [Float] {
        var dst = [Float](repeating: 0.0, count: outW * outH)
        for y in 0..<outH {
            let fy = Float(y) * Float(max(1, height - 1)) / Float(max(1, outH - 1))
            let y0 = min(Int(floor(fy)), height - 1)
            let y1 = min(y0 + 1, height - 1)
            let ty = fy - Float(y0)
            for x in 0..<outW {
                let fx = Float(x) * Float(max(1, width - 1)) / Float(max(1, outW - 1))
                let x0 = min(Int(floor(fx)), width - 1)
                let x1 = min(x0 + 1, width - 1)
                let tx = fx - Float(x0)

                let v00 = src[y0 * width + x0]
                let v10 = src[y0 * width + x1]
                let v01 = src[y1 * width + x0]
                let v11 = src[y1 * width + x1]
                let top = v00 + (v10 - v00) * tx
                let bot = v01 + (v11 - v01) * tx
                dst[y * outW + x] = top + (bot - top) * ty
            }
        }
        return dst
    }
}
