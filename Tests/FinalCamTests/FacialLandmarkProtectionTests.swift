import XCTest
import CoreGraphics
@testable import ImageProcessing

final class FacialLandmarkProtectionTests: XCTestCase {
    func testVisionCoordinateConversionMatchesTopLeftPixelSpace() {
        // Vision bbox: lower-left origin at (0.2, 0.3), size (0.4, 0.4) -> top edge at y=0.7 from bottom => y=0.3 from top
        let visionBox = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.4)
        let topLeftRect = FacialLandmarkDetector.convertVisionBoundingBox(visionBox)
        XCTAssertEqual(topLeftRect.x, 0.2, accuracy: 1e-5)
        XCTAssertEqual(topLeftRect.y, 0.3, accuracy: 1e-5)
        XCTAssertEqual(topLeftRect.width, 0.4, accuracy: 1e-5)
        XCTAssertEqual(topLeftRect.height, 0.4, accuracy: 1e-5)

        // Region point (0.5, 1.0) is top-center of face bbox -> (0.4, 0.3) in top-left image space
        let topCenter = FacialLandmarkDetector.convertVisionPoint(
            regionPoint: CGPoint(x: 0.5, y: 1.0),
            visionBoundingBox: visionBox
        )
        XCTAssertEqual(topCenter.x, 0.4, accuracy: 1e-5)
        XCTAssertEqual(topCenter.y, 0.3, accuracy: 1e-5)
    }

    func testProtectionMaskProtectsEyesEyebrowsEyelashesLipsAndSemanticMattes() {
        let face = DetectedFaceLandmarks(
            boundingBox: NormalizedImageRect(x: 0.2, y: 0.15, width: 0.6, height: 0.7),
            leftEye: [
                NormalizedLandmarkPoint(x: 0.32, y: 0.40),
                NormalizedLandmarkPoint(x: 0.42, y: 0.38),
                NormalizedLandmarkPoint(x: 0.44, y: 0.42),
                NormalizedLandmarkPoint(x: 0.32, y: 0.43),
            ],
            rightEye: [
                NormalizedLandmarkPoint(x: 0.56, y: 0.40),
                NormalizedLandmarkPoint(x: 0.66, y: 0.38),
                NormalizedLandmarkPoint(x: 0.68, y: 0.42),
                NormalizedLandmarkPoint(x: 0.56, y: 0.43),
            ],
            leftEyebrow: [
                NormalizedLandmarkPoint(x: 0.30, y: 0.31),
                NormalizedLandmarkPoint(x: 0.44, y: 0.30),
            ],
            rightEyebrow: [
                NormalizedLandmarkPoint(x: 0.55, y: 0.30),
                NormalizedLandmarkPoint(x: 0.69, y: 0.31),
            ],
            outerLips: [
                NormalizedLandmarkPoint(x: 0.40, y: 0.68),
                NormalizedLandmarkPoint(x: 0.60, y: 0.68),
                NormalizedLandmarkPoint(x: 0.58, y: 0.74),
                NormalizedLandmarkPoint(x: 0.42, y: 0.74),
            ]
        )

        let width = 64
        let height = 64

        // Hair matte along top 8 rows, glasses strip on right temple, teeth spot inside lips
        var hairBytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<8 {
            for x in 0..<width { hairBytes[y * width + x] = 255 }
        }
        var glassesBytes = [UInt8](repeating: 0, count: width * height)
        for y in 24..<29 {
            for x in 46..<54 { glassesBytes[y * width + x] = 255 }
        }
        var teethBytes = [UInt8](repeating: 0, count: width * height)
        for y in 44..<47 {
            for x in 28..<36 { teethBytes[y * width + x] = 255 }
        }

        let mattes = SemanticProtectionMatteSet(
            hair: SemanticProtectionMatteInput(width: width, height: height, bytes: hairBytes),
            teeth: SemanticProtectionMatteInput(width: width, height: height, bytes: teethBytes),
            glasses: SemanticProtectionMatteInput(width: width, height: height, bytes: glassesBytes)
        )

        let generator = SkinProtectionMaskGenerator()
        let result = generator.generateMask(
            width: width,
            height: height,
            faces: [face],
            semanticMattes: mattes
        )

        XCTAssertTrue(result.usedVisionLandmarks)
        XCTAssertTrue(result.protectedHairMatte)
        XCTAssertTrue(result.protectedTeethMatte)
        XCTAssertTrue(result.protectedGlassesMatte)
        XCTAssertEqual(result.protectedFaceCount, 1)

        // Left eye center (~24, 26) must be fully protected
        XCTAssertLessThan(result.mask[26 * width + 24], 0.05)
        // Upper eyelash zone just above left eye (~24, 23) must be protected
        XCTAssertLessThan(result.mask[23 * width + 24], 0.15)
        // Eyebrow (~24, 19) must be protected
        XCTAssertLessThan(result.mask[19 * width + 24], 0.05)
        // Lips & teeth (~32, 45) must be protected
        XCTAssertLessThan(result.mask[45 * width + 32], 0.05)
        // Hair (~32, 3) and glasses (~50, 26) must be protected
        XCTAssertLessThan(result.mask[3 * width + 32], 0.05)
        XCTAssertLessThan(result.mask[26 * width + 50], 0.05)
        // Unprotected cheek skin (~22, 37) must remain editable (> 0.90)
        XCTAssertGreaterThan(result.mask[37 * width + 22], 0.90)
    }

    func testConservativeRednessReductionAcrossLightingConditions() {
        let reducer = SkinRednessReducer()
        let width = 16
        let height = 16
        // Mask protects top half (e.g. lips/eyes) and exposes bottom half (cheek skin)
        var mask = [Float](repeating: 1.0, count: width * height)
        for y in 0..<8 {
            for x in 0..<width { mask[y * width + x] = 0.0 }
        }

        // Test three lighting conditions: daylight neutral, warm tungsten, dim low-key
        let lightingCases: [(String, Float, Float, Float)] = [
            ("Daylight", 0.72, 0.44, 0.38),
            ("WarmTungsten", 0.80, 0.50, 0.32),
            ("DimLowKey", 0.28, 0.16, 0.14),
        ]

        let params = SkinRednessParameters(strength: 0.6, rednessThreshold: 0.06, maxChromaShift: 0.10)

        for (label, r, g, b) in lightingCases {
            var rgba = [Float](repeating: 0.0, count: width * height * 4)
            for i in 0..<(width * height) {
                rgba[i * 4] = r
                rgba[i * 4 + 1] = g
                rgba[i * 4 + 2] = b
                rgba[i * 4 + 3] = 1.0
            }

            let res = reducer.reduceRedness(
                rgbaFloat: rgba,
                width: width,
                height: height,
                parameters: params,
                protectionMask: mask
            )

            // Protected region pixel (2, 2) must be untouched
            let pIdx = (2 * width + 2) * 4
            XCTAssertEqual(res.rgbaFloat[pIdx], r, accuracy: 1e-6, "\(label): protected pixel must not shift")

            // Unprotected cheek pixel (12, 12) must have reduced redness while preserving luminance
            let cIdx = (12 * width + 12) * 4
            let newR = res.rgbaFloat[cIdx]
            let newG = res.rgbaFloat[cIdx + 1]
            let newB = res.rgbaFloat[cIdx + 2]

            XCTAssertLessThan(newR, r, "\(label): redness should be reduced on cheek skin")
            XCTAssertLessThanOrEqual(res.maxAppliedRedShift, params.maxChromaShift + 1e-5, "\(label): shift must stay conservative")

            let oldLuma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let newLuma = 0.2126 * newR + 0.7152 * newG + 0.0722 * newB
            XCTAssertEqual(newLuma, oldLuma, accuracy: 1e-3, "\(label): Rec.709 luminance must be preserved")
        }
    }
}
