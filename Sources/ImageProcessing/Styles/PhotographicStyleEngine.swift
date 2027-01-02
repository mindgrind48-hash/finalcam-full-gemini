import Foundation
@preconcurrency import Metal

private struct PhotographicStyleUniforms {
    var width: UInt32
    var height: UInt32
    var presetIndex: UInt32
    var tone: Float
    var color: Float
    var paletteIntensity: Float
    var protectSkinUndertones: UInt32
}

/// Clean-room 3-axis photographic style engine running on Metal GPU (`PhotographicStyleKernels.metal`)
/// with a mathematically matched CPU reference fallback.
public actor PhotographicStyleEngine {
    public let capabilities: MetalCapabilities

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?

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

    /// Applies non-destructive 3-axis photographic style grading to an interleaved linear/sRGB RGBA Float32 buffer.
    public func applyStyle(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: PhotographicStyleParameters,
        preferGPU: Bool = true
    ) -> PhotographicStyleRenderResult {
        let startClock = ContinuousClock.now
        let pixelCount = width * height

        guard width > 0, height > 0, rgbaFloat.count == pixelCount * 4 else {
            return PhotographicStyleRenderResult(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                parameters: parameters,
                executionPath: .coreImageCPUFallback(reason: "Invalid dimensions or RGBA buffer length"),
                measuredMilliseconds: elapsedMilliseconds(since: startClock)
            )
        }

        if !parameters.isEffectivelyActive {
            return PhotographicStyleRenderResult(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                parameters: parameters,
                executionPath: .coreImageCPUFallback(reason: "Style intensity is zero (neutral passthrough)"),
                measuredMilliseconds: elapsedMilliseconds(since: startClock)
            )
        }

        if preferGPU,
           let gpuOut = tryRenderOnGPU(
               rgbaFloat: rgbaFloat,
               width: width,
               height: height,
               parameters: parameters
           ) {
            return PhotographicStyleRenderResult(
                rgbaFloat: gpuOut,
                width: width,
                height: height,
                parameters: parameters,
                executionPath: .metalGPU,
                measuredMilliseconds: elapsedMilliseconds(since: startClock)
            )
        }

        let cpuOut = renderOnCPU(
            rgbaFloat: rgbaFloat,
            width: width,
            height: height,
            parameters: parameters
        )
        return PhotographicStyleRenderResult(
            rgbaFloat: cpuOut,
            width: width,
            height: height,
            parameters: parameters,
            executionPath: .coreImageCPUFallback(reason: preferGPU ? "Metal GPU pipeline unavailable; executed on CPU fallback" : "CPU fallback requested"),
            measuredMilliseconds: elapsedMilliseconds(since: startClock)
        )
    }

    private func tryRenderOnGPU(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: PhotographicStyleParameters
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let shaderRegistry,
              let pipeline = try? shaderRegistry.pipelineState(for: MetalKernelName.photographicStyleGrade.rawValue) else {
            return nil
        }

        let pixelCount = width * height
        let byteCount = pixelCount * 4 * MemoryLayout<Float>.stride
        guard let inBuf = device.makeBuffer(bytes: rgbaFloat, length: byteCount, options: .storageModeShared),
              let outBuf = device.makeBuffer(length: byteCount, options: .storageModeShared),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = PhotographicStyleUniforms(
            width: UInt32(width),
            height: UInt32(height),
            presetIndex: parameters.preset.shaderPresetIndex,
            tone: Float(parameters.tone),
            color: Float(parameters.color),
            paletteIntensity: Float(parameters.paletteIntensity),
            protectSkinUndertones: parameters.protectSkinUndertones ? 1 : 0
        )

        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(inBuf, offset: 0, index: 0)
        encoder.setBuffer(outBuf, offset: 0, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<PhotographicStyleUniforms>.stride, index: 2)

        let tgW = max(1, min(pipeline.threadExecutionWidth, 16))
        let tgH = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / tgW, 16))
        let tg = MTLSize(width: tgW, height: tgH, depth: 1)
        if capabilities.supportsNonUniformThreadgroups {
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: tg)
        } else {
            encoder.dispatchThreadgroups(MTLSize(width: (width + tgW - 1) / tgW, height: (height + tgH - 1) / tgH, depth: 1), threadsPerThreadgroup: tg)
        }
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        let ptr = outBuf.contents().bindMemory(to: Float.self, capacity: pixelCount * 4)
        return Array(UnsafeBufferPointer(start: ptr, count: pixelCount * 4))
    }

    private func renderOnCPU(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: PhotographicStyleParameters
    ) -> [Float] {
        let pixelCount = width * height
        var out = rgbaFloat
        let intensity = min(max(Float(parameters.paletteIntensity), 0.0), 1.0)
        let tone = Float(parameters.tone)
        let color = Float(parameters.color)
        let presetIdx = parameters.preset.shaderPresetIndex

        let toneGamma = pow(2.0, -tone * 0.48)
        var contrast: Float = 1.0 - tone * 0.14
        if presetIdx == 3 {
            contrast += 0.14
        } else if presetIdx == 5 {
            contrast -= 0.10
        } else if presetIdx == 8 {
            contrast += 0.24
        }

        for i in 0..<pixelCount {
            let idx = i * 4
            let sr = max(rgbaFloat[idx], 0.0)
            let sg = max(rgbaFloat[idx + 1], 0.0)
            let sb = max(rgbaFloat[idx + 2], 0.0)

            var gr = max((pow(min(max(sr, 0.0), 4.0), toneGamma) - 0.5) * contrast + 0.5, 0.0)
            var gg = max((pow(min(max(sg, 0.0), 4.0), toneGamma) - 0.5) * contrast + 0.5, 0.0)
            var gb = max((pow(min(max(sb, 0.0), 4.0), toneGamma) - 0.5) * contrast + 0.5, 0.0)

            if presetIdx == 5 {
                gr = gr * 0.96 + 0.025
                gg = gg * 0.96 + 0.025
                gb = gb * 0.96 + 0.025
            }

            if presetIdx == 7 || presetIdx == 8 {
                let mono: Float = (presetIdx == 7)
                    ? (0.299 * gr + 0.587 * gg + 0.114 * gb)
                    : (0.36 * gr + 0.54 * gg + 0.10 * gb)
                gr = mono
                gg = mono
                gb = mono
            } else {
                let skinWeight: Float = parameters.protectSkinUndertones ? Self.skinHueWeight(r: sr, g: sg, b: sb) : 0.0
                let chromaProtection = 1.0 - 0.60 * skinWeight

                let luma = 0.2126 * gr + 0.7152 * gg + 0.0722 * gb
                var satGain = 1.0 + color * 0.42 * chromaProtection
                if presetIdx == 6 {
                    satGain += 0.15 * chromaProtection
                }
                gr = max(luma + (gr - luma) * satGain, 0.0)
                gg = max(luma + (gg - luma) * satGain, 0.0)
                gb = max(luma + (gb - luma) * satGain, 0.0)

                var warmth = color * 0.06 * chromaProtection
                if presetIdx == 1 {
                    warmth += 0.045 * chromaProtection
                } else if presetIdx == 2 {
                    warmth -= 0.045 * chromaProtection
                } else if presetIdx == 4 {
                    warmth += 0.020 * chromaProtection
                }

                gr = max(gr * (1.0 + warmth), 0.0)
                gb = max(gb * (1.0 - warmth), 0.0)
            }

            out[idx] = max(sr + (gr - sr) * intensity, 0.0)
            out[idx + 1] = max(sg + (gg - sg) * intensity, 0.0)
            out[idx + 2] = max(sb + (gb - sb) * intensity, 0.0)
            out[idx + 3] = rgbaFloat[idx + 3]
        }

        return out
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private static func skinHueWeight(r: Float, g: Float, b: Float) -> Float {
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        guard luma >= 0.05 && luma <= 0.96 else { return 0.0 }
        let rgDiff = r - g
        let gbDiff = g - b
        let wWarm = smoothstep(0.01, 0.08, rgDiff) * smoothstep(-0.02, 0.06, gbDiff)
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0.0
        let wSat = smoothstep(0.08, 0.20, sat) * (1.0 - smoothstep(0.58, 0.78, sat))
        return min(max(wWarm * wSat, 0.0), 1.0)
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) * 1000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
