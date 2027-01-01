import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import ImageProcessing
import XCTest

final class Phase20EditorAndFilmLookTests: XCTestCase {
    // MARK: - .cube 3D LUT Parser

    func testParsedCubeLUTParsesValid2x2x2CubeWithDomain() {
        let cubeText = """
        # Sample 2x2x2 identity .cube LUT
        TITLE "Test Cinema LUT"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.0 0.0 0.0
        DOMAIN_MAX 1.0 1.0 1.0
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let parsed = ParsedCubeLUT.parse(cubeText: cubeText)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.title, "Test Cinema LUT")
        XCTAssertEqual(parsed?.dimension, 2)
        // 8 entries * 4 Float32s * 4 bytes = 128 bytes
        XCTAssertEqual(parsed?.cubeData.count, 8 * 4 * MemoryLayout<Float>.size)

        // Malformed / truncated LUT must return nil
        XCTAssertNil(ParsedCubeLUT.parse(cubeText: "LUT_3D_SIZE 2\n0.0 0.0 0.0\n"))
    }

    // MARK: - Film Look Engine & Halation

    func testAllBuiltInFilmLooksAndHalationRenderCleanly() {
        XCTAssertEqual(FilmLookPreset.builtInLooks.count, 9)
        let src = CIImage(color: CIColor(red: 0.9, green: 0.85, blue: 0.8, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: 24, height: 24))

        for preset in FilmLookPreset.builtInLooks where preset != .none {
            let params = FilmLookParameters(preset: preset, intensity: 0.8, halationStrength: 0.35)
            let out = FilmLookEngine.apply(to: src, parameters: params)
            XCTAssertEqual(out.extent.width, 24, accuracy: 0.1)
            XCTAssertEqual(out.extent.height, 24, accuracy: 0.1)
        }
    }

    // MARK: - Geometry Transforms

    func testGeometryInscribedScaleAndTransforms() {
        let s0 = GeometryTransformEngine.inscribedScaleFactor(width: 400, height: 300, degrees: 0.0)
        XCTAssertEqual(s0, 1.0, accuracy: 1e-5)

        let s10 = GeometryTransformEngine.inscribedScaleFactor(width: 400, height: 300, degrees: 10.0)
        XCTAssertGreaterThan(s10, 1.15)

        let src = CIImage(color: CIColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        let params = GeometryEditParameters(
            straightenDegrees: 5.0,
            verticalPerspective: 0.25,
            horizontalPerspective: 0.0,
            cropRect: NormalizedCropRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        )
        let out = GeometryTransformEngine.apply(to: src, parameters: params)
        XCTAssertGreaterThan(out.extent.width, 10)
        XCTAssertGreaterThan(out.extent.height, 10)
    }

    // MARK: - Copy/Paste Edit Recipe & Burst Frame Picker

    @MainActor
    func testEditRecipeClipboardCopiesAndPastesRecipe() {
        let clipboard = EditRecipeClipboard()
        XCTAssertFalse(clipboard.hasCopiedRecipe)

        let recipe = ImageEditRecipe(
            exposureEV: 0.4,
            filmLook: FilmLookParameters(preset: .gold200, intensity: 0.9, halationStrength: 0.2),
            geometry: GeometryEditParameters(straightenDegrees: -2.5),
            useLinearRAWSource: true
        )
        XCTAssertFalse(recipe.isIdentity)

        clipboard.copy(recipe)
        XCTAssertTrue(clipboard.hasCopiedRecipe)
        XCTAssertEqual(clipboard.paste(), recipe)

        clipboard.clear()
        XCTAssertFalse(clipboard.hasCopiedRecipe)
    }

    func testBurstFramePickerIdentifiesSharpestFrame() {
        // Blurry uniform tile vs sharp high-contrast checkerboard tile
        let w = 16
        let h = 16
        let blurry = [Float](repeating: 0.5, count: w * h)
        var sharp = [Float](repeating: 0.0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                sharp[y * w + x] = ((x + y) % 2 == 0) ? 1.0 : 0.0
            }
        }
        let sBlurry = BurstFramePickerEvaluator.sharpnessScore(luma: blurry, width: w, height: h)
        let sSharp = BurstFramePickerEvaluator.sharpnessScore(luma: sharp, width: w, height: h)
        XCTAssertGreaterThan(sSharp, sBlurry + 0.1)

        let candidates = BurstFramePickerEvaluator.evaluateCandidates(
            evOffsets: [-2.0, 0.0, 1.0],
            sharpnessScores: [sBlurry, sSharp, sBlurry]
        )
        XCTAssertEqual(candidates.count, 3)
        XCTAssertTrue(candidates[1].isRecommendedSharpest)
        XCTAssertFalse(candidates[0].isRecommendedSharpest)
    }
}
