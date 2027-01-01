import Foundation

/// Photographic exposure priority mode.
public enum ExposurePriorityMode: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case auto = "AUTO"
    case shutterPriority = "Tv"
    case isoPriority = "Sv"
    case manual = "MAN"

    public var id: String { rawValue }

    public var displayBadge: String { rawValue }

    public var accessibilityLabel: String {
        switch self {
        case .auto: return "Auto Exposure"
        case .shutterPriority: return "Shutter Priority (Tv)"
        case .isoPriority: return "ISO Priority (Sv)"
        case .manual: return "Manual Exposure"
        }
    }
}

/// Hardware continuous rear torch state and intensity (`0.0...1.0`).
public struct TorchState: Sendable, Equatable, Codable {
    public let isSupported: Bool
    public let isEnabled: Bool
    public let level: Float

    public init(isSupported: Bool = false, isEnabled: Bool = false, level: Float = 0.0) {
        self.isSupported = isSupported
        self.isEnabled = isSupported && isEnabled
        let clamped = level.isFinite ? min(max(level, 0.0), 1.0) : 0.0
        self.level = self.isEnabled ? max(0.05, clamped) : 0.0
    }

    public static let unavailable = TorchState(isSupported: false, isEnabled: false, level: 0.0)
}

/// Result of one closed-loop priority exposure metering iteration.
public struct ExposurePriorityStepResult: Sendable, Equatable {
    public let targetISO: Float
    public let targetDurationSeconds: Double
    public let shouldApply: Bool
    public let clampedAtHardwareLimit: Bool

    public init(
        targetISO: Float,
        targetDurationSeconds: Double,
        shouldApply: Bool,
        clampedAtHardwareLimit: Bool
    ) {
        self.targetISO = targetISO
        self.targetDurationSeconds = targetDurationSeconds
        self.shouldApply = shouldApply
        self.clampedAtHardwareLimit = clampedAtHardwareLimit
    }
}

/// Pure, deterministic closed-loop metering math for Shutter-Priority (`Tv`) and ISO-Priority (`Sv`).
/// Driven by `AVCaptureDevice.exposureTargetOffset` (measured in EV stops: positive = overexposed,
/// negative = underexposed).
public enum ExposurePriorityMath {
    /// Default deadzone in EV stops below which no adjustment is applied (prevents hunting).
    public static let defaultDeadzoneEV: Float = 0.08
    /// Default proportional damping gain in `(0, 1]` to converge smoothly without overshoot.
    public static let defaultDamping: Float = 0.55

    /// Computes the next hardware-clamped `(ISO, duration)` pair for `Tv` or `Sv` closed-loop metering.
    ///
    /// - Parameters:
    ///   - mode: Active priority mode (`shutterPriority` adjusts ISO; `isoPriority` adjusts shutter).
    ///   - exposureTargetOffset: Live `AVCaptureDevice.exposureTargetOffset` in EV stops.
    ///   - currentISO: Current active ISO.
    ///   - currentDurationSeconds: Current active shutter duration in seconds.
    ///   - lockedShutterSeconds: User-locked shutter duration when in `.shutterPriority`.
    ///   - lockedISO: User-locked ISO when in `.isoPriority`.
    ///   - minISO: Hardware format minimum ISO.
    ///   - maxISO: Hardware format maximum ISO.
    ///   - minDurationSeconds: Hardware format minimum exposure duration (seconds).
    ///   - maxDurationSeconds: Hardware format maximum exposure duration (seconds).
    ///   - deadzoneEV: Minimum absolute offset required to trigger an update.
    ///   - damping: Fractional step size per control tick (`0.1...1.0`).
    public static func stepPriorityExposure(
        mode: ExposurePriorityMode,
        exposureTargetOffset: Float,
        currentISO: Float,
        currentDurationSeconds: Double,
        lockedShutterSeconds: Double,
        lockedISO: Float,
        minISO: Float,
        maxISO: Float,
        minDurationSeconds: Double,
        maxDurationSeconds: Double,
        deadzoneEV: Float = defaultDeadzoneEV,
        damping: Float = defaultDamping
    ) -> ExposurePriorityStepResult {
        let safeISO = ExposureController.clampedISO(currentISO, minISO: minISO, maxISO: maxISO)
        let safeDur = ExposureController.clampedDuration(
            currentDurationSeconds,
            minSeconds: minDurationSeconds,
            maxSeconds: maxDurationSeconds
        )

        guard mode == .shutterPriority || mode == .isoPriority else {
            return ExposurePriorityStepResult(
                targetISO: safeISO,
                targetDurationSeconds: safeDur,
                shouldApply: false,
                clampedAtHardwareLimit: false
            )
        }

        let offset = exposureTargetOffset.isFinite ? exposureTargetOffset : 0.0
        let safeDeadzone = max(0.01, deadzoneEV.isFinite ? deadzoneEV : defaultDeadzoneEV)
        let safeDamping = min(max(damping.isFinite ? damping : defaultDamping, 0.1), 1.0)

        // Positive offset means the scene is currently brighter than the metered target -> reduce exposure.
        // Negative offset means the scene is darker than the metered target -> increase exposure.
        let evAdjustment = Double(-offset * safeDamping)
        let multiplier = pow(2.0, evAdjustment)

        switch mode {
        case .shutterPriority:
            let fixedShutter = ExposureController.clampedDuration(
                lockedShutterSeconds,
                minSeconds: minDurationSeconds,
                maxSeconds: maxDurationSeconds
            )
            let shutterNeedsSync = abs(fixedShutter - safeDur) > max(1e-6, fixedShutter * 0.01)
            if abs(offset) < safeDeadzone && !shutterNeedsSync {
                return ExposurePriorityStepResult(
                    targetISO: safeISO,
                    targetDurationSeconds: fixedShutter,
                    shouldApply: false,
                    clampedAtHardwareLimit: false
                )
            }
            let rawNextISO = Float(Double(safeISO) * multiplier)
            let nextISO = ExposureController.clampedISO(rawNextISO, minISO: minISO, maxISO: maxISO)
            let hitLimit = (rawNextISO < minISO) || (rawNextISO > maxISO)
            return ExposurePriorityStepResult(
                targetISO: nextISO,
                targetDurationSeconds: fixedShutter,
                shouldApply: true,
                clampedAtHardwareLimit: hitLimit
            )

        case .isoPriority:
            let fixedISO = ExposureController.clampedISO(lockedISO, minISO: minISO, maxISO: maxISO)
            let isoNeedsSync = abs(fixedISO - safeISO) > 1.0
            if abs(offset) < safeDeadzone && !isoNeedsSync {
                return ExposurePriorityStepResult(
                    targetISO: fixedISO,
                    targetDurationSeconds: safeDur,
                    shouldApply: false,
                    clampedAtHardwareLimit: false
                )
            }
            let rawNextDuration = safeDur * multiplier
            let nextDuration = ExposureController.clampedDuration(
                rawNextDuration,
                minSeconds: minDurationSeconds,
                maxSeconds: maxDurationSeconds
            )
            let hitLimit = (rawNextDuration < minDurationSeconds) || (rawNextDuration > maxDurationSeconds)
            return ExposurePriorityStepResult(
                targetISO: fixedISO,
                targetDurationSeconds: nextDuration,
                shouldApply: true,
                clampedAtHardwareLimit: hitLimit
            )

        case .auto, .manual:
            return ExposurePriorityStepResult(
                targetISO: safeISO,
                targetDurationSeconds: safeDur,
                shouldApply: false,
                clampedAtHardwareLimit: false
            )
        }
    }
}
