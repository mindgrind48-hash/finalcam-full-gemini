import Foundation
@preconcurrency import Metal

private struct ToneMapUniforms {
    var width: UInt32
    var height: UInt32
    var mode: UInt32
    var exposureOffsetEV: Float
    var midGrayPivot: Float
    var contrastSlope: Float
    var saturation: Float
}

private struct Lanczos2Uniforms {
    var srcWidth: UInt32
    var srcHeight: UInt32
    var dstWidth: UInt32
    var dstHeight: UInt32
}

private struct RLStepUniforms {
    var width: UInt32
    var height: UInt32
    var damping: Float
    var maxRatioClamp: Float
}

/// Professional HDR tone-mapping, Lanczos-2 supersampling, and 2-iteration damped Richardson-Lucy
/// deconvolution actor with Metal GPU execution and deterministic CPU fallback.
public actor ToneMappingEngine {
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

    /// Tone-maps an unbounded linear HDR RGB float buffer (`width * height * 3`) into display RGBA8
    /// using AgX-inspired or Log-Logistic Sigmoid curves.
    public func toneMap(
        linearRGBFloats: [Float],
        width: Int,
        height: Int,
        config: ToneMappingConfiguration = ToneMappingConfiguration(),
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> ToneMappedImageResult {
        if Task.isCancelled { throw MetalProcessingError.cancelled }
        if thermalState == .critical { throw MetalProcessingError.thermalThrottled }
        guard width > 0, height > 0 else {
            throw MetalProcessingError.invalidDimensions(width: width, height: height)
        }
        let expected = width * height * 3
        guard linearRGBFloats.count == expected else {
            throw MetalProcessingError.invalidInputBufferLength(expected: expected, actual: linearRGBFloats.count)
        }

        let start = ContinuousClock.now
        var currentRGBA: [UInt8]
        var currentW = width
        var currentH = height
        var execPath: MetalExecutionPath

        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let pipeline = try registry.pipelineState(for: MetalKernelName.tonemapHDR.rawValue)
                currentRGBA = try executeToneMapOnGPU(
                    linearRGB: linearRGBFloats,
                    width: width,
                    height: height,
                    config: config,
                    pipeline: pipeline,
                    queue: queue,
                    pool: pool
                )
                execPath = .metalGPU
            } catch {
                currentRGBA = Self.executeToneMapOnCPU(linearRGB: linearRGBFloats, width: width, height: height, config: config)
                execPath = .coreImageCPUFallback(reason: error.localizedDescription)
            }
        } else {
            currentRGBA = Self.executeToneMapOnCPU(linearRGB: linearRGBFloats, width: width, height: height, config: config)
            let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
            execPath = .coreImageCPUFallback(reason: reason)
        }

        // Honor 48 MP -> 24 MP Lanczos-2 supersampling when configured
        let resolved = ToneMappingConfiguration.resolveSupersampledDimensions(
            sourceWidth: currentW,
            sourceHeight: currentH,
            enable48To24MP: config.enable48To24MPSupersampling
        )
        var didSupersample = false
        if resolved.didSupersample {
            let resampled = try lanczos2Resample(
                rgbaBytes: currentRGBA,
                srcWidth: currentW,
                srcHeight: currentH,
                dstWidth: resolved.width,
                dstHeight: resolved.height,
                thermalState: thermalState
            )
            currentRGBA = resampled.rgbaBytes
            currentW = resampled.width
            currentH = resampled.height
            didSupersample = true
        }

        // Honor 2-iteration damped Richardson-Lucy deconvolution when configured
        var rlIterations = 0
        if config.enableDeconvolution {
            let sharpened = try dampedRichardsonLucy2Iterations(
                rgbaBytes: currentRGBA,
                width: currentW,
                height: currentH,
                damping: config.deconvolutionDamping,
                thermalState: thermalState
            )
            currentRGBA = sharpened.rgbaBytes
            rlIterations = sharpened.deconvolutionIterations
        }

        return ToneMappedImageResult(
            rgbaBytes: currentRGBA,
            width: currentW,
            height: currentH,
            curve: config.curve,
            didSupersample: didSupersample,
            deconvolutionIterations: rlIterations,
            executionPath: execPath,
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    /// Resamples an RGBA8 image using a normalized 2-lobe Lanczos-2 filter (supports 48 MP -> 24 MP supersampling).
    public func lanczos2Resample(
        rgbaBytes: [UInt8],
        srcWidth: Int,
        srcHeight: Int,
        dstWidth: Int,
        dstHeight: Int,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> ToneMappedImageResult {
        if Task.isCancelled { throw MetalProcessingError.cancelled }
        if thermalState == .critical { throw MetalProcessingError.thermalThrottled }
        guard srcWidth > 0, srcHeight > 0, dstWidth > 0, dstHeight > 0 else {
            throw MetalProcessingError.invalidDimensions(width: dstWidth, height: dstHeight)
        }
        let expected = srcWidth * srcHeight * 4
        guard rgbaBytes.count == expected else {
            throw MetalProcessingError.invalidInputBufferLength(expected: expected, actual: rgbaBytes.count)
        }

        let start = ContinuousClock.now
        let didSupersample = (dstWidth != srcWidth || dstHeight != srcHeight)

        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let pipeline = try registry.pipelineState(for: MetalKernelName.lanczos2Resample.rawValue)
                let outBytes = try executeLanczos2OnGPU(
                    rgbaBytes: rgbaBytes,
                    srcW: srcWidth,
                    srcH: srcHeight,
                    dstW: dstWidth,
                    dstH: dstHeight,
                    pipeline: pipeline,
                    queue: queue,
                    pool: pool
                )
                return ToneMappedImageResult(
                    rgbaBytes: outBytes,
                    width: dstWidth,
                    height: dstHeight,
                    curve: .agXInspired,
                    didSupersample: didSupersample,
                    deconvolutionIterations: 0,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                let cpuBytes = Self.executeLanczos2OnCPU(rgbaBytes: rgbaBytes, srcW: srcWidth, srcH: srcHeight, dstW: dstWidth, dstH: dstHeight)
                return ToneMappedImageResult(
                    rgbaBytes: cpuBytes,
                    width: dstWidth,
                    height: dstHeight,
                    curve: .agXInspired,
                    didSupersample: didSupersample,
                    deconvolutionIterations: 0,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let cpuBytes = Self.executeLanczos2OnCPU(rgbaBytes: rgbaBytes, srcW: srcWidth, srcH: srcHeight, dstW: dstWidth, dstH: dstHeight)
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return ToneMappedImageResult(
            rgbaBytes: cpuBytes,
            width: dstWidth,
            height: dstHeight,
            curve: .agXInspired,
            didSupersample: didSupersample,
            deconvolutionIterations: 0,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    /// Runs 2-iteration damped Richardson-Lucy optical deconvolution on an RGBA8 image.
    public func dampedRichardsonLucy2Iterations(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        damping: Float = 0.55,
        maxRatioClamp: Float = 1.6,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> ToneMappedImageResult {
        if Task.isCancelled { throw MetalProcessingError.cancelled }
        if thermalState == .critical { throw MetalProcessingError.thermalThrottled }
        guard width > 0, height > 0 else {
            throw MetalProcessingError.invalidDimensions(width: width, height: height)
        }
        let expected = width * height * 4
        guard rgbaBytes.count == expected else {
            throw MetalProcessingError.invalidInputBufferLength(expected: expected, actual: rgbaBytes.count)
        }

        let start = ContinuousClock.now
        let clampedDamping = min(max(damping, 0.05), 1.0)
        let clampedRatio = min(max(maxRatioClamp, 1.05), 3.0)

        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let pipeline = try registry.pipelineState(for: MetalKernelName.richardsonLucyStep.rawValue)
                let outBytes = try executeRL2OnGPU(
                    rgbaBytes: rgbaBytes,
                    width: width,
                    height: height,
                    damping: clampedDamping,
                    maxRatioClamp: clampedRatio,
                    pipeline: pipeline,
                    queue: queue,
                    pool: pool
                )
                return ToneMappedImageResult(
                    rgbaBytes: outBytes,
                    width: width,
                    height: height,
                    curve: .agXInspired,
                    didSupersample: false,
                    deconvolutionIterations: 2,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                let cpuBytes = Self.executeRL2OnCPU(rgbaBytes: rgbaBytes, width: width, height: height, damping: clampedDamping, maxRatioClamp: clampedRatio)
                return ToneMappedImageResult(
                    rgbaBytes: cpuBytes,
                    width: width,
                    height: height,
                    curve: .agXInspired,
                    didSupersample: false,
                    deconvolutionIterations: 2,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let cpuBytes = Self.executeRL2OnCPU(rgbaBytes: rgbaBytes, width: width, height: height, damping: clampedDamping, maxRatioClamp: clampedRatio)
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return ToneMappedImageResult(
            rgbaBytes: cpuBytes,
            width: width,
            height: height,
            curve: .agXInspired,
            didSupersample: false,
            deconvolutionIterations: 2,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    // MARK: - GPU Paths

    private func executeToneMapOnGPU(
        linearRGB: [Float],
        width: Int,
        height: Int,
        config: ToneMappingConfiguration,
        pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [UInt8] {
        var rgba32 = [Float](repeating: 1.0, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba32[i * 4] = linearRGB[i * 3]
            rgba32[i * 4 + 1] = linearRGB[i * 3 + 1]
            rgba32[i * 4 + 2] = linearRGB[i * 3 + 2]
        }

        let inTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba32Float, usage: [.shaderRead])
        let outTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderWrite])
        defer {
            pool.recycleTexture(inTex)
            pool.recycleTexture(outTex)
        }

        let region = MTLRegionMake2D(0, 0, width, height)
        rgba32.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                inTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 16)
            }
        }

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create tone-mapping command buffer.")
        }

        var uniforms = ToneMapUniforms(
            width: UInt32(width),
            height: UInt32(height),
            mode: config.curve.rawValue,
            exposureOffsetEV: config.exposureOffsetEV,
            midGrayPivot: config.midGrayPivot,
            contrastSlope: config.contrastSlope,
            saturation: config.saturation
        )
        enc.setComputePipelineState(pipeline)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<ToneMapUniforms>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pipeline, width: width, height: height)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw MetalProcessingError.commandBufferFailed(err.localizedDescription) }

        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outTex.getBytes(base, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
            }
        }
        return out
    }

    private func executeLanczos2OnGPU(
        rgbaBytes: [UInt8],
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int,
        pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [UInt8] {
        let inTex = try pool.acquireTexture(width: srcW, height: srcH, pixelFormat: .rgba8Unorm, usage: [.shaderRead])
        let outTex = try pool.acquireTexture(width: dstW, height: dstH, pixelFormat: .rgba8Unorm, usage: [.shaderWrite])
        defer {
            pool.recycleTexture(inTex)
            pool.recycleTexture(outTex)
        }

        rgbaBytes.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                inTex.replace(region: MTLRegionMake2D(0, 0, srcW, srcH), mipmapLevel: 0, withBytes: base, bytesPerRow: srcW * 4)
            }
        }

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create Lanczos-2 command buffer.")
        }

        var uniforms = Lanczos2Uniforms(srcWidth: UInt32(srcW), srcHeight: UInt32(srcH), dstWidth: UInt32(dstW), dstHeight: UInt32(dstH))
        enc.setComputePipelineState(pipeline)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<Lanczos2Uniforms>.stride, index: 0)
        dispatch2D(encoder: enc, pipeline: pipeline, width: dstW, height: dstH)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw MetalProcessingError.commandBufferFailed(err.localizedDescription) }

        var out = [UInt8](repeating: 0, count: dstW * dstH * 4)
        out.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outTex.getBytes(base, bytesPerRow: dstW * 4, from: MTLRegionMake2D(0, 0, dstW, dstH), mipmapLevel: 0)
            }
        }
        return out
    }

    private func executeRL2OnGPU(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        damping: Float,
        maxRatioClamp: Float,
        pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [UInt8] {
        let obsTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderRead])
        let pingTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderRead, .shaderWrite])
        let pongTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderRead, .shaderWrite])
        defer {
            pool.recycleTexture(obsTex)
            pool.recycleTexture(pingTex)
            pool.recycleTexture(pongTex)
        }

        let region = MTLRegionMake2D(0, 0, width, height)
        rgbaBytes.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                obsTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4)
                pingTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4)
            }
        }

        guard let cmd = queue.makeCommandBuffer() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create RL command buffer.")
        }

        var uniforms = RLStepUniforms(width: UInt32(width), height: UInt32(height), damping: damping, maxRatioClamp: maxRatioClamp)

        // Iteration 1: ping -> pong
        if let enc1 = cmd.makeComputeCommandEncoder() {
            enc1.setComputePipelineState(pipeline)
            enc1.setTexture(obsTex, index: 0)
            enc1.setTexture(pingTex, index: 1)
            enc1.setTexture(pongTex, index: 2)
            enc1.setBytes(&uniforms, length: MemoryLayout<RLStepUniforms>.stride, index: 0)
            dispatch2D(encoder: enc1, pipeline: pipeline, width: width, height: height)
            enc1.endEncoding()
        }
        // Iteration 2: pong -> ping
        if let enc2 = cmd.makeComputeCommandEncoder() {
            enc2.setComputePipelineState(pipeline)
            enc2.setTexture(obsTex, index: 0)
            enc2.setTexture(pongTex, index: 1)
            enc2.setTexture(pingTex, index: 2)
            enc2.setBytes(&uniforms, length: MemoryLayout<RLStepUniforms>.stride, index: 0)
            dispatch2D(encoder: enc2, pipeline: pipeline, width: width, height: height)
            enc2.endEncoding()
        }

        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw MetalProcessingError.commandBufferFailed(err.localizedDescription) }

        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                pingTex.getBytes(base, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
            }
        }
        return out
    }

    // MARK: - Deterministic CPU Reference Paths

    static func evaluateAgX(r: Float, g: Float, b: Float, saturation: Float) -> (Float, Float, Float) {
        let cr = max(r, 1e-6 as Float)
        let cg = max(g, 1e-6 as Float)
        let cb = max(b, 1e-6 as Float)

        var ir = 0.842479062253094 * cr + 0.0784335999999992 * cg + 0.0792237451477643 * cb
        var ig = 0.0423282422610123 * cr + 0.878468636469772 * cg + 0.0791661274605434 * cb
        var ib = 0.0423756549057051 * cr + 0.0784336 * cg + 0.879142973793104 * cb

        func encodeAndCurve(_ v: Float) -> Float {
            let lg = min(max(log2(max(v, 1e-6)), -12.47393), 4.026069)
            let x = (lg - (-12.47393)) / (4.026069 - (-12.47393))
            let x2 = x * x
            let x4 = x2 * x2
            return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
        }

        ir = encodeAndCurve(ir)
        ig = encodeAndCurve(ig)
        ib = encodeAndCurve(ib)

        var or = min(max(1.19687900512017 * ir - 0.0980208811401368 * ig - 0.0990297440797205 * ib, 0.0), 1.0)
        var og = min(max(-0.0528968517574562 * ir + 1.15190312990417 * ig - 0.0989611768448433 * ib, 0.0), 1.0)
        var ob = min(max(-0.0529716355144438 * ir - 0.0980434501171241 * ig + 1.15107367264116 * ib, 0.0), 1.0)

        let luma = 0.2126 * or + 0.7152 * og + 0.0722 * ob
        or = min(max(luma + (or - luma) * saturation, 0.0), 1.0)
        og = min(max(luma + (og - luma) * saturation, 0.0), 1.0)
        ob = min(max(luma + (ob - luma) * saturation, 0.0), 1.0)
        return (or, og, ob)
    }

    static func evaluateLogLogistic(
        r: Float,
        g: Float,
        b: Float,
        midGrayPivot: Float,
        contrastSlope: Float,
        saturation: Float
    ) -> (Float, Float, Float) {
        let pr = max(r, 0.0)
        let pg = max(g, 0.0)
        let pb = max(b, 0.0)
        let luma = max(0.2126 * pr + 0.7152 * pg + 0.0722 * pb, 1e-6)
        let lp = pow(luma, contrastSlope)
        let mp = pow(max(midGrayPivot, 1e-4), contrastSlope)
        let mappedLuma = lp / (lp + mp)

        let ratio = mappedLuma / luma
        let sr = pr * ratio
        let sg = pg * ratio
        let sb = pb * ratio
        let desat = min(max(1.0 - 0.25 * mappedLuma * mappedLuma, 0.5), 1.0) * saturation
        let or = min(max(mappedLuma + (sr - mappedLuma) * desat, 0.0), 1.0)
        let og = min(max(mappedLuma + (sg - mappedLuma) * desat, 0.0), 1.0)
        let ob = min(max(mappedLuma + (sb - mappedLuma) * desat, 0.0), 1.0)
        return (or, og, ob)
    }

    private static func executeToneMapOnCPU(
        linearRGB: [Float],
        width: Int,
        height: Int,
        config: ToneMappingConfiguration
    ) -> [UInt8] {
        let gain = pow(2.0, config.exposureOffsetEV)
        var out = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let r = linearRGB[i * 3] * gain
            let g = linearRGB[i * 3 + 1] * gain
            let b = linearRGB[i * 3 + 2] * gain

            let sr: Float
            let sg: Float
            let sb: Float
            switch config.curve {
            case .agXInspired:
                // AgX contrast approximation already outputs display-encoded sRGB values.
                (sr, sg, sb) = evaluateAgX(r: r, g: g, b: b, saturation: config.saturation)
            case .logLogisticSigmoid:
                let (mr, mg, mb) = evaluateLogLogistic(
                    r: r,
                    g: g,
                    b: b,
                    midGrayPivot: config.midGrayPivot,
                    contrastSlope: config.contrastSlope,
                    saturation: config.saturation
                )
                sr = AdvancedHDRAlignment.linearToSRGB(mr)
                sg = AdvancedHDRAlignment.linearToSRGB(mg)
                sb = AdvancedHDRAlignment.linearToSRGB(mb)
            }

            out[i * 4] = UInt8((min(max(sr, 0.0), 1.0) * 255.0).rounded())
            out[i * 4 + 1] = UInt8((min(max(sg, 0.0), 1.0) * 255.0).rounded())
            out[i * 4 + 2] = UInt8((min(max(sb, 0.0), 1.0) * 255.0).rounded())
            out[i * 4 + 3] = 255
        }
        return out
    }

    private static func lanczos2(_ x: Double) -> Double {
        let ax = abs(x)
        if ax < 1e-6 { return 1.0 }
        if ax >= 2.0 { return 0.0 }
        let pix = Double.pi * ax
        let pix2 = pix * 0.5
        return (sin(pix) / pix) * (sin(pix2) / pix2)
    }

    private static func executeLanczos2OnCPU(
        rgbaBytes: [UInt8],
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int
    ) -> [UInt8] {
        let scaleX = Double(srcW) / Double(dstW)
        let scaleY = Double(srcH) / Double(dstH)
        let fScaleX = max(1.0, scaleX)
        let fScaleY = max(1.0, scaleY)

        var out = [UInt8](repeating: 255, count: dstW * dstH * 4)
        for dy in 0..<dstH {
            let srcY = (Double(dy) + 0.5) * scaleY - 0.5
            let minY = max(0, Int(floor(srcY - 2.0 * fScaleY)))
            let maxY = min(srcH - 1, Int(ceil(srcY + 2.0 * fScaleY)))

            for dx in 0..<dstW {
                let srcX = (Double(dx) + 0.5) * scaleX - 0.5
                let minX = max(0, Int(floor(srcX - 2.0 * fScaleX)))
                let maxX = min(srcW - 1, Int(ceil(srcX + 2.0 * fScaleX)))

                var sr = 0.0, sg = 0.0, sb = 0.0, sw = 0.0
                for sy in minY...maxY {
                    let wy = lanczos2((Double(sy) - srcY) / fScaleY)
                    if abs(wy) < 1e-7 { continue }
                    for sx in minX...maxX {
                        let wx = lanczos2((Double(sx) - srcX) / fScaleX)
                        let w = wx * wy
                        let idx = (sy * srcW + sx) * 4
                        sr += Double(rgbaBytes[idx]) * w
                        sg += Double(rgbaBytes[idx + 1]) * w
                        sb += Double(rgbaBytes[idx + 2]) * w
                        sw += w
                    }
                }
                let outIdx = (dy * dstW + dx) * 4
                if sw > 1e-6 {
                    out[outIdx] = UInt8(min(max((sr / sw).rounded(), 0.0), 255.0))
                    out[outIdx + 1] = UInt8(min(max((sg / sw).rounded(), 0.0), 255.0))
                    out[outIdx + 2] = UInt8(min(max((sb / sw).rounded(), 0.0), 255.0))
                }
                out[outIdx + 3] = 255
            }
        }
        return out
    }

    private static func executeRL2OnCPU(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        damping: Float,
        maxRatioClamp: Float
    ) -> [UInt8] {
        let count = width * height * 3
        var obs = [Float](repeating: 0.0, count: count)
        for i in 0..<(width * height) {
            obs[i * 3] = Float(rgbaBytes[i * 4]) / 255.0
            obs[i * 3 + 1] = Float(rgbaBytes[i * 4 + 1]) / 255.0
            obs[i * 3 + 2] = Float(rgbaBytes[i * 4 + 2]) / 255.0
        }
        var est = obs
        let invClamp = 1.0 / maxRatioClamp

        for _ in 0..<2 {
            // Step 1: ratio = obs / (PSF * est)
            var ratioField = [Float](repeating: 1.0, count: count)
            for y in 0..<height {
                let ym = max(y - 1, 0)
                let yp = min(y + 1, height - 1)
                for x in 0..<width {
                    let xm = max(x - 1, 0)
                    let xp = min(x + 1, width - 1)
                    let cBase = (y * width + x) * 3
                    for c in 0..<3 {
                        let blur =
                            est[cBase + c] * 0.25 +
                            (est[(y * width + xm) * 3 + c] + est[(y * width + xp) * 3 + c] +
                             est[(ym * width + x) * 3 + c] + est[(yp * width + x) * 3 + c]) * 0.125 +
                            (est[(ym * width + xm) * 3 + c] + est[(ym * width + xp) * 3 + c] +
                             est[(yp * width + xm) * 3 + c] + est[(yp * width + xp) * 3 + c]) * 0.0625
                        ratioField[cBase + c] = min(max(obs[cBase + c] / max(blur, 1e-4), invClamp), maxRatioClamp)
                    }
                }
            }

            // Step 2: Second blur pass — convolve ratioField with symmetric PSF^T before multiplicative update
            var next = [Float](repeating: 0.0, count: count)
            for y in 0..<height {
                let ym = max(y - 1, 0)
                let yp = min(y + 1, height - 1)
                for x in 0..<width {
                    let xm = max(x - 1, 0)
                    let xp = min(x + 1, width - 1)
                    let cBase = (y * width + x) * 3
                    for c in 0..<3 {
                        let corr =
                            ratioField[cBase + c] * 0.25 +
                            (ratioField[(y * width + xm) * 3 + c] + ratioField[(y * width + xp) * 3 + c] +
                             ratioField[(ym * width + x) * 3 + c] + ratioField[(yp * width + x) * 3 + c]) * 0.125 +
                            (ratioField[(ym * width + xm) * 3 + c] + ratioField[(ym * width + xp) * 3 + c] +
                             ratioField[(yp * width + xm) * 3 + c] + ratioField[(yp * width + xp) * 3 + c]) * 0.0625
                        let update = 1.0 + (corr - 1.0) * damping
                        next[cBase + c] = min(max(est[cBase + c] * update, 0.0), 1.0)
                    }
                }
            }
            est = next
        }

        var out = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            out[i * 4] = UInt8((est[i * 3] * 255.0).rounded())
            out[i * 4 + 1] = UInt8((est[i * 3 + 1] * 255.0).rounded())
            out[i * 4 + 2] = UInt8((est[i * 3 + 2] * 255.0).rounded())
            out[i * 4 + 3] = 255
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
