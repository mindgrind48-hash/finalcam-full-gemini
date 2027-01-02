import CoreGraphics
@preconcurrency import CoreImage
import Foundation
@preconcurrency import Metal
@preconcurrency import ImageIO
import SharedCore
import UniformTypeIdentifiers

/// High-level result returned by `ComputationalCaptureOrchestrator` with real telemetry.
public struct OrchestratedCaptureOutput: Sendable, Equatable {
    public let imageData: Data
    public let fileExtension: String
    public let engineSummary: String
    public let measuredMilliseconds: Double

    public init(
        imageData: Data,
        fileExtension: String,
        engineSummary: String,
        measuredMilliseconds: Double
    ) {
        self.imageData = imageData
        self.fileExtension = fileExtension
        self.engineSummary = engineSummary
        self.measuredMilliseconds = measuredMilliseconds
    }
}

/// Unified orchestrator wiring all 6 Phase-1-verified computational photography engines
/// (TwoStageHDRFusionEngine, ToneMappingEngine, ISO21496GainMapExporter, WronskiMFSREngine,
/// BayerDNGReader + BayerDemosaicEngine, SkinProcessingPipeline, and JointBilateralDepthRefiner + OpticalBokehEngine)
/// directly into live capture and non-destructive editor export.
public actor ComputationalCaptureOrchestrator {
    private let hdrEngine: TwoStageHDRFusionEngine
    private let toneMapper: ToneMappingEngine
    private let gainMapExporter: ISO21496GainMapExporter
    private let mfsrEngine: WronskiMFSREngine
    private let bayerDemosaicEngine: BayerDemosaicEngine
    private let skinPipeline: SkinProcessingPipeline
    private let depthRefiner: JointBilateralDepthRefiner
    private let bokehEngine: OpticalBokehEngine

    public init(forceCPUFallback: Bool = false) {
        self.hdrEngine = TwoStageHDRFusionEngine(forceCPUFallback: forceCPUFallback)
        self.toneMapper = ToneMappingEngine(forceCPUFallback: forceCPUFallback)
        self.gainMapExporter = ISO21496GainMapExporter()
        self.mfsrEngine = WronskiMFSREngine(forceCPUFallback: forceCPUFallback)
        self.bayerDemosaicEngine = BayerDemosaicEngine(forceCPUFallback: forceCPUFallback)
        self.skinPipeline = SkinProcessingPipeline()
        self.depthRefiner = JointBilateralDepthRefiner(forceCPUFallback: forceCPUFallback)
        self.bokehEngine = OpticalBokehEngine(device: forceCPUFallback ? nil : MTLCreateSystemDefaultDevice())
    }

    // MARK: - 1. Advanced Two-Stage HDR + AgX Tone Mapping + ISO 21496-1 Gain Map

    public func fuseHDRWithToneMapAndGainMap(
        framesData: [Data],
        evOffsets: [Float],
        curve: ToneMappingCurve = .agXInspired,
        preferHEIC: Bool = false
    ) async -> OrchestratedCaptureOutput? {
        let start = ContinuousClock.now
        var brackets: [HDRBracketFrame] = []
        var refWidth = 0
        var refHeight = 0

        for (idx, data) in framesData.enumerated() {
            guard let decoded = Self.decodeRGBA8(from: data, maxDimension: 2048) else { continue }
            if refWidth == 0 {
                refWidth = decoded.width
                refHeight = decoded.height
            }
            guard decoded.width == refWidth, decoded.height == refHeight else { continue }
            let ev = idx < evOffsets.count ? evOffsets[idx] : 0.0
            brackets.append(
                HDRBracketFrame(
                    rgbaBytes: decoded.rgbaBytes,
                    width: decoded.width,
                    height: decoded.height,
                    exposureBiasEV: ev
                )
            )
        }
        guard !brackets.isEmpty else { return nil }

        do {
            let hdrResult = try await hdrEngine.fuseBrackets(brackets)
            let tmConfig = ToneMappingConfiguration(
                curve: curve,
                enable48To24MPSupersampling: true,
                enableDeconvolution: true
            )
            let toneMapped = try await toneMapper.toneMap(
                linearRGBFloats: hdrResult.linearRGBFloats,
                width: hdrResult.width,
                height: hdrResult.height,
                config: tmConfig
            )

            // Export ISO 21496-1 HDR Gain Map container when dimensions match
            if toneMapped.width == hdrResult.width && toneMapped.height == hdrResult.height,
               let payload = try? gainMapExporter.generateGainMap(
                   linearHDRRGB: hdrResult.linearRGBFloats,
                   sdrRGBABytes: toneMapped.rgbaBytes,
                   width: toneMapped.width,
                   height: toneMapped.height
               ),
               let containerData = gainMapExporter.exportContainerWithGainMap(
                   sdrRGBABytes: toneMapped.rgbaBytes,
                   payload: payload,
                   preferHEIC: preferHEIC
               ) {
                let ext = preferHEIC ? "heic" : "jpg"
                return OrchestratedCaptureOutput(
                    imageData: containerData,
                    fileExtension: ext,
                    engineSummary: "AuraHDR + AgX + ISO 21496-1 Gain Map (\(brackets.count)f)",
                    measuredMilliseconds: Self.msSince(start)
                )
            }

            guard let jpeg = Self.encodeJPEG(rgbaBytes: toneMapped.rgbaBytes, width: toneMapped.width, height: toneMapped.height) else {
                return nil
            }
            return OrchestratedCaptureOutput(
                imageData: jpeg,
                fileExtension: "jpg",
                engineSummary: "AuraHDR + AgX Tone Map (\(brackets.count)f)",
                measuredMilliseconds: Self.msSince(start)
            )
        } catch {
            AppLogger.camera.warning("Advanced HDR orchestrator failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - 2. Wronski Tiled MFSR (Night / Multi-Frame Super-Resolution)

    public func superResolveNightBurst(
        framesData: [Data],
        scaleFactor: Double = 1.0
    ) async -> OrchestratedCaptureOutput? {
        let start = ContinuousClock.now
        var burstFrames: [MFSRBurstFrame] = []
        var refW = 0
        var refH = 0

        for (idx, data) in framesData.enumerated() {
            guard let decoded = Self.decodeRGBA8(from: data, maxDimension: 2048) else { continue }
            if refW == 0 {
                refW = decoded.width
                refH = decoded.height
            }
            guard decoded.width == refW, decoded.height == refH else { continue }
            let meta = BurstFrameCaptureMetadata(
                frameIndex: idx,
                timestampSeconds: Double(idx) * 0.03,
                exposureDurationSeconds: 1.0 / 30.0,
                iso: 400.0,
                sharpnessScore: Self.estimateSharpness(rgbaBytes: decoded.rgbaBytes, width: decoded.width, height: decoded.height),
                width: decoded.width,
                height: decoded.height
            )
            burstFrames.append(MFSRBurstFrame(rgbaBytes: decoded.rgbaBytes, metadata: meta))
        }
        guard !burstFrames.isEmpty else { return nil }

        do {
            let config = MFSRConfiguration(scaleFactor: scaleFactor)
            let result = try await mfsrEngine.superResolve(burst: burstFrames, config: config)
            guard let jpeg = Self.encodeJPEG(rgbaBytes: result.rgbaBytes, width: result.outputWidth, height: result.outputHeight) else {
                return nil
            }
            return OrchestratedCaptureOutput(
                imageData: jpeg,
                fileExtension: "jpg",
                engineSummary: "Wronski MFSR (\(result.acceptedFrameCount)/\(burstFrames.count)f)",
                measuredMilliseconds: Self.msSince(start)
            )
        } catch {
            AppLogger.camera.warning("MFSR orchestrator failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - 3. Bayer RAW DNG Metadata + Demosaic + Tone Map

    public func developBayerRAW(
        dngData: Data,
        rawSamples: [UInt16],
        curve: ToneMappingCurve = .agXInspired
    ) async throws -> OrchestratedCaptureOutput {
        let start = ContinuousClock.now
        let metadata = try BayerDNGReader().readMetadata(from: dngData)
        let frame = BayerRAWFrame(metadata: metadata, samples: rawSamples)
        let demosaiced = try await bayerDemosaicEngine.demosaic(frame: frame)
        let tmConfig = ToneMappingConfiguration(
            curve: curve,
            enable48To24MPSupersampling: false,
            enableDeconvolution: false
        )
        let toneMapped = try await toneMapper.toneMap(
            linearRGBFloats: demosaiced.linearRGBFloats,
            width: demosaiced.width,
            height: demosaiced.height,
            config: tmConfig
        )
        guard let jpeg = Self.encodeJPEG(rgbaBytes: toneMapped.rgbaBytes, width: toneMapped.width, height: toneMapped.height) else {
            throw CameraError.captureFailed(reason: "Unable to encode developed RAW image.")
        }
        return OrchestratedCaptureOutput(
            imageData: jpeg,
            fileExtension: "jpg",
            engineSummary: "Bayer RAW Demosaic + AgX",
            measuredMilliseconds: Self.msSince(start)
        )
    }

    // MARK: - 4. Three-Band YCbCr & Vision-Protected Skin Processing Pipeline

    public func applyProSkinProcessing(
        jpegData: Data,
        parameters: SkinSmoothingEditParameters
    ) async -> Data? {
        guard parameters.isEffectivelyActive else { return jpegData }
        guard let decoded = Self.decodeRGBAFloat(from: jpegData, maxDimension: 3072) else { return nil }

        let faces: [DetectedFaceLandmarks]
        if parameters.protectFacialFeatures,
           let cgImg = Self.makeCGImageRGBA8(from: jpegData) {
            faces = FacialLandmarkDetector.detectFaces(in: cgImg, orientation: .up)
        } else {
            faces = []
        }

        let outcome = await skinPipeline.process(
            rgbaFloat: decoded.rgbaFloat,
            width: decoded.width,
            height: decoded.height,
            parameters: parameters,
            faces: faces
        )
        switch outcome {
        case .completed(let result):
            return Self.encodeJPEG(rgbaFloat: result.rgbaFloat, width: result.width, height: result.height)
        case .bypassedOriginal, .cancelledForThermalBudget:
            return jpegData
        }
    }

    // MARK: - 5. Joint Bilateral Depth Refinement + Optical Bokeh Engine

    public func applyDepthOpticalBokeh(
        jpegData: Data,
        depthValues: [Float],
        depthWidth: Int,
        depthHeight: Int,
        matteBytes: [UInt8]? = nil,
        refocus: DepthRefocusEditParameters
    ) async -> OrchestratedCaptureOutput? {
        guard refocus.isEnabled, depthWidth > 0, depthHeight > 0,
              depthValues.count == depthWidth * depthHeight else {
            return nil
        }
        let start = ContinuousClock.now
        guard let decoded = Self.decodeRGBA8(from: jpegData, maxDimension: 2048) else { return nil }
        let w = decoded.width
        let h = decoded.height

        let alignedMatte: [UInt8]? = (matteBytes?.count == w * h) ? matteBytes : nil
        guard let refined = try? await depthRefiner.refine(
            guideRGBABytes: decoded.rgbaBytes,
            guideWidth: w,
            guideHeight: h,
            rawDepth: depthValues,
            depthWidth: depthWidth,
            depthHeight: depthHeight,
            subjectMatteBytes: alignedMatte
        ) else {
            return nil
        }

        // Sample focus-plane depth at normalized tap coordinate
        let fx = min(max(Int(refocus.focusPointX * Double(w - 1)), 0), w - 1)
        let fy = min(max(Int(refocus.focusPointY * Double(h - 1)), 0), h - 1)
        let focusDepth = refocus.sampledFocusDepth ?? refined.refinedDepth[fy * w + fx]
        let transition = max(0.05, refocus.focusTransitionWidth)
        let fStopScale = Float(max(0.0, (16.0 - refocus.simulatedApertureFStop) / 14.6))

        var cocMap = [Float](repeating: 0.0, count: w * h)
        for i in 0..<(w * h) {
            let d = refined.refinedDepth[i]
            if !d.isFinite || d <= 1e-5 {
                cocMap[i] = 0.0
                continue
            }
            let diff = abs(d - focusDepth)
            let normalized = max(0.0, (diff - transition * 0.4) / max(transition * 2.5, 0.1))
            cocMap[i] = min(max(normalized * fStopScale, 0.0), 1.0)
        }

        var rgbaFloat = [Float](repeating: 0.0, count: w * h * 4)
        for i in 0..<(w * h * 4) {
            rgbaFloat[i] = Float(decoded.rgbaBytes[i]) / 255.0
        }

        let maxRadius = min(max(Int((Double(max(w, h)) / 2048.0) * 28.0 * Double(fStopScale)), 4), 64)
        let bokehConfig = OpticalBokehRenderConfig(
            profile: refocus.bokehProfile,
            maxBlurRadiusPixels: maxRadius,
            specularBoost: 1.25
        )
        let rendered = await bokehEngine.renderBokeh(
            rgbaFloat: rgbaFloat,
            cocMap: cocMap,
            width: w,
            height: h,
            config: bokehConfig
        )
        guard let jpeg = Self.encodeJPEG(rgbaFloat: rendered.rgbaFloat, width: w, height: h) else {
            return nil
        }
        return OrchestratedCaptureOutput(
            imageData: jpeg,
            fileExtension: "jpg",
            engineSummary: "Joint Bilateral Depth + \(refocus.bokehProfile.displayName) Bokeh",
            measuredMilliseconds: Self.msSince(start)
        )
    }

    // MARK: - Private Pixel Buffer Helpers

    private static func decodeRGBA8(from data: Data, maxDimension: Int) -> (rgbaBytes: [UInt8], width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        let w = cgImg.width
        let h = cgImg.height
        guard w > 0, h > 0 else { return nil }

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (bytes, w, h) : nil
    }

    private static func decodeRGBAFloat(from data: Data, maxDimension: Int) -> (rgbaFloat: [Float], width: Int, height: Int)? {
        guard let decoded = decodeRGBA8(from: data, maxDimension: maxDimension) else { return nil }
        var floats = [Float](repeating: 0.0, count: decoded.rgbaBytes.count)
        for i in 0..<decoded.rgbaBytes.count {
            floats[i] = Float(decoded.rgbaBytes[i]) / 255.0
        }
        return (floats, decoded.width, decoded.height)
    }

    private static func makeCGImageRGBA8(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func encodeJPEG(rgbaBytes: [UInt8], width: Int, height: Int) -> Data? {
        let cs = CGColorSpaceCreateDeviceRGB()
        let dataCopy = Data(rgbaBytes)
        guard let provider = CGDataProvider(data: dataCopy as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func encodeJPEG(rgbaFloat: [Float], width: Int, height: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: rgbaFloat.count)
        for i in 0..<rgbaFloat.count {
            let v = rgbaFloat[i].isFinite ? min(max(rgbaFloat[i], 0.0), 1.0) : 0.0
            bytes[i] = UInt8((v * 255.0).rounded())
        }
        return encodeJPEG(rgbaBytes: bytes, width: width, height: height)
    }

    private static func estimateSharpness(rgbaBytes: [UInt8], width: Int, height: Int) -> Double {
        guard width >= 4, height >= 4 else { return 1.0 }
        var sumDiff = 0.0
        var count = 0
        let step = max(1, min(width, height) / 64)
        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                let c = Int(rgbaBytes[(y * width + x) * 4])
                let r = Int(rgbaBytes[(y * width + (x + 1)) * 4])
                let d = Int(rgbaBytes[((y + 1) * width + x) * 4])
                sumDiff += Double(abs(c - r) + abs(c - d))
                count += 1
                x += step
            }
            y += step
        }
        return count > 0 ? (sumDiff / Double(count)) : 1.0
    }

    private static func msSince(_ start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
    }
}
