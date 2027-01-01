import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import ImageProcessing
import XCTest

final class ImageProcessingTests: XCTestCase {
    func testIdentityRecipeReportsIsIdentity() {
        let recipe = ImageEditRecipe.identity
        XCTAssertTrue(recipe.isIdentity)
        XCTAssertEqual(recipe.exposureEV, 0.0, accuracy: 0.0001)
        XCTAssertEqual(recipe.contrast, 1.0, accuracy: 0.0001)
        XCTAssertEqual(recipe.textureProtection, 0.75, accuracy: 0.0001)
    }

    func testRecipeClampsOutOfRangeAndNonFiniteValues() {
        let clamped = ImageEditRecipe(
            exposureEV: 9.5,
            highlights: -5.0,
            shadows: .infinity,
            contrast: 0.1,
            vibrance: .nan,
            warmthKelvinShift: -9000.0,
            tintShift: 120.0,
            sharpening: 3.0,
            noiseReduction: -2.0,
            filmGrain: 5.0,
            skinSmoothing: 1.5,
            textureProtection: -1.0
        )

        XCTAssertEqual(clamped.exposureEV, 2.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.highlights, -1.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.shadows, 0.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.contrast, 0.75, accuracy: 0.0001)
        XCTAssertEqual(clamped.vibrance, 0.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.warmthKelvinShift, -1500.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.tintShift, 50.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.sharpening, 1.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.noiseReduction, 0.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.filmGrain, 1.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.skinSmoothing, 1.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.textureProtection, 0.0, accuracy: 0.0001)
        XCTAssertFalse(clamped.isIdentity)
    }

    func testRecipeCodableRoundTrip() throws {
        let original = ProcessingPreset.softPortrait.recipe
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ImageEditRecipe.self, from: encoded)
        XCTAssertEqual(original, decoded)
    }

    func testPresetsAreDeterministicAndPreserveTextureProtection() {
        XCTAssertTrue(ProcessingPreset.natural.recipe.isIdentity)
        XCTAssertFalse(ProcessingPreset.crispDetail.recipe.isIdentity)
        XCTAssertFalse(ProcessingPreset.softPortrait.recipe.isIdentity)
        XCTAssertFalse(ProcessingPreset.filmicNeutral.recipe.isIdentity)

        for preset in ProcessingPreset.allCases {
            XCTAssertGreaterThanOrEqual(preset.recipe.textureProtection, 0.75)
            XCTAssertLessThanOrEqual(preset.recipe.skinSmoothing, 0.35)
        }
    }

    func testPipelineRendersSyntheticImageAndExportsJPEG() async {
        let processor = ImageProcessingActor()
        let extent = CGRect(x: 0, y: 0, width: 64, height: 48)
        let synthetic = CIImage(color: CIColor(red: 0.45, green: 0.55, blue: 0.65, alpha: 1.0))
            .cropped(to: extent)

        // Encode a valid synthetic JPEG in memory so only Sendable Data crosses actor boundaries in Swift 6
        let ciContext = CIContext()
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let sourceJPEG = ciContext.jpegRepresentation(of: synthetic, colorSpace: colorSpace) else {
            XCTFail("Failed to synthesize baseline JPEG fixture.")
            return
        }

        // Identity pass-through preserves dimensions
        let identityCG = await processor.renderCGImage(
            from: sourceJPEG,
            recipe: .identity
        )
        XCTAssertNotNil(identityCG)
        XCTAssertEqual(identityCG?.width, 64)
        XCTAssertEqual(identityCG?.height, 48)

        // Full preset graph preserves dimensions without crashing
        let styledCG = await processor.renderCGImage(
            from: sourceJPEG,
            recipe: ProcessingPreset.softPortrait.recipe
        )
        XCTAssertNotNil(styledCG)
        XCTAssertEqual(styledCG?.width, 64)
        XCTAssertEqual(styledCG?.height, 48)

        // Downscaled preview respects maxDimension
        let renderedCG = await processor.renderCGImage(
            from: sourceJPEG,
            recipe: ProcessingPreset.filmicNeutral.recipe,
            maxDimension: 32
        )
        XCTAssertNotNil(renderedCG)
        XCTAssertEqual(renderedCG?.width, 32)
        XCTAssertEqual(renderedCG?.height, 24)

        let exportedJPEG = await processor.renderJPEGData(
            from: sourceJPEG,
            recipe: ProcessingPreset.crispDetail.recipe,
            compressionQuality: 0.90
        )
        XCTAssertNotNil(exportedJPEG)
        if let bytes = exportedJPEG {
            XCTAssertGreaterThan(bytes.count, 100)
            XCTAssertEqual(bytes[0], 0xFF)
            XCTAssertEqual(bytes[1], 0xD8)
        }
    }
}
