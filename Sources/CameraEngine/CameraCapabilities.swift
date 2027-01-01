import CoreGraphics
import Foundation

/// Normalized 2D coordinate in `0.0...1.0` camera sensor/device space.
public struct NormalizedPoint: Sendable, Equatable, Codable, Hashable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

/// Active focus operating mode reported by `CameraSessionActor`.
public enum FocusModeState: String, Sendable, Equatable, Codable {
    case continuousAuto
    case autoPoint
    case lockedAuto
    case manual

    public var displayBadge: String? {
        switch self {
        case .continuousAuto, .autoPoint:
            return nil
        case .lockedAuto:
            return "AF/AE LOCK"
        case .manual:
            return "MF"
        }
    }
}

/// Active exposure operating mode reported by `CameraSessionActor`.
public enum ExposureModeState: String, Sendable, Equatable, Codable {
    case continuousAuto
    case lockedAuto
    case customManual
}

/// Active white-balance operating mode reported by `CameraSessionActor`.
public enum WhiteBalanceModeState: String, Sendable, Equatable, Codable {
    case continuousAuto
    case lockedManual
}

/// Runtime-discovered hardware exposure and white-balance limits and live values.
public struct ExposureCapabilities: Sendable, Equatable, Codable {
    public let minEV: Float
    public let maxEV: Float
    public let minISO: Float
    public let maxISO: Float
    public let minDurationSeconds: Double
    public let maxDurationSeconds: Double
    public let supportsCustomExposure: Bool
    public let supportsLockedWhiteBalance: Bool

    public let currentEV: Float
    public let currentISO: Float
    public let currentDurationSeconds: Double
    public let currentTemperatureKelvin: Float
    public let currentTint: Float
    public let exposureMode: ExposureModeState
    public let whiteBalanceMode: WhiteBalanceModeState

    public init(
        minEV: Float = -8.0,
        maxEV: Float = 8.0,
        minISO: Float = 50.0,
        maxISO: Float = 3200.0,
        minDurationSeconds: Double = 1.0 / 8000.0,
        maxDurationSeconds: Double = 1.0,
        supportsCustomExposure: Bool = false,
        supportsLockedWhiteBalance: Bool = false,
        currentEV: Float = 0.0,
        currentISO: Float = 100.0,
        currentDurationSeconds: Double = 1.0 / 60.0,
        currentTemperatureKelvin: Float = ExposureController.defaultKelvin,
        currentTint: Float = 0.0,
        exposureMode: ExposureModeState = .continuousAuto,
        whiteBalanceMode: WhiteBalanceModeState = .continuousAuto
    ) {
        self.minEV = minEV
        self.maxEV = maxEV
        self.minISO = minISO
        self.maxISO = maxISO
        self.minDurationSeconds = minDurationSeconds
        self.maxDurationSeconds = maxDurationSeconds
        self.supportsCustomExposure = supportsCustomExposure
        self.supportsLockedWhiteBalance = supportsLockedWhiteBalance
        self.currentEV = currentEV
        self.currentISO = currentISO
        self.currentDurationSeconds = currentDurationSeconds
        self.currentTemperatureKelvin = currentTemperatureKelvin
        self.currentTint = currentTint
        self.exposureMode = exposureMode
        self.whiteBalanceMode = whiteBalanceMode
    }
}

/// Identifies a discovered physical or virtual camera device on the current iPhone.
public struct LensDescriptor: Identifiable, Sendable, Equatable, Hashable {
    public let id: String                 // AVCaptureDevice.uniqueID
    public let localizedName: String
    public let shortLabel: String         // e.g. "Triple", "0.5×", "1×", "Tele", "Front"
    public let position: CameraPosition
    public let isVirtualDevice: Bool
    public let physicalApertureFNumber: Float
    public let minZoomFactor: Double
    public let maxZoomFactor: Double

    public init(
        id: String,
        localizedName: String,
        shortLabel: String,
        position: CameraPosition,
        isVirtualDevice: Bool,
        physicalApertureFNumber: Float,
        minZoomFactor: Double,
        maxZoomFactor: Double
    ) {
        self.id = id
        self.localizedName = localizedName
        self.shortLabel = shortLabel
        self.position = position
        self.isVirtualDevice = isVirtualDevice
        self.physicalApertureFNumber = physicalApertureFNumber
        self.minZoomFactor = minZoomFactor
        self.maxZoomFactor = maxZoomFactor
    }
}

/// A dynamically generated optical or optical-quality zoom pill (e.g. 0.5×, 1×, 2×, 4×, 8×).
public struct ZoomPreset: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayLabel: String       // e.g. "0.5×", "1×", "2×", "4×", "8×"
    public let displayMultiplier: Double  // User-facing multiplier relative to 1× Main
    public let deviceZoomFactor: Double   // Raw AVCaptureDevice.videoZoomFactor to apply

    public init(
        displayLabel: String,
        displayMultiplier: Double,
        deviceZoomFactor: Double
    ) {
        self.id = "\(displayLabel)_\(String(format: "%.2f", deviceZoomFactor))"
        self.displayLabel = displayLabel
        self.displayMultiplier = displayMultiplier
        self.deviceZoomFactor = deviceZoomFactor
    }
}

/// Runtime-discovered hardware capabilities for the currently active camera device and format.
public struct CameraCapabilitiesSnapshot: Sendable, Equatable {
    public let activeLens: LensDescriptor
    public let availableLenses: [LensDescriptor]
    public let zoomPresets: [ZoomPreset]
    public let baseWideZoomFactor: Double
    public let currentDeviceZoomFactor: Double
    public let minDeviceZoomFactor: Double
    public let maxDeviceZoomFactor: Double
    public let switchOverDeviceZoomFactors: [Double]

    // Focus capabilities (Batch 4.3)
    public let supportsTapToFocus: Bool
    public let supportsManualFocus: Bool
    public let currentFocusMode: FocusModeState
    public let currentLensPosition: Float

    // Exposure & white balance capabilities (Batch 4.4)
    public let exposure: ExposureCapabilities

    // Flash capabilities (Batch 4.5)
    public let supportsFlash: Bool

    // Front-camera capabilities (Batch 4.6)
    public let frontCapabilities: FrontCameraCapabilities?

    // Video capture mode & capabilities (Batch 4.7)
    public let captureMode: CaptureMode
    public let video: VideoCapabilities

    // Photo output format capabilities (Batch 5.1)
    public let photoFormats: PhotoFormatCapabilities

    // Pro hardware controls, torch, and priority exposure (Phase 17)
    public let torch: TorchState
    public let exposurePriorityMode: ExposurePriorityMode
    public let cameraControlStatus: CameraControlBridgeStatus

    public init(
        activeLens: LensDescriptor,
        availableLenses: [LensDescriptor],
        zoomPresets: [ZoomPreset],
        baseWideZoomFactor: Double,
        currentDeviceZoomFactor: Double,
        minDeviceZoomFactor: Double,
        maxDeviceZoomFactor: Double,
        switchOverDeviceZoomFactors: [Double],
        supportsTapToFocus: Bool = false,
        supportsManualFocus: Bool = false,
        currentFocusMode: FocusModeState = .continuousAuto,
        currentLensPosition: Float = 0.5,
        exposure: ExposureCapabilities = ExposureCapabilities(),
        supportsFlash: Bool = false,
        frontCapabilities: FrontCameraCapabilities? = nil,
        captureMode: CaptureMode = .photo,
        video: VideoCapabilities = VideoCapabilities(),
        photoFormats: PhotoFormatCapabilities = PhotoFormatCapabilities(),
        torch: TorchState = .unavailable,
        exposurePriorityMode: ExposurePriorityMode = .auto,
        cameraControlStatus: CameraControlBridgeStatus = .unsupported
    ) {
        self.activeLens = activeLens
        self.availableLenses = availableLenses
        self.zoomPresets = zoomPresets
        self.baseWideZoomFactor = baseWideZoomFactor
        self.currentDeviceZoomFactor = currentDeviceZoomFactor
        self.minDeviceZoomFactor = minDeviceZoomFactor
        self.maxDeviceZoomFactor = maxDeviceZoomFactor
        self.switchOverDeviceZoomFactors = switchOverDeviceZoomFactors
        self.supportsTapToFocus = supportsTapToFocus
        self.supportsManualFocus = supportsManualFocus
        self.currentFocusMode = currentFocusMode
        self.currentLensPosition = currentLensPosition
        self.exposure = exposure
        self.supportsFlash = supportsFlash
        self.frontCapabilities = frontCapabilities
        self.captureMode = captureMode
        self.video = video
        self.photoFormats = photoFormats
        self.torch = torch
        self.exposurePriorityMode = exposurePriorityMode
        self.cameraControlStatus = cameraControlStatus
    }

    /// Converts the active raw `videoZoomFactor` into a user-facing multiplier (1.0 = Main wide lens).
    public var currentDisplayZoomMultiplier: Double {
        guard baseWideZoomFactor > 0 else { return currentDeviceZoomFactor }
        return currentDeviceZoomFactor / baseWideZoomFactor
    }

    /// Clamps any requested raw device zoom factor to the active device's valid bounds.
    public func clampedDeviceZoomFactor(_ requested: Double) -> Double {
        min(max(requested, minDeviceZoomFactor), maxDeviceZoomFactor)
    }
}
