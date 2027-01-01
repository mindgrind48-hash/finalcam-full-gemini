@preconcurrency import AVFoundation
import Foundation

/// Active camera capture mode.
public enum CaptureMode: String, CaseIterable, Sendable, Equatable, Codable {
    case photo
    case video

    public var displayLabel: String {
        switch self {
        case .photo: return "PHOTO"
        case .video: return "VIDEO"
        }
    }
}

/// Supported video resolution presets queried dynamically against hardware formats.
public enum VideoResolutionPreset: String, CaseIterable, Sendable, Equatable, Codable {
    case hd1080p
    case uhd4K

    public var displayLabel: String {
        switch self {
        case .hd1080p: return "1080p"
        case .uhd4K: return "4K"
        }
    }

    public var targetWidth: Int32 {
        switch self {
        case .hd1080p: return 1920
        case .uhd4K: return 3840
        }
    }

    public var targetHeight: Int32 {
        switch self {
        case .hd1080p: return 1080
        case .uhd4K: return 2160
        }
    }

    public var sessionPreset: AVCaptureSession.Preset {
        switch self {
        case .hd1080p: return .hd1920x1080
        case .uhd4K: return .hd4K3840x2160
        }
    }
}

/// Standard cinema and broadcast frame rates validated against `videoSupportedFrameRateRanges`.
public enum VideoFrameRate: Int, CaseIterable, Sendable, Equatable, Codable {
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60

    public var displayLabel: String {
        "\(rawValue) fps"
    }

    public var shortLabel: String {
        "\(rawValue)"
    }
}

/// Supported video codecs validated against `AVCaptureMovieFileOutput.availableVideoCodecTypes`.
public enum VideoCodecOption: String, CaseIterable, Sendable, Equatable, Codable {
    case hevc
    case h264

    public var displayLabel: String {
        switch self {
        case .hevc: return "HEVC"
        case .h264: return "H.264"
        }
    }

    public var avCodecType: AVVideoCodecType {
        switch self {
        case .hevc: return .hevc
        case .h264: return .h264
        }
    }
}

/// Runtime-discovered video recording capabilities for the active camera device.
public struct VideoCapabilities: Sendable, Equatable, Codable {
    public let supportedResolutions: [VideoResolutionPreset]
    public let supportedFrameRates: [VideoFrameRate]
    public let supportedCodecs: [VideoCodecOption]
    public let activeResolution: VideoResolutionPreset
    public let activeFrameRate: VideoFrameRate
    public let activeCodec: VideoCodecOption
    public let isAudioAttached: Bool

    public init(
        supportedResolutions: [VideoResolutionPreset] = [.hd1080p],
        supportedFrameRates: [VideoFrameRate] = [.fps30],
        supportedCodecs: [VideoCodecOption] = [.hevc],
        activeResolution: VideoResolutionPreset = .hd1080p,
        activeFrameRate: VideoFrameRate = .fps30,
        activeCodec: VideoCodecOption = .hevc,
        isAudioAttached: Bool = false
    ) {
        self.supportedResolutions = supportedResolutions
        self.supportedFrameRates = supportedFrameRates
        self.supportedCodecs = supportedCodecs
        self.activeResolution = activeResolution
        self.activeFrameRate = activeFrameRate
        self.activeCodec = activeCodec
        self.isAudioAttached = isAudioAttached
    }
}

/// Completed video recording payload ready for PhotoKit import.
public struct RecordedVideoPayload: Sendable, Equatable {
    public let fileURL: URL
    public let durationSeconds: Double
    public let recordedAt: Date
    public let resolution: VideoResolutionPreset
    public let frameRate: VideoFrameRate
    public let codec: VideoCodecOption

    public init(
        fileURL: URL,
        durationSeconds: Double,
        recordedAt: Date = Date(),
        resolution: VideoResolutionPreset,
        frameRate: VideoFrameRate,
        codec: VideoCodecOption
    ) {
        self.fileURL = fileURL
        self.durationSeconds = max(0.0, durationSeconds)
        self.recordedAt = recordedAt
        self.resolution = resolution
        self.frameRate = frameRate
        self.codec = codec
    }
}

/// Pure, unit-testable helpers for video duration formatting and option cycling.
public enum VideoConfigurationValidator {
    /// Formats elapsed recording seconds as `"MM:SS"` (or `"H:MM:SS"` past 1 hour).
    public static func formatDuration(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// Returns the next element in a non-empty list of supported options, wrapping cleanly.
    public static func nextOption<T: Equatable>(after current: T, in supported: [T]) -> T {
        guard !supported.isEmpty else { return current }
        guard let idx = supported.firstIndex(of: current) else {
            return supported[0]
        }
        return supported[(idx + 1) % supported.count]
    }
}
