import Foundation

/// Identifies a discovered physical or virtual camera device on the current iPhone.
public struct LensDescriptor: Identifiable, Sendable, Equatable, Hashable {
    public let id: String                 // AVCaptureDevice.uniqueID
    public let localizedName: String
    public let shortLabel: String         // e.g. "Auto", "0.5x", "1x", "4x", "Front"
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

/// A dynamically generated optical or optical-quality zoom pill (e.g. 0.5x, 1x, 2x, 4x, 8x).
public struct ZoomPreset: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayLabel: String       // e.g. "0.5×", "1×", "2×", "4×", "8×"
    public let displayMultiplier: Double  // User-facing multiplier relative to 1x Main (e.g. 0.5, 1.0, 2.0, 4.0, 8.0)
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

    public init(
        activeLens: LensDescriptor,
        availableLenses: [LensDescriptor],
        zoomPresets: [ZoomPreset],
        baseWideZoomFactor: Double,
        currentDeviceZoomFactor: Double,
        minDeviceZoomFactor: Double,
        maxDeviceZoomFactor: Double,
        switchOverDeviceZoomFactors: [Double]
    ) {
        self.activeLens = activeLens
        self.availableLenses = availableLenses
        self.zoomPresets = zoomPresets
        self.baseWideZoomFactor = baseWideZoomFactor
        self.currentDeviceZoomFactor = currentDeviceZoomFactor
        self.minDeviceZoomFactor = minDeviceZoomFactor
        self.maxDeviceZoomFactor = maxDeviceZoomFactor
        self.switchOverDeviceZoomFactors = switchOverDeviceZoomFactors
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
