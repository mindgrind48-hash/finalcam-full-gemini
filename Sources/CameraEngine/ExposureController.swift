import Foundation

/// Pure, hardware-agnostic math and formatting utilities for exposure bias (EV),
/// manual ISO, shutter speed, and white balance (Kelvin / Tint).
public enum ExposureController {
    public static let minKelvin: Float = 2500.0
    public static let maxKelvin: Float = 10000.0
    public static let defaultKelvin: Float = 5200.0
    public static let minTint: Float = -150.0
    public static let maxTint: Float = 150.0

    /// Clamps EV bias to the active hardware's supported range.
    public static func clampedEV(_ value: Float, minEV: Float, maxEV: Float) -> Float {
        guard value.isFinite else { return 0.0 }
        let low = Swift.min(minEV, maxEV)
        let high = Swift.max(minEV, maxEV)
        return Swift.min(Swift.max(value, low), high)
    }

    /// Clamps ISO to the active format's supported range.
    public static func clampedISO(_ value: Float, minISO: Float, maxISO: Float) -> Float {
        guard value.isFinite else { return Swift.max(1.0, minISO) }
        let low = Swift.max(1.0, Swift.min(minISO, maxISO))
        let high = Swift.max(low, Swift.max(minISO, maxISO))
        return Swift.min(Swift.max(value, low), high)
    }

    /// Clamps shutter duration in seconds to the active format's supported range.
    public static func clampedDuration(_ seconds: Double, minSeconds: Double, maxSeconds: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return Swift.max(0.00001, minSeconds) }
        let low = Swift.max(0.00001, Swift.min(minSeconds, maxSeconds))
        let high = Swift.max(low, Swift.max(minSeconds, maxSeconds))
        return Swift.min(Swift.max(seconds, low), high)
    }

    /// Clamps Kelvin color temperature to a safe photographic range (`2500K...10000K`).
    public static func clampedKelvin(_ kelvin: Float) -> Float {
        guard kelvin.isFinite else { return defaultKelvin }
        return Swift.min(Swift.max(kelvin, minKelvin), maxKelvin)
    }

    /// Clamps white-balance tint to AVFoundation's standard range (`-150...150`).
    public static func clampedTint(_ tint: Float) -> Float {
        guard tint.isFinite else { return 0.0 }
        return Swift.min(Swift.max(tint, minTint), maxTint)
    }

    /// Clamps an RGB white-balance gain triplet to `1.0...maxGain` to prevent AVFoundation exceptions.
    public static func clampedGains(
        red: Float,
        green: Float,
        blue: Float,
        maxGain: Float
    ) -> (red: Float, green: Float, blue: Float) {
        let upper = Swift.max(1.0, maxGain.isFinite ? maxGain : 1.0)
        func clampOne(_ v: Float) -> Float {
            guard v.isFinite else { return 1.0 }
            return Swift.min(Swift.max(v, 1.0), upper)
        }
        return (clampOne(red), clampOne(green), clampOne(blue))
    }

    /// Maps an ISO value into a perceptual logarithmic slider position in `0.0...1.0`.
    public static func sliderProgress(forISO iso: Float, minISO: Float, maxISO: Float) -> Double {
        let low = Double(Swift.max(1.0, minISO))
        let high = Double(Swift.max(low, maxISO))
        guard high > low else { return 0.0 }
        let clamped = Double(clampedISO(iso, minISO: minISO, maxISO: maxISO))
        return Swift.min(Swift.max(log(clamped / low) / log(high / low), 0.0), 1.0)
    }

    /// Maps a `0.0...1.0` logarithmic slider position back to an ISO value.
    public static func iso(forSliderProgress progress: Double, minISO: Float, maxISO: Float) -> Float {
        let low = Double(Swift.max(1.0, minISO))
        let high = Double(Swift.max(low, maxISO))
        let p = Swift.min(Swift.max(progress.isFinite ? progress : 0.0, 0.0), 1.0)
        guard high > low else { return Float(low) }
        return Float(low * pow(high / low, p))
    }

    /// Maps a shutter duration (seconds) into a perceptual logarithmic slider position in `0.0...1.0`.
    public static func sliderProgress(forDuration seconds: Double, minSeconds: Double, maxSeconds: Double) -> Double {
        let low = Swift.max(0.00001, minSeconds)
        let high = Swift.max(low, maxSeconds)
        guard high > low else { return 0.0 }
        let clamped = clampedDuration(seconds, minSeconds: low, maxSeconds: high)
        return Swift.min(Swift.max(log(clamped / low) / log(high / low), 0.0), 1.0)
    }

    /// Maps a `0.0...1.0` logarithmic slider position back to shutter duration in seconds.
    public static func duration(forSliderProgress progress: Double, minSeconds: Double, maxSeconds: Double) -> Double {
        let low = Swift.max(0.00001, minSeconds)
        let high = Swift.max(low, maxSeconds)
        let p = Swift.min(Swift.max(progress.isFinite ? progress : 0.0, 0.0), 1.0)
        guard high > low else { return low }
        return low * pow(high / low, p)
    }

    /// Formats EV bias as `"+0.0 EV"`, `"+1.3 EV"`, or `"-0.7 EV"`.
    public static func formatEV(_ ev: Float) -> String {
        let safe = ev.isFinite ? ev : 0.0
        if abs(safe) < 0.05 {
            return "0.0 EV"
        }
        return String(format: "%+.1f EV", safe)
    }

    /// Formats ISO as `"ISO 100"`.
    public static func formatISO(_ iso: Float) -> String {
        let safe = iso.isFinite && iso > 0 ? iso : 100.0
        return "ISO \(Int(safe.rounded()))"
    }

    /// Formats shutter duration in standard photographic notation (`"1/1000s"`, `"1/60s"`, `"0.5s"`, `"1.0s"`).
    public static func formatShutterSpeed(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "Auto" }
        if seconds >= 0.5 {
            return String(format: "%.1fs", seconds)
        }
        let denominator = max(1, Int((1.0 / seconds).rounded()))
        return "1/\(denominator)s"
    }

    /// Formats Kelvin color temperature as `"5200K"`.
    public static func formatKelvin(_ kelvin: Float) -> String {
        let clamped = clampedKelvin(kelvin)
        let roundedToFifty = Int((clamped / 50.0).rounded()) * 50
        return "\(roundedToFifty)K"
    }
}
