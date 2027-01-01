import CoreGraphics
import CoreImage
import Foundation
import ImageProcessing
import XCTest

final class HDRNightTests: XCTestCase {
    func testBracketPlanEnforcesRawMutualExclusion() {
        let hdrWithRaw = CaptureBracketPlan.plan(
            for: .autoHDR,
            isRawOrProRAWActive: true,
            thermalState: .nominal
        )
        XCTAssertEqual(hdrWithRaw.mode, .standard)
        XCTAssertEqual(hdrWithRaw.frameCount, 1)
        XCTAssertNotNil(hdrWithRaw.mutualExclusionNotice)

        let nightWithRaw = CaptureBracketPlan.plan(
            for: .night,
            isRawOrProRAWActive: true,
            thermalState: .nominal
        )
        XCTAssertEqual(nightWithRaw.mode, .standard)
        XCTAssertEqual(nightWithRaw.frameCount, 1)
        XCTAssertNotNil(nightWithRaw.mutualExclusionNotice)
    }

    func testBracketPlanRespectsThermalDegradation() {
        let nominalHDR = CaptureBracketPlan.plan(
            for: .autoHDR,
            isRawOrProRAWActive: false,
            thermalState: .nominal
        )
        XCTAssertEqual(nominalHDR.frameCount, 3)
        XCTAssertFalse(nominalHDR.isDegradedByThermalState)

        let seriousHDR = CaptureBracketPlan.plan(
            for: .autoHDR,
            isRawOrProRAWActive: false,
            thermalState: .serious
        )
        XCTAssertEqual(seriousHDR.frameCount, 2)
        XCTAssertTrue(seriousHDR.isDegradedByThermalState)

        let criticalNight = CaptureBracketPlan.plan(
            for: .night,
            isRawOrProRAWActive: false,
            thermalState: .critical
        )
        XCTAssertEqual(criticalNight.mode, .standard)
        XCTAssertEqual(criticalNight.frameCount, 1)
        XCTAssertTrue(criticalNight.isDegradedByThermalState)
    }

    func testHDRAndNightFusionProduceValidJPEGsWithRealLatency() async {
        let fusion = HDRNightFusionActor()
        let extent = CGRect(x: 0, y: 0, width: 64, height: 48)
        let context = CIContext()
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let colors: [CIColor] = [
            CIColor(red: 0.25, green: 0.25, blue: 0.30, alpha: 1.0),
            CIColor(red: 0.50, green: 0.50, blue: 0.55, alpha: 1.0),
            CIColor(red: 0.75, green: 0.75, blue: 0.80, alpha: 1.0)
        ]

        let frames: [Data] = colors.compactMap { color in
            let img = CIImage(color: color).cropped(to: extent)
            return context.jpegRepresentation(of: img, colorSpace: colorSpace)
        }
        XCTAssertEqual(frames.count, 3)

        let hdrResult = await fusion.fuseHDR(framesData: frames)
        XCTAssertNotNil(hdrResult)
        if let hdr = hdrResult {
            XCTAssertEqual(hdr.mode, .autoHDR)
            XCTAssertEqual(hdr.inputFrameCount, 3)
            XCTAssertGreaterThanOrEqual(hdr.alignedFrameCount, 1)
            XCTAssertGreaterThanOrEqual(hdr.measuredProcessingMilliseconds, 0.0)
            XCTAssertGreaterThan(hdr.jpegData.count, 100)
            XCTAssertEqual(hdr.jpegData[0], 0xFF)
            XCTAssertEqual(hdr.jpegData[1], 0xD8)
        }

        let nightResult = await fusion.fuseNightBurst(framesData: frames)
        XCTAssertNotNil(nightResult)
        if let night = nightResult {
            XCTAssertEqual(night.mode, .night)
            XCTAssertEqual(night.inputFrameCount, 3)
            XCTAssertGreaterThanOrEqual(night.alignedFrameCount, 1)
            XCTAssertGreaterThanOrEqual(night.measuredProcessingMilliseconds, 0.0)
            XCTAssertGreaterThan(night.jpegData.count, 100)
            XCTAssertEqual(night.jpegData[0], 0xFF)
            XCTAssertEqual(night.jpegData[1], 0xD8)
        }
    }
}
