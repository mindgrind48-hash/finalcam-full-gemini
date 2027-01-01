import CoreGraphics
import Foundation
import ImageProcessing
import simd
import XCTest

final class Phase19HDRLabTests: XCTestCase {
    // MARK: - 12-Engine HDR Lab Catalog & Dual-Zone AI HDR Metering

    func testAll12HDREnginesHaveValidScoresAndEVLadders() {
        XCTAssertEqual(HDREngineProfile.allCases.count, 12)
        for engine in HDREngineProfile.allCases {
            XCTAssertGreaterThanOrEqual(engine.labGuideScoreOutOf100, 80)
            XCTAssertLessThanOrEqual(engine.labGuideScoreOutOf100, 100)
            XCTAssertGreaterThanOrEqual(engine.targetFrameCount, 1)
            XCTAssertFalse(engine.defaultEVOffsets.isEmpty)
            XCTAssertFalse(engine.architectureSummary.isEmpty)
        }
        XCTAssertTrue(HDREngineProfile.indigo16fDiskStream.usesDiskStreaming)
        XCTAssertEqual(HDREngineProfile.proRAWRescue2Shot.defaultEVOffsets, [0.0, -2.5])
    }

    func testDualZoneSceneAnalyzerPlansBacklitAndLowLightScenes() {
        let backlit = DualZoneSceneAnalyzer.planAIHDR(
            subjectMeanLuma: 0.22,
            globalMeanLuma: 0.72,
            highlightClipFraction: 0.14,
            shadowCrushFraction: 0.18,
            motionMagnitude: 0.05,
            iso: 100,
            isProRAWSupported: true
        )
        XCTAssertEqual(backlit.recommendedEngine, .auraHDR5f)
        XCTAssertEqual(backlit.highlightRescueEV, -3.0, accuracy: 0.01)
        XCTAssertGreaterThan(backlit.shadowLiftEV, 0.5)

        let lowLight = DualZoneSceneAnalyzer.planAIHDR(
            subjectMeanLuma: 0.20,
            globalMeanLuma: 0.20,
            highlightClipFraction: 0.0,
            shadowCrushFraction: 0.25,
            motionMagnitude: 0.04,
            iso: 2400,
            isProRAWSupported: true
        )
        XCTAssertEqual(lowLight.recommendedEngine, .indigo16fDiskStream)
    }

    // MARK: - TrueRadiance HDR Engine

    func testTrueRadianceCompressesHDRHighlightsAndBuildsGainMap() {
        let w = 16
        let h = 16
        var linear = [Float](repeating: 1.0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let b = (y * w + x) * 4
                let val: Float = (x < w / 2) ? 0.18 : 4.0 // 4.0 linear HDR highlight on right half
                linear[b] = val
                linear[b + 1] = val
                linear[b + 2] = val
                linear[b + 3] = 1.0
            }
        }

        let engine = TrueRadianceHDREngine()
        let out = engine.processLinearRGBA(linearRGBA: linear, width: w, height: h)
        XCTAssertEqual(out.sdrRGBA.count, w * h * 4)
        XCTAssertEqual(out.gainMapLog2.count, w * h)
        XCTAssertGreaterThan(out.measuredPeakHeadroomStops, 1.5)

        // All SDR output channels must remain cleanly within [0, 1]
        XCTAssertTrue(out.sdrRGBA.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        // Bright right-half pixels should carry higher gain-map headroom than mid-gray left half
        let leftGain = out.gainMapLog2[8 * w + 2]
        let rightGain = out.gainMapLog2[8 * w + 13]
        XCTAssertGreaterThan(rightGain, leftGain)
    }

    // MARK: - Bradford XYZ D50 -> Linear Display P3

    func testBradfordDNGMatrixMapsD50WhiteToBalancedDisplayP3White() {
        // D50 reference white in CIE XYZ
        let d50White = SIMD3<Float>(0.96422, 1.0, 0.82521)
        let p3White = BradfordDNGColorMatrix.transformRGB(
            d50White,
            matrix: BradfordDNGColorMatrix.xyzD50toLinearDisplayP3
        )
        XCTAssertEqual(p3White.x, 1.0, accuracy: 0.02)
        XCTAssertEqual(p3White.y, 1.0, accuracy: 0.02)
        XCTAssertEqual(p3White.z, 1.0, accuracy: 0.02)

        // Identity ForwardMatrix1 should yield xyzD50toLinearDisplayP3
        let identityFM: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let mat = BradfordDNGColorMatrix.cameraToLinearDisplayP3(forwardMatrix1: identityFM)
        let out = BradfordDNGColorMatrix.transformRGB(d50White, matrix: mat)
        XCTAssertEqual(out.y, 1.0, accuracy: 0.02)
    }

    // MARK: - Semantic Scene Mask Builder

    func testSemanticSceneMaskBuilderDetectsSkyPriorAndFaceEllipse() {
        let w = 16
        let h = 16
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let b = (y * w + x) * 4
                if y < 6 {
                    // Bright blue sky at top
                    rgba[b] = 90; rgba[b + 1] = 165; rgba[b + 2] = 245; rgba[b + 3] = 255
                } else {
                    // Dark warm ground at bottom
                    rgba[b] = 55; rgba[b + 1] = 45; rgba[b + 2] = 35; rgba[b + 3] = 255
                }
            }
        }
        let builder = SemanticSceneMaskBuilder()
        let sky = builder.buildSkyLikelihoodMask(rgbaBytes: rgba, width: w, height: h)
        XCTAssertGreaterThan(sky[1 * w + 8], 0.5)
        XCTAssertLessThan(sky[14 * w + 8], 0.05)

        let face = builder.rasterizeFaceMask(
            normalizedFaceRects: [CGRect(x: 0.35, y: 0.35, width: 0.30, height: 0.30)],
            width: w,
            height: h
        )
        XCTAssertGreaterThan(face[8 * w + 8], 0.8)
        XCTAssertLessThan(face[0], 0.05)
    }

    // MARK: - 2D FFT Wiener Merge & 5-Level Laplacian Mertens Pyramid

    func testWienerFFTMergeReducesZeroMeanNoise() {
        let n = 16
        let count = n * n
        let signal: Float = 0.5
        // 4 noisy frames alternating +/- 0.08 noise around 0.5
        let t0 = (0..<count).map { i in signal + ((i % 2 == 0) ? 0.08 : -0.08) }
        let t1 = (0..<count).map { i in signal + ((i % 2 == 0) ? -0.08 : 0.08) }
        let t2 = (0..<count).map { i in signal + ((i % 3 == 0) ? 0.06 : -0.03) }
        let t3 = (0..<count).map { i in signal + ((i % 3 == 0) ? -0.06 : 0.03) }

        let merged = WienerFFTTemporalMerger.mergeTiles(
            tiles: [t0, t1, t2, t3],
            tileSize: n,
            noiseVariance: 0.01,
            wienerConstant: 4.0
        )
        XCTAssertEqual(merged.count, count)

        let inputMSE = t0.reduce(Float(0)) { $0 + ($1 - signal) * ($1 - signal) } / Float(count)
        let mergedMSE = merged.reduce(Float(0)) { $0 + ($1 - signal) * ($1 - signal) } / Float(count)
        XCTAssertLessThan(mergedMSE, inputMSE * 0.5)
    }

    func testLaplacianMertensPyramidPrefersWellExposedFrame() {
        let w = 16
        let h = 16
        let count = w * h
        let underexposed = [Float](repeating: 0.04, count: count * 4)
        let wellExposed = [Float](repeating: 0.52, count: count * 4)
        let overexposed = [Float](repeating: 0.98, count: count * 4)

        let fused = LaplacianMertensPyramidFusion.fuse(
            framesRGBA: [underexposed, wellExposed, overexposed],
            width: w,
            height: h,
            levels: 5
        )
        XCTAssertEqual(fused.count, count * 4)
        let centerR = fused[(8 * w + 8) * 4]
        XCTAssertEqual(centerR, 0.52, accuracy: 0.12)
    }
}
