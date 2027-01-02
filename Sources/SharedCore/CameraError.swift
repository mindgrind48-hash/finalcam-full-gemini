import Foundation

/// Typed, user-presentable errors across FinalCam modules.
public enum CameraError: Error, Sendable, Equatable, LocalizedError {
    case cameraPermissionDenied
    case photoLibraryPermissionDenied
    case cameraUnavailable
    case configurationFailed(reason: String)
    case captureFailed(reason: String)
    case videoRecordingFailed(reason: String)
    case modelError(reason: String)
    case unsupportedFormat(reason: String)
    case thermalThrottled
    case memoryPressureAbort

    public var errorDescription: String? {
        switch self {
        case .cameraPermissionDenied:
            return "Camera access is denied. Enable Camera access in iOS Settings to use FinalCam."
        case .photoLibraryPermissionDenied:
            return "Photo Library access is denied. Enable Photos access in iOS Settings to save and browse photos."
        case .cameraUnavailable:
            return "No compatible camera hardware is currently available on this device."
        case let .configurationFailed(reason):
            return "Camera configuration failed: \(reason)"
        case let .captureFailed(reason):
            return "Photo capture failed: \(reason)"
        case let .videoRecordingFailed(reason):
            return "Video recording failed: \(reason)"
        case let .modelError(reason):
            return "Model error: \(reason)"
        case let .unsupportedFormat(reason):
            return "Unsupported capture format: \(reason)"
        case .thermalThrottled:
            return "Device temperature is critically high. Heavy processing is paused until the iPhone cools down."
        case .memoryPressureAbort:
            return "Capture processing was canceled due to high memory pressure."
        }
    }
}
