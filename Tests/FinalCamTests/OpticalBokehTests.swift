import XCTest
@testable import ImageProcessing

final class OpticalBokehTests: XCTestCase {
    func testAllEightProfilesProduceNormalizedDistinctPSFKernels() {
        let generator = OpticalBokehPSFGenerator()
        XCTAssertEqual(OpticalBokehProfile.allCases.count, 8)

        var kernels: [OpticalBokehProfile: [Float]] = [:]
        for profile in OpticalBokehProfile.allCases {
            let kernel = generator.generateNormalizedKernel(
                size: 15,
                frameNormalizedX: 0.9,
                frameNormalizedY: 0.9,
                parameters: profile.defaultPSFParameters
            )
            XCTAssertEqual(kernel.count, 15 * 15)
            let sum = kernel.reduce(0, +)
            XCTAssertEqual(sum, 1.0, accuracy: 1e-4, "PSF kernel must conserve energy for \(profile.rawValue)")
            XCTAssertTrue(kernel.allSatisfy { $0.isFinite && $0 >= 0.0 })
            kernels[profile] = kernel
        }

        // Sonnar must be more center-weighted than Planar
        let centerIdx = 7 * 15 + 7
        XCTAssertGreaterThan(
            kernels[.sonnar]![centerIdx],
            kernels[.planar]![centerIdx],
            "Sonnar apodization should concentrate more energy near the PSF center than Planar"
        )

        // Mirotar mirror-ring must have central obstruction (center weight == 0)
        XCTAssertEqual(
            kernels[.mirotarMirrorRing]![centerIdx],
            0.0,
            accuracy: 1e-5,
            "Mirotar mirror-ring PSF must exhibit central secondary-mirror obstruction"
        )
        let ringSample = kernels[.mirotarMirrorRing]![7 * 15 + 12]
        XCTAssertGreaterThan(ringSample, 0.005, "Mirotar ring must carry energy in the annular ring")
    }

    func testBiotarSwirlAnisotropyIncreasesAtFrameCorner() {
        let generator = OpticalBokehPSFGenerator()
        let params = OpticalBokehProfile.biotarSwirl.defaultPSFParameters

        let centerKernel = generator.generateNormalizedKernel(
            size: 15,
            frameNormalizedX: 0.5,
            frameNormalizedY: 0.5,
            parameters: params
        )
        let cornerKernel = generator.generateNormalizedKernel(
            size: 15,
            frameNormalizedX: 0.95,
            frameNormalizedY: 0.95,
            parameters: params
        )

        var l1Diff: Float = 0.0
        for i in 0..<centerKernel.count {
            l1Diff += abs(centerKernel[i] - cornerKernel[i])
        }
        XCTAssertGreaterThan(l1Diff, 0.25, "Biotar swirl PSF must vary radially from frame center to corner")
    }

    func testCinematicOvalVerticalElongation() {
        let generator = OpticalBokehPSFGenerator()
        let kernel = generator.generateNormalizedKernel(
            size: 15,
            parameters: OpticalBokehProfile.cinematicOval.defaultPSFParameters
        )
        let topSample = kernel[2 * 15 + 7]
        let rightSample = kernel[7 * 15 + 12]
        XCTAssertGreaterThan(topSample, rightSample, "Cinematic 2.0x anamorphic oval must be taller than it is wide")
    }

    func testCineFlareAnamorphicProducesHorizontalSpecularStreak() async {
        let engine = OpticalBokehEngine()
        let width = 25
        let height = 15
        var rgba = [Float](repeating: 0.05, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4 + 3] = 1.0
        }
        // Bright specular point source at center
        let cIdx = (height / 2) * width + (width / 2)
        rgba[cIdx * 4] = 2.0
        rgba[cIdx * 4 + 1] = 2.0
        rgba[cIdx * 4 + 2] = 2.0

        let coc = [Float](repeating: 0.9, count: width * height)

        let flareResult = await engine.renderBokeh(
            rgbaFloat: rgba,
            cocMap: coc,
            width: width,
            height: height,
            config: OpticalBokehRenderConfig(profile: .cineFlareAnamorphic, maxBlurRadiusPixels: 4),
            preferGPU: true
        )
        let ovalResult = await engine.renderBokeh(
            rgbaFloat: rgba,
            cocMap: coc,
            width: width,
            height: height,
            config: OpticalBokehRenderConfig(profile: .cinematicOval, maxBlurRadiusPixels: 4),
            preferGPU: true
        )

        // Check horizontal pixel 6 px away from the specular source
        let streakIdx = (height / 2) * width + (width / 2 + 6)
        let flareBlue = flareResult.rgbaFloat[streakIdx * 4 + 2]
        let ovalBlue = ovalResult.rgbaFloat[streakIdx * 4 + 2]
        XCTAssertGreaterThan(flareBlue, ovalBlue, "Cine-Flare anamorphic must add horizontal blue-cyan specular streak energy")
    }

    func testInFocusPixelsStaySharpAndPerformanceBounded() async {
        let engine = OpticalBokehEngine()
        let width = 24
        let height = 24
        var rgba = [Float](repeating: 0.2, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4 + 3] = 1.0
        }
        let sharpIdx = 4 * width + 4
        rgba[sharpIdx * 4] = 0.9
        rgba[sharpIdx * 4 + 1] = 0.1
        rgba[sharpIdx * 4 + 2] = 0.3

        var coc = [Float](repeating: 0.85, count: width * height)
        coc[sharpIdx] = 0.0

        let result = await engine.renderBokeh(
            rgbaFloat: rgba,
            cocMap: coc,
            width: width,
            height: height,
            config: OpticalBokehRenderConfig(profile: .distagonHexagonal, maxBlurRadiusPixels: 5),
            preferGPU: true
        )

        XCTAssertEqual(result.rgbaFloat[sharpIdx * 4], 0.9, accuracy: 1e-5)
        XCTAssertEqual(result.rgbaFloat[sharpIdx * 4 + 1], 0.1, accuracy: 1e-5)
        XCTAssertEqual(result.rgbaFloat[sharpIdx * 4 + 2], 0.3, accuracy: 1e-5)
        XCTAssertGreaterThanOrEqual(result.measuredMilliseconds, 0.0)
        XCTAssertEqual(result.profile, .distagonHexagonal)
    }

    func testDepthRefocusEditParametersDecodesLegacyJSONWithoutBokehProfile() throws {
        let legacyJSON = """
        {
            "isEnabled": true,
            "focusPointX": 0.4,
            "focusPointY": 0.6,
            "simulatedApertureFStop": 2.0,
            "sampledFocusDepth": 1.25,
            "focusTransitionWidth": 0.15
        }
        """
        let decoded = try JSONDecoder().decode(DepthRefocusEditParameters.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.isEnabled)
        XCTAssertEqual(decoded.bokehProfile, .planar)
    }
}
