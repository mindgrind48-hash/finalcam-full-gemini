import CameraEngine
import CoreGraphics
import CoreImage
import Foundation
import ImageProcessing
import XCTest

final class Phase18CaptureModesTests: XCTestCase {
    // MARK: - Bracket Chunk Planner & Plan

    func testBracketChunkPlannerSplitsAndClampsEVOffsets() {
        let chunks = BracketChunkPlanner.splitIntoChunks(
            evOffsets: [-12.0, -2.0, 0.0, 1.5, 10.0],
            maxPerChunk: 4,
            minEV: -8.0,
            maxEV: 8.0
        )
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].startIndex, 0)
        XCTAssertEqual(chunks[0].evOffsets, [-8.0, -2.0, 0.0, 1.5])
        XCTAssertEqual(chunks[1].startIndex, 4)
        XCTAssertEqual(chunks[1].evOffsets, [8.0])

        let plan = BracketCapturePlan(evOffsets: [-2.5, -0.2, 1.5])
        XCTAssertEqual(plan.pinnedReferenceIndex, 1)
    }

    // MARK: - Handheld Long Exposure Engine

    func testHandheldLongExposureSmoothAndLightTrailsMerge() async throws {
        let frame1 = try makeSolidJPEG(r: 0.1, g: 0.1, b: 0.1)
        let frame2 = try makeSolidJPEG(r: 0.9, g: 0.9, b: 0.9)
        let frame3 = try makeSolidJPEG(r: 0.1, g: 0.1, b: 0.1)

        let engine = HandheldLongExposureEngine()

        let smoothResult = try await engine.merge(
            frameDataList: [frame1, frame2, frame3],
            config: LongExposureConfig(style: .smooth, targetFrameCount: 3)
        )
        XCTAssertEqual(smoothResult.inputFrameCount, 3)
        XCTAssertGreaterThanOrEqual(smoothResult.alignedFrameCount, 1)
        XCTAssertFalse(smoothResult.jpegData.isEmpty)

        let trailsResult = try await engine.merge(
            frameDataList: [frame1, frame2, frame3],
            config: LongExposureConfig(style: .lightTrails, targetFrameCount: 3)
        )
        XCTAssertEqual(trailsResult.style, .lightTrails)
        XCTAssertFalse(trailsResult.jpegData.isEmpty)

        // Verify Light Trails mean luminance is significantly higher than Smooth average.
        let smoothMean = averageLuminance(ofJPEG: smoothResult.jpegData)
        let trailsMean = averageLuminance(ofJPEG: trailsResult.jpegData)
        XCTAssertGreaterThan(trailsMean, smoothMean + 0.25)
    }

    // MARK: - Portrait 8x Zoom & Night-in-Portrait

    func testPortrait8xZoomRouterAndNightInPortrait() {
        let proTele = PortraitZoomRouter.resolvePortrait8xZoom(
            baseWideZoomFactor: 2.0,
            minDeviceZoomFactor: 1.0,
            maxDeviceZoomFactor: 30.0
        )
        XCTAssertEqual(proTele.targetDeviceZoomFactor, 16.0, accuracy: 1e-6)
        XCTAssertEqual(proTele.effectiveDisplayZoomMultiplier, 8.0, accuracy: 1e-6)
        XCTAssertTrue(proTele.reachedFull8x)
        XCTAssertTrue(proTele.requiresAIDepthFallback)

        let limitedTele = PortraitZoomRouter.resolvePortrait8xZoom(
            baseWideZoomFactor: 2.0,
            minDeviceZoomFactor: 1.0,
            maxDeviceZoomFactor: 10.0
        )
        XCTAssertEqual(limitedTele.effectiveDisplayZoomMultiplier, 5.0, accuracy: 1e-6)
        XCTAssertFalse(limitedTele.reachedFull8x)
        XCTAssertFalse(limitedTele.requiresAIDepthFallback)

        XCTAssertTrue(
            PortraitZoomRouter.shouldUseNightInPortrait(
                isPortraitModeEnabled: true,
                enableNightInPortrait: true,
                currentISO: 1200
            )
        )
        XCTAssertFalse(
            PortraitZoomRouter.shouldUseNightInPortrait(
                isPortraitModeEnabled: true,
                enableNightInPortrait: true,
                currentISO: 200
            )
        )
    }

    // MARK: - Smart Framing Evaluator

    func testSmartFramingRecommendsLandscapeForWideGroupAndPortraitForSingleSubject() {
        let wideGroup = [
            CGRect(x: 0.10, y: 0.35, width: 0.20, height: 0.25),
            CGRect(x: 0.65, y: 0.35, width: 0.20, height: 0.25)
        ]
        let groupRec = SmartFramingEvaluator.recommendFraming(
            subjectBoundingBoxes: wideGroup,
            supportsSquareSensor: true
        )
        XCTAssertEqual(groupRec.recommendedAspect, .landscape4x3)
        XCTAssertEqual(groupRec.subjectCount, 2)

        let single = [CGRect(x: 0.35, y: 0.25, width: 0.30, height: 0.45)]
        let singleRec = SmartFramingEvaluator.recommendFraming(
            subjectBoundingBoxes: single,
            supportsSquareSensor: true
        )
        XCTAssertEqual(singleRec.recommendedAspect, .portrait4x3)
    }

    // MARK: - Helpers

    private func makeSolidJPEG(r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
        let ci = CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let ctx = CIContext()
        let cs = CGColorSpaceCreateDeviceRGB()
        return try XCTUnwrap(ctx.jpegRepresentation(of: ci, colorSpace: cs))
    }

    private func averageLuminance(ofJPEG data: Data) -> Double {
        guard let ci = CIImage(data: data) else { return 0.0 }
        let ctx = CIContext()
        var pixel = [UInt8](repeating: 0, count: 4)
        let avg = ci.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: ci.extent)])
        ctx.render(
            avg,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}
