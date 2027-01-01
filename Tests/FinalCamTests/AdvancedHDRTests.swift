import Foundation
import ImageProcessing
import XCTest

final class AdvancedHDRTests: XCTestCase {
    func testAuraHDRBracketScheduleSpansMinus3ToPlus2EVAndDegradesUnderHeat() {
        let nominal = AuraHDRBracketSchedule.schedule(thermalState: .nominal, isBayerRawActive: false)
        XCTAssertEqual(nominal.evOffsets, [-3.0, -1.5, 0.0, 1.0, 2.0])
        XCTAssertEqual(nominal.referenceIndex, 2)
        XCTAssertFalse(nominal.isDegradedByThermalState)

        let serious = AuraHDRBracketSchedule.schedule(thermalState: .serious, isBayerRawActive: false)
        XCTAssertEqual(serious.evOffsets.count, 3)
        XCTAssertTrue(serious.isDegradedByThermalState)

        let critical = AuraHDRBracketSchedule.schedule(thermalState: .critical, isBayerRawActive: false)
        XCTAssertEqual(critical.evOffsets, [0.0])
        XCTAssertTrue(critical.isDegradedByThermalState)

        let rawLocked = AuraHDRBracketSchedule.schedule(thermalState: .nominal, isBayerRawActive: true)
        XCTAssertEqual(rawLocked.evOffsets, [0.0])
        XCTAssertNotNil(rawLocked.notice)
    }

    func testTwoStageHDRRecoversClippedHighlightsAndCrushedShadows() async throws {
        // 4x4 scene: left half = 4.0 linear sun highlight (clipped at 0 EV), right half = 0.008 deep shadow
        let w = 4
        let h = 4
        let evs: [Float] = [-3.0, -1.5, 0.0, 1.0, 2.0]

        func linearToSRGBByte(_ v: Float) -> UInt8 {
            let c = min(max(v, 0.0), 1.0)
            let s = c <= 0.0031308 ? (c * 12.92) : (1.055 * pow(c, 1.0 / 2.4) - 0.055)
            return UInt8((min(max(s, 0.0), 1.0) * 255.0).rounded())
        }

        let brackets: [HDRBracketFrame] = evs.map { ev in
            let gain = pow(2.0, ev)
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let sceneLin: Float = (x < 2) ? 4.0 : 0.008
                    let b = linearToSRGBByte(sceneLin * gain)
                    let idx = (y * w + x) * 4
                    bytes[idx] = b
                    bytes[idx + 1] = b
                    bytes[idx + 2] = b
                    bytes[idx + 3] = 255
                }
            }
            return HDRBracketFrame(rgbaBytes: bytes, width: w, height: h, exposureBiasEV: ev)
        }

        let engine = TwoStageHDRFusionEngine(forceCPUFallback: true)
        let result = try await engine.fuseBrackets(brackets, thermalState: .nominal)

        XCTAssertEqual(result.bracketCount, 5)
        // Highlight pixel (0,0) must exceed 1.0 linear white because -3.0 EV recovered headroom
        let highlightLin = result.linearRGBFloats[0]
        XCTAssertGreaterThan(highlightLin, 2.5)
        XCTAssertGreaterThan(result.peakLinearRadiance, 2.5)

        // Shadow pixel (3,0) must preserve real positive detail near 0.008
        let shadowLin = result.linearRGBFloats[(0 * w + 3) * 3]
        XCTAssertGreaterThan(shadowLin, 0.003)
        XCTAssertLessThan(shadowLin, 0.05)
    }

    func testMotionGhostRejectionSuppressesMovingObjectInNonReferenceBracket() async throws {
        let w = 4
        let h = 4
        // Mid-gray static reference at 0 EV (128,128,128)
        let refBytes = [UInt8](repeating: 128, count: w * h * 4)
        // Moving bright ghost in +1.0 EV bracket (all 255)
        let ghostBytes = [UInt8](repeating: 255, count: w * h * 4)

        let ref = HDRBracketFrame(rgbaBytes: refBytes, width: w, height: h, exposureBiasEV: 0.0)
        let ghost = HDRBracketFrame(rgbaBytes: ghostBytes, width: w, height: h, exposureBiasEV: 1.0)

        let engine = TwoStageHDRFusionEngine(forceCPUFallback: true)
        let result = try await engine.fuseBrackets([ref, ghost], ghostSigma: 0.25, detailStrength: 0.0, thermalState: .nominal)

        // Reference linear value for 128/255 is ~0.215; ghost should be strongly suppressed
        XCTAssertGreaterThan(result.ghostSuppressedPixelRatio, 0.5)
        XCTAssertLessThan(result.linearRGBFloats[0], 0.35)
    }

    func testSequentialProRAWMinus2_5EVRescueRecoversHighlightsWithoutShiftingMidtones() async throws {
        let w = 4
        let h = 4
        var primaryBytes = [UInt8](repeating: 255, count: w * h * 4)
        var rescueBytes = [UInt8](repeating: 255, count: w * h * 4)

        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                if x < 2 {
                    // Clipped highlight in primary (255), well-exposed in -2.5 EV rescue (180)
                    primaryBytes[idx] = 255; primaryBytes[idx + 1] = 255; primaryBytes[idx + 2] = 255
                    rescueBytes[idx] = 180; rescueBytes[idx + 1] = 180; rescueBytes[idx + 2] = 180
                } else {
                    // Normal midtone in primary (128), darker in -2.5 EV rescue (60)
                    primaryBytes[idx] = 128; primaryBytes[idx + 1] = 128; primaryBytes[idx + 2] = 128
                    rescueBytes[idx] = 60; rescueBytes[idx + 1] = 60; rescueBytes[idx + 2] = 60
                }
            }
        }

        let primary = HDRBracketFrame(rgbaBytes: primaryBytes, width: w, height: h, exposureBiasEV: 0.0)
        let rescue = HDRBracketFrame(rgbaBytes: rescueBytes, width: w, height: h, exposureBiasEV: -2.5)
        let plan = ProRAWRescuePlan.plan(isAppleProRAWSupported: true, thermalState: .nominal)
        XCTAssertTrue(plan.isSupported)

        let engine = TwoStageHDRFusionEngine(forceCPUFallback: true)
        let res = try await engine.rescueProRAWHighlights(primary: primary, underexposedRescue: rescue, plan: plan, thermalState: .nominal)

        // Highlight pixel (0,0) gains > 2.0 linear headroom
        XCTAssertGreaterThan(res.linearRGBFloats[0], 2.0)
        // Midtone pixel (3,0) stays untouched near ~0.215 linear
        XCTAssertEqual(res.linearRGBFloats[3 * 3], 0.2158, accuracy: 0.01)
    }
}
