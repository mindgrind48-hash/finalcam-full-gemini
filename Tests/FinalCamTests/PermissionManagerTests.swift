@testable import FinalCam
import XCTest

private struct MockPermissionAuthorizer: PermissionAuthorizing {
    let initialCamera: AccessState
    let requestedCamera: AccessState
    let initialPhotos: AccessState
    let requestedPhotos: AccessState

    func currentCameraAccess() -> AccessState { initialCamera }
    func requestCameraAccess() async -> AccessState { requestedCamera }
    func currentPhotoLibraryAccess() -> AccessState { initialPhotos }
    func requestPhotoLibraryAccess() async -> AccessState { requestedPhotos }
}

final class PermissionManagerTests: XCTestCase {
    @MainActor
    func testRequestPermissionsTransitionsFromNotDeterminedToAuthorized() async {
        let mock = MockPermissionAuthorizer(
            initialCamera: .notDetermined,
            requestedCamera: .authorized,
            initialPhotos: .notDetermined,
            requestedPhotos: .limited
        )
        let manager = PermissionManager(authorizer: mock)

        XCTAssertFalse(manager.canRunCamera)
        XCTAssertFalse(manager.needsSettingsRedirect)

        await manager.requestRequiredPermissions()

        XCTAssertEqual(manager.cameraAccess, .authorized)
        XCTAssertEqual(manager.photoLibraryAccess, .limited)
        XCTAssertTrue(manager.canRunCamera)
        XCTAssertFalse(manager.needsSettingsRedirect)
    }

    @MainActor
    func testDeniedCameraTriggersSettingsRedirect() async {
        let mock = MockPermissionAuthorizer(
            initialCamera: .notDetermined,
            requestedCamera: .denied,
            initialPhotos: .authorized,
            requestedPhotos: .authorized
        )
        let manager = PermissionManager(authorizer: mock)

        await manager.requestRequiredPermissions()

        XCTAssertEqual(manager.cameraAccess, .denied)
        XCTAssertFalse(manager.canRunCamera)
        XCTAssertTrue(manager.needsSettingsRedirect)
    }
}
