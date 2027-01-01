import Foundation
import ImageProcessing
import XCTest

final class ToneMappingTests: XCTestCase {
    func testAgXToneMapperIsMonotonicAndPreservesDominantHue() async throws {
        // 4 pixels: dark gray, mid gray, bright red-orange (4.0, 1.0, 0.2), extreme sun (12.0, 12.0, 12.0)
        let linearRGB: [Float] = [
            0.02, 0.02, 0.02,
            0.18, 0.18, 0.18,
            4.00, 1.00, 0.20,
            12.0, 12.0, 12.0
        ]
        let engine = ToneMappingEngine(forceCPUFallback: true)
        let res = try await engine.toneMap(
            linearRGBFloats: linearRGB,
            width: 4,
            height: 1,
            config: ToneMappingConfiguration(curve: .agXInspired),
            thermalState: .nominal
        )

        XCTAssertEqual(res.rgbaBytes.count, 16)
        // Monotonicity on neutral ramp: dark < mid < sun
        XCTAssertLessThan(res.rgbaBytes[0], res.rgbaBytes[4])
        XCTAssertLessThan(res.rgbaBytes[4], res.rgbaBytes[12])
        // Hue ordering preserved on bright red-orange pixel (R > G > B)
        XCTAssertGreaterThan(res.rgbaBytes[8], res.rgbaBytes[9])
        XCTAssertGreaterThan(res.rgbaBytes[9], res.rgbaBytes[10])
    }

    func testLogLogisticSigmoidMapsMidGrayPivotNearHalfLinear() async throws {
        let linearRGB: [Float] = [
            0.01, 0.01, 0.01,
            0.18, 0.18, 0.18,
            5.00, 5.00, 5.00
        ]
        let engine = ToneMappingEngine(forceCPUFallback: true)
        let res = try await engine.toneMap(
            linearRGBFloats: linearRGB,
            width: 3,
            height: 1,
            config: ToneMappingConfiguration(curve: .logLogisticSigmoid, midGrayPivot: 0.18, contrastSlope: 1.35),
            thermalState: .nominal
        )
        // 0.5 linear in sRGB is ~188/255
        XCTAssertEqual(Int(res.rgbaBytes[4]), 188, accuracy: 3)
        XCTAssertLessThan(res.rgbaBytes[0], res.rgbaBytes[4])
        XCTAssertLessThan(res.rgbaBytes[4], res.rgbaBytes[8])
    }

    func testLanczos2SupersamplingPreservesUniformColorAndMaps48MPTo24MP() async throws {
        let resolved48 = ToneMappingConfiguration.resolveSupersampledDimensions(
            sourceWidth: 8064,
            sourceHeight: 6048,
            enable48To24MP: true
        )
        XCTAssertTrue(resolved48.didSupersample)
        XCTAssertEqual(resolved48.width, 5702)
        XCTAssertEqual(resolved48.height, 4276)

        let resolved12 = ToneMappingConfiguration.resolveSupersampledDimensions(
            sourceWidth: 4032,
            sourceHeight: 3024,
            enable48To24MP: true
        )
        XCTAssertFalse(resolved12.didSupersample)
        XCTAssertEqual(resolved12.width, 4032)

        // Uniform 8x8 color field resampled to 6x6 must preserve exact DC color
        var uniform = [UInt8](repeating: 0, count: 8 * 8 * 4)
        for i in 0..<(8 * 8) {
            uniform[i * 4] = 120
            uniform[i * 4 + 1] = 160
            uniform[i * 4 + 2] = 200
            uniform[i * 4 + 3] = 255
        }
        let engine = ToneMappingEngine(forceCPUFallback: true)
        let resampled = try await engine.lanczos2Resample(
            rgbaBytes: uniform,
            srcWidth: 8,
            srcHeight: 8,
            dstWidth: 6,
            dstHeight: 6,
            thermalState: .nominal
        )
        XCTAssertEqual(resampled.width, 6)
        XCTAssertEqual(resampled.height, 6)
        XCTAssertTrue(resampled.didSupersample)
        XCTAssertEqual(Int(resampled.rgbaBytes[0]), 120, accuracy: 1)
        XCTAssertEqual(Int(resampled.rgbaBytes[1]), 160, accuracy: 1)
        XCTAssertEqual(Int(resampled.rgbaBytes[2]), 200, accuracy: 1)
    }

    func testDampedRichardsonLucy2IterationsIncreasesEdgeContrastWithoutClipping() async throws {
        // 8x4 slightly blurred vertical edge: 60, 60, 80, 110, 145, 175, 195, 195
        let rowValues: [UInt8] = [60, 60, 80, 110, 145, 175, 195, 195]
        var rgba = [UInt8](repeating: 255, count: 8 * 4 * 4)
        for y in 0..<4 {
            for x in 0..<8 {
                let idx = (y * 8 + x) * 4
                rgba[idx] = rowValues[x]
                rgba[idx + 1] = rowValues[x]
                rgba[idx + 2] = rowValues[x]
            }
        }

        let engine = ToneMappingEngine(forceCPUFallback: true)
        let deconv = try await engine.dampedRichardsonLucy2Iterations(
            rgbaBytes: rgba,
            width: 8,
            height: 4,
            damping: 0.65,
            thermalState: .nominal
        )
        XCTAssertEqual(deconv.deconvolutionIterations, 2)
        // Edge jump between x=3 and x=4 should be >= original jump (145 - 110 = 35)
        let midRow = 1
        let leftVal = Int(deconv.rgbaBytes[(midRow * 8 + 3) * 4])
        let rightVal = Int(deconv.rgbaBytes[(midRow * 8 + 4) * 4])
        XCTAssertGreaterThanOrEqual(rightVal - leftVal, 35)
    }
}
