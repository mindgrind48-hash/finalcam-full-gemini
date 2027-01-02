import Foundation
@preconcurrency import Metal

/// Configuration for physically modeled optical bokeh rendering.
public struct OpticalBokehRenderConfig: Sendable, Equatable, Codable {
    public var psfParameters: OpticalBokehPSFParameters
    public var maxBlurRadiusPixels: Int
    public var specularBoost: Float

    public init(
        profile: OpticalBokehProfile = .planar,
        maxBlurRadiusPixels: Int = 8,
        specularBoost: Float = 1.25
    ) {
        self.psfParameters = profile.defaultPSFParameters
        self.maxBlurRadiusPixels = min(max(maxBlurRadiusPixels, 1), 64)
        self.specularBoost = min(max(specularBoost.isFinite ? specularBoost : 1.25, 0.0), 4.0)
    }

    public init(
        psfParameters: OpticalBokehPSFParameters,
        maxBlurRadiusPixels: Int = 8,
        specularBoost: Float = 1.25
    ) {
        self.psfParameters = psfParameters
        self.maxBlurRadiusPixels = min(max(maxBlurRadiusPixels, 1), 64)
        self.specularBoost = min(max(specularBoost.isFinite ? specularBoost : 1.25, 0.0), 4.0)
    }
}

/// Result of an optical bokeh render pass, reporting the active profile and actual GPU/CPU execution path.
public struct OpticalBokehRenderResult: Sendable, Equatable {
    public let rgbaFloat: [Float]
    public let width: Int
    public let height: Int
    public let profile: OpticalBokehProfile
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        profile: OpticalBokehProfile,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.rgbaFloat = rgbaFloat
        self.width = width
        self.height = height
        self.profile = profile
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

private struct OpticalBokehUniforms {
    var width: UInt32
    var height: UInt32
    var profileIndex: UInt32
    var maxRadius: Int32
    var bladeCount: Int32
    var bladeCurvature: Float
    var anamorphicSqueeze: Float
    var apodizationPower: Float
    var swirlStrength: Float
    var centralObstructionRatio: Float
    var flareStreakStrength: Float
    var flareThreshold: Float
    var apertureRotationRadians: Float
    var specularBoost: Float
}

/// Renders depth-guided optical bokeh using physically configurable PSF kernels on Metal GPU
/// with a mathematically matched CPU fallback when Metal is unavailable.
public actor OpticalBokehEngine {
    public let capabilities: MetalCapabilities

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?
    private let psfGenerator = OpticalBokehPSFGenerator()

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        self.device = device
        self.capabilities = MetalCapabilities.detect(from: device)
        if let device {
            self.commandQueue = device.makeCommandQueue()
            self.shaderRegistry = MetalShaderRegistry(device: device)
        } else {
            self.commandQueue = nil
            self.shaderRegistry = nil
        }
    }

    /// Renders optical bokeh onto an interleaved linear RGBA Float32 image (`count == width * height * 4`)
    /// driven by a normalized `[0, 1]` Circle-of-Confusion map (`count == width * height`).
    public func renderBokeh(
        rgbaFloat: [Float],
        cocMap: [Float],
        width: Int,
        height: Int,
        config: OpticalBokehRenderConfig = OpticalBokehRenderConfig(),
        preferGPU: Bool = true
    ) -> OpticalBokehRenderResult {
        let startClock = ContinuousClock.now
        let pixelCount = width * height
        guard width > 0, height > 0,
              rgbaFloat.count == pixelCount * 4,
              cocMap.count == pixelCount else {
            let elapsed = elapsedMilliseconds(since: startClock)
            return OpticalBokehRenderResult(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                profile: config.psfParameters.profile,
                executionPath: .coreImageCPUFallback(reason: "Invalid dimensions or input buffer length"),
                measuredMilliseconds: elapsed
            )
        }

        if preferGPU,
           let gpuResult = tryRenderOnGPU(
               rgbaFloat: rgbaFloat,
               cocMap: cocMap,
               width: width,
               height: height,
               config: config
           ) {
            let elapsed = elapsedMilliseconds(since: startClock)
            return OpticalBokehRenderResult(
                rgbaFloat: gpuResult,
                width: width,
                height: height,
                profile: config.psfParameters.profile,
                executionPath: .metalGPU,
                measuredMilliseconds: elapsed
            )
        }

        let cpuResult = renderOnCPU(
            rgbaFloat: rgbaFloat,
            cocMap: cocMap,
            width: width,
            height: height,
            config: config
        )
        let elapsed = elapsedMilliseconds(since: startClock)
        return OpticalBokehRenderResult(
            rgbaFloat: cpuResult,
            width: width,
            height: height,
            profile: config.psfParameters.profile,
            executionPath: .coreImageCPUFallback(reason: preferGPU ? "Metal GPU pipeline unavailable; executed on CPU fallback" : "CPU fallback requested"),
            measuredMilliseconds: elapsed
        )
    }

    private func tryRenderOnGPU(
        rgbaFloat: [Float],
        cocMap: [Float],
        width: Int,
        height: Int,
        config: OpticalBokehRenderConfig
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let shaderRegistry,
              let pipeline = try? shaderRegistry.pipelineState(for: MetalKernelName.opticalBokehConvolve.rawValue) else {
            return nil
        }

        let pixelCount = width * height
        let rgbaBytes = pixelCount * 4 * MemoryLayout<Float>.stride
        let cocBytes = pixelCount * MemoryLayout<Float>.stride

        guard let inBuffer = device.makeBuffer(bytes: rgbaFloat, length: rgbaBytes, options: .storageModeShared),
              let cocBuffer = device.makeBuffer(bytes: cocMap, length: cocBytes, options: .storageModeShared),
              let outBuffer = device.makeBuffer(length: rgbaBytes, options: .storageModeShared),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        let p = config.psfParameters
        var uniforms = OpticalBokehUniforms(
            width: UInt32(width),
            height: UInt32(height),
            profileIndex: p.profile.shaderProfileIndex,
            maxRadius: Int32(config.maxBlurRadiusPixels),
            bladeCount: Int32(p.bladeCount),
            bladeCurvature: p.bladeCurvature,
            anamorphicSqueeze: p.anamorphicSqueeze,
            apodizationPower: p.apodizationPower,
            swirlStrength: p.swirlStrength,
            centralObstructionRatio: p.centralObstructionRatio,
            flareStreakStrength: p.flareStreakStrength,
            flareThreshold: p.flareThreshold,
            apertureRotationRadians: p.apertureRotationRadians,
            specularBoost: config.specularBoost
        )

        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(inBuffer, offset: 0, index: 0)
        encoder.setBuffer(cocBuffer, offset: 0, index: 1)
        encoder.setBuffer(outBuffer, offset: 0, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<OpticalBokehUniforms>.stride, index: 3)

        let tgWidth = max(1, min(pipeline.threadExecutionWidth, 16))
        let tgHeight = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / tgWidth, 16))
        let threadsPerGroup = MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        if capabilities.supportsNonUniformThreadgroups {
            let gridSize = MTLSize(width: width, height: height, depth: 1)
            encoder.dispatchThreads(gridSize, threadsPerThreadgroup: threadsPerGroup)
        } else {
            let groups = MTLSize(
                width: (width + tgWidth - 1) / tgWidth,
                height: (height + tgHeight - 1) / tgHeight,
                depth: 1
            )
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threadsPerGroup)
        }
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else {
            return nil
        }

        let outPtr = outBuffer.contents().bindMemory(to: Float.self, capacity: pixelCount * 4)
        return Array(UnsafeBufferPointer(start: outPtr, count: pixelCount * 4))
    }

    private func renderOnCPU(
        rgbaFloat: [Float],
        cocMap: [Float],
        width: Int,
        height: Int,
        config: OpticalBokehRenderConfig
    ) -> [Float] {
        var output = rgbaFloat
        let p = config.psfParameters
        let maxR = config.maxBlurRadiusPixels
        let invW = 1.0 / Float(max(width, 1))
        let invH = 1.0 / Float(max(height, 1))

        for y in 0..<height {
            let frameY = (Float(y) + 0.5) * invH
            for x in 0..<width {
                let cIdx = y * width + x
                let centerCoC = min(max(cocMap[cIdx].isFinite ? cocMap[cIdx] : 0.0, 0.0), 1.0)
                let baseOut = cIdx * 4

                if centerCoC < 0.015 || maxR < 1 {
                    continue
                }

                let blurRadius = max(1.0, centerCoC * Float(maxR))
                let iRadius = max(1, min(maxR, Int(ceil(blurRadius))))
                let frameX = (Float(x) + 0.5) * invW

                var accR: Float = 0.0
                var accG: Float = 0.0
                var accB: Float = 0.0
                var wSum: Float = 0.0

                for dy in -iRadius...iRadius {
                    let ny = min(max(y + dy, 0), height - 1)
                    let v = Float(dy) / blurRadius
                    for dx in -iRadius...iRadius {
                        let nx = min(max(x + dx, 0), width - 1)
                        let u = Float(dx) / blurRadius
                        let psfW = psfGenerator.evaluatePSFWeight(
                            u: u,
                            v: v,
                            frameX: frameX,
                            frameY: frameY,
                            parameters: p
                        )
                        if psfW <= 1e-5 { continue }

                        let nIdx = ny * width + nx
                        let nCoC = min(max(cocMap[nIdx].isFinite ? cocMap[nIdx] : 0.0, 0.0), 1.0)
                        let gateLo = centerCoC * 0.20
                        let gateHi = centerCoC * 0.55
                        let gateDenom = max(gateHi - gateLo, 1e-5)
                        let gateT = min(max((nCoC - gateLo) / gateDenom, 0.0), 1.0)
                        let cocGate: Float = gateT * gateT * (3.0 - 2.0 * gateT)
                        let sBase = nIdx * 4
                        let r = rgbaFloat[sBase]
                        let g = rgbaFloat[sBase + 1]
                        let b = rgbaFloat[sBase + 2]
                        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        let specWeight = 1.0 + config.specularBoost * max(0.0, luma - 0.75)
                        let w = psfW * cocGate * specWeight
                        accR += r * w
                        accG += g * w
                        accB += b * w
                        wSum += w
                    }
                }

                var outR = wSum > 1e-6 ? accR / wSum : rgbaFloat[baseOut]
                var outG = wSum > 1e-6 ? accG / wSum : rgbaFloat[baseOut + 1]
                var outB = wSum > 1e-6 ? accB / wSum : rgbaFloat[baseOut + 2]

                if p.flareStreakStrength > 0.01 {
                    let streakRadius = min(maxR * 2, 20)
                    var flareR: Float = 0.0
                    var flareG: Float = 0.0
                    var flareB: Float = 0.0
                    var flareNorm: Float = 0.0
                    for sx in -streakRadius...streakRadius {
                        let nx = min(max(x + sx, 0), width - 1)
                        let nIdx = y * width + nx
                        let nCoC = min(max(cocMap[nIdx].isFinite ? cocMap[nIdx] : 0.0, 0.0), 1.0)
                        let sBase = nIdx * 4
                        let sr = rgbaFloat[sBase]
                        let sg = rgbaFloat[sBase + 1]
                        let sb = rgbaFloat[sBase + 2]
                        let luma = 0.2126 * sr + 0.7152 * sg + 0.0722 * sb
                        let excess = max(0.0, luma - p.flareThreshold)
                        let distNorm = abs(Float(sx)) / Float(max(streakRadius, 1))
                        let decay = exp(-distNorm * 2.4)
                        if excess > 0.0 && nCoC > 0.1 {
                            let f = excess * decay * nCoC
                            flareR += sr * f
                            flareG += sg * f
                            flareB += sb * f
                        }
                        flareNorm += decay
                    }
                    if flareNorm > 1e-5 {
                        outR += (flareR / flareNorm) * p.flareStreakStrength * 0.72
                        outG += (flareG / flareNorm) * p.flareStreakStrength * 0.88
                        outB += (flareB / flareNorm) * p.flareStreakStrength * 1.18
                    }
                }

                output[baseOut] = outR
                output[baseOut + 1] = outG
                output[baseOut + 2] = outB
                output[baseOut + 3] = rgbaFloat[baseOut + 3]
            }
        }

        return output
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) * 1000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
