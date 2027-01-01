import Foundation
@preconcurrency import Metal

/// Parameters controlling joint-bilateral depth upsampling and subject boundary preservation.
public struct JointBilateralDepthConfig: Sendable, Equatable, Codable {
    public let radius: Int
    public let sigmaSpatial: Float
    public let sigmaColor: Float
    public let sigmaMatte: Float

    public init(
        radius: Int = 3,
        sigmaSpatial: Float = 2.0,
        sigmaColor: Float = 0.08,
        sigmaMatte: Float = 0.06
    ) {
        self.radius = min(max(radius, 1), 6)
        self.sigmaSpatial = max(0.25, sigmaSpatial)
        self.sigmaColor = max(0.01, sigmaColor)
        self.sigmaMatte = max(0.01, sigmaMatte)
    }
}

/// Output of joint-bilateral depth refinement.
public struct RefinedDepthMapResult: Sendable, Equatable {
    public let refinedDepth: [Float]
    public let width: Int
    public let height: Int
    public let usedMatteBoundaryPreservation: Bool
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        refinedDepth: [Float],
        width: Int,
        height: Int,
        usedMatteBoundaryPreservation: Bool,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.refinedDepth = refinedDepth
        self.width = width
        self.height = height
        self.usedMatteBoundaryPreservation = usedMatteBoundaryPreservation
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

private struct JointBilateralUniforms {
    var guideWidth: UInt32
    var guideHeight: UInt32
    var depthWidth: UInt32
    var depthHeight: UInt32
    var radius: Int32
    var sigmaSpatial: Float
    var sigmaColor: Float
    var sigmaMatte: Float
    var hasMatte: UInt32
}

/// Actor performing edge-aware joint-bilateral depth upsampling and refinement guided by RGB color
/// and optional portrait/hair mattes on Metal GPU with deterministic CPU fallback.
public actor JointBilateralDepthRefiner {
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

    /// Refines and upsamples `rawDepth` to match `guideWidth x guideHeight` while preserving sharp color
    /// and subject-matte edges.
    public func refine(
        guideRGBABytes: [UInt8],
        guideWidth: Int,
        guideHeight: Int,
        rawDepth: [Float],
        depthWidth: Int,
        depthHeight: Int,
        subjectMatteBytes: [UInt8]? = nil,
        config: JointBilateralDepthConfig = JointBilateralDepthConfig(),
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> RefinedDepthMapResult {
        if Task.isCancelled { throw MetalProcessingError.cancelled }
        if thermalState == .critical { throw MetalProcessingError.thermalThrottled }
        guard guideWidth > 0, guideHeight > 0, depthWidth > 0, depthHeight > 0 else {
            throw MetalProcessingError.invalidDimensions(width: guideWidth, height: guideHeight)
        }
        guard guideRGBABytes.count == guideWidth * guideHeight * 4 else {
            throw MetalProcessingError.invalidInputBufferLength(expected: guideWidth * guideHeight * 4, actual: guideRGBABytes.count)
        }
        guard rawDepth.count == depthWidth * depthHeight else {
            throw MetalProcessingError.invalidInputBufferLength(expected: depthWidth * depthHeight, actual: rawDepth.count)
        }

        let validMatte: [UInt8]? = (subjectMatteBytes?.count == guideWidth * guideHeight) ? subjectMatteBytes : nil
        let start = ContinuousClock.now

        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let pipeline = try registry.pipelineState(for: MetalKernelName.jointBilateralDepth.rawValue)
                let outDepth = try executeOnGPU(
                    guideRGBA: guideRGBABytes,
                    guideW: guideWidth,
                    guideH: guideHeight,
                    rawDepth: rawDepth,
                    depthW: depthWidth,
                    depthH: depthHeight,
                    matte: validMatte,
                    config: config,
                    pipeline: pipeline,
                    queue: queue,
                    pool: pool
                )
                return RefinedDepthMapResult(
                    refinedDepth: outDepth,
                    width: guideWidth,
                    height: guideHeight,
                    usedMatteBoundaryPreservation: validMatte != nil,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                let cpuDepth = Self.executeOnCPU(
                    guideRGBA: guideRGBABytes,
                    guideW: guideWidth,
                    guideH: guideHeight,
                    rawDepth: rawDepth,
                    depthW: depthWidth,
                    depthH: depthHeight,
                    matte: validMatte,
                    config: config
                )
                return RefinedDepthMapResult(
                    refinedDepth: cpuDepth,
                    width: guideWidth,
                    height: guideHeight,
                    usedMatteBoundaryPreservation: validMatte != nil,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let cpuDepth = Self.executeOnCPU(
            guideRGBA: guideRGBABytes,
            guideW: guideWidth,
            guideH: guideHeight,
            rawDepth: rawDepth,
            depthW: depthWidth,
            depthH: depthHeight,
            matte: validMatte,
            config: config
        )
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return RefinedDepthMapResult(
            refinedDepth: cpuDepth,
            width: guideWidth,
            height: guideHeight,
            usedMatteBoundaryPreservation: validMatte != nil,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    // MARK: - GPU Path

    private func executeOnGPU(
        guideRGBA: [UInt8],
        guideW: Int,
        guideH: Int,
        rawDepth: [Float],
        depthW: Int,
        depthH: Int,
        matte: [UInt8]?,
        config: JointBilateralDepthConfig,
        pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [Float] {
        let guideTex = try pool.acquireTexture(width: guideW, height: guideH, pixelFormat: .rgba8Unorm, usage: [.shaderRead])
        let depthTex = try pool.acquireTexture(width: depthW, height: depthH, pixelFormat: .r32Float, usage: [.shaderRead])
        let matteTex = try pool.acquireTexture(width: guideW, height: guideH, pixelFormat: .r8Unorm, usage: [.shaderRead])
        let outTex = try pool.acquireTexture(width: guideW, height: guideH, pixelFormat: .r32Float, usage: [.shaderWrite])
        defer {
            pool.recycleTexture(guideTex)
            pool.recycleTexture(depthTex)
            pool.recycleTexture(matteTex)
            pool.recycleTexture(outTex)
        }

        guideRGBA.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                guideTex.replace(region: MTLRegionMake2D(0, 0, guideW, guideH), mipmapLevel: 0, withBytes: base, bytesPerRow: guideW * 4)
            }
        }
        rawDepth.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                depthTex.replace(region: MTLRegionMake2D(0, 0, depthW, depthH), mipmapLevel: 0, withBytes: base, bytesPerRow: depthW * 4)
            }
        }
        let matteBytes = matte ?? [UInt8](repeating: 0, count: guideW * guideH)
        matteBytes.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                matteTex.replace(region: MTLRegionMake2D(0, 0, guideW, guideH), mipmapLevel: 0, withBytes: base, bytesPerRow: guideW)
            }
        }

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create joint-bilateral command buffer.")
        }

        var uniforms = JointBilateralUniforms(
            guideWidth: UInt32(guideW),
            guideHeight: UInt32(guideH),
            depthWidth: UInt32(depthW),
            depthHeight: UInt32(depthH),
            radius: Int32(config.radius),
            sigmaSpatial: config.sigmaSpatial,
            sigmaColor: config.sigmaColor,
            sigmaMatte: config.sigmaMatte,
            hasMatte: matte != nil ? 1 : 0
        )
        enc.setComputePipelineState(pipeline)
        enc.setTexture(guideTex, index: 0)
        enc.setTexture(depthTex, index: 1)
        enc.setTexture(matteTex, index: 2)
        enc.setTexture(outTex, index: 3)
        enc.setBytes(&uniforms, length: MemoryLayout<JointBilateralUniforms>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pipeline, width: guideW, height: guideH)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw MetalProcessingError.commandBufferFailed(err.localizedDescription) }

        var out = [Float](repeating: 0.0, count: guideW * guideH)
        out.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outTex.getBytes(base, bytesPerRow: guideW * 4, from: MTLRegionMake2D(0, 0, guideW, guideH), mipmapLevel: 0)
            }
        }
        return out
    }

    // MARK: - Deterministic CPU Path

    private static func sampleDepthBilinear(
        _ depth: [Float],
        u: Float,
        v: Float,
        dw: Int,
        dh: Int
    ) -> Float {
        let fx = min(max(u * Float(dw) - 0.5, 0.0), Float(dw - 1))
        let fy = min(max(v * Float(dh) - 0.5, 0.0), Float(dh - 1))
        let x0 = Int(floor(fx))
        let y0 = Int(floor(fy))
        let x1 = min(x0 + 1, dw - 1)
        let y1 = min(y0 + 1, dh - 1)
        let tx = fx - Float(x0)
        let ty = fy - Float(y0)

        let d00 = depth[y0 * dw + x0]
        let d10 = depth[y0 * dw + x1]
        let d01 = depth[y1 * dw + x0]
        let d11 = depth[y1 * dw + x1]
        let samples: [(Float, Float)] = [
            (d00, (1.0 - tx) * (1.0 - ty)),
            (d10, tx * (1.0 - ty)),
            (d01, (1.0 - tx) * ty),
            (d11, tx * ty)
        ]
        var valSum: Float = 0.0
        var wSum: Float = 0.0
        for (val, w) in samples where val.isFinite && val > 1e-5 {
            valSum += val * w
            wSum += w
        }
        return wSum > 1e-6 ? (valSum / wSum) : Float.nan
    }

    private static func executeOnCPU(
        guideRGBA: [UInt8],
        guideW: Int,
        guideH: Int,
        rawDepth: [Float],
        depthW: Int,
        depthH: Int,
        matte: [UInt8]?,
        config: JointBilateralDepthConfig
    ) -> [Float] {
        let invTwoSpatialSq = 1.0 / max(2.0 * config.sigmaSpatial * config.sigmaSpatial, 1e-4)
        let invTwoColorSq = 1.0 / max(2.0 * config.sigmaColor * config.sigmaColor, 1e-4)
        let invTwoMatteSq = 1.0 / max(2.0 * config.sigmaMatte * config.sigmaMatte, 1e-4)
        let r = config.radius

        var out = [Float](repeating: 0.0, count: guideW * guideH)
        for cy in 0..<guideH {
            for cx in 0..<guideW {
                let cBase = (cy * guideW + cx) * 4
                let cr = Float(guideRGBA[cBase]) / 255.0
                let cg = Float(guideRGBA[cBase + 1]) / 255.0
                let cb = Float(guideRGBA[cBase + 2]) / 255.0
                let cm: Float = matte.map { Float($0[cy * guideW + cx]) / 255.0 } ?? 0.0

                var sumD: Float = 0.0
                var sumW: Float = 0.0

                for dy in -r...r {
                    let ny = min(max(cy + dy, 0), guideH - 1)
                    let v = (Float(ny) + 0.5) / Float(guideH)
                    for dx in -r...r {
                        let nx = min(max(cx + dx, 0), guideW - 1)
                        let u = (Float(nx) + 0.5) / Float(guideW)

                        let nBase = (ny * guideW + nx) * 4
                        let dr = Float(guideRGBA[nBase]) / 255.0 - cr
                        let dg = Float(guideRGBA[nBase + 1]) / 255.0 - cg
                        let db = Float(guideRGBA[nBase + 2]) / 255.0 - cb

                        let spatialW = exp(-Float(dx * dx + dy * dy) * invTwoSpatialSq)
                        let colorW = exp(-(dr * dr + dg * dg + db * db) * invTwoColorSq)
                        var matteW: Float = 1.0
                        if let m = matte {
                            let md = Float(m[ny * guideW + nx]) / 255.0 - cm
                            matteW = exp(-(md * md) * invTwoMatteSq)
                        }

                        let dVal = sampleDepthBilinear(rawDepth, u: u, v: v, dw: depthW, dh: depthH)
                        guard dVal.isFinite && dVal > 1e-5 else { continue }
                        let w = spatialW * colorW * matteW
                        sumD += dVal * w
                        sumW += w
                    }
                }
                out[cy * guideW + cx] = sumW > 1e-6 ? (sumD / sumW) : 0.0
            }
        }
        return out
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
