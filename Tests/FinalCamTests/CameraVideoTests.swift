@testable import CameraEngine
import XCTest

final class CameraVideoTests: XCTestCase {
    func testFormatDurationMinutesAndHours() {
        XCTAssertEqual(VideoConfigurationValidator.formatDuration(seconds: 0), "00:00")
        XCTAssertEqual(VideoConfigurationValidator.formatDuration(seconds: 5), "00:05")
        XCTAssertEqual(VideoConfigurationValidator.formatDuration(seconds: 125), "02:05")
        XCTAssertEqual(VideoConfigurationValidator.formatDuration(seconds: 3661), "1:01:01")
        XCTAssertEqual(VideoConfigurationValidator.formatDuration(seconds: -10), "00:00")
    }

    func testNextOptionWrapsCleanly() {
        let supported: [VideoFrameRate] = [.fps24, .fps30, .fps60]
        let noSupportedRates: [VideoFrameRate] = []
        XCTAssertEqual(VideoConfigurationValidator.nextOption(after: .fps24, in: supported), .fps30)
        XCTAssertEqual(VideoConfigurationValidator.nextOption(after: .fps60, in: supported), .fps24)
        XCTAssertEqual(
            VideoConfigurationValidator.nextOption(after: VideoFrameRate.fps30, in: noSupportedRates),
            VideoFrameRate.fps30
        )
    }

    func testResolutionPresetDimensions() {
        XCTAssertEqual(VideoResolutionPreset.hd1080p.targetWidth, 1920)
        XCTAssertEqual(VideoResolutionPreset.hd1080p.targetHeight, 1080)
        XCTAssertEqual(VideoResolutionPreset.uhd4K.targetWidth, 3840)
        XCTAssertEqual(VideoResolutionPreset.uhd4K.targetHeight, 2160)
    }

    func testCodecDisplayLabels() {
        XCTAssertEqual(VideoCodecOption.hevc.displayLabel, "HEVC")
        XCTAssertEqual(VideoCodecOption.h264.displayLabel, "H.264")
    }
}
