import XCTest
import CoreGraphics
import ImageIO
import ImageProcessing
@testable import FinalCam

final class Phase1EngineBugFixTests: XCTestCase {

    // MARK: - 1. HDR Alignment (Textured Checkerboard with +/-24 px Pyramid)

    func testHDRAlignmentRecoversLargeShiftOnTexturedCheckerboard() {
        let w = 96
        let h = 96
        var refBytes = [UInt8](repeating: 255, count: w * h * 4)
        var targetBytes = [UInt8](repeating: 255, count: w * h * 4)

        // Textured multi-frequency checkerboard pattern (not flat colors)
        for y in 0..<h {
            for x in 0..<w {
                let checker = ((x / 8) + (y / 8)) % 2 == 0 ? 195 : 55
                let fine = ((x * 3 + y * 5) % 11) * 4
                let val = UInt8(min(max(checker + fine, 15), 245))
                let idx = (y * w + x) * 4
                refBytes[idx] = val
                refBytes[idx + 1] = val
                refBytes[idx + 2] = val
                refBytes[idx + 3] = 255
            }
        }

        let trueDX = 10
        let trueDY = -7
        for y in 0..<h {
            for x in 0..<w {
                let sx = min(max(x - trueDX, 0), w - 1)
                let sy = min(max(y - trueDY, 0), h - 1)
                let srcIdx = (sy * w + sx) * 4
                let dstIdx = (y * w + x) * 4
                targetBytes[dstIdx] = refBytes[srcIdx]
                targetBytes[dstIdx + 1] = refBytes[srcIdx + 1]
                targetBytes[dstIdx + 2] = refBytes[srcIdx + 2]
                targetBytes[dstIdx + 3] = 255
            }
        }

        let refFrame = HDRBracketFrame(rgbaBytes: refBytes, width: w, height: h, exposureBiasEV: 0.0)
        let targetFrame = HDRBracketFrame(rgbaBytes: targetBytes, width: w, height: h, exposureBiasEV: 0.0)

        let aligner = AdvancedHDRAlignment()
        let shift = aligner.estimateExposureCompensatedShift(
            reference: refFrame,
            bracket: targetFrame,
            maxSearchRadius: 24
        )
        XCTAssertLessThanOrEqual(abs(shift.shiftX - trueDX), 1, "Expected shiftX near \(trueDX), got \(shift.shiftX)")
        XCTAssertLessThanOrEqual(abs(shift.shiftY - trueDY), 1, "Expected shiftY near \(trueDY), got \(shift.shiftY)")
    }

    // MARK: - 2. HDR Preview Curve Preserves Midtones

    func testHDRFusionMidtoneIsNotDarkened() async throws {
        let w = 16
        let h = 16
        var midGray = [UInt8](repeating: 128, count: w * h * 4)
        for i in 0..<(w * h) {
            midGray[i * 4 + 3] = 255
        }
        let frame0 = HDRBracketFrame(rgbaBytes: midGray, width: w, height: h, exposureBiasEV: 0.0)
        let frame1 = HDRBracketFrame(rgbaBytes: midGray, width: w, height: h, exposureBiasEV: -2.0)

        let engine = TwoStageHDRFusionEngine(forceCPUFallback: true)
        let result = try await engine.fuseBrackets([frame0, frame1])
        let centerR = result.previewRGBABytes[(h / 2 * w + w / 2) * 4]
        XCTAssertGreaterThan(centerR, 100, "Midtone gray should not be crushed by HDR preview curve")
        XCTAssertLessThan(centerR, 175)
    }

    // MARK: - 3. ISO 21496-1 Gain Map Auxiliary Metadata Export

    func testGainMapExportIncludesAuxiliaryMetadata() throws {
        let w = 16
        let h = 16
        var sdr = [UInt8](repeating: 128, count: w * h * 4)
        for i in 0..<(w * h) {
            sdr[i * 4 + 3] = 255
        }
        let hdr = [Float](repeating: 1.5, count: w * h * 3)
        let exporter = ISO21496GainMapExporter()
        let payload = try exporter.generateGainMap(
            linearHDRRGB: hdr,
            sdrRGBABytes: sdr,
            width: w,
            height: h
        )
        let data = try XCTUnwrap(
            exporter.exportContainerWithGainMap(sdrRGBABytes: sdr, payload: payload, preferHEIC: false)
        )
        XCTAssertFalse(data.isEmpty)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source,
            0,
            kCGImageAuxiliaryDataTypeHDRGainMap
        ) as? [CFString: Any]
        XCTAssertNotNil(aux, "Exported JPEG must contain HDR gain map auxiliary data")
        XCTAssertNotNil(aux?[kCGImageAuxiliaryDataInfoMetadata], "Gain map must carry XMP metadata")
    }

    // MARK: - 4. Tone Mapping AgX Single Encoding & Deconvolution

    func testToneMappingAgXNotWashedOutAndDeconvolves() async throws {
        let w = 16
        let h = 16
        let linear = [Float](repeating: 0.18, count: w * h * 3)
        let engine = ToneMappingEngine(forceCPUFallback: true)
        let config = ToneMappingConfiguration(
            curve: .agXInspired,
            exposureOffsetEV: 0.0,
            enable48To24MPSupersampling: false,
            enableDeconvolution: true
        )
        let result = try await engine.toneMap(linearRGBFloats: linear, width: w, height: h, config: config)
        XCTAssertEqual(result.deconvolutionIterations, 2, "Deconvolution must run when enabled")
        // 0.18 linear under AgX (single display encoding) should be mid-gray (~80-170/255), not washed out (>200/255)
        let sampleR = result.rgbaBytes[0]
        XCTAssertGreaterThan(sampleR, 60)
        XCTAssertLessThan(sampleR, 185, "AgX must not apply double display encoding")
    }

    // MARK: - 5. MFSR Reference Frame Selection

    func testMFSRGivesFullWeightToSelectedReferenceFrame() async throws {
        let w = 16
        let h = 16
        var dark = [UInt8](repeating: 30, count: w * h * 4)
        var bright = [UInt8](repeating: 220, count: w * h * 4)
        for i in 0..<(w * h) {
            dark[i * 4 + 3] = 255
            bright[i * 4 + 3] = 255
        }
        // Frame 1 has much higher sharpnessScore so it becomes the reference frame
        let meta0 = BurstFrameCaptureMetadata(
            frameIndex: 0, timestampSeconds: 0.0, exposureDurationSeconds: 1.0 / 60.0,
            iso: 100, sharpnessScore: 0.2, width: w, height: h
        )
        let meta1 = BurstFrameCaptureMetadata(
            frameIndex: 1, timestampSeconds: 0.02, exposureDurationSeconds: 1.0 / 60.0,
            iso: 100, sharpnessScore: 9.5, width: w, height: h
        )
        let engine = WronskiMFSREngine(forceCPUFallback: true)
        let config = MFSRConfiguration(scaleFactor: 1.0)
        let result = try await engine.superResolve(
            burst: [
                MFSRBurstFrame(rgbaBytes: dark, metadata: meta0),
                MFSRBurstFrame(rgbaBytes: bright, metadata: meta1)
            ],
            config: config
        )
        XCTAssertEqual(result.referenceFrameIndex, 1)
        XCTAssertGreaterThan(result.rgbaBytes[0], 150, "Output must anchor to sharpest reference frame (index 1)")
    }

    // MARK: - 6. Vault Store Resilience, Format Extension & Manifest Collision Guard

    func testVaultStoreSurvivesCorruptRecordAndPreservesFormatAndProtectsManifest() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamVaultPhase1Test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = CaptureFirstVaultStore(rootDirectory: tmpDir)
        let bundle = try await store.createBundle(route: .twoStageAuraHDR5Frame)

        // Storing a file named manifest.json must throw reservedFilename instead of overwriting manifest
        do {
            _ = try await store.storeAsset(
                bundleID: bundle.id,
                role: .burstFrame,
                filename: "manifest.json",
                data: Data([1, 2, 3])
            )
            XCTFail("Expected reservedFilename error for manifest.json")
        } catch {
            // Expected
        }

        // Merged output with JPEG header must get .jpg extension, not hardcoded .heic
        let merged = try await store.runBackgroundMerge(bundleID: bundle.id) { _ in
            Data([0xFF, 0xD8, 0xFF, 0xE0])
        }
        let mergedEntry = try XCTUnwrap(merged.entries.first(where: { $0.role == .mergedOutput }))
        XCTAssertTrue(mergedEntry.relativeFilename.hasSuffix(".jpg"), "JPEG output must use .jpg extension")

        // Create a second pending bundle and a corrupt bundle directory
        let pending = try await store.createBundle(route: .nightMultiFrameBurst)
        let badDir = tmpDir.appendingPathComponent("corrupt-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try Data("{{corrupt-json".utf8).write(to: badDir.appendingPathComponent("manifest.json"))

        let recovered = try await store.recoverIncompleteMerges()
        XCTAssertTrue(recovered.contains(pending.id), "Corrupt bundle must not block recovery of healthy bundles")
    }

    // MARK: - 7. Depth Refinement Excludes Missing Depth (Zero / NaN)

    func testJointBilateralDepthRefinerIgnoresMissingZeroDepth() async throws {
        let w = 8
        let h = 8
        var guide = [UInt8](repeating: 128, count: w * h * 4)
        for i in 0..<(w * h) { guide[i * 4 + 3] = 255 }
        var rawDepth = [Float](repeating: 2.0, count: w * h)
        for i in 0..<(w * h / 2) {
            rawDepth[i] = 0.0
        }
        let refiner = JointBilateralDepthRefiner(forceCPUFallback: true)
        let result = try await refiner.refine(
            guideRGBABytes: guide,
            guideWidth: w,
            guideHeight: h,
            rawDepth: rawDepth,
            depthWidth: w,
            depthHeight: h,
            subjectMatteBytes: nil,
            config: JointBilateralDepthConfig(radius: 2)
        )
        let boundaryIdx = (h / 2) * w + (w / 2)
        XCTAssertGreaterThan(result.refinedDepth[boundaryIdx], 1.85, "Missing depth (0.0) must not pull valid depth toward zero")
    }

    // MARK: - 8. Optical Bokeh Radius > 16 & No Foreground Bleed

    func testOpticalBokehSupportsLargeRadiusAndBlocksSharpForegroundBleed() async {
        let config = OpticalBokehRenderConfig(profile: .planar, maxBlurRadiusPixels: 48, specularBoost: 0.0)
        XCTAssertEqual(config.maxBlurRadiusPixels, 48, "Bokeh radius must allow values > 16 up to 64")

        let w = 16
        let h = 16
        var rgba = [Float](repeating: 0.0, count: w * h * 4)
        var coc = [Float](repeating: 1.0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                if x < w / 2 {
                    rgba[idx * 4] = 1.0
                    rgba[idx * 4 + 3] = 1.0
                    coc[idx] = 0.0
                } else {
                    rgba[idx * 4 + 2] = 1.0
                    rgba[idx * 4 + 3] = 1.0
                    coc[idx] = 1.0
                }
            }
        }
        let engine = OpticalBokehEngine(device: nil)
        let smallCfg = OpticalBokehRenderConfig(profile: .planar, maxBlurRadiusPixels: 4, specularBoost: 0.0)
        let result = await engine.renderBokeh(rgbaFloat: rgba, cocMap: coc, width: w, height: h, config: smallCfg, preferGPU: false)
        let adjIdx = (h / 2) * w + (w / 2)
        XCTAssertLessThan(result.rgbaFloat[adjIdx * 4], 0.01, "Sharp foreground must not bleed into blurred background")
    }
}
