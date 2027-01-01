import CameraEngine
import SharedCore
import XCTest

final class CameraEngineTests: XCTestCase {
    func testCameraPositionToggleRoundTrip() {
        XCTAssertEqual(CameraPosition.back.toggled, .front)
        XCTAssertEqual(CameraPosition.front.toggled, .back)
        XCTAssertEqual(CameraPosition.back.avPosition, .back)
        XCTAssertEqual(CameraPosition.front.avPosition, .front)
    }

    func testCapturedPhotoPayloadStoresMetadata() {
        let sample = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let payload = CapturedPhotoPayload(data: sample, fileExtension: "jpg", isMirrored: true)
        XCTAssertEqual(payload.data, sample)
        XCTAssertEqual(payload.fileExtension, "jpg")
        XCTAssertTrue(payload.isMirrored)
    }

    func testUnstartedSessionRejectsCaptureCleanly() async {
        let actor = CameraSessionActor()
        let initialState = await actor.state
        XCTAssertEqual(initialState, .idle)

        do {
            _ = try await actor.capturePhoto()
            XCTFail("Expected capturePhoto() to throw when session is not running.")
        } catch let error as CameraError {
            if case .captureFailed = error {
                // Expected typed failure.
            } else {
                XCTFail("Unexpected CameraError variant: \(error)")
            }
        } catch {
            XCTFail("Unexpected non-CameraError thrown: \(error)")
        }
    }
}
