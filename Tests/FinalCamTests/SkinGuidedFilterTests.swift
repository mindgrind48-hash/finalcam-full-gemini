import XCTest
@testable import ImageProcessing

final class SkinGuidedFilterTests: XCTestCase {
    func testThreeBandDecompositionConservesExactIdentity() async {
        let engine = ThreeBandSkinFilterEngine()
        let width = 32
        let height = 32
        var rgba = [Float](repeating: 0.0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let base: Float = 0.55 + 0.05 * Float(x) / Float(width)
                let blemish: Float = ((x / 4 + y / 4) % 2 == 0) ? 0.06 : -0.06
                let pore: Float = ((x + y) % 2 == 0) ? 0.025 : -0.025
                rgba[idx] = min(max(base + blemish + pore, 0.0), 1.0)
                rgba[idx + 1] = min(max(base * 0.82 + blemish * 0.7 + pore, 0.0), 1.0)
                rgba[idx + 2] = min(max(base * 0.70 + blemish * 0.5 + pore, 0.0), 1.0)
                rgba[idx + 3] = 1.0
            }
        }

        let decomp = await engine.decomposeThreeBands(rgbaFloat: rgba, width: width, height: height)
        XCTAssertEqual(decomp.baseBand.count, width * height * 3)
        XCTAssertEqual(decomp.blemishBand.count, width * height * 3)
        XCTAssertEqual(decomp.poreBand.count, width * height * 3)

        var maxErr: Float = 0.0
        for i in 0..<(width * height) {
            for c in 0..<3 {
                let reconstructed = decomp.baseBand[i * 3 + c]
                    + decomp.blemishBand[i * 3 + c]
                    + decomp.poreBand[i * 3 + c]
                let original = rgba[i * 4 + c]
                maxErr = max(maxErr, abs(reconstructed - original))
            }
        }
        XCTAssertLessThan(maxErr, 1e-5, "Base + Blemish + Pore must exactly reconstruct input pixels")
    }

    func testPreviewAnd48MPExportMatchPhysicalSpatialScale() {
        let mapper = SkinResolutionScaleMapper()
        let params = SkinThreeBandParameters()

        let preview = mapper.resolve(width: 1200, height: 900, parameters: params)
        let export48MP = mapper.resolve(width: 8064, height: 6048, parameters: params)

        XCTAssertGreaterThan(export48MP.fineSubsampleFactor, preview.fineSubsampleFactor)
        XCTAssertEqual(
            preview.effectiveFineFraction,
            export48MP.effectiveFineFraction,
            accuracy: 0.002,
            "Preview and 48 MP export must maintain matched physical fine-band radius"
        )
        XCTAssertEqual(
            preview.effectiveCoarseFraction,
            export48MP.effectiveCoarseFraction,
            accuracy: 0.004,
            "Preview and 48 MP export must maintain matched physical coarse-band radius"
        )
    }

    func testEdgePreservationAndProtectionMaskEnforcement() async {
        let engine = ThreeBandSkinFilterEngine()
        let width = 32
        let height = 32
        var rgba = [Float](repeating: 0.0, count: width * height * 4)
        var mask = [Float](repeating: 1.0, count: width * height)

        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                // Sharp high-contrast vertical edge at x == 16
                let val: Float = x < 16 ? 0.15 : 0.85
                rgba[idx] = val
                rgba[idx + 1] = val
                rgba[idx + 2] = val
                rgba[idx + 3] = 1.0
                if y < 8 {
                    mask[y * width + x] = 0.0 // Protected region (e.g. eye/eyebrow)
                }
            }
        }

        let params = SkinThreeBandParameters(
            baseSmoothing: 0.3,
            blemishReduction: 0.8,
            poreRetention: 1.0,
            overallStrength: 1.0
        )
        let result = await engine.applyThreeBandSmoothing(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: params,
            protectionMask: mask,
            preferGPU: true
        )

        // Protected pixels (y < 8) must remain untouched
        let protectedIdx = (2 * width + 10) * 4
        XCTAssertEqual(result.rgbaFloat[protectedIdx], rgba[protectedIdx], accuracy: 1e-5)

        // Sharp step edge at x == 15 vs x == 16 must remain well preserved (contrast > 0.50)
        let leftEdge = result.rgbaFloat[(20 * width + 15) * 4]
        let rightEdge = result.rgbaFloat[(20 * width + 16) * 4]
        XCTAssertGreaterThan(rightEdge - leftEdge, 0.50, "Guided filter must preserve sharp structural edges")
        XCTAssertGreaterThanOrEqual(result.measuredMilliseconds, 0.0)
    }

    func testPoreRetentionPreservesHighFrequencyDetailWhileSmoothingBlemishes() async {
        let engine = ThreeBandSkinFilterEngine()
        let width = 40
        let height = 40
        var rgba = [Float](repeating: 0.0, count: width * height * 4)

        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let pore: Float = ((x + y) % 2 == 0) ? 0.03 : -0.03
                let base: Float = 0.60
                rgba[idx] = base + pore
                rgba[idx + 1] = base * 0.85 + pore
                rgba[idx + 2] = base * 0.72 + pore
                rgba[idx + 3] = 1.0
            }
        }

        let highRetention = await engine.applyThreeBandSmoothing(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: SkinThreeBandParameters(baseSmoothing: 0.0, blemishReduction: 0.7, poreRetention: 1.0, overallStrength: 1.0),
            preferGPU: true
        )
        let lowRetention = await engine.applyThreeBandSmoothing(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: SkinThreeBandParameters(baseSmoothing: 0.0, blemishReduction: 0.7, poreRetention: 0.1, overallStrength: 1.0),
            preferGPU: true
        )

        func highFreqEnergy(_ buf: [Float]) -> Float {
            var sum: Float = 0
            for y in 4..<(height - 4) {
                for x in 4..<(width - 5) {
                    let a = buf[(y * width + x) * 4]
                    let b = buf[(y * width + x + 1) * 4]
                    sum += abs(a - b)
                }
            }
            return sum
        }

        XCTAssertGreaterThan(
            highFreqEnergy(highRetention.rgbaFloat),
            highFreqEnergy(lowRetention.rgbaFloat) * 1.5,
            "High poreRetention must preserve fine micro-texture significantly better than low poreRetention"
        )
    }
}
