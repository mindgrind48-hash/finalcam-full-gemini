import XCTest
@testable import ImageProcessing

final class SkinIntegrationRegressionTests: XCTestCase {
    func testImageEditRecipeCodableBackwardsCompatibilityAndIdentity() throws {
        let legacyRecipe = ImageEditRecipe()
        XCTAssertTrue(legacyRecipe.isIdentity)

        let data = try JSONEncoder().encode(legacyRecipe)
        let decoded = try JSONDecoder().decode(ImageEditRecipe.self, from: data)
        XCTAssertNil(decoded.skinProcessing)
        XCTAssertTrue(decoded.isIdentity)

        var activeRecipe = ImageEditRecipe()
        activeRecipe.skinProcessing = SkinSmoothingEditParameters(isEnabled: true, overallStrength: 0.7)
        XCTAssertFalse(activeRecipe.isIdentity)
    }

    func testOriginalComparisonBypassLeavesPixelsUntouched() async {
        let pipeline = SkinProcessingPipeline()
        let width = 16
        let height = 16
        let rgba = [Float](repeating: 0.55, count: width * height * 4)
        let params = SkinSmoothingEditParameters(isEnabled: true, overallStrength: 0.85)

        let outcome = await pipeline.process(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: params,
            compareOriginal: true
        )

        if case .bypassedOriginal(let out, let w, let h, _) = outcome {
            XCTAssertEqual(w, width)
            XCTAssertEqual(h, height)
            XCTAssertEqual(out, rgba)
        } else {
            XCTFail("Expected bypassedOriginal when compareOriginal is true")
        }
    }

    func testCriticalThermalStateCancelsExportCleanly() async {
        let pipeline = SkinProcessingPipeline()
        let width = 16
        let height = 16
        let rgba = [Float](repeating: 0.5, count: width * height * 4)
        let params = SkinSmoothingEditParameters(isEnabled: true, overallStrength: 0.6)

        let outcome = await pipeline.process(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: params,
            budget: SkinProcessingBudget(maxTileDimension: 2048, abortOnCriticalThermal: true),
            thermalState: .critical
        )

        XCTAssertEqual(outcome, .cancelledForThermalBudget(state: .critical))
    }

    func testTiledExportBoundsMemoryAndMaintainsQualityParity() async {
        let pipeline = SkinProcessingPipeline()
        // Verify 48 MP (8064x6048) memory footprint stays strictly bounded under tiling
        let full48MPBytes = 8064 * 6048 * (4 * 16 + 4)
        let tiled48MPBytes = pipeline.estimatedPeakWorkingBytes(
            width: 8064,
            height: 6048,
            budget: SkinProcessingBudget(maxTileDimension: 2048)
        )
        XCTAssertLessThan(
            tiled48MPBytes,
            full48MPBytes / 10,
            "Tiled 48 MP export must cut peak working memory by more than 10x"
        )

        // Verify tiled execution on a synthetic portrait patch matches single-pass quality closely
        let width = 48
        let height = 48
        var rgba = [Float](repeating: 0.0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let pore: Float = ((x + y) % 2 == 0) ? 0.02 : -0.02
                rgba[idx] = 0.70 + pore
                rgba[idx + 1] = 0.50 + pore
                rgba[idx + 2] = 0.42 + pore
                rgba[idx + 3] = 1.0
            }
        }

        let params = SkinSmoothingEditParameters(
            isEnabled: true,
            overallStrength: 0.75,
            baseSmoothing: 0.20,
            blemishReduction: 0.60,
            poreRetention: 0.90,
            rednessReduction: 0.25,
            protectFacialFeatures: false
        )

        let singlePass = await pipeline.process(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: params,
            budget: SkinProcessingBudget(maxTileDimension: 128),
            thermalState: .nominal
        )
        let tiledPass = await pipeline.process(
            rgbaFloat: rgba,
            width: width,
            height: height,
            parameters: params,
            budget: SkinProcessingBudget(maxTileDimension: 24),
            thermalState: .nominal
        )

        guard case .completed(let singleRes) = singlePass,
              case .completed(let tiledRes) = tiledPass else {
            XCTFail("Both single-pass and tiled skin renders should complete")
            return
        }

        XCTAssertEqual(singleRes.tileCount, 1)
        XCTAssertEqual(tiledRes.tileCount, 4)

        var meanAbsDiff: Float = 0.0
        for i in 0..<singleRes.rgbaFloat.count {
            meanAbsDiff += abs(singleRes.rgbaFloat[i] - tiledRes.rgbaFloat[i])
        }
        meanAbsDiff /= Float(singleRes.rgbaFloat.count)
        XCTAssertLessThan(meanAbsDiff, 0.02, "Tiled export must closely match single-pass preview intent")
    }
}
