@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// User-selected flash preference mapped safely to `AVCaptureDevice.FlashMode`.
public enum FlashPreference: String, CaseIterable, Sendable, Equatable, Codable {
    case off
    case auto
    case on

    public var displayLabel: String {
        switch self {
        case .off: return "Off"
        case .auto: return "Auto"
        case .on: return "On"
        }
    }

    public var symbolName: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.automatic.fill"
        case .on: return "bolt.fill"
        }
    }

    public var avFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }

    public func next() -> FlashPreference {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }
}

/// Countdown timer options before firing the shutter.
public enum ShutterTimerOption: Int, CaseIterable, Sendable, Equatable, Codable {
    case off = 0
    case threeSeconds = 3
    case tenSeconds = 10

    public var seconds: Int { rawValue }

    public var displayLabel: String {
        switch self {
        case .off: return "Off"
        case .threeSeconds: return "3s"
        case .tenSeconds: return "10s"
        }
    }

    public func next() -> ShutterTimerOption {
        switch self {
        case .off: return .threeSeconds
        case .threeSeconds: return .tenSeconds
        case .tenSeconds: return .off
        }
    }
}

/// Framing aspect-ratio guide for the viewfinder.
public enum CropAspectRatio: String, CaseIterable, Sendable, Equatable, Codable {
    case fourByThree
    case sixteenByNine
    case square

    public var displayLabel: String {
        switch self {
        case .fourByThree: return "4:3"
        case .sixteenByNine: return "16:9"
        case .square: return "1:1"
        }
    }

    /// Portrait width-to-height ratio (inverts cleanly for landscape containers).
    public var portraitWidthToHeightRatio: CGFloat {
        switch self {
        case .fourByThree: return 3.0 / 4.0
        case .sixteenByNine: return 9.0 / 16.0
        case .square: return 1.0
        }
    }

    public func next() -> CropAspectRatio {
        switch self {
        case .fourByThree: return .sixteenByNine
        case .sixteenByNine: return .square
        case .square: return .fourByThree
        }
    }

    /// Computes the centered framing rectangle inside a container of `containerSize`.
    public func framingRect(in containerSize: CGSize) -> CGRect {
        guard containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let isLandscape = containerSize.width > containerSize.height
        let targetRatio: CGFloat = isLandscape
            ? (1.0 / portraitWidthToHeightRatio)
            : portraitWidthToHeightRatio
        let containerRatio = containerSize.width / containerSize.height

        let frameWidth: CGFloat
        let frameHeight: CGFloat
        if containerRatio > targetRatio {
            frameHeight = containerSize.height
            frameWidth = frameHeight * targetRatio
        } else {
            frameWidth = containerSize.width
            frameHeight = frameWidth / targetRatio
        }

        let originX = (containerSize.width - frameWidth) * 0.5
        let originY = (containerSize.height - frameHeight) * 0.5
        return CGRect(x: originX, y: originY, width: frameWidth, height: frameHeight)
    }

    /// Computes the exact pixel-aligned centered crop rectangle for a captured image of `imageSize`
    /// so saved 16:9 and 1:1 photos match the on-screen viewfinder framing guide 1:1.
    public func cropRect(forImageSize imageSize: CGSize) -> CGRect {
        let rect = framingRect(in: imageSize)
        return CGRect(
            x: rect.origin.x.rounded(.toNearestOrAwayFromZero),
            y: rect.origin.y.rounded(.toNearestOrAwayFromZero),
            width: max(1, rect.size.width.rounded(.toNearestOrAwayFromZero)),
            height: max(1, rect.size.height.rounded(.toNearestOrAwayFromZero))
        )
    }
}

/// Composition grid overlay styles for the viewfinder.
public enum GridOverlayMode: String, CaseIterable, Sendable, Equatable, Codable {
    case off
    case ruleOfThirds
    case goldenRatio

    public var displayLabel: String {
        switch self {
        case .off: return "Off"
        case .ruleOfThirds: return "3×3"
        case .goldenRatio: return "Phi"
        }
    }

    /// Normalized `0.0...1.0` divider positions along both horizontal and vertical axes.
    public var normalizedLinePositions: [CGFloat] {
        switch self {
        case .off:
            return []
        case .ruleOfThirds:
            return [1.0 / 3.0, 2.0 / 3.0]
        case .goldenRatio:
            return [0.382, 0.618]
        }
    }

    public func next() -> GridOverlayMode {
        switch self {
        case .off: return .ruleOfThirds
        case .ruleOfThirds: return .goldenRatio
        case .goldenRatio: return .off
        }
    }
}

/// Gravity-derived capture orientation mapped from `AVCaptureDevice.RotationCoordinator` angles.
public enum CaptureOrientation: String, Sendable, Equatable, Codable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    public static func from(rotationAngle: CGFloat) -> CaptureOrientation {
        let normalized = ((Int(rotationAngle.rounded()) % 360) + 360) % 360
        switch normalized {
        case 45..<135:
            return .portrait
        case 135..<225:
            return .landscapeRight
        case 225..<315:
            return .portraitUpsideDown
        default:
            return .landscapeLeft
        }
    }
}
