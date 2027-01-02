import AVFoundation
import Foundation

/// Logical camera lens position.
public enum CameraPosition: String, Sendable, Equatable, Codable {
    case back
    case front

    public var toggled: CameraPosition {
        self == .back ? .front : .back
    }

    public var avPosition: AVCaptureDevice.Position {
        self == .back ? .back : .front
    }
}

/// Lifecycle state of the underlying `AVCaptureSession`.
public enum CameraSessionState: Sendable, Equatable {
    case idle
    case configuring
    case running(position: CameraPosition, deviceName: String)
    case interrupted(reason: String)
    case stopped
    case failed(message: String)
}

/// Captured photo payload returned by `CameraSessionActor.capturePhoto()` with verified container format.
public struct CapturedPhotoPayload: Sendable {
    public let data: Data
    public let fileExtension: String
    public let isMirrored: Bool
    public let capturedAt: Date
    public let verifiedFormat: PhotoFormatOption
    public let isRawPhoto: Bool
    public let depthPayload: CapturedDepthPayload?

    public init(
        data: Data,
        fileExtension: String,
        isMirrored: Bool,
        capturedAt: Date = Date(),
        verifiedFormat: PhotoFormatOption = .heif,
        isRawPhoto: Bool = false,
        depthPayload: CapturedDepthPayload? = nil
    ) {
        self.data = data
        self.fileExtension = fileExtension
        self.isMirrored = isMirrored
        self.capturedAt = capturedAt
        self.verifiedFormat = verifiedFormat
        self.isRawPhoto = isRawPhoto
        self.depthPayload = depthPayload
    }
}
