import Foundation

/// Pure, deterministic focus validation and formatting helpers.
public enum FocusController {
    /// Clamps a requested manual focus lens position to Apple's valid `0.0` (near) ... `1.0` (infinity) range.
    public static func clampedLensPosition(_ position: Float) -> Float {
        min(max(position, 0.0), 1.0)
    }

    /// Formats a normalized lens position into a concise human-readable readout.
    public static func formatLensPosition(_ position: Float) -> String {
        let clamped = clampedLensPosition(position)
        if clamped <= 0.03 {
            return "Near"
        }
        if clamped >= 0.97 {
            return "∞"
        }
        return String(format: "%.2f", clamped)
    }
}
