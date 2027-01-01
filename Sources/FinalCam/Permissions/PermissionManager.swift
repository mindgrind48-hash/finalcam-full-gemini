@preconcurrency import AVFoundation
import Foundation
import Observation
@preconcurrency import Photos
import SharedCore

/// Normalized permission state shared across Camera and Photo Library checks.
public enum AccessState: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted

    public var isUsable: Bool {
        self == .authorized || self == .limited
    }
}

/// Abstraction over AVFoundation and PhotoKit permission APIs for deterministic unit testing.
public protocol PermissionAuthorizing: Sendable {
    func currentCameraAccess() -> AccessState
    func requestCameraAccess() async -> AccessState
    func currentPhotoLibraryAccess() -> AccessState
    func requestPhotoLibraryAccess() async -> AccessState
}

/// Production permission provider backed by `AVCaptureDevice` and `PHPhotoLibrary`.
public struct SystemPermissionAuthorizer: PermissionAuthorizing {
    public init() {}

    public func currentCameraAccess() -> AccessState {
        mapVideoStatus(AVCaptureDevice.authorizationStatus(for: .video))
    }

    public func requestCameraAccess() async -> AccessState {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        return granted ? .authorized : currentCameraAccess()
    }

    public func currentPhotoLibraryAccess() -> AccessState {
        mapPhotoStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestPhotoLibraryAccess() async -> AccessState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return mapPhotoStatus(status)
    }

    private func mapVideoStatus(_ status: AVAuthorizationStatus) -> AccessState {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private func mapPhotoStatus(_ status: PHAuthorizationStatus) -> AccessState {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}

/// Main-actor observable coordinator managing Camera and Photo Library authorization.
@MainActor
@Observable
public final class PermissionManager {
    public private(set) var cameraAccess: AccessState
    public private(set) var photoLibraryAccess: AccessState
    public private(set) var isRequesting: Bool = false

    private let authorizer: any PermissionAuthorizing

    public init(authorizer: any PermissionAuthorizing = SystemPermissionAuthorizer()) {
        self.authorizer = authorizer
        self.cameraAccess = authorizer.currentCameraAccess()
        self.photoLibraryAccess = authorizer.currentPhotoLibraryAccess()
    }

    public var canRunCamera: Bool {
        cameraAccess.isUsable
    }

    public var needsSettingsRedirect: Bool {
        cameraAccess == .denied || cameraAccess == .restricted
    }

    public func refreshStatuses() {
        cameraAccess = authorizer.currentCameraAccess()
        photoLibraryAccess = authorizer.currentPhotoLibraryAccess()
    }

    public func requestRequiredPermissions() async {
        guard !isRequesting else { return }
        isRequesting = true
        defer { isRequesting = false }

        if cameraAccess == .notDetermined {
            AppLogger.permissions.info("Requesting Camera permission")
            cameraAccess = await authorizer.requestCameraAccess()
        } else {
            cameraAccess = authorizer.currentCameraAccess()
        }

        if photoLibraryAccess == .notDetermined {
            AppLogger.permissions.info("Requesting Photo Library permission")
            photoLibraryAccess = await authorizer.requestPhotoLibraryAccess()
        } else {
            photoLibraryAccess = authorizer.currentPhotoLibraryAccess()
        }
    }
}
