import Foundation
import ImageProcessing
import XCTest

final class DepthProcessingTests: XCTestCase {
    func testJointBilateralRefinementPreservesSharpSubjectColorAndMatteBoundary() async throws {
        // 8x4 guide image: left 4 cols = foreground (bright warm subject + matte=255), right 4 cols = background (dark + matte=0)
        let w = 8
        let h = 4
        var guide = [UInt8](repeating: 255, count: w * h * 4)
        var matte = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                if x < 4 {
                    guide[idx] = 220; guide[idx + 1] = 180; guide[idx + 2] = 150
                    matte[y * w + x] = 255
                } else {
                    guide[idx] = 30; guide[idx + 1] = 40; guide[idx + 2] = 50
                    matte[y * w + x] = 0
                }
            }
        }

        // Low-res 4x2 depth map: left half = 2.0 (near subject), right half = 0.2 (far background)
        let rawDepth: [Float] = [
            2.0, 2.0, 0.2, 0.2,
            2.0, 2.0, 0.2, 0.2
        ]

        let refiner = JointBilateralDepthRefiner(forceCPUFallback: true)
        let result = try await refiner.refine(
            guideRGBABytes: guide,
            guideWidth: w,
            guideHeight: h,
            rawDepth: rawDepth,
            depthWidth: 4,
            depthHeight: 2,
            subjectMatteBytes: matte,
            config: JointBilateralDepthConfig(radius: 2, sigmaSpatial: 1.5, sigmaColor: 0.08, sigmaMatte: 0.05),
            thermalState: .nominal
        )

        XCTAssertTrue(result.usedMatteBoundaryPreservation)
        XCTAssertEqual(result.refinedDepth.count, w * h)

        // Subject interior (x=1) stays near 2.0, background interior (x=6) stays near 0.2
        XCTAssertGreaterThan(result.refinedDepth[1 * w + 1], 1.7)
        XCTAssertLessThan(result.refinedDepth[1 * w + 6], 0.5)
        // Sharp separation preserved right across the x=3 | x=4 boundary
        let fgEdge = result.refinedDepth[1 * w + 3]
        let bgEdge = result.refinedDepth[1 * w + 4]
        XCTAssertGreaterThan(fgEdge - bgEdge, 0.9)
    }

    func testTapToRefocusShiftsZeroCoCPlaneAndScalesWithSimulatedAperture() {
        let w = 4
        let h = 2
        // Left half depth = 2.0 (subject), right half depth = 0.2 (background)
        let depth: [Float] = [
            2.0, 2.0, 0.2, 0.2,
            2.0, 2.0, 0.2, 0.2
        ]

        let refocus = DepthRefocusEngine()
        // Tap foreground (x=0.1, y=0.5) at Sim f/1.4
        let fgParams = DepthRefocusEditParameters(isEnabled: true, focusPointX: 0.1, focusPointY: 0.5, simulatedApertureFStop: 1.4)
        let fgOutcome = refocus.computeCircleOfConfusion(refinedDepth: depth, width: w, height: h, parameters: fgParams)
        if case .computed(let focusDepth, let coc, _, _) = fgOutcome {
            XCTAssertEqual(focusDepth, 2.0, accuracy: 0.001)
            XCTAssertEqual(coc[0], 0.0, accuracy: 0.001) // Foreground sharp
            XCTAssertGreaterThan(coc[3], 0.8)          // Background blurred
        } else {
            XCTFail("Expected computed CoC outcome.")
        }

        // Tap background (x=0.9, y=0.5) at Sim f/8.0 (less blur than f/1.4)
        let bgParams = DepthRefocusEditParameters(isEnabled: true, focusPointX: 0.9, focusPointY: 0.5, simulatedApertureFStop: 8.0)
        let bgOutcome = refocus.computeCircleOfConfusion(refinedDepth: depth, width: w, height: h, parameters: bgParams)
        if case .computed(let focusDepth, let coc, _, _) = bgOutcome {
            XCTAssertEqual(focusDepth, 0.2, accuracy: 0.001)
            XCTAssertEqual(coc[3], 0.0, accuracy: 0.001) // Background sharp
            XCTAssertGreaterThan(coc[0], 0.05)           // Foreground mildly blurred
            XCTAssertLessThan(coc[0], 0.5)
        } else {
            XCTFail("Expected computed CoC outcome.")
        }
    }

    func testEditorRecipeIntegrationAndUnsupportedCameraFallback() throws {
        let refocus = DepthRefocusEngine()
        // Unsupported camera (nil depth) returns honest .depthUnavailable without crashing
        let unavailable = refocus.computeCircleOfConfusion(
            refinedDepth: nil,
            width: 4,
            height: 2,
            parameters: DepthRefocusEditParameters(isEnabled: true)
        )
        if case .depthUnavailable(let reason) = unavailable {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("Expected .depthUnavailable when depth map is nil.")
        }

        // Non-destructive editor recipe + undo/redo stack round trip
        let depth: [Float] = [2.0, 2.0, 0.2, 0.2]
        var stack = EditHistoryStack()
        let refocusedRecipe = refocus.applyTapToRefocus(
            to: stack.currentRecipe,
            normalizedX: 0.1,
            normalizedY: 0.5,
            simulatedApertureFStop: 2.0,
            refinedDepth: depth,
            width: 2,
            height: 2
        )
        XCTAssertFalse(refocusedRecipe.isIdentity)
        stack.push(refocusedRecipe)

        let encoded = try JSONEncoder().encode(refocusedRecipe)
        let decoded = try JSONDecoder().decode(ImageEditRecipe.self, from: encoded)
        XCTAssertEqual(decoded, refocusedRecipe)

        let undone = stack.undo()
        XCTAssertTrue(undone.isIdentity)
    }
}
