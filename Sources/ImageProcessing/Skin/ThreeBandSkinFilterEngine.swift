import Foundation
@preconcurrency import Metal

private struct GuidedFilterUniforms {
    var fullWidth: UInt32
    var fullHeight: UInt32
    var subWidth: UInt32
    var subHeight: UInt32
    var radius: Int32
    var epsilon: Float
}

private struct SkinThreeBandUniforms {
    var width: UInt32
    var height: UInt32
    var baseSmoothing: Float
    var blemishReduction: Float
    var poreRetention: Float
    var overallStrength: Float
    var hasProtectionMask: UInt32
}

/// Resolution-independent Three-Band Fast Guided Filter engine (Base, Blemish, Pore)
/// running on Metal GPU (`SkinTexture.metal`) with a mathematically matched CPU fallback.
public actor ThreeBandSkinFilterEngine {
    public let capabilities: MetalCapabilities

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?
    private let scaleMapper = SkinResolutionScaleMapper()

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

    /// Separates an interleaved linear RGBA Float32 image into exact `Base`, `Blemish`, and `Pore` RGB bands
    /// satisfying `Base + Blemish + Pore == Input`.
    public func decomposeThreeBands(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: SkinThreeBandParameters = SkinThreeBandParameters(),
        preferGPU: Bool = true
    ) -> SkinThreeBandDecomposition {
        let profile = scaleMapper.resolve(width: width, height: height, parameters: parameters)
        let pixelCount = width * height
        guard width > 0, height > 0, rgbaFloat.count == pixelCount * 4 else {
            return SkinThreeBandDecomposition(
                baseBand: [],
                blemishBand: [],
                poreBand: [],
                width: width,
                height: height,
                resolvedProfile: profile,
                executionPath: .coreImageCPUFallback(reason: "Invalid dimensions or RGBA buffer length")
            )
        }

        let (fine, finePath) = runFastGuidedFilter(
            rgbaFloat: rgbaFloat,
            width: width,
            height: height,
            subsampleFactor: profile.fineSubsampleFactor,
            subsampledRadius: profile.fineSubsampledRadius,
            epsilon: parameters.fineEpsilon,
            preferGPU: preferGPU
        )

        let (coarse, coarsePath) = runFastGuidedFilter(
            rgbaFloat: rgbaFloat,
            width: width,
            height: height,
            subsampleFactor: profile.coarseSubsampleFactor,
            subsampledRadius: profile.coarseSubsampledRadius,
            epsilon: parameters.coarseEpsilon,
            preferGPU: preferGPU
        )

        var baseBand = [Float](repeating: 0.0, count: pixelCount * 3)
        var blemishBand = [Float](repeating: 0.0, count: pixelCount * 3)
        var poreBand = [Float](repeating: 0.0, count: pixelCount * 3)

        for i in 0..<pixelCount {
            let rgbaIdx = i * 4
            let rgbIdx = i * 3
            for c in 0..<3 {
                let srcVal = rgbaFloat[rgbaIdx + c]
                let fineVal = fine[rgbaIdx + c]
                let coarseVal = coarse[rgbaIdx + c]
                baseBand[rgbIdx + c] = coarseVal
                blemishBand[rgbIdx + c] = fineVal - coarseVal
                poreBand[rgbIdx + c] = srcVal - fineVal
            }
        }

        let combinedPath: MetalExecutionPath = (finePath == .metalGPU && coarsePath == .metalGPU) ? .metalGPU : .coreImageCPUFallback(reason: "Guided filter ran on CPU fallback")
        return SkinThreeBandDecomposition(
            baseBand: baseBand,
            blemishBand: blemishBand,
            poreBand: poreBand,
            width: width,
            height: height,
            resolvedProfile: profile,
            executionPath: combinedPath
        )
    }

    /// Applies resolution-independent three-band skin texture filtering with optional per-pixel protection mask
    /// (`0.0 = fully protected`, `1.0 = full effect`).
    public func applyThreeBandSmoothing(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: SkinThreeBandParameters = SkinThreeBandParameters(),
        protectionMask: [Float]? = nil,
        preferGPU: Bool = true
    ) -> SkinGuidedFilterResult {
        let startClock = ContinuousClock.now
        let profile = scaleMapper.resolve(width: width, height: height, parameters: parameters)
        let pixelCount = width * height

        guard width > 0, height > 0, rgbaFloat.count == pixelCount * 4 else {
            return SkinGuidedFilterResult(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                resolvedProfile: profile,
                executionPath: .coreImageCPUFallback(reason: "Invalid dimensions or RGBA buffer length"),
                measuredMilliseconds: elapsedMilliseconds(since: startClock)
            )
        }

        let validMask: [Float]? = (protectionMask?.count == pixelCount) ? protectionMask : nil

        let (fine, finePath) = runFastGuidedFilter(
            rgbaFloat: rgbaFloat,
            width: width,
            height: height,
            subsampleFactor: profile.fineSubsampleFactor,
            subsampledRadius: profile.fineSubsampledRadius,
            epsilon: parameters.fineEpsilon,
            preferGPU: preferGPU
        )

        let (coarse, coarsePath) = runFastGuidedFilter(
            rgbaFloat: rgbaFloat,
            width: width,
            height: height,
            subsampleFactor: profile.coarseSubsampleFactor,
            subsampledRadius: profile.coarseSubsampledRadius,
            epsilon: parameters.coarseEpsilon,
            preferGPU: preferGPU
        )

        if preferGPU,
           finePath == .metalGPU,
           coarsePath == .metalGPU,
           let gpuOut = tryReconstructOnGPU(
               inputRGBA: rgbaFloat,
               fineGuided: fine,
               coarseGuided: coarse,
               protectionMask: validMask,
               width: width,
               height: height,
               parameters: parameters
           ) {
            return SkinGuidedFilterResult(
                rgbaFloat: gpuOut,
                width: width,
                height: height,
                resolvedProfile: profile,
                executionPath: .metalGPU,
                measuredMilliseconds: elapsedMilliseconds(since: startClock)
            )
        }

        let cpuOut = reconstructOnCPU(
            inputRGBA: rgbaFloat,
            fineGuided: fine,
            coarseGuided: coarse,
            protectionMask: validMask,
            width: width,
            height: height,
            parameters: parameters
        )
        return SkinGuidedFilterResult(
            rgbaFloat: cpuOut,
            width: width,
            height: height,
            resolvedProfile: profile,
            executionPath: .coreImageCPUFallback(reason: preferGPU ? "Metal GPU pipeline unavailable; executed on CPU fallback" : "CPU fallback requested"),
            measuredMilliseconds: elapsedMilliseconds(since: startClock)
        )
    }

    // MARK: - Fast Guided Filter (GPU + CPU Parity)

    private func runFastGuidedFilter(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        subsampleFactor: Int,
        subsampledRadius: Int,
        epsilon: Float,
        preferGPU: Bool
    ) -> ([Float], MetalExecutionPath) {
        let subW = max(2, (width + subsampleFactor - 1) / subsampleFactor)
        let subH = max(2, (height + subsampleFactor - 1) / subsampleFactor)
        let subRGBA = downsampleRGBA(rgbaFloat, width: width, height: height, targetWidth: subW, targetHeight: subH)

        if preferGPU,
           let gpuFiltered = tryFastGuidedFilterOnGPU(
               fullRGBA: rgbaFloat,
               subRGBA: subRGBA,
               fullWidth: width,
               fullHeight: height,
               subWidth: subW,
               subHeight: subH,
               radius: subsampledRadius,
               epsilon: epsilon
           ) {
            return (gpuFiltered, .metalGPU)
        }

        let cpuFiltered = fastGuidedFilterOnCPU(
            fullRGBA: rgbaFloat,
            subRGBA: subRGBA,
            fullWidth: width,
            fullHeight: height,
            subWidth: subW,
            subHeight: subH,
            radius: subsampledRadius,
            epsilon: epsilon
        )
        return (cpuFiltered, .coreImageCPUFallback(reason: preferGPU ? "Metal GPU pipeline unavailable; executed on CPU fallback" : "CPU fallback requested"))
    }

    private func tryFastGuidedFilterOnGPU(
        fullRGBA: [Float],
        subRGBA: [Float],
        fullWidth: Int,
        fullHeight: Int,
        subWidth: Int,
        subHeight: Int,
        radius: Int,
        epsilon: Float
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let shaderRegistry,
              let statsPipeline = try? shaderRegistry.pipelineState(for: MetalKernelName.guidedFilterStats.rawValue),
              let applyPipeline = try? shaderRegistry.pipelineState(for: MetalKernelName.guidedFilterApply.rawValue) else {
            return nil
        }

        let fullBytes = fullWidth * fullHeight * 4 * MemoryLayout<Float>.stride
        let subBytes = subWidth * subHeight * 4 * MemoryLayout<Float>.stride

        guard let fullInBuf = device.makeBuffer(bytes: fullRGBA, length: fullBytes, options: .storageModeShared),
              let subInBuf = device.makeBuffer(bytes: subRGBA, length: subBytes, options: .storageModeShared),
              let coeffABuf = device.makeBuffer(length: subBytes, options: .storageModeShared),
              let coeffBBuf = device.makeBuffer(length: subBytes, options: .storageModeShared),
              let fullOutBuf = device.makeBuffer(length: fullBytes, options: .storageModeShared),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        var uniforms = GuidedFilterUniforms(
            fullWidth: UInt32(fullWidth),
            fullHeight: UInt32(fullHeight),
            subWidth: UInt32(subWidth),
            subHeight: UInt32(subHeight),
            radius: Int32(radius),
            epsilon: epsilon
        )

        if let enc1 = commandBuffer.makeComputeCommandEncoder() {
            enc1.setComputePipelineState(statsPipeline)
            enc1.setBuffer(subInBuf, offset: 0, index: 0)
            enc1.setBuffer(coeffABuf, offset: 0, index: 1)
            enc1.setBuffer(coeffBBuf, offset: 0, index: 2)
            enc1.setBytes(&uniforms, length: MemoryLayout<GuidedFilterUniforms>.stride, index: 3)
            let tgW = max(1, min(statsPipeline.threadExecutionWidth, 16))
            let tgH = max(1, min(statsPipeline.maxTotalThreadsPerThreadgroup / tgW, 16))
            let tg = MTLSize(width: tgW, height: tgH, depth: 1)
            if capabilities.supportsNonUniformThreadgroups {
                enc1.dispatchThreads(MTLSize(width: subWidth, height: subHeight, depth: 1), threadsPerThreadgroup: tg)
            } else {
                enc1.dispatchThreadgroups(MTLSize(width: (subWidth + tgW - 1) / tgW, height: (subHeight + tgH - 1) / tgH, depth: 1), threadsPerThreadgroup: tg)
            }
            enc1.endEncoding()
        } else {
            return nil
        }

        if let enc2 = commandBuffer.makeComputeCommandEncoder() {
            enc2.setComputePipelineState(applyPipeline)
            enc2.setBuffer(fullInBuf, offset: 0, index: 0)
            enc2.setBuffer(coeffABuf, offset: 0, index: 1)
            enc2.setBuffer(coeffBBuf, offset: 0, index: 2)
            enc2.setBuffer(fullOutBuf, offset: 0, index: 3)
            enc2.setBytes(&uniforms, length: MemoryLayout<GuidedFilterUniforms>.stride, index: 4)
            let tgW = max(1, min(applyPipeline.threadExecutionWidth, 16))
            let tgH = max(1, min(applyPipeline.maxTotalThreadsPerThreadgroup / tgW, 16))
            let tg = MTLSize(width: tgW, height: tgH, depth: 1)
            if capabilities.supportsNonUniformThreadgroups {
                enc2.dispatchThreads(MTLSize(width: fullWidth, height: fullHeight, depth: 1), threadsPerThreadgroup: tg)
            } else {
                enc2.dispatchThreadgroups(MTLSize(width: (fullWidth + tgW - 1) / tgW, height: (fullHeight + tgH - 1) / tgH, depth: 1), threadsPerThreadgroup: tg)
            }
            enc2.endEncoding()
        } else {
            return nil
        }

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        let ptr = fullOutBuf.contents().bindMemory(to: Float.self, capacity: fullWidth * fullHeight * 4)
        return Array(UnsafeBufferPointer(start: ptr, count: fullWidth * fullHeight * 4))
    }

    private func fastGuidedFilterOnCPU(
        fullRGBA: [Float],
        subRGBA: [Float],
        fullWidth: Int,
        fullHeight: Int,
        subWidth: Int,
        subHeight: Int,
        radius: Int,
        epsilon: Float
    ) -> [Float] {
        let subCount = subWidth * subHeight
        var coeffA = [Float](repeating: 0.0, count: subCount * 4)
        var coeffB = [Float](repeating: 0.0, count: subCount * 4)
        let r = max(radius, 1)

        // Compute self-guided (a, b) on subsampled grid
        for y in 0..<subHeight {
            for x in 0..<subWidth {
                var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0
                var sumRR: Float = 0, sumGG: Float = 0, sumBB: Float = 0
                var count: Float = 0
                for dy in -r...r {
                    let ny = min(max(y + dy, 0), subHeight - 1)
                    for dx in -r...r {
                        let nx = min(max(x + dx, 0), subWidth - 1)
                        let idx = (ny * subWidth + nx) * 4
                        let rv = subRGBA[idx]
                        let gv = subRGBA[idx + 1]
                        let bv = subRGBA[idx + 2]
                        sumR += rv; sumG += gv; sumB += bv
                        sumRR += rv * rv; sumGG += gv * gv; sumBB += bv * bv
                        count += 1
                    }
                }
                let invN = 1.0 / max(count, 1.0)
                let mR = sumR * invN, mG = sumG * invN, mB = sumB * invN
                let vR = max(sumRR * invN - mR * mR, 0.0)
                let vG = max(sumGG * invN - mG * mG, 0.0)
                let vB = max(sumBB * invN - mB * mB, 0.0)

                let aR = vR / (vR + epsilon), aG = vG / (vG + epsilon), aB = vB / (vB + epsilon)
                let outIdx = (y * subWidth + x) * 4
                coeffA[outIdx] = aR; coeffA[outIdx + 1] = aG; coeffA[outIdx + 2] = aB; coeffA[outIdx + 3] = 1.0
                coeffB[outIdx] = mR - aR * mR
                coeffB[outIdx + 1] = mG - aG * mG
                coeffB[outIdx + 2] = mB - aB * mB
                coeffB[outIdx + 3] = 1.0
            }
        }

        // Box-average (a, b) over [-r, r] on subsampled grid (He et al. Guided Filter Step 4)
        var meanA = [Float](repeating: 0.0, count: subCount * 4)
        var meanB = [Float](repeating: 0.0, count: subCount * 4)
        for y in 0..<subHeight {
            for x in 0..<subWidth {
                var sAR: Float = 0, sAG: Float = 0, sAB: Float = 0
                var sBR: Float = 0, sBG: Float = 0, sBB: Float = 0
                var cnt: Float = 0
                for dy in -r...r {
                    let ny = min(max(y + dy, 0), subHeight - 1)
                    for dx in -r...r {
                        let nx = min(max(x + dx, 0), subWidth - 1)
                        let sIdx = (ny * subWidth + nx) * 4
                        sAR += coeffA[sIdx]; sAG += coeffA[sIdx + 1]; sAB += coeffA[sIdx + 2]
                        sBR += coeffB[sIdx]; sBG += coeffB[sIdx + 1]; sBB += coeffB[sIdx + 2]
                        cnt += 1
                    }
                }
                let inv = 1.0 / max(cnt, 1.0)
                let oIdx = (y * subWidth + x) * 4
                meanA[oIdx] = sAR * inv; meanA[oIdx + 1] = sAG * inv; meanA[oIdx + 2] = sAB * inv; meanA[oIdx + 3] = 1.0
                meanB[oIdx] = sBR * inv; meanB[oIdx + 1] = sBG * inv; meanB[oIdx + 2] = sBB * inv; meanB[oIdx + 3] = 1.0
            }
        }

        // Upsample (meanA, meanB) bilinearly and apply q = meanA * I + meanB at full resolution
        var out = [Float](repeating: 0.0, count: fullWidth * fullHeight * 4)
        let scaleX = Float(max(subWidth, 1) - 1) / Float(max(fullWidth, 2) - 1)
        let scaleY = Float(max(subHeight, 1) - 1) / Float(max(fullHeight, 2) - 1)

        for y in 0..<fullHeight {
            let sy = Float(y) * scaleY
            for x in 0..<fullWidth {
                let sx = Float(x) * scaleX
                let (aR, aG, aB) = sampleBilinearRGB(meanA, width: subWidth, height: subHeight, fx: sx, fy: sy)
                let (bR, bG, bB) = sampleBilinearRGB(meanB, width: subWidth, height: subHeight, fx: sx, fy: sy)
                let idx = (y * fullWidth + x) * 4
                out[idx] = max(aR * fullRGBA[idx] + bR, 0.0)
                out[idx + 1] = max(aG * fullRGBA[idx + 1] + bG, 0.0)
                out[idx + 2] = max(aB * fullRGBA[idx + 2] + bB, 0.0)
                out[idx + 3] = fullRGBA[idx + 3]
            }
        }
        return out
    }

    // MARK: - Three-Band Reconstruction

    private func tryReconstructOnGPU(
        inputRGBA: [Float],
        fineGuided: [Float],
        coarseGuided: [Float],
        protectionMask: [Float]?,
        width: Int,
        height: Int,
        parameters: SkinThreeBandParameters
    ) -> [Float]? {
        guard let device,
              let commandQueue,
              let shaderRegistry,
              let pipeline = try? shaderRegistry.pipelineState(for: MetalKernelName.skinThreeBandReconstruct.rawValue) else {
            return nil
        }

        let pixelCount = width * height
        let rgbaBytes = pixelCount * 4 * MemoryLayout<Float>.stride
        let maskArray = protectionMask ?? [Float](repeating: 1.0, count: 1)
        let maskBytes = maskArray.count * MemoryLayout<Float>.stride

        guard let inBuf = device.makeBuffer(bytes: inputRGBA, length: rgbaBytes, options: .storageModeShared),
              let fineBuf = device.makeBuffer(bytes: fineGuided, length: rgbaBytes, options: .storageModeShared),
              let coarseBuf = device.makeBuffer(bytes: coarseGuided, length: rgbaBytes, options: .storageModeShared),
              let maskBuf = device.makeBuffer(bytes: maskArray, length: maskBytes, options: .storageModeShared),
              let outBuf = device.makeBuffer(length: rgbaBytes, options: .storageModeShared),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        var uniforms = SkinThreeBandUniforms(
            width: UInt32(width),
            height: UInt32(height),
            baseSmoothing: parameters.baseSmoothing,
            blemishReduction: parameters.blemishReduction,
            poreRetention: parameters.poreRetention,
            overallStrength: parameters.overallStrength,
            hasProtectionMask: protectionMask != nil ? 1 : 0
        )

        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(inBuf, offset: 0, index: 0)
        encoder.setBuffer(fineBuf, offset: 0, index: 1)
        encoder.setBuffer(coarseBuf, offset: 0, index: 2)
        encoder.setBuffer(maskBuf, offset: 0, index: 3)
        encoder.setBuffer(outBuf, offset: 0, index: 4)
        encoder.setBytes(&uniforms, length: MemoryLayout<SkinThreeBandUniforms>.stride, index: 5)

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

    private func reconstructOnCPU(
        inputRGBA: [Float],
        fineGuided: [Float],
        coarseGuided: [Float],
        protectionMask: [Float]?,
        width: Int,
        height: Int,
        parameters: SkinThreeBandParameters
    ) -> [Float] {
        let pixelCount = width * height
        var out = inputRGBA

        for i in 0..<pixelCount {
            let maskVal = protectionMask.map { min(max($0[i], 0.0), 1.0) } ?? 1.0
            let effect = min(max(parameters.overallStrength, 0.0), 1.0) * maskVal
            if effect <= 1e-5 { continue }

            let idx = i * 4
            let srcR = inputRGBA[idx], srcG = inputRGBA[idx + 1], srcB = inputRGBA[idx + 2]
            let fineR = fineGuided[idx], fineG = fineGuided[idx + 1], fineB = fineGuided[idx + 2]
            let baseR = coarseGuided[idx], baseG = coarseGuided[idx + 1], baseB = coarseGuided[idx + 2]

            let blemishR = fineR - baseR, blemishG = fineG - baseG, blemishB = fineB - baseB
            let poreR = srcR - fineR, poreG = srcG - fineG, poreB = srcB - fineB

            // True spatial low-frequency base smoothing (5x5 strided spatial average of coarseGuided)
            let px = i % width
            let py = i / width
            var sbR: Float = 0, sbG: Float = 0, sbB: Float = 0
            var sbCnt: Float = 0
            for dy in -2...2 {
                let ny = min(max(py + dy * 2, 0), height - 1)
                for dx in -2...2 {
                    let nx = min(max(px + dx * 2, 0), width - 1)
                    let nIdx = (ny * width + nx) * 4
                    sbR += coarseGuided[nIdx]
                    sbG += coarseGuided[nIdx + 1]
                    sbB += coarseGuided[nIdx + 2]
                    sbCnt += 1
                }
            }
            let invSB = 1.0 / max(sbCnt, 1.0)
            let baseMix = min(max(parameters.baseSmoothing, 0.0), 1.0) * effect
            let adjBaseR = baseR + (sbR * invSB - baseR) * baseMix
            let adjBaseG = baseG + (sbG * invSB - baseG) * baseMix
            let adjBaseB = baseB + (sbB * invSB - baseB) * baseMix

            let blemishGain = 1.0 - min(max(parameters.blemishReduction, 0.0), 1.0) * effect
            let poreGain = 1.0 + (min(max(parameters.poreRetention, 0.0), 1.25) - 1.0) * effect

            out[idx] = max(adjBaseR + blemishR * blemishGain + poreR * poreGain, 0.0)
            out[idx + 1] = max(adjBaseG + blemishG * blemishGain + poreG * poreGain, 0.0)
            out[idx + 2] = max(adjBaseB + blemishB * blemishGain + poreB * poreGain, 0.0)
        }
        return out
    }

    // MARK: - Helpers

    private func downsampleRGBA(
        _ rgba: [Float],
        width: Int,
        height: Int,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Float] {
        if width == targetWidth && height == targetHeight {
            return rgba
        }
        var out = [Float](repeating: 0.0, count: targetWidth * targetHeight * 4)
        let scaleX = Float(max(width, 1) - 1) / Float(max(targetWidth, 2) - 1)
        let scaleY = Float(max(height, 1) - 1) / Float(max(targetHeight, 2) - 1)
        for y in 0..<targetHeight {
            let sy = Float(y) * scaleY
            for x in 0..<targetWidth {
                let sx = Float(x) * scaleX
                let (r, g, b) = sampleBilinearRGB(rgba, width: width, height: height, fx: sx, fy: sy)
                let idx = (y * targetWidth + x) * 4
                out[idx] = r; out[idx + 1] = g; out[idx + 2] = b; out[idx + 3] = 1.0
            }
        }
        return out
    }

    private func sampleBilinearRGB(
        _ img: [Float],
        width: Int,
        height: Int,
        fx: Float,
        fy: Float
    ) -> (Float, Float, Float) {
        let cx = min(max(fx, 0.0), Float(max(width, 1) - 1))
        let cy = min(max(fy, 0.0), Float(max(height, 1) - 1))
        let x0 = Int(floor(cx))
        let y0 = Int(floor(cy))
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let tx = cx - Float(x0)
        let ty = cy - Float(y0)

        let i00 = (y0 * width + x0) * 4
        let i10 = (y0 * width + x1) * 4
        let i01 = (y1 * width + x0) * 4
        let i11 = (y1 * width + x1) * 4

        func bilerp(_ c: Int) -> Float {
            let top = img[i00 + c] + (img[i10 + c] - img[i00 + c]) * tx
            let bot = img[i01 + c] + (img[i11 + c] - img[i01 + c]) * tx
            return top + (bot - top) * ty
        }
        return (bilerp(0), bilerp(1), bilerp(2))
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) * 1000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
