import CoreGraphics
import CoreImage
import Foundation
import ImageProcessing
import XCTest

final class PortraitPhotographyTests: XCTestCase {
    func testSimulatedApertureClampingAndHonestLabel() {
        let tooWide = PortraitRenderConfig(simulatedApertureFNumber: 0.5)
        XCTAssertEqual(tooWide.simulatedApertureFNumber, PortraitRenderConfig.minSimulatedFNumber, accuracy: 0.001)
        XCTAssertTrue(tooWide.formattedSimulatedAperture.hasPrefix("Sim ƒ/"))

        let tooNarrow = PortraitRenderConfig(simulatedApertureFNumber: 32.0)
        XCTAssertEqual(tooNarrow.simulatedApertureFNumber, PortraitRenderConfig.maxSimulatedFNumber, accuracy: 0.001)
        XCTAssertEqual(tooNarrow.formattedSimulatedAperture, "Sim ƒ/16.0")

        let nonFinite = PortraitRenderConfig(simulatedApertureFNumber: .nan, hairEdgeProtection: .infinity)
        XCTAssertEqual(nonFinite.simulatedApertureFNumber, 2.8, accuracy: 0.001)
        XCTAssertEqual(nonFinite.hairEdgeProtection, 0.80, accuracy: 0.001)
    }

    func testWiderSimulatedApertureProducesLargerBlurRadius() {
        let wide = PortraitRenderConfig(simulatedApertureFNumber: 1.4)
        let mid = PortraitRenderConfig(simulatedApertureFNumber: 4.0)
        let narrow = PortraitRenderConfig(simulatedApertureFNumber: 16.0)

        XCTAssertGreaterThan(wide.blurRadiusPixels, mid.blurRadiusPixels)
        XCTAssertGreaterThan(mid.blurRadiusPixels, narrow.blurRadiusPixels)
        XCTAssertGreaterThan(narrow.blurRadiusPixels, 0.0)
    }

    func testPortraitBokehRendererHandlesSyntheticImageCleanly() async {
        let renderer = PortraitBokehActor()
        let extent = CGRect(x: 0, y: 0, width: 64, height: 48)
        let synthetic = CIImage(color: CIColor(red: 0.35, green: 0.45, blue: 0.55, alpha: 1.0))
            .cropped(to: extent)
        let context = CIContext()
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let sourceJPEG = context.jpegRepresentation(of: synthetic, colorSpace: colorSpace) else {
            XCTFail("Failed to synthesize JPEG fixture.")
            return
        }

        let config = PortraitRenderConfig(simulatedApertureFNumber: 2.0)
        let output = await renderer.renderPortrait(from: sourceJPEG, config: config)
        XCTAssertNotNil(output)
        if let result = output {
            XCTAssertEqual(result.depthSource, .appleVisionFallback)
            XCTAssertEqual(result.simulatedApertureFNumber, 2.0, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(result.measuredProcessingMilliseconds, 0.0)
            XCTAssertGreaterThan(result.jpegData.count, 100)
            XCTAssertEqual(result.jpegData[0], 0xFF)
            XCTAssertEqual(result.jpegData[1], 0xD8)
        }
    }
}
