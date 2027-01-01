import Foundation

/// Pure, deterministic zoom calculation helpers for pinch gestures, logarithmic sliders,
/// and hardware zoom ramping bounds.
public enum ZoomController {
    public static let minRampRate: Float = 1.0
    public static let maxRampRate: Float = 16.0
    public static let defaultPresetRampRate: Float = 6.0

    /// Computes a clamped target raw `videoZoomFactor` from a pinch gesture's starting zoom and magnification.
    public static func pinchTargetDeviceZoom(
        startDeviceZoom: Double,
        magnification: Double,
        minDeviceZoom: Double,
        maxDeviceZoom: Double
    ) -> Double {
        let safeScale = max(0.05, magnification)
        let raw = startDeviceZoom * safeScale
        return min(max(raw, minDeviceZoom), maxDeviceZoom)
    }

    /// Clamps a requested hardware ramp rate (doublings per second) to safe smooth limits.
    public static func clampedRampRate(_ rate: Float) -> Float {
        min(max(rate, minRampRate), maxRampRate)
    }

    /// Maps a raw device zoom factor to a normalized `0.0...1.0` logarithmic slider position
    /// so ultra-wide, main, and telephoto ranges share balanced thumb travel.
    public static func sliderProgress(
        forDeviceZoom zoom: Double,
        minDeviceZoom: Double,
        maxDeviceZoom: Double
    ) -> Double {
        guard maxDeviceZoom > minDeviceZoom, minDeviceZoom > 0 else { return 0.0 }
        let clamped = min(max(zoom, minDeviceZoom), maxDeviceZoom)
        let ratio = log(clamped / minDeviceZoom) / log(maxDeviceZoom / minDeviceZoom)
        return min(max(ratio, 0.0), 1.0)
    }

    /// Maps a normalized `0.0...1.0` logarithmic slider position back to a raw device zoom factor.
    public static func deviceZoom(
        forSliderProgress progress: Double,
        minDeviceZoom: Double,
        maxDeviceZoom: Double
    ) -> Double {
        guard maxDeviceZoom > minDeviceZoom, minDeviceZoom > 0 else { return max(1.0, minDeviceZoom) }
        let clampedProgress = min(max(progress, 0.0), 1.0)
        return minDeviceZoom * pow(maxDeviceZoom / minDeviceZoom, clampedProgress)
    }
}
