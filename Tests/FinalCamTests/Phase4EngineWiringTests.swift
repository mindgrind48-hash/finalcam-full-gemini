import XCTest
import CoreGraphics
import UIKit
import CameraEngine
import ImageProcessing
@testable import FinalCam

final class Phase4EngineWiringTests: XCTestCase {

    private func makeTestJPEG(width: Int = 64, height: Int = 64, color: UIColor = .gray) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        let img = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        }
        return img.jpegData(compressionQuality: 0.92) ?? Data()
    }

    func testOrchestratorHDRToneMapGainMapPipelineRunsEndToEnd() async throws {
        let f0 = makeTestJPEG(color: UIColor(white: 0.25, alpha: 1))
        let f1 = makeTestJPEG(color: UIColor(white: 0.50, alpha: 1))
        let f2 = makeTestJPEG(color: UIColor(white: 0.75, alpha: 1))

        let orch = ComputationalCaptureOrchestrator(forceCPUFallback: true)
        let hdrResult = await orch.fuseHDRWithToneMapAndGainMap(
            framesData: [f0, f1, f2],
            evOffsets: [-2.0, 0.0, 1.5]
        )
        let output = try XCTUnwrap(hdrResult)
        XCTAssertFalse(output.imageData.isEmpty)
        XCTAssertTrue(output.engineSummary.contains("AuraHDR"))
    }

    func testOrchestratorMFSRNightPipelineRunsEndToEnd() async throws {
        let f0 = makeTestJPEG(color: UIColor(white: 0.35, alpha: 1))
        let f1 = makeTestJPEG(color: UIColor(white: 0.38, alpha: 1))

        let orch = ComputationalCaptureOrchestrator(forceCPUFallback: true)
        let mfsrResult = await orch.superResolveNightBurst(
            framesData: [f0, f1],
            scaleFactor: 1.0
        )
        let output = try XCTUnwrap(mfsrResult)
        XCTAssertFalse(output.imageData.isEmpty)
        XCTAssertTrue(output.engineSummary.contains("MFSR"))
    }

    func testOrchestratorDepthOpticalBokehRunsEndToEnd() async throws {
        let photo = makeTestJPEG(width: 32, height: 32, color: .systemBlue)
        var depth = [Float](repeating: 3.5, count: 16 * 16)
        for y in 4..<12 {
            for x in 4..<12 {
                depth[y * 16 + x] = 1.0
            }
        }
        let refocus = DepthRefocusEditParameters(
            isEnabled: true,
            focusPointX: 0.5,
            focusPointY: 0.5,
            simulatedApertureFStop: 1.8,
            bokehProfile: .planar
        )
        let orch = ComputationalCaptureOrchestrator(forceCPUFallback: true)
        let bokehResult = await orch.applyDepthOpticalBokeh(
            jpegData: photo,
            depthValues: depth,
            depthWidth: 16,
            depthHeight: 16,
            refocus: refocus
        )
        let output = try XCTUnwrap(bokehResult)
        XCTAssertFalse(output.imageData.isEmpty)
        XCTAssertTrue(output.engineSummary.contains("Bokeh"))
    }

    func testOrchestratorProSkinProcessingRunsEndToEnd() async throws {
        let photo = makeTestJPEG(width: 32, height: 32, color: UIColor(red: 0.85, green: 0.68, blue: 0.56, alpha: 1))
        let params = SkinSmoothingEditParameters(isEnabled: true, overallStrength: 0.7, protectFacialFeatures: false)
        let orch = ComputationalCaptureOrchestrator(forceCPUFallback: true)
        let skinResult = await orch.applyProSkinProcessing(jpegData: photo, parameters: params)
        let output = try XCTUnwrap(skinResult)
        XCTAssertFalse(output.isEmpty)
    }

    func testCapturedPhotoPayloadCarriesDepthPayload() {
        let depthMap = CapturedDepthMap(
            width: 4, height: 4, isDisparity: true, isFiltered: true,
            isAbsoluteAccuracy: false, values: [Float](repeating: 1.5, count: 16)
        )
        let depthPayload = CapturedDepthPayload(depthMap: depthMap, portraitEffectsMatte: nil, semanticMattes: [])
        let photo = CapturedPhotoPayload(data: Data([1, 2, 3]), fileExtension: "heic", isMirrored: false, depthPayload: depthPayload)
        XCTAssertEqual(photo.depthPayload?.depthMap?.width, 4)
    }
}
