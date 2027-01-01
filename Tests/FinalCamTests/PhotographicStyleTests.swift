import Foundation
import ImageProcessing
import XCTest

final class PhotographicStyleTests: XCTestCase {
    func testImageEditRecipeDecodesLegacyJSONWithoutPhotographicStyle() throws {
        let legacyJSON = """
        {
            "exposureEV": 0.25,
            "highlights": 0.0,
            "shadows": 0.0,
            "contrast": 1.0,
            "vibrance": 0.0,
            "warmthKelvinShift": 0.0,
            "tintShift": 0.0,
            "sharpening": 0.0,
            "noiseReduction": 0.0,
            "filmGrain": 0.0,
            "skinSmoothing": 0.0,
            "textureProtection": 0.75
        }
        """
        let decoded = try JSONDecoder().decode(ImageEditRecipe.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.photographicStyle)
        XCTAssertEqual(decoded.exposureEV, 0.25, accuracy: 1e-6)

        var styledRecipe = ImageEditRecipe()
        XCTAssertTrue(styledRecipe.isIdentity)
        styledRecipe.photographicStyle = PhotographicStylePreset.naturalWarm.defaultParameters
        XCTAssertFalse(styledRecipe.isIdentity)
    }

    func testZeroIntensityStyleLeavesPixelsBitExact() async {
        let engine = PhotographicStyleEngine()
        let rgba: [Float] = [
            0.72, 0.50, 0.40, 1.0,
            0.18, 0.42, 0.78, 1.0,
            0.50, 0.50, 0.50, 1.0,
            0.90, 0.82, 0.75, 1.0
        ]
        let neutral = PhotographicStyleParameters(preset: .richContrast, tone: -0.5, color: 0.6, paletteIntensity: 0.0)
        let res = await engine.applyStyle(rgbaFloat: rgba, width: 2, height: 2, parameters: neutral, preferGPU: false)
        XCTAssertEqual(res.rgbaFloat, rgba)
    }

    func testToneAxisLiftsMidtonesAndMonochromeProducesNeutralChannels() async {
        let engine = PhotographicStyleEngine()
        let rgba: [Float] = [0.60, 0.40, 0.25, 1.0]

        let lifted = await engine.applyStyle(
            rgbaFloat: rgba,
            width: 1,
            height: 1,
            parameters: PhotographicStyleParameters(preset: .standard, tone: 0.6, color: 0.0, paletteIntensity: 1.0),
            preferGPU: false
        )
        let deepened = await engine.applyStyle(
            rgbaFloat: rgba,
            width: 1,
            height: 1,
            parameters: PhotographicStyleParameters(preset: .standard, tone: -0.6, color: 0.0, paletteIntensity: 1.0),
            preferGPU: false
        )
        XCTAssertGreaterThan(lifted.rgbaFloat[0], deepened.rgbaFloat[0])
        XCTAssertGreaterThan(lifted.rgbaFloat[1], deepened.rgbaFloat[1])

        let mono = await engine.applyStyle(
            rgbaFloat: rgba,
            width: 1,
            height: 1,
            parameters: PhotographicStylePreset.monochromeSilver.defaultParameters,
            preferGPU: false
        )
        XCTAssertEqual(mono.rgbaFloat[0], mono.rgbaFloat[1], accuracy: 1e-5)
        XCTAssertEqual(mono.rgbaFloat[1], mono.rgbaFloat[2], accuracy: 1e-5)
    }

    func testSkinUndertoneProtectionReducesChromaticDriftOnSkinPixels() async {
        let engine = PhotographicStyleEngine()
        // Natural warm skin pixel
        let skinRGBA: [Float] = [0.76, 0.56, 0.45, 1.0]

        let protected = await engine.applyStyle(
            rgbaFloat: skinRGBA,
            width: 1,
            height: 1,
            parameters: PhotographicStyleParameters(
                preset: .vibrantEditorial,
                tone: 0.0,
                color: 0.85,
                paletteIntensity: 1.0,
                protectSkinUndertones: true
            ),
            preferGPU: false
        )
        let unprotected = await engine.applyStyle(
            rgbaFloat: skinRGBA,
            width: 1,
            height: 1,
            parameters: PhotographicStyleParameters(
                preset: .vibrantEditorial,
                tone: 0.0,
                color: 0.85,
                paletteIntensity: 1.0,
                protectSkinUndertones: false
            ),
            preferGPU: false
        )

        let protectedShift = abs(protected.rgbaFloat[0] - skinRGBA[0]) + abs(protected.rgbaFloat[2] - skinRGBA[2])
        let unprotectedShift = abs(unprotected.rgbaFloat[0] - skinRGBA[0]) + abs(unprotected.rgbaFloat[2] - skinRGBA[2])
        XCTAssertLessThan(protectedShift, unprotectedShift, "Skin-undertone protection must reduce chromatic drift on skin hues")
    }
}
