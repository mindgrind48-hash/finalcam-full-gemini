import CoreGraphics
import Foundation
@preconcurrency import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import CameraEngine
@testable import FinalCam
@testable import ImageProcessing

final class Phase22FinalClosureTests: XCTestCase {
    private func makeTestJPEGWithExifAndGPS() -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Data()
        }
        ctx.setFillColor(red: 0.45, green: 0.55, blue: 0.65, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        guard let cgImage = ctx.makeImage() else { return Data() }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return Data()
        }

        let props: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 16 Pro"
            ],
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifFNumber as String: 1.78,
                kCGImagePropertyExifISOSpeedRatings as String: [100]
            ],
            kCGImagePropertyGPSDictionary as String: [
                kCGImagePropertyGPSLatitude as String: 19.2967,
                kCGImagePropertyGPSLatitudeRef as String: "N",
                kCGImagePropertyGPSLongitude as String: 73.0631,
                kCGImagePropertyGPSLongitudeRef as String: "E"
            ]
        ]

        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    func testMetadataPreservationKeepsExifAndStripsGPSWhenRequested() {
        let sourceData = makeTestJPEGWithExifAndGPS()
        XCTAssertFalse(sourceData.isEmpty)

        let extracted = MetadataPreservationManager.extractMetadata(from: sourceData)
        XCTAssertNotNil(extracted[kCGImagePropertyExifDictionary as String])
        XCTAssertNotNil(extracted[kCGImagePropertyTIFFDictionary as String])
        XCTAssertNotNil(extracted[kCGImagePropertyGPSDictionary as String])

        // Re-embed preserving GPS
        let preserved = MetadataPreservationManager.embedMetadata(
            into: sourceData,
            sourceMetadata: extracted,
            stripGPS: false
        )
        XCTAssertNotNil(preserved)
        let preservedProps = MetadataPreservationManager.extractMetadata(from: preserved ?? Data())
        XCTAssertNotNil(preservedProps[kCGImagePropertyExifDictionary as String])
        XCTAssertNotNil(preservedProps[kCGImagePropertyGPSDictionary as String])

        // Re-embed stripping GPS for privacy
        let stripped = MetadataPreservationManager.embedMetadata(
            into: sourceData,
            sourceMetadata: extracted,
            stripGPS: true
        )
        XCTAssertNotNil(stripped)
        let strippedProps = MetadataPreservationManager.extractMetadata(from: stripped ?? Data())
        XCTAssertNotNil(strippedProps[kCGImagePropertyExifDictionary as String])
        XCTAssertNil(strippedProps[kCGImagePropertyGPSDictionary as String])
    }

    func testImageProcessingActorAppliesCustomCubeLUTAndPreservesExif() async {
        let sourceData = makeTestJPEGWithExifAndGPS()
        let identityCubeText = """
        TITLE "UnitTestCube"
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let parsedLUT = ParsedCubeLUT.parse(cubeText: identityCubeText)
        XCTAssertNotNil(parsedLUT)

        var recipe = ImageEditRecipe.identity
        recipe.filmLook = FilmLookParameters(
            preset: .customCube,
            intensity: 0.9,
            halationStrength: 0.0,
            customLUTName: parsedLUT?.title
        )

        let actor = ImageProcessingActor()
        let jpeg = await actor.renderJPEGData(
            from: sourceData,
            recipe: recipe,
            compressionQuality: 0.92,
            customLUT: parsedLUT,
            preserveMetadata: true,
            stripGPS: true
        )
        XCTAssertNotNil(jpeg)
        let outProps = MetadataPreservationManager.extractMetadata(from: jpeg ?? Data())
        XCTAssertNotNil(outProps[kCGImagePropertyExifDictionary as String])
        XCTAssertNil(outProps[kCGImagePropertyGPSDictionary as String])
    }

    func testBokehPreferenceStorePersistsWhenRememberLastBokehEnabled() {
        let store = BokehPreferenceStore()
        var custom = ExtendedBokehParameters.defaults
        custom.simulatedApertureFNumber = 1.8
        custom.virtualFocalLengthMM = 85.0
        custom.bokehSwirl = 0.42
        custom.rememberLastBokeh = true
        store.save(custom)

        let loaded = store.load()
        XCTAssertEqual(loaded.simulatedApertureFNumber, 1.8, accuracy: 0.001)
        XCTAssertEqual(loaded.virtualFocalLengthMM, 85.0, accuracy: 0.001)
        XCTAssertEqual(loaded.bokehSwirl, 0.42, accuracy: 0.001)
        XCTAssertTrue(loaded.rememberLastBokeh)
    }

    func testProViewfinderOverlayOptionsClampsZebraThreshold() {
        let low = ProViewfinderOverlayOptions(zebraThreshold: 0.2)
        XCTAssertEqual(low.zebraThreshold, 0.75, accuracy: 0.0001)
        let high = ProViewfinderOverlayOptions(zebraThreshold: 1.5)
        XCTAssertEqual(high.zebraThreshold, 1.0, accuracy: 0.0001)
    }

    func testViewfinderFrameSamplerRapidStreamReplacementDoesNotDeadlock() {
        let sampler = ViewfinderFrameSampler()
        for _ in 0..<25 {
            _ = sampler.makeStream()
        }
        XCTAssertNotNil(sampler.sampleQueue)
    }

    func testGeometryInscribedScaleFactorGuardsNonFiniteDegrees() {
        XCTAssertEqual(GeometryTransformEngine.inscribedScaleFactor(width: 1000, height: 800, degrees: .nan), 1.0, accuracy: 0.0001)
        XCTAssertEqual(GeometryTransformEngine.inscribedScaleFactor(width: 1000, height: 800, degrees: .infinity), 1.0, accuracy: 0.0001)
        XCTAssertEqual(GeometryTransformEngine.inscribedScaleFactor(width: 0, height: 800, degrees: 5.0), 1.0, accuracy: 0.0001)
    }

    func testVogelSpiralBokehWithSwirlCatEyeAndColorFringeProducesFiniteOutput() {
        let w = 16
        let h = 16
        let rgba = [Float](repeating: 0.65, count: w * h * 4)
        let depth = [Float](repeating: 0.1, count: w * h)
        var params = ExtendedBokehParameters.defaults
        params.simulatedApertureFNumber = 1.4
        params.virtualFocalLengthMM = 85.0
        params.bokehSwirl = 0.6
        params.catEye = 0.5
        params.colorFringe = 0.4

        let out = VogelSpiralBokehEngine.renderBokeh(
            rgba: rgba,
            depthDisparity: depth,
            width: w,
            height: h,
            parameters: params,
            tapCount: 32
        )
        XCTAssertEqual(out.count, rgba.count)
        XCTAssertTrue(out.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 })
    }
}
