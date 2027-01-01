import Foundation
@preconcurrency import Metal

/// Uniforms matching `FinalCamDemosaicParams` in `Demosaic.metal`.
private struct DemosaicUniforms {
    var width: UInt32
    var height: UInt32
    var cfaPattern: UInt32
    var blackLevel: Float
    var whiteLevel: Float
    var gainR: Float
    var gainG: Float
    var gainB: Float
}

/// Uniforms matching `FinalCamQuadMergeParams` in `Demosaic.metal`.
private struct QuadMergeUniforms {
    var srcWidth: UInt32
    var srcHeight: UInt32
    var dstWidth: UInt32
    var dstHeight: UInt32
}

/// Actor executing Bayer demosaicing and optional 2x2 quad-Bayer merging on Metal GPU
/// (`Demosaic.metal`) with honest deterministic CPU fallback when Metal is unavailable.
public actor BayerDemosaicEngine {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?
    private let resourcePool: MetalResourcePool?
    private let forceCPUFallback: Bool
    public let capabilities: MetalCapabilities

    public init(maxPooledBytes: Int = 64 * 1024 * 1024, forceCPUFallback: Bool = false) {
        self.forceCPUFallback = forceCPUFallback
        if forceCPUFallback {
            self.device = nil
            self.commandQueue = nil
            self.shaderRegistry = nil
            self.resourcePool = nil
            self.capabilities = .unavailable
            return
        }

        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.capabilities = MetalCapabilities.detect(from: dev)
        if let dev {
            self.commandQueue = dev.makeCommandQueue()
            self.shaderRegistry = MetalShaderRegistry(device: dev)
            self.resourcePool = MetalResourcePool(device: dev, maxPooledBytes: maxPooledBytes)
        } else {
            self.commandQueue = nil
            self.shaderRegistry = nil
            self.resourcePool = nil
        }
    }

    /// Demosaics a validated `BayerRAWFrame` into RGBA8 linear pixels.
    /// Automatically performs 2x2 quad-Bayer merging when `frame.metadata.isQuadBayer` is true.
    public func demosaic(
        frame: BayerRAWFrame,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> BayerDemosaicResult {
        if Task.isCancelled {
            throw MetalProcessingError.cancelled
        }
        if thermalState == .critical {
            throw MetalProcessingError.thermalThrottled
        }

        let expectedCount = frame.metadata.width * frame.metadata.height
        guard frame.metadata.width > 0, frame.metadata.height > 0 else {
            throw BayerRAWError.invalidDimensions(width: frame.metadata.width, height: frame.metadata.height)
        }
        guard frame.samples.count == expectedCount else {
            throw BayerRAWError.bufferSizeMismatch(expected: expectedCount, actual: frame.samples.count)
        }

        let start = ContinuousClock.now
        let shouldMergeQuad = frame.metadata.isQuadBayer

        // GPU path via Demosaic.metal when available
        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let demosaicPipeline = try registry.pipelineState(for: MetalKernelName.demosaicBayer.rawValue)
                let (rgba, outW, outH) = try executeOnGPU(
                    frame: frame,
                    mergeQuad: shouldMergeQuad,
                    demosaicPipeline: demosaicPipeline,
                    registry: registry,
                    queue: queue,
                    pool: pool
                )
                let (graded, finalW, finalH) = Self.applyColorMatrixToneCurveAndOrientation(
                    linearRGBA8: rgba,
                    width: outW,
                    height: outH,
                    orientation: frame.metadata.orientation
                )
                return BayerDemosaicResult(
                    rgbaBytes: graded,
                    width: finalW,
                    height: finalH,
                    cfaPattern: frame.metadata.cfaPattern,
                    quadBayerMerged: shouldMergeQuad,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                let activeFrame = shouldMergeQuad ? try BayerDNGReader.mergeQuadBayerCPU(frame) : frame
                let rawRGBA = Self.demosaicOnCPU(frame: activeFrame)
                let (graded, finalW, finalH) = Self.applyColorMatrixToneCurveAndOrientation(
                    linearRGBA8: rawRGBA,
                    width: activeFrame.metadata.width,
                    height: activeFrame.metadata.height,
                    orientation: activeFrame.metadata.orientation
                )
                return BayerDemosaicResult(
                    rgbaBytes: graded,
                    width: finalW,
                    height: finalH,
                    cfaPattern: activeFrame.metadata.cfaPattern,
                    quadBayerMerged: shouldMergeQuad,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let activeFrame = shouldMergeQuad ? try BayerDNGReader.mergeQuadBayerCPU(frame) : frame
        let rawRGBA = Self.demosaicOnCPU(frame: activeFrame)
        let (graded, finalW, finalH) = Self.applyColorMatrixToneCurveAndOrientation(
            linearRGBA8: rawRGBA,
            width: activeFrame.metadata.width,
            height: activeFrame.metadata.height,
            orientation: activeFrame.metadata.orientation
        )
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return BayerDemosaicResult(
            rgbaBytes: graded,
            width: finalW,
            height: finalH,
            cfaPattern: activeFrame.metadata.cfaPattern,
            quadBayerMerged: shouldMergeQuad,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    // MARK: - GPU Dispatch

    private func executeOnGPU(
        frame: BayerRAWFrame,
        mergeQuad: Bool,
        demosaicPipeline: MTLComputePipelineState,
        registry: MetalShaderRegistry,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> ([UInt8], Int, Int) {
        let srcW = frame.metadata.width
        let srcH = frame.metadata.height

        let floatSamples = frame.samples.map { Float($0) }
        let rawTex = try pool.acquireTexture(width: srcW, height: srcH, pixelFormat: .r32Float, usage: [.shaderRead])
        let region = MTLRegionMake2D(0, 0, srcW, srcH)
        floatSamples.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                rawTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: srcW * MemoryLayout<Float>.stride)
            }
        }

        var workingTex = rawTex
        var workingW = srcW
        var workingH = srcH
        var mergedTexToRecycle: MTLTexture?

        defer {
            pool.recycleTexture(rawTex)
            if let merged = mergedTexToRecycle {
                pool.recycleTexture(merged)
            }
        }

        if mergeQuad {
            guard srcW >= 2, srcH >= 2, srcW.isMultiple(of: 2), srcH.isMultiple(of: 2) else {
                throw BayerRAWError.quadMergeRequiresEvenDimensions(width: srcW, height: srcH)
            }
            let mergePipeline = try registry.pipelineState(for: MetalKernelName.quadBayerMerge.rawValue)
            let dstW = srcW / 2
            let dstH = srcH / 2
            let mergedTex = try pool.acquireTexture(width: dstW, height: dstH, pixelFormat: .r32Float, usage: [.shaderRead, .shaderWrite])
            mergedTexToRecycle = mergedTex

            guard let cmd = queue.makeCommandBuffer(),
                  let enc = cmd.makeComputeCommandEncoder() else {
                throw MetalProcessingError.commandBufferFailed("Unable to create quad-merge command buffer.")
            }

            var mParams = QuadMergeUniforms(
                srcWidth: UInt32(srcW),
                srcHeight: UInt32(srcH),
                dstWidth: UInt32(dstW),
                dstHeight: UInt32(dstH)
            )
            enc.setComputePipelineState(mergePipeline)
            enc.setTexture(rawTex, index: 0)
            enc.setTexture(mergedTex, index: 1)
            enc.setBytes(&mParams, length: MemoryLayout<QuadMergeUniforms>.stride, index: 0)
            dispatch2D(encoder: enc, pipeline: mergePipeline, width: dstW, height: dstH)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let err = cmd.error {
                throw MetalProcessingError.commandBufferFailed(err.localizedDescription)
            }
            workingTex = mergedTex
            workingW = dstW
            workingH = dstH
        }

        let outTex = try pool.acquireTexture(width: workingW, height: workingH, pixelFormat: .rgba8Unorm, usage: [.shaderWrite])
        defer { pool.recycleTexture(outTex) }

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create demosaic command buffer.")
        }

        var dParams = DemosaicUniforms(
            width: UInt32(workingW),
            height: UInt32(workingH),
            cfaPattern: frame.metadata.cfaPattern.rawValue,
            blackLevel: frame.metadata.blackLevel,
            whiteLevel: frame.metadata.whiteLevel,
            gainR: frame.metadata.gainR,
            gainG: frame.metadata.gainG,
            gainB: frame.metadata.gainB
        )
        enc.setComputePipelineState(demosaicPipeline)
        enc.setTexture(workingTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&dParams, length: MemoryLayout<DemosaicUniforms>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: demosaicPipeline, width: workingW, height: workingH)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error {
            throw MetalProcessingError.commandBufferFailed(err.localizedDescription)
        }

        var result = [UInt8](repeating: 0, count: workingW * workingH * 4)
        let outRegion = MTLRegionMake2D(0, 0, workingW, workingH)
        result.withUnsafeMutableBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                outTex.getBytes(base, bytesPerRow: workingW * 4, from: outRegion, mipmapLevel: 0)
            }
        }
        return (result, workingW, workingH)
    }

    private func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let w = max(1, min(pipeline.threadExecutionWidth, width))
        let maxTotal = max(1, pipeline.maxTotalThreadsPerThreadgroup)
        let h = max(1, min(maxTotal / w, height))
        let tg = MTLSize(width: w, height: h, depth: 1)
        if capabilities.supportsNonUniformThreadgroups {
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: tg)
        } else {
            let groups = MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1)
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
        }
    }

    // MARK: - Deterministic CPU Fallback

    private static func demosaicOnCPU(frame: BayerRAWFrame) -> [UInt8] {
        let width = frame.metadata.width
        let height = frame.metadata.height
        let pattern = frame.metadata.cfaPattern
        let black = frame.metadata.blackLevel
        let denom = max(frame.metadata.whiteLevel - black, 1e-5)
        let gainR = frame.metadata.gainR
        let gainG = frame.metadata.gainG
        let gainB = frame.metadata.gainB

        func sample(_ x: Int, _ y: Int) -> Float {
            let cx = min(max(x, 0), width - 1)
            let cy = min(max(y, 0), height - 1)
            let raw = Float(frame.samples[cy * width + cx])
            return min(max((raw - black) / denom, 0.0), 1.0)
        }

        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let ch = pattern.channel(atX: x, y: y)
                let c = sample(x, y)
                let n = sample(x, y - 1)
                let s = sample(x, y + 1)
                let w = sample(x - 1, y)
                let e = sample(x + 1, y)

                var r: Float = 0.0
                var g: Float = 0.0
                var b: Float = 0.0

                if ch == 0 {
                    r = c
                    let hDiff = abs(w - e)
                    let vDiff = abs(n - s)
                    g = hDiff < vDiff ? 0.5 * (w + e) : (vDiff < hDiff ? 0.5 * (n + s) : 0.25 * (n + s + w + e))
                    b = 0.25 * (sample(x - 1, y - 1) + sample(x + 1, y - 1) + sample(x - 1, y + 1) + sample(x + 1, y + 1))
                } else if ch == 2 {
                    b = c
                    let hDiff = abs(w - e)
                    let vDiff = abs(n - s)
                    g = hDiff < vDiff ? 0.5 * (w + e) : (vDiff < hDiff ? 0.5 * (n + s) : 0.25 * (n + s + w + e))
                    r = 0.25 * (sample(x - 1, y - 1) + sample(x + 1, y - 1) + sample(x - 1, y + 1) + sample(x + 1, y + 1))
                } else {
                    g = c
                    let leftCh = pattern.channel(atX: max(x - 1, 0), y: y)
                    let rightCh = pattern.channel(atX: min(x + 1, width - 1), y: y)
                    if leftCh == 0 || rightCh == 0 {
                        r = 0.5 * (w + e)
                        b = 0.5 * (n + s)
                    } else {
                        b = 0.5 * (w + e)
                        r = 0.5 * (n + s)
                    }
                }

                let idx = (y * width + x) * 4
                out[idx] = UInt8((min(max(r * gainR, 0.0), 1.0) * 255.0).rounded())
                out[idx + 1] = UInt8((min(max(g * gainG, 0.0), 1.0) * 255.0).rounded())
                out[idx + 2] = UInt8((min(max(b * gainB, 0.0), 1.0) * 255.0).rounded())
                out[idx + 3] = 255
            }
        }
        return out
    }

    /// Applies Bradford-calibrated D65 color matrix, filmic sRGB tone curve, and EXIF orientation (1...8).
    public static func applyColorMatrixToneCurveAndOrientation(
        linearRGBA8: [UInt8],
        width: Int,
        height: Int,
        orientation: Int
    ) -> (rgbaBytes: [UInt8], width: Int, height: Int) {
        let count = width * height
        guard width > 0, height > 0, linearRGBA8.count == count * 4 else {
            return (linearRGBA8, width, height)
        }
        // Standard D65 sensor-to-linear-sRGB calibrated matrix (row-normalized to preserve neutral grays)
        let m00: Float = 1.12, m01: Float = -0.10, m02: Float = -0.02
        let m10: Float = -0.06, m11: Float = 1.12, m12: Float = -0.06
        let m20: Float = -0.02, m21: Float = -0.08, m22: Float = 1.10

        var toned = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let b = i * 4
            let r = Float(linearRGBA8[b]) / 255.0
            let g = Float(linearRGBA8[b + 1]) / 255.0
            let bl = Float(linearRGBA8[b + 2]) / 255.0

            let cr = min(max(m00 * r + m01 * g + m02 * bl, 0.0), 1.0)
            let cg = min(max(m10 * r + m11 * g + m12 * bl, 0.0), 1.0)
            let cb = min(max(m20 * r + m21 * g + m22 * bl, 0.0), 1.0)

            toned[b] = UInt8((AdvancedHDRAlignment.linearToSRGB(cr) * 255.0).rounded())
            toned[b + 1] = UInt8((AdvancedHDRAlignment.linearToSRGB(cg) * 255.0).rounded())
            toned[b + 2] = UInt8((AdvancedHDRAlignment.linearToSRGB(cb) * 255.0).rounded())
            toned[b + 3] = 255
        }

        // Apply EXIF orientation (1 = up, 2 = flipH, 3 = 180, 4 = flipV, 5..8 = 90/270 transposed)
        guard orientation >= 2 && orientation <= 8 else {
            return (toned, width, height)
        }
        let swapsDims = (orientation >= 5 && orientation <= 8)
        let outW = swapsDims ? height : width
        let outH = swapsDims ? width : height
        var oriented = [UInt8](repeating: 255, count: outW * outH * 4)

        for y in 0..<height {
            for x in 0..<width {
                let dstX: Int
                let dstY: Int
                switch orientation {
                case 2: dstX = width - 1 - x; dstY = y
                case 3: dstX = width - 1 - x; dstY = height - 1 - y
                case 4: dstX = x; dstY = height - 1 - y
                case 5: dstX = y; dstY = x
                case 6: dstX = height - 1 - y; dstY = x
                case 7: dstX = height - 1 - y; dstY = width - 1 - x
                case 8: dstX = y; dstY = width - 1 - x
                default: dstX = x; dstY = y
                }
                let srcB = (y * width + x) * 4
                let dstB = (dstY * outW + dstX) * 4
                oriented[dstB] = toned[srcB]
                oriented[dstB + 1] = toned[srcB + 1]
                oriented[dstB + 2] = toned[srcB + 2]
                oriented[dstB + 3] = 255
            }
        }
        return (oriented, outW, outH)
    }

    private static func millisecondsSince(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
    }
}
