import Foundation
@preconcurrency import Metal

/// Uniforms matching `FinalCamMFSRTileParams` in `MFSRKernels.metal`.
private struct MFSRTileUniforms {
    var srcWidth: UInt32
    var srcHeight: UInt32
    var dstWidth: UInt32
    var dstHeight: UInt32
    var tileOriginX: UInt32
    var tileOriginY: UInt32
    var tileWidth: UInt32
    var tileHeight: UInt32
    var scaleFactor: Float
    var shiftX: Float
    var shiftY: Float
    var frameWeight: Float
    var kernelSigma: Float
    var robustnessThreshold: Float
}

/// Research-grounded Wronski-style tiled Multi-Frame Super-Resolution actor.
/// Executes tiled Gaussian splat accumulation on Metal GPU (`MFSRKernels.metal`) when available
/// and falls back honestly to deterministic tiled CPU execution when GPU is unavailable.
public actor WronskiMFSREngine {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?
    private let resourcePool: MetalResourcePool?
    private let alignmentEngine: MFSRAlignmentEngine
    private let forceCPUFallback: Bool
    public let capabilities: MetalCapabilities

    public init(maxPooledBytes: Int = 64 * 1024 * 1024, forceCPUFallback: Bool = false) {
        self.forceCPUFallback = forceCPUFallback
        self.alignmentEngine = MFSRAlignmentEngine()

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

    /// Merges a burst of RGBA8 frames into a `scaleFactor`x (default 1.5x) super-resolved image
    /// using bounded tiled processing, sub-pixel alignment, and motion rejection.
    public func superResolve(
        burst frames: [MFSRBurstFrame],
        config: MFSRConfiguration = MFSRConfiguration(),
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> MFSRResult {
        if Task.isCancelled {
            throw MFSRError.cancelled
        }
        if thermalState == .critical {
            throw MFSRError.thermalThrottled
        }
        guard !frames.isEmpty else {
            throw MFSRError.emptyBurst
        }

        let boundedFrames = Array(frames.prefix(config.maxFrameCount))
        let srcW = boundedFrames[0].metadata.width
        let srcH = boundedFrames[0].metadata.height
        guard srcW > 0, srcH > 0 else {
            throw MFSRError.mismatchedFrameDimensions
        }

        let expectedBytes = srcW * srcH * 4
        for frame in boundedFrames {
            guard frame.metadata.width == srcW, frame.metadata.height == srcH else {
                throw MFSRError.mismatchedFrameDimensions
            }
            guard frame.rgbaBytes.count == expectedBytes else {
                throw MFSRError.invalidFrameBuffer(
                    frameIndex: frame.metadata.frameIndex,
                    expected: expectedBytes,
                    actual: frame.rgbaBytes.count
                )
            }
        }

        let start = ContinuousClock.now
        let refIndex = alignmentEngine.selectReferenceFrameIndex(in: boundedFrames)
        let refFrame = boundedFrames[refIndex]

        var alignments: [MFSRAlignmentVector] = []
        var accepted: [(frame: MFSRBurstFrame, alignment: MFSRAlignmentVector)] = []
        var rejectedCount = 0

        for (idx, frame) in boundedFrames.enumerated() {
            if Task.isCancelled {
                throw MFSRError.cancelled
            }
            if idx == refIndex {
                let identity = MFSRAlignmentVector(
                    frameIndex: frame.metadata.frameIndex,
                    shiftX: 0.0,
                    shiftY: 0.0,
                    photometricResidual: 0.0,
                    isRejectedForMotion: false
                )
                alignments.append(identity)
                accepted.append((frame, identity))
            } else {
                let vec = alignmentEngine.estimateAlignment(reference: refFrame, target: frame, config: config)
                alignments.append(vec)
                if vec.isRejectedForMotion {
                    rejectedCount += 1
                } else {
                    accepted.append((frame, vec))
                }
            }
        }

        let (dstW, dstH) = config.outputDimensions(forSourceWidth: srcW, height: srcH)
        let tileCols = (dstW + config.tileSize - 1) / config.tileSize
        let tileRows = (dstH + config.tileSize - 1) / config.tileSize
        let totalTiles = tileCols * tileRows

        if !forceCPUFallback,
           capabilities.supportsReadWriteTextureTier2,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let accPipeline = try registry.pipelineState(for: MetalKernelName.mfsrAccumulateTile.rawValue)
                let normPipeline = try registry.pipelineState(for: MetalKernelName.mfsrNormalizeTile.rawValue)
                let outputBytes = try executeTiledOnGPU(
                    reference: refFrame,
                    accepted: accepted,
                    srcW: srcW,
                    srcH: srcH,
                    dstW: dstW,
                    dstH: dstH,
                    config: config,
                    accPipeline: accPipeline,
                    normPipeline: normPipeline,
                    queue: queue,
                    pool: pool
                )
                return MFSRResult(
                    rgbaBytes: outputBytes,
                    sourceWidth: srcW,
                    sourceHeight: srcH,
                    outputWidth: dstW,
                    outputHeight: dstH,
                    scaleFactor: config.scaleFactor,
                    referenceFrameIndex: refFrame.metadata.frameIndex,
                    acceptedFrameCount: accepted.count,
                    rejectedFrameCount: rejectedCount,
                    tilesProcessed: totalTiles,
                    alignments: alignments,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                let cpuBytes = try executeTiledOnCPU(
                    reference: refFrame,
                    accepted: accepted,
                    srcW: srcW,
                    srcH: srcH,
                    dstW: dstW,
                    dstH: dstH,
                    config: config
                )
                return MFSRResult(
                    rgbaBytes: cpuBytes,
                    sourceWidth: srcW,
                    sourceHeight: srcH,
                    outputWidth: dstW,
                    outputHeight: dstH,
                    scaleFactor: config.scaleFactor,
                    referenceFrameIndex: refFrame.metadata.frameIndex,
                    acceptedFrameCount: accepted.count,
                    rejectedFrameCount: rejectedCount,
                    tilesProcessed: totalTiles,
                    alignments: alignments,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let cpuBytes = try executeTiledOnCPU(
            reference: refFrame,
            accepted: accepted,
            srcW: srcW,
            srcH: srcH,
            dstW: dstW,
            dstH: dstH,
            config: config
        )
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return MFSRResult(
            rgbaBytes: cpuBytes,
            sourceWidth: srcW,
            sourceHeight: srcH,
            outputWidth: dstW,
            outputHeight: dstH,
            scaleFactor: config.scaleFactor,
            referenceFrameIndex: refFrame.metadata.frameIndex,
            acceptedFrameCount: accepted.count,
            rejectedFrameCount: rejectedCount,
            tilesProcessed: totalTiles,
            alignments: alignments,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    /// Releases pooled GPU textures immediately under memory pressure.
    public func purgeResources() {
        resourcePool?.purgeAll()
        shaderRegistry?.clearCache()
    }

    // MARK: - Tiled GPU Execution

    private func executeTiledOnGPU(
        reference: MFSRBurstFrame,
        accepted: [(frame: MFSRBurstFrame, alignment: MFSRAlignmentVector)],
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int,
        config: MFSRConfiguration,
        accPipeline: MTLComputePipelineState,
        normPipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [UInt8] {
        let refTex = try uploadRGBA8(reference.rgbaBytes, width: srcW, height: srcH, pool: pool)
        defer { pool.recycleTexture(refTex) }

        var frameTextures: [MTLTexture] = []
        defer {
            for tex in frameTextures {
                pool.recycleTexture(tex)
            }
        }
        for item in accepted {
            let tex = try uploadRGBA8(item.frame.rgbaBytes, width: srcW, height: srcH, pool: pool)
            frameTextures.append(tex)
        }

        var output = [UInt8](repeating: 0, count: dstW * dstH * 4)

        var tileY = 0
        while tileY < dstH {
            var tileX = 0
            while tileX < dstW {
                if Task.isCancelled {
                    throw MFSRError.cancelled
                }
                let tw = min(config.tileSize, dstW - tileX)
                let th = min(config.tileSize, dstH - tileY)

                let accumTex = try pool.acquireTexture(width: tw, height: th, pixelFormat: .rgba32Float, usage: [.shaderRead, .shaderWrite])
                let outTileTex = try pool.acquireTexture(width: tw, height: th, pixelFormat: .rgba8Unorm, usage: [.shaderWrite])
                defer {
                    pool.recycleTexture(accumTex)
                    pool.recycleTexture(outTileTex)
                }

                // Zero accumTex before accumulating frames
                let zeros = [Float](repeating: 0.0, count: tw * th * 4)
                let tileRegion = MTLRegionMake2D(0, 0, tw, th)
                zeros.withUnsafeBytes { rawPtr in
                    if let base = rawPtr.baseAddress {
                        accumTex.replace(region: tileRegion, mipmapLevel: 0, withBytes: base, bytesPerRow: tw * 16)
                    }
                }

                guard let cmd = queue.makeCommandBuffer() else {
                    throw MetalProcessingError.commandBufferFailed("Unable to allocate MFSR command buffer.")
                }

                for (idx, item) in accepted.enumerated() {
                    guard let enc = cmd.makeComputeCommandEncoder() else {
                        throw MetalProcessingError.commandBufferFailed("Unable to allocate MFSR accumulate encoder.")
                    }
                    var uniforms = MFSRTileUniforms(
                        srcWidth: UInt32(srcW),
                        srcHeight: UInt32(srcH),
                        dstWidth: UInt32(dstW),
                        dstHeight: UInt32(dstH),
                        tileOriginX: UInt32(tileX),
                        tileOriginY: UInt32(tileY),
                        tileWidth: UInt32(tw),
                        tileHeight: UInt32(th),
                        scaleFactor: Float(config.scaleFactor),
                        shiftX: Float(item.alignment.shiftX),
                        shiftY: Float(item.alignment.shiftY),
                        frameWeight: item.frame.metadata.frameIndex == reference.metadata.frameIndex ? 1.0 : 0.85,
                        kernelSigma: config.kernelSigma,
                        robustnessThreshold: config.robustnessThreshold
                    )
                    enc.setComputePipelineState(accPipeline)
                    enc.setTexture(refTex, index: 0)
                    enc.setTexture(frameTextures[idx], index: 1)
                    enc.setTexture(accumTex, index: 2)
                    enc.setBytes(&uniforms, length: MemoryLayout<MFSRTileUniforms>.stride, index: 0)
                    dispatch2D(encoder: enc, pipeline: accPipeline, width: tw, height: th)
                    enc.endEncoding()
                }

                guard let normEnc = cmd.makeComputeCommandEncoder() else {
                    throw MetalProcessingError.commandBufferFailed("Unable to allocate MFSR normalize encoder.")
                }
                normEnc.setComputePipelineState(normPipeline)
                normEnc.setTexture(accumTex, index: 0)
                normEnc.setTexture(outTileTex, index: 1)
                dispatch2D(encoder: normEnc, pipeline: normPipeline, width: tw, height: th)
                normEnc.endEncoding()

                cmd.commit()
                cmd.waitUntilCompleted()
                if let err = cmd.error {
                    throw MetalProcessingError.commandBufferFailed(err.localizedDescription)
                }

                var tileBytes = [UInt8](repeating: 0, count: tw * th * 4)
                tileBytes.withUnsafeMutableBytes { rawPtr in
                    if let base = rawPtr.baseAddress {
                        outTileTex.getBytes(base, bytesPerRow: tw * 4, from: tileRegion, mipmapLevel: 0)
                    }
                }

                for row in 0..<th {
                    let dstOffset = ((tileY + row) * dstW + tileX) * 4
                    let srcOffset = row * tw * 4
                    output.replaceSubrange(dstOffset..<(dstOffset + tw * 4), with: tileBytes[srcOffset..<(srcOffset + tw * 4)])
                }

                tileX += config.tileSize
            }
            tileY += config.tileSize
        }

        return output
    }

    // MARK: - Deterministic Tiled CPU Fallback

    private func executeTiledOnCPU(
        reference: MFSRBurstFrame,
        accepted: [(frame: MFSRBurstFrame, alignment: MFSRAlignmentVector)],
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int,
        config: MFSRConfiguration
    ) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: dstW * dstH * 4)
        let invTwoSigmaSq = 1.0 / max(2.0 * Double(config.kernelSigma) * Double(config.kernelSigma), 1e-4)
        let invTwoRobustSq = 1.0 / max(2.0 * Double(config.robustnessThreshold) * Double(config.robustnessThreshold), 1e-4)

        var tileY = 0
        while tileY < dstH {
            var tileX = 0
            while tileX < dstW {
                if Task.isCancelled {
                    throw MFSRError.cancelled
                }
                let tw = min(config.tileSize, dstW - tileX)
                let th = min(config.tileSize, dstH - tileY)

                for ty in 0..<th {
                    let dstY = tileY + ty
                    let srcY = (Double(dstY) + 0.5) / config.scaleFactor - 0.5
                    let refY = min(max(Int(srcY.rounded()), 0), srcH - 1)

                    for tx in 0..<tw {
                        let dstX = tileX + tx
                        let srcX = (Double(dstX) + 0.5) / config.scaleFactor - 0.5
                        let refX = min(max(Int(srcX.rounded()), 0), srcW - 1)

                        let refBase = (refY * srcW + refX) * 4
                        let refR = Double(reference.rgbaBytes[refBase]) / 255.0
                        let refG = Double(reference.rgbaBytes[refBase + 1]) / 255.0
                        let refB = Double(reference.rgbaBytes[refBase + 2]) / 255.0

                        var sumR = 0.0
                        var sumG = 0.0
                        var sumB = 0.0
                        var sumW = 0.0

                        for (idx, item) in accepted.enumerated() {
                            let alignedX = srcX + item.alignment.shiftX
                            let alignedY = srcY + item.alignment.shiftY
                            let baseX = Int(floor(alignedX))
                            let baseY = Int(floor(alignedY))
                            let frameW = item.frame.metadata.frameIndex == reference.metadata.frameIndex ? 1.0 : 0.85

                            for dy in -1...1 {
                                let sy = min(max(baseY + dy, 0), srcH - 1)
                                for dx in -1...1 {
                                    let sx = min(max(baseX + dx, 0), srcW - 1)
                                    let sBase = (sy * srcW + sx) * 4
                                    let sr = Double(item.frame.rgbaBytes[sBase]) / 255.0
                                    let sg = Double(item.frame.rgbaBytes[sBase + 1]) / 255.0
                                    let sb = Double(item.frame.rgbaBytes[sBase + 2]) / 255.0

                                    let distX = Double(sx) - alignedX
                                    let distY = Double(sy) - alignedY
                                    let spatialW = exp(-(distX * distX + distY * distY) * invTwoSigmaSq)

                                    let dr = sr - refR
                                    let dg = sg - refG
                                    let db = sb - refB
                                    let robustW = exp(-(dr * dr + dg * dg + db * db) * invTwoRobustSq)

                                    let w = spatialW * robustW * frameW
                                    sumR += sr * w
                                    sumG += sg * w
                                    sumB += sb * w
                                    sumW += w
                                }
                            }
                        }

                        let invW = sumW > 1e-5 ? (1.0 / sumW) : 0.0
                        let outBase = (dstY * dstW + dstX) * 4
                        output[outBase] = UInt8((min(max(sumR * invW, 0.0), 1.0) * 255.0).rounded())
                        output[outBase + 1] = UInt8((min(max(sumG * invW, 0.0), 1.0) * 255.0).rounded())
                        output[outBase + 2] = UInt8((min(max(sumB * invW, 0.0), 1.0) * 255.0).rounded())
                        output[outBase + 3] = 255
                    }
                }

                tileX += config.tileSize
            }
            tileY += config.tileSize
        }

        return output
    }

    private func uploadRGBA8(_ bytes: [UInt8], width: Int, height: Int, pool: MetalResourcePool) throws -> MTLTexture {
        let tex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderRead])
        let region = MTLRegionMake2D(0, 0, width, height)
        bytes.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                tex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4)
            }
        }
        return tex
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

    private static func millisecondsSince(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
    }
}
