import Foundation

/// Serializable non-destructive skin smoothing controls persisted inside `ImageEditRecipe`.
public struct SkinSmoothingEditParameters: Sendable, Equatable, Codable, Hashable {
    public var isEnabled: Bool
    /// Master effect strength (0.0 ... 1.0).
    public var overallStrength: Double
    /// Independent low-frequency Base band evening (0.0 ... 1.0).
    public var baseSmoothing: Double
    /// Independent mid-frequency Blemish band reduction (0.0 ... 1.0).
    public var blemishReduction: Double
    /// Independent high-frequency Pore band retention (0.0 ... 1.25; 1.0 = full natural pores).
    public var poreRetention: Double
    /// Conservative skin redness reduction (0.0 ... 1.0).
    public var rednessReduction: Double
    /// Protects eyes, eyebrows, eyelashes, lips, teeth, hair, and glasses using Vision landmarks & semantic mattes.
    public var protectFacialFeatures: Bool

    public init(
        isEnabled: Bool = false,
        overallStrength: Double = 0.65,
        baseSmoothing: Double = 0.25,
        blemishReduction: Double = 0.55,
        poreRetention: Double = 0.90,
        rednessReduction: Double = 0.25,
        protectFacialFeatures: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.overallStrength = Self.clamp(overallStrength, 0.0, 1.0, fallback: 0.65)
        self.baseSmoothing = Self.clamp(baseSmoothing, 0.0, 1.0, fallback: 0.25)
        self.blemishReduction = Self.clamp(blemishReduction, 0.0, 1.0, fallback: 0.55)
        self.poreRetention = Self.clamp(poreRetention, 0.0, 1.25, fallback: 0.90)
        self.rednessReduction = Self.clamp(rednessReduction, 0.0, 1.0, fallback: 0.25)
        self.protectFacialFeatures = protectFacialFeatures
    }

    public var isEffectivelyActive: Bool {
        isEnabled && overallStrength > 0.001
    }

    public func toThreeBandParameters() -> SkinThreeBandParameters {
        SkinThreeBandParameters(
            baseSmoothing: Float(baseSmoothing),
            blemishReduction: Float(blemishReduction),
            poreRetention: Float(poreRetention),
            overallStrength: Float(overallStrength)
        )
    }

    public func toRednessParameters() -> SkinRednessParameters {
        SkinRednessParameters(strength: Float(rednessReduction * overallStrength))
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, lo), hi)
    }
}

/// Platform-testable thermal state mirror of `ProcessInfo.ThermalState`.
public enum SkinThermalState: String, Sendable, Equatable, Codable {
    case nominal
    case fair
    case serious
    case critical

    public static var currentSystemState: SkinThermalState {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }
}

/// Memory and thermal execution guardrails for preview and 48 MP full-resolution skin export.
public struct SkinProcessingBudget: Sendable, Equatable, Codable {
    /// Maximum tile dimension (width & height in pixels) before switching to halo-padded tiled export.
    public var maxTileDimension: Int
    /// Maximum allowed thermal state before cancelling background export cleanly.
    public var abortOnCriticalThermal: Bool

    public init(maxTileDimension: Int = 2048, abortOnCriticalThermal: Bool = true) {
        self.maxTileDimension = min(max(maxTileDimension, 16), 4096)
        self.abortOnCriticalThermal = abortOnCriticalThermal
    }
}

/// Successful render metrics and image payload from `SkinProcessingPipeline`.
public struct SkinPipelineRenderResult: Sendable, Equatable {
    public let rgbaFloat: [Float]
    public let width: Int
    public let height: Int
    public let resolvedProfile: SkinResolutionProfile
    public let tileCount: Int
    public let peakEstimatedWorkingBytes: Int
    public let usedProtectionMask: Bool
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double
}

/// Outcome of the integrated non-destructive skin processing pipeline.
public enum SkinPipelineOutcome: Sendable, Equatable {
    case completed(SkinPipelineRenderResult)
    case bypassedOriginal(rgbaFloat: [Float], width: Int, height: Int, reason: String)
    case cancelledForThermalBudget(state: SkinThermalState)
}

/// Unified non-destructive skin processing pipeline connecting 3-Band Guided Filtering,
/// Vision facial landmark & semantic matte protection, conservative redness reduction,
/// original-image comparison bypass, and memory-bounded tiled 48 MP export parity.
public actor SkinProcessingPipeline {
    private let filterEngine: ThreeBandSkinFilterEngine
    private let maskGenerator = SkinProtectionMaskGenerator()
    private let rednessReducer = SkinRednessReducer()
    private let scaleMapper = SkinResolutionScaleMapper()

    public init(filterEngine: ThreeBandSkinFilterEngine = ThreeBandSkinFilterEngine()) {
        self.filterEngine = filterEngine
    }

    /// Estimates the peak working buffer footprint (bytes) for a given image size and tile budget.
    public nonisolated func estimatedPeakWorkingBytes(
        width: Int,
        height: Int,
        budget: SkinProcessingBudget = SkinProcessingBudget()
    ) -> Int {
        let fullW = max(width, 1)
        let fullH = max(height, 1)
        let tileW = min(fullW, budget.maxTileDimension)
        let tileH = min(fullH, budget.maxTileDimension)
        // Full-size input + output RGBA Float32 (2 * 16 bytes/px) + full protection/skin mask (4 bytes/px)
        let fullImageBytes = fullW * fullH * (2 * 16 + 4)
        // Active tile working buffers: tile input + fine + coarse + tile output + tile mask
        let tileWorkingBytes = tileW * tileH * (4 * 16 + 4)
        return fullImageBytes + tileWorkingBytes
    }

    /// Renders non-destructive skin smoothing with full preview-to-48 MP physical scale parity.
    public func process(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        parameters: SkinSmoothingEditParameters,
        faces: [DetectedFaceLandmarks] = [],
        semanticMattes: SemanticProtectionMatteSet = SemanticProtectionMatteSet(),
        compareOriginal: Bool = false,
        budget: SkinProcessingBudget = SkinProcessingBudget(),
        thermalState: SkinThermalState = .currentSystemState,
        preferGPU: Bool = true
    ) async -> SkinPipelineOutcome {
        if compareOriginal {
            return .bypassedOriginal(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                reason: "Original comparison view is active."
            )
        }

        guard parameters.isEffectivelyActive else {
            return .bypassedOriginal(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                reason: "Skin smoothing is disabled or set to 0% strength."
            )
        }

        if budget.abortOnCriticalThermal && thermalState == .critical {
            return .cancelledForThermalBudget(state: thermalState)
        }

        let startClock = ContinuousClock.now
        let pixelCount = width * height
        guard width > 0, height > 0, rgbaFloat.count == pixelCount * 4 else {
            return .bypassedOriginal(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                reason: "Input image dimensions did not match RGBA buffer length."
            )
        }

        let threeBandParams = parameters.toThreeBandParameters()
        let fullProfile = scaleMapper.resolve(width: width, height: height, parameters: threeBandParams)

        // Build skin-tone + face-ROI gate so background and clothing are never smoothed.
        var combinedMask = Self.computeSkinGateMask(
            rgbaFloat: rgbaFloat,
            width: width,
            height: height,
            faces: faces
        )
        let usedProtection: Bool
        if parameters.protectFacialFeatures {
            let maskResult = maskGenerator.generateMask(
                width: width,
                height: height,
                faces: faces,
                semanticMattes: semanticMattes
            )
            if maskResult.mask.count == pixelCount {
                for i in 0..<pixelCount {
                    combinedMask[i] *= maskResult.mask[i]
                }
            }
            usedProtection = maskResult.usedVisionLandmarks
                || maskResult.protectedHairMatte
                || maskResult.protectedTeethMatte
                || maskResult.protectedGlassesMatte
        } else {
            usedProtection = false
        }
        let protectionMask: [Float]? = combinedMask

        // Process directly if within single-tile memory budget, otherwise use halo-padded tiled export
        let needsTiling = width > budget.maxTileDimension || height > budget.maxTileDimension
        var smoothedRGBA: [Float]
        var execPath: MetalExecutionPath = .coreImageCPUFallback(reason: "CPU reference fallback")
        let tileCount: Int

        if !needsTiling {
            tileCount = 1
            let res = await filterEngine.applyThreeBandSmoothing(
                rgbaFloat: rgbaFloat,
                width: width,
                height: height,
                parameters: threeBandParams,
                protectionMask: protectionMask,
                preferGPU: preferGPU
            )
            smoothedRGBA = res.rgbaFloat
            execPath = res.executionPath
        } else {
            let tileDim = budget.maxTileDimension
            // Double guided-filter radius + 5x5 base-smoother margin eliminates tile boundary seams.
            let halo = min(max(fullProfile.coarseRadiusPixels * 2 + 6, 12), tileDim / 2)
            let cols = (width + tileDim - 1) / tileDim
            let rows = (height + tileDim - 1) / tileDim
            tileCount = cols * rows
            smoothedRGBA = [Float](repeating: 0.0, count: pixelCount * 4)
            var allGPU = true

            for ty in 0..<rows {
                let yStart = ty * tileDim
                let yEnd = min(yStart + tileDim, height)
                let padY0 = max(0, yStart - halo)
                let padY1 = min(height, yEnd + halo)
                let tileH = padY1 - padY0

                for tx in 0..<cols {
                    let xStart = tx * tileDim
                    let xEnd = min(xStart + tileDim, width)
                    let padX0 = max(0, xStart - halo)
                    let padX1 = min(width, xEnd + halo)
                    let tileW = padX1 - padX0

                    var tileRGBA = [Float](repeating: 0.0, count: tileW * tileH * 4)
                    var tileMask: [Float]? = protectionMask != nil ? [Float](repeating: 1.0, count: tileW * tileH) : nil

                    for row in 0..<tileH {
                        let srcRowStart = ((padY0 + row) * width + padX0) * 4
                        let dstRowStart = (row * tileW) * 4
                        for k in 0..<(tileW * 4) {
                            tileRGBA[dstRowStart + k] = rgbaFloat[srcRowStart + k]
                        }
                        if let fullMask = protectionMask {
                            let mSrc = (padY0 + row) * width + padX0
                            let mDst = row * tileW
                            for col in 0..<tileW {
                                tileMask?[mDst + col] = fullMask[mSrc + col]
                            }
                        }
                    }

                    // Preserve full-image physical spatial scale inside each tile
                    var tileParams = threeBandParams
                    let tileMinDim = Float(max(min(tileW, tileH), 1))
                    tileParams.fineRadiusFraction = min(Float(fullProfile.fineRadiusPixels) / tileMinDim, 0.025)
                    tileParams.coarseRadiusFraction = min(max(Float(fullProfile.coarseRadiusPixels) / tileMinDim, tileParams.fineRadiusFraction * 2.0), 0.080)

                    let tileRes = await filterEngine.applyThreeBandSmoothing(
                        rgbaFloat: tileRGBA,
                        width: tileW,
                        height: tileH,
                        parameters: tileParams,
                        protectionMask: tileMask,
                        preferGPU: preferGPU
                    )
                    if tileRes.executionPath != .metalGPU {
                        allGPU = false
                    }

                    // Copy interior (non-halo) pixels into final output
                    for y in yStart..<yEnd {
                        let localY = y - padY0
                        let srcStart = (localY * tileW + (xStart - padX0)) * 4
                        let dstStart = (y * width + xStart) * 4
                        let copyFloats = (xEnd - xStart) * 4
                        for k in 0..<copyFloats {
                            smoothedRGBA[dstStart + k] = tileRes.rgbaFloat[srcStart + k]
                        }
                    }
                }
            }
            execPath = allGPU ? .metalGPU : .coreImageCPUFallback(reason: "One or more tiles executed on CPU fallback")
        }

        // Apply conservative luminance-preserving redness reduction if enabled
        if parameters.rednessReduction > 0.001 {
            let rednessResult = rednessReducer.reduceRedness(
                rgbaFloat: smoothedRGBA,
                width: width,
                height: height,
                parameters: parameters.toRednessParameters(),
                protectionMask: protectionMask
            )
            smoothedRGBA = rednessResult.rgbaFloat
        }

        let peakBytes = estimatedPeakWorkingBytes(width: width, height: height, budget: budget)
        return .completed(
            SkinPipelineRenderResult(
                rgbaFloat: smoothedRGBA,
                width: width,
                height: height,
                resolvedProfile: fullProfile,
                tileCount: tileCount,
                peakEstimatedWorkingBytes: peakBytes,
                usedProtectionMask: usedProtection,
                executionPath: execPath,
                measuredMilliseconds: elapsedMilliseconds(since: startClock)
            )
        )
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) * 1000.0
            + Double(duration.components.attoseconds) / 1e15
    }

    /// Computes a smooth `[0, 1]` YCbCr skin-tone + face-ROI gate so skin smoothing never blurs
    /// clothing or background pixels.
    public static func computeSkinGateMask(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        faces: [DetectedFaceLandmarks]
    ) -> [Float] {
        let count = width * height
        guard width > 0, height > 0, rgbaFloat.count == count * 4 else { return [] }
        var mask = [Float](repeating: 0.0, count: count)
        let invW = 1.0 / Float(max(width, 1))
        let invH = 1.0 / Float(max(height, 1))

        for y in 0..<height {
            let ny = (Float(y) + 0.5) * invH
            for x in 0..<width {
                let nx = (Float(x) + 0.5) * invW
                let idx = y * width + x
                let b = idx * 4
                let r = min(max(rgbaFloat[b], 0.0), 1.0) * 255.0
                let g = min(max(rgbaFloat[b + 1], 0.0), 1.0) * 255.0
                let bl = min(max(rgbaFloat[b + 2], 0.0), 1.0) * 255.0

                // Standard Rec.601 YCbCr skin locus: Cb in [77, 127], Cr in [133, 173], feathered smoothly
                let cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * bl
                let cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * bl
                let cbDist = max(0.0, max(77.0 - cb, cb - 127.0))
                let crDist = max(0.0, max(133.0 - cr, cr - 173.0))
                let skinScore = max(0.0, 1.0 - (cbDist + crDist) / 14.0)

                if faces.isEmpty {
                    mask[idx] = skinScore
                } else {
                    var inFaceROI: Float = 0.0
                    for face in faces {
                        let box = face.boundingBox
                        // Expand slightly around face box for neck/jawline continuity
                        let padX = box.width * 0.20
                        let padY = box.height * 0.25
                        let minX = box.x - padX
                        let maxX = box.x + box.width + padX
                        let minY = box.y - padY
                        let maxY = box.y + box.height + padY
                        if nx >= minX && nx <= maxX && ny >= minY && ny <= maxY {
                            inFaceROI = 1.0
                            break
                        }
                    }
                    mask[idx] = skinScore * inFaceROI
                }
            }
        }
        return mask
    }
}
