import Foundation

/// Resolution of a Portrait 8x (200mm) zoom request against runtime hardware zoom bounds.
public struct Portrait8xZoomResolution: Sendable, Equatable {
    public let targetDeviceZoomFactor: Double
    public let effectiveDisplayZoomMultiplier: Double
    public let reachedFull8x: Bool
    public let requiresAIDepthFallback: Bool

    public init(
        targetDeviceZoomFactor: Double,
        effectiveDisplayZoomMultiplier: Double,
        reachedFull8x: Bool,
        requiresAIDepthFallback: Bool
    ) {
        self.targetDeviceZoomFactor = targetDeviceZoomFactor
        self.effectiveDisplayZoomMultiplier = effectiveDisplayZoomMultiplier
        self.reachedFull8x = reachedFull8x
        self.requiresAIDepthFallback = requiresAIDepthFallback
    }
}

/// Pure routing math for Portrait 8× (200mm) zoom and Night-in-Portrait capture.
public enum PortraitZoomRouter {
    /// Computes the raw `AVCaptureDevice.videoZoomFactor` needed for an 8× (200mm) Portrait crop
    /// and indicates whether on-device AI Depth fallback is needed (hardware `AVDepthData` typically
    /// disables above 5× telephoto on iPhone).
    public static func resolvePortrait8xZoom(
        baseWideZoomFactor: Double,
        minDeviceZoomFactor: Double,
        maxDeviceZoomFactor: Double
    ) -> Portrait8xZoomResolution {
        let base = max(0.5, baseWideZoomFactor.isFinite ? baseWideZoomFactor : 1.0)
        let requestedDeviceZoom = base * 8.0
        let clampedDeviceZoom = min(max(requestedDeviceZoom, minDeviceZoomFactor), maxDeviceZoomFactor)
        let effectiveDisplay = clampedDeviceZoom / base
        let reachedFull = effectiveDisplay >= 7.8
        // Hardware AVDepthData is generally unsupported at 8x sensor crop / digital tele zoom.
        let needsAIDepth = effectiveDisplay > 5.05

        return Portrait8xZoomResolution(
            targetDeviceZoomFactor: clampedDeviceZoom,
            effectiveDisplayZoomMultiplier: effectiveDisplay,
            reachedFull8x: reachedFull,
            requiresAIDepthFallback: needsAIDepth
        )
    }

    /// Determines whether Night Sight multi-frame fusion should run prior to Portrait bokeh rendering.
    public static func shouldUseNightInPortrait(
        isPortraitModeEnabled: Bool,
        enableNightInPortrait: Bool,
        currentISO: Float,
        isoThreshold: Float = 800.0
    ) -> Bool {
        guard isPortraitModeEnabled, enableNightInPortrait else { return false }
        return currentISO.isFinite && currentISO >= isoThreshold
    }
}
