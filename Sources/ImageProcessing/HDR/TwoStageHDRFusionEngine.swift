import Foundation
@preconcurrency import Metal

private struct HDRStage1Uniforms {
    var width: UInt32
    var height: UInt32
    var exposureGain: Float
    var shiftX: Float
    var shiftY: Float
    var ghostSigma: Float
    var isReference: UInt32
}

private struct HDRStage2Uniforms {
    var width: UInt32
    var height: UInt32
    var detailStrength: Float
}

/// Two-stage HDR fusion actor implementing:
/// - Stage 1: Exposure-aligned, ghost-suppressed linear HDR radiance reconstruction (-3 EV to +2 EV).
/// - Stage 2: Edge-preserving local detail refinement without highlight halos.
/// - Sequential ProRAW -2.5 EV highlight rescue.
public actor TwoStageHDRFusionEngine {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?
    private let resourcePool: MetalResourcePool?
    private let aligner: AdvancedHDRAlignment
    private let forceCPUFallback: Bool
    public let capabilities: MetalCapabilities

    public init(maxPooledBytes: Int = 64 * 1024 * 1024, forceCPUFallback: Bool = false) {
        self.forceCPUFallback = forceCPUFallback
        self.aligner = AdvancedHDRAlignment()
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

    /// Runs two-stage HDR fusion across an AuraHDR bracket stack (e.g., -3, -1.5, 0, +1, +2 EV).
    public func fuseBrackets(
        _ brackets: [HDRBracketFrame],
        ghostSigma: Float = 0.35,
        detailStrength: Float = 0.18,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> TwoStageHDRResult {
        if Task.isCancelled { throw AdvancedHDRError.cancelled }
        if thermalState == .critical { throw AdvancedHDRError.thermalThrottled }
        guard !brackets.isEmpty else { throw AdvancedHDRError.emptyBrackets }

        let w = brackets[0].width
        let h = brackets[0].height
        guard w > 0, h > 0 else { throw AdvancedHDRError.mismatchedDimensions }
        let expectedBytes = w * h * 4
        for brk in brackets {
            guard brk.width == w, brk.height == h else { throw AdvancedHDRError.mismatchedDimensions }
            guard brk.rgbaBytes.count == expectedBytes else {
                throw AdvancedHDRError.invalidBufferLength(expected: expectedBytes, actual: brk.rgbaBytes.count)
            }
        }

        let start = ContinuousClock.now
        // Select frame closest to 0.0 EV as reference
        let refIdx = brackets.enumerated().min(by: { abs($0.element.exposureBiasEV) < abs($1.element.exposureBiasEV) })?.offset ?? 0
        let refFrame = brackets[refIdx]

        var shifts: [(Int, Int)] = []
        for (idx, brk) in brackets.enumerated() {
            if idx == refIdx {
                shifts.append((0, 0))
            } else {
                shifts.append(aligner.estimateExposureCompensatedShift(reference: refFrame, bracket: brk))
            }
        }

        if !forceCPUFallback,
           capabilities.supportsReadWriteTextureTier2,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let s1 = try registry.pipelineState(for: MetalKernelName.hdrStage1Radiance.rawValue)
                let s2 = try registry.pipelineState(for: MetalKernelName.hdrStage2DetailRefine.rawValue)
                let linearRGB = try executeTwoStageOnGPU(
                    brackets: brackets,
                    refIdx: refIdx,
                    shifts: shifts,
                    ghostSigma: ghostSigma,
                    detailStrength: detailStrength,
                    stage1Pipeline: s1,
                    stage2Pipeline: s2,
                    queue: queue,
                    pool: pool
                )
                let (preview, peak) = Self.buildPreviewAndPeak(linearRGB: linearRGB, width: w, height: h)
                let gpuGhostRatio = Self.estimateGhostSuppressedRatio(
                    brackets: brackets,
                    refIdx: refIdx,
                    shifts: shifts,
                    ghostSigma: ghostSigma
                )
                return TwoStageHDRResult(
                    linearRGBFloats: linearRGB,
                    previewRGBABytes: preview,
                    width: w,
                    height: h,
                    bracketCount: brackets.count,
                    peakLinearRadiance: peak,
                    ghostSuppressedPixelRatio: gpuGhostRatio,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                // Honest fallback to CPU
                let (linearRGB, ghostRatio) = executeTwoStageOnCPU(
                    brackets: brackets,
                    refIdx: refIdx,
                    shifts: shifts,
                    ghostSigma: ghostSigma,
                    detailStrength: detailStrength
                )
                let (preview, peak) = Self.buildPreviewAndPeak(linearRGB: linearRGB, width: w, height: h)
                return TwoStageHDRResult(
                    linearRGBFloats: linearRGB,
                    previewRGBABytes: preview,
                    width: w,
                    height: h,
                    bracketCount: brackets.count,
                    peakLinearRadiance: peak,
                    ghostSuppressedPixelRatio: ghostRatio,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let (linearRGB, ghostRatio) = executeTwoStageOnCPU(
            brackets: brackets,
            refIdx: refIdx,
            shifts: shifts,
            ghostSigma: ghostSigma,
            detailStrength: detailStrength
        )
        let (preview, peak) = Self.buildPreviewAndPeak(linearRGB: linearRGB, width: w, height: h)
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable or lacks RW Tier 2"
        return TwoStageHDRResult(
            linearRGBFloats: linearRGB,
            previewRGBABytes: preview,
            width: w,
            height: h,
            bracketCount: brackets.count,
            peakLinearRadiance: peak,
            ghostSuppressedPixelRatio: ghostRatio,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    /// Performs sequential ProRAW highlight rescue by blending a -2.5 EV secondary frame
    /// strictly into clipped highlight pixels of the primary 0 EV frame.
    public func rescueProRAWHighlights(
        primary: HDRBracketFrame,
        underexposedRescue: HDRBracketFrame,
        plan: ProRAWRescuePlan = ProRAWRescuePlan(isSupported: true),
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> TwoStageHDRResult {
        if Task.isCancelled { throw AdvancedHDRError.cancelled }
        if thermalState == .critical { throw AdvancedHDRError.thermalThrottled }
        guard primary.width == underexposedRescue.width,
              primary.height == underexposedRescue.height,
              primary.width > 0, primary.height > 0 else {
            throw AdvancedHDRError.mismatchedDimensions
        }

        let start = ContinuousClock.now
        let w = primary.width
        let h = primary.height
        let expected = w * h * 4
        guard primary.rgbaBytes.count == expected, underexposedRescue.rgbaBytes.count == expected else {
            throw AdvancedHDRError.invalidBufferLength(expected: expected, actual: min(primary.rgbaBytes.count, underexposedRescue.rgbaBytes.count))
        }

        let (dx, dy) = aligner.estimateExposureCompensatedShift(reference: primary, bracket: underexposedRescue)
        let evDelta = primary.exposureBiasEV - underexposedRescue.exposureBiasEV
        let rescueGain = pow(2.0, evDelta) // e.g., +2.5 EV -> 5.6568x linear headroom

        var linearRGB = [Float](repeating: 0.0, count: w * h * 3)
        let blendStart = plan.highlightBlendStart
        let blendSpan = max(plan.highlightBlendEnd - blendStart, 1e-4)

        for y in 0..<h {
            for x in 0..<w {
                let pBase = (y * w + x) * 4
                let rx = min(max(x + dx, 0), w - 1)
                let ry = min(max(y + dy, 0), h - 1)
                let rBase = (ry * w + rx) * 4

                let prSRGB = Float(primary.rgbaBytes[pBase]) / 255.0
                let pgSRGB = Float(primary.rgbaBytes[pBase + 1]) / 255.0
                let pbSRGB = Float(primary.rgbaBytes[pBase + 2]) / 255.0
                let maxPrimary = max(prSRGB, max(pgSRGB, pbSRGB))

                let pLinR = AdvancedHDRAlignment.srgbToLinear(prSRGB)
                let pLinG = AdvancedHDRAlignment.srgbToLinear(pgSRGB)
                let pLinB = AdvancedHDRAlignment.srgbToLinear(pbSRGB)

                let uLinR = AdvancedHDRAlignment.srgbToLinear(Float(underexposedRescue.rgbaBytes[rBase]) / 255.0) * rescueGain
                let uLinG = AdvancedHDRAlignment.srgbToLinear(Float(underexposedRescue.rgbaBytes[rBase + 1]) / 255.0) * rescueGain
                let uLinB = AdvancedHDRAlignment.srgbToLinear(Float(underexposedRescue.rgbaBytes[rBase + 2]) / 255.0) * rescueGain

                // Smooth Hermite ramp strictly in clipped highlights; midtones & shadows remain 100% primary
                let t = min(max((maxPrimary - blendStart) / blendSpan, 0.0), 1.0)
                let alpha = plan.isSupported ? (t * t * (3.0 - 2.0 * t)) : 0.0

                let outIdx = (y * w + x) * 3
                linearRGB[outIdx] = pLinR * (1.0 - alpha) + max(pLinR, uLinR) * alpha
                linearRGB[outIdx + 1] = pLinG * (1.0 - alpha) + max(pLinG, uLinG) * alpha
                linearRGB[outIdx + 2] = pLinB * (1.0 - alpha) + max(pLinB, uLinB) * alpha
            }
        }

        let (preview, peak) = Self.buildPreviewAndPeak(linearRGB: linearRGB, width: w, height: h)
        return TwoStageHDRResult(
            linearRGBFloats: linearRGB,
            previewRGBABytes: preview,
            width: w,
            height: h,
            bracketCount: 2,
            peakLinearRadiance: peak,
            ghostSuppressedPixelRatio: 0.0,
            executionPath: .coreImageCPUFallback(reason: "Sequential ProRAW linear rescue pass"),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    // MARK: - GPU Two-Stage Path

    private func executeTwoStageOnGPU(
        brackets: [HDRBracketFrame],
        refIdx: Int,
        shifts: [(Int, Int)],
        ghostSigma: Float,
        detailStrength: Float,
        stage1Pipeline: MTLComputePipelineState,
        stage2Pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [Float] {
        let w = brackets[0].width
        let h = brackets[0].height
        let region = MTLRegionMake2D(0, 0, w, h)

        let refTex = try uploadRGBA8(brackets[refIdx].rgbaBytes, width: w, height: h, pool: pool)
        let accumTex = try pool.acquireTexture(width: w, height: h, pixelFormat: .rgba32Float, usage: [.shaderRead, .shaderWrite])
        let outLinearTex = try pool.acquireTexture(width: w, height: h, pixelFormat: .rgba32Float, usage: [.shaderWrite])
        var bracketTextures: [MTLTexture] = []
        defer {
            pool.recycleTexture(refTex)
            pool.recycleTexture(accumTex)
            pool.recycleTexture(outLinearTex)
            for tex in bracketTextures { pool.recycleTexture(tex) }
        }

        let zeros = [Float](repeating: 0.0, count: w * h * 4)
        zeros.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                accumTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: w * 16)
            }
        }

        for brk in brackets {
            bracketTextures.append(try uploadRGBA8(brk.rgbaBytes, width: w, height: h, pool: pool))
        }

        guard let cmd = queue.makeCommandBuffer() else {
            throw MetalProcessingError.commandBufferFailed("Unable to allocate HDR command buffer.")
        }

        let refEV = brackets[refIdx].exposureBiasEV
        for (idx, brk) in brackets.enumerated() {
            guard let enc = cmd.makeComputeCommandEncoder() else {
                throw MetalProcessingError.commandBufferFailed("Unable to create Stage 1 encoder.")
            }
            var uniforms = HDRStage1Uniforms(
                width: UInt32(w),
                height: UInt32(h),
                exposureGain: pow(2.0, refEV - brk.exposureBiasEV),
                shiftX: Float(shifts[idx].0),
                shiftY: Float(shifts[idx].1),
                ghostSigma: ghostSigma,
                isReference: idx == refIdx ? 1 : 0
            )
            enc.setComputePipelineState(stage1Pipeline)
            enc.setTexture(refTex, index: 0)
            enc.setTexture(bracketTextures[idx], index: 1)
            enc.setTexture(accumTex, index: 2)
            enc.setBytes(&uniforms, length: MemoryLayout<HDRStage1Uniforms>.stride, index: 0)
            dispatch2D(encoder: enc, pipeline: stage1Pipeline, width: w, height: h)
            enc.endEncoding()
        }

        guard let enc2 = cmd.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create Stage 2 encoder.")
        }
        var s2Uniforms = HDRStage2Uniforms(width: UInt32(w), height: UInt32(h), detailStrength: detailStrength)
        enc2.setComputePipelineState(stage2Pipeline)
        enc2.setTexture(accumTex, index: 0)
        enc2.setTexture(outLinearTex, index: 1)
        enc2.setBytes(&s2Uniforms, length: MemoryLayout<HDRStage2Uniforms>.stride, index: 0)
        dispatch2D(encoder: enc2, pipeline: stage2Pipeline, width: w, height: h)
        enc2.endEncoding()

        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error {
            throw MetalProcessingError.commandBufferFailed(err.localizedDescription)
        }

        var rgba32 = [Float](repeating: 0.0, count: w * h * 4)
        rgba32.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                outLinearTex.getBytes(base, bytesPerRow: w * 16, from: region, mipmapLevel: 0)
            }
        }
        var rgb = [Float](repeating: 0.0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[i * 3] = rgba32[i * 4]
            rgb[i * 3 + 1] = rgba32[i * 4 + 1]
            rgb[i * 3 + 2] = rgba32[i * 4 + 2]
        }
        return rgb
    }

    // MARK: - Deterministic CPU Two-Stage Path

    private func executeTwoStageOnCPU(
        brackets: [HDRBracketFrame],
        refIdx: Int,
        shifts: [(Int, Int)],
        ghostSigma: Float,
        detailStrength: Float
    ) -> ([Float], Double) {
        let w = brackets[0].width
        let h = brackets[0].height
        let refFrame = brackets[refIdx]
        let refEV = refFrame.exposureBiasEV

        var accumR = [Float](repeating: 0.0, count: w * h)
        var accumG = [Float](repeating: 0.0, count: w * h)
        var accumB = [Float](repeating: 0.0, count: w * h)
        var accumW = [Float](repeating: 0.0, count: w * h)

        var ghostedSamples = 0
        var totalNonRefSamples = 0
        let invTwoSigmaSq = 1.0 / max(2.0 * ghostSigma * ghostSigma, 1e-4)

        for (idx, brk) in brackets.enumerated() {
            let gain = pow(2.0, refEV - brk.exposureBiasEV)
            let (dx, dy) = shifts[idx]
            let isRef = (idx == refIdx)

            for y in 0..<h {
                let sy = min(max(y + dy, 0), h - 1)
                for x in 0..<w {
                    let sx = min(max(x + dx, 0), w - 1)
                    let pIdx = y * w + x
                    let rBase = pIdx * 4
                    let bBase = (sy * w + sx) * 4

                    let refR = Float(refFrame.rgbaBytes[rBase]) / 255.0
                    let refG = Float(refFrame.rgbaBytes[rBase + 1]) / 255.0
                    let refB = Float(refFrame.rgbaBytes[rBase + 2]) / 255.0

                    let brkR = Float(brk.rgbaBytes[bBase]) / 255.0
                    let brkG = Float(brk.rgbaBytes[bBase + 1]) / 255.0
                    let brkB = Float(brk.rgbaBytes[bBase + 2]) / 255.0

                    let refLinR = AdvancedHDRAlignment.srgbToLinear(refR)
                    let refLinG = AdvancedHDRAlignment.srgbToLinear(refG)
                    let refLinB = AdvancedHDRAlignment.srgbToLinear(refB)

                    let radR = AdvancedHDRAlignment.srgbToLinear(brkR) * gain
                    let radG = AdvancedHDRAlignment.srgbToLinear(brkG) * gain
                    let radB = AdvancedHDRAlignment.srgbToLinear(brkB) * gain

                    let brkLuma = 0.2126 * brkR + 0.7152 * brkG + 0.0722 * brkB
                    let hat = max(0.02, 1.0 - abs(2.0 * brkLuma - 1.0))

                    var ghostW: Float = 1.0
                    if !isRef {
                        totalNonRefSamples += 1
                        let refMax = max(refR, max(refG, refB))
                        let refMin = min(refR, min(refG, refB))
                        let refClippedHigh = (refMax > 0.94 && gain > 1.0)
                        let refCrushedLow = (refMin < 0.06 && gain < 1.0)
                        if !refClippedHigh && !refCrushedLow {
                            let dr = radR - refLinR
                            let dg = radG - refLinG
                            let db = radB - refLinB
                            let denom = max(refLinR * refLinR + refLinG * refLinG + refLinB * refLinB + 0.04, 0.04)
                            let distSq = (dr * dr + dg * dg + db * db) / denom
                            ghostW = exp(-distSq * invTwoSigmaSq)
                            if ghostW < 0.35 { ghostedSamples += 1 }
                        }
                    }

                    let weight = hat * ghostW
                    accumR[pIdx] += radR * weight
                    accumG[pIdx] += radG * weight
                    accumB[pIdx] += radB * weight
                    accumW[pIdx] += weight
                }
            }
        }

        // Normalize Stage 1
        var stage1 = [Float](repeating: 0.0, count: w * h * 3)
        for i in 0..<(w * h) {
            let inv = accumW[i] > 1e-5 ? (1.0 / accumW[i]) : 0.0
            stage1[i * 3] = accumR[i] * inv
            stage1[i * 3 + 1] = accumG[i] * inv
            stage1[i * 3 + 2] = accumB[i] * inv
        }

        // Stage 2: Edge-preserving local detail refinement
        var stage2 = [Float](repeating: 0.0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let cIdx = (y * w + x) * 3
                let lIdx = (y * w + max(x - 1, 0)) * 3
                let rIdx = (y * w + min(x + 1, w - 1)) * 3
                let uIdx = (max(y - 1, 0) * w + x) * 3
                let dIdx = (min(y + 1, h - 1) * w + x) * 3
                for c in 0..<3 {
                    let center = stage1[cIdx + c]
                    let blur = 0.25 * (stage1[lIdx + c] + stage1[rIdx + c] + stage1[uIdx + c] + stage1[dIdx + c])
                    stage2[cIdx + c] = max(0.0, center + (center - blur) * detailStrength)
                }
            }
        }

        let ghostRatio = totalNonRefSamples > 0 ? Double(ghostedSamples) / Double(totalNonRefSamples) : 0.0
        return (stage2, ghostRatio)
    }

    private static func estimateGhostSuppressedRatio(
        brackets: [HDRBracketFrame],
        refIdx: Int,
        shifts: [(Int, Int)],
        ghostSigma: Float
    ) -> Double {
        guard brackets.count > 1 else { return 0.0 }
        let w = brackets[0].width
        let h = brackets[0].height
        let refFrame = brackets[refIdx]
        let refEV = refFrame.exposureBiasEV
        let invTwoSigmaSq = 1.0 / max(2.0 * ghostSigma * ghostSigma, 1e-4)
        let stride = max(1, min(w, h) / 64)

        var ghosted = 0
        var total = 0
        for (idx, brk) in brackets.enumerated() where idx != refIdx {
            let gain = pow(2.0, refEV - brk.exposureBiasEV)
            let (dx, dy) = shifts[idx]
            var y = 0
            while y < h {
                let sy = min(max(y + dy, 0), h - 1)
                var x = 0
                while x < w {
                    let sx = min(max(x + dx, 0), w - 1)
                    let rBase = (y * w + x) * 4
                    let bBase = (sy * w + sx) * 4
                    let refR = Float(refFrame.rgbaBytes[rBase]) / 255.0
                    let refG = Float(refFrame.rgbaBytes[rBase + 1]) / 255.0
                    let refB = Float(refFrame.rgbaBytes[rBase + 2]) / 255.0
                    let brkR = Float(brk.rgbaBytes[bBase]) / 255.0
                    let brkG = Float(brk.rgbaBytes[bBase + 1]) / 255.0
                    let brkB = Float(brk.rgbaBytes[bBase + 2]) / 255.0

                    total += 1
                    let refMax = max(refR, max(refG, refB))
                    let refMin = min(refR, min(refG, refB))
                    let refClippedHigh = (refMax > 0.94 && gain > 1.0)
                    let refCrushedLow = (refMin < 0.06 && gain < 1.0)
                    if !refClippedHigh && !refCrushedLow {
                        let refLinR = AdvancedHDRAlignment.srgbToLinear(refR)
                        let refLinG = AdvancedHDRAlignment.srgbToLinear(refG)
                        let refLinB = AdvancedHDRAlignment.srgbToLinear(refB)
                        let radR = AdvancedHDRAlignment.srgbToLinear(brkR) * gain
                        let radG = AdvancedHDRAlignment.srgbToLinear(brkG) * gain
                        let radB = AdvancedHDRAlignment.srgbToLinear(brkB) * gain
                        let dr = radR - refLinR
                        let dg = radG - refLinG
                        let db = radB - refLinB
                        let denom = max(refLinR * refLinR + refLinG * refLinG + refLinB * refLinB + 0.04, 0.04)
                        let distSq = (dr * dr + dg * dg + db * db) / denom
                        let ghostW = exp(-distSq * invTwoSigmaSq)
                        if ghostW < 0.35 { ghosted += 1 }
                    }
                    x += stride
                }
                y += stride
            }
        }
        return total > 0 ? Double(ghosted) / Double(total) : 0.0
    }

    private static func buildPreviewAndPeak(linearRGB: [Float], width: Int, height: Int) -> ([UInt8], Float) {
        var preview = [UInt8](repeating: 255, count: width * height * 4)
        var peak: Float = 0.0
        for i in 0..<(width * height) {
            let r = linearRGB[i * 3]
            let g = linearRGB[i * 3 + 1]
            let b = linearRGB[i * 3 + 2]
            peak = max(peak, max(r, max(g, b)))
            // Exposure-preserving highlight rolloff: linear [0, 0.8] stays un-darkened while HDR > 0.8 compresses smoothly into [0.8, 1.0].
            func rolloff(_ c: Float) -> Float {
                let v = max(0.0, c)
                if v <= 0.8 { return v }
                let excess = v - 0.8
                return 0.8 + 0.2 * (excess / (0.2 + excess))
            }
            let pr = AdvancedHDRAlignment.linearToSRGB(rolloff(r))
            let pg = AdvancedHDRAlignment.linearToSRGB(rolloff(g))
            let pb = AdvancedHDRAlignment.linearToSRGB(rolloff(b))
            preview[i * 4] = UInt8((min(max(pr, 0.0), 1.0) * 255.0).rounded())
            preview[i * 4 + 1] = UInt8((min(max(pg, 0.0), 1.0) * 255.0).rounded())
            preview[i * 4 + 2] = UInt8((min(max(pb, 0.0), 1.0) * 255.0).rounded())
            preview[i * 4 + 3] = 255
        }
        return (preview, peak)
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
