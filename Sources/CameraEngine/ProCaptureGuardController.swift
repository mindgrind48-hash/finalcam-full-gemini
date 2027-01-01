import Foundation

/// Bounded queue and thermal-protection policy for Pro viewfinder overlays and burst captures.
public struct ProCaptureHardwareBudget: Sendable, Equatable, Codable {
    /// Maximum concurrent in-flight photo/HDR capture buffers allowed before backpressure engages.
    public let maxInFlightBuffers: Int
    /// Target live histogram refresh rate under nominal/fair thermal conditions.
    public let nominalHistogramHz: Int
    /// Reduced live histogram refresh rate under `.serious` thermal conditions.
    public let seriousThermalHistogramHz: Int

    public init(
        maxInFlightBuffers: Int = 3,
        nominalHistogramHz: Int = 15,
        seriousThermalHistogramHz: Int = 5
    ) {
        self.maxInFlightBuffers = max(1, min(maxInFlightBuffers, 8))
        self.nominalHistogramHz = max(1, min(nominalHistogramHz, 30))
        self.seriousThermalHistogramHz = max(1, min(seriousThermalHistogramHz, self.nominalHistogramHz))
    }
}

/// Real-time capture and overlay guardrail decision returned by `ProCaptureGuardController`.
public struct ProCaptureGuardDecision: Sendable, Equatable {
    public let canStartCapture: Bool
    public let recommendedHistogramHz: Int
    public let allowFocusPeakingOverlay: Bool
    public let warningBanner: String?

    public init(
        canStartCapture: Bool,
        recommendedHistogramHz: Int,
        allowFocusPeakingOverlay: Bool,
        warningBanner: String?
    ) {
        self.canStartCapture = canStartCapture
        self.recommendedHistogramHz = max(0, recommendedHistogramHz)
        self.allowFocusPeakingOverlay = allowFocusPeakingOverlay
        self.warningBanner = warningBanner
    }
}

/// Evaluates live thermal state and bounded queue depth to keep capture and HUD overlays responsive
/// without exceeding iOS memory or thermal ceilings.
public struct ProCaptureGuardController: Sendable {
    public let budget: ProCaptureHardwareBudget

    public init(budget: ProCaptureHardwareBudget = ProCaptureHardwareBudget()) {
        self.budget = budget
    }

    public func evaluate(
        thermalState: ProcessInfo.ThermalState,
        inFlightCaptureCount: Int,
        isMultiFrameBurst: Bool = false
    ) -> ProCaptureGuardDecision {
        let clampedInFlight = max(0, inFlightCaptureCount)

        if thermalState == .critical {
            return ProCaptureGuardDecision(
                canStartCapture: false,
                recommendedHistogramHz: 0,
                allowFocusPeakingOverlay: false,
                warningBanner: "Device temperature is critical. Pause capture briefly to cool down."
            )
        }

        if clampedInFlight >= budget.maxInFlightBuffers {
            return ProCaptureGuardDecision(
                canStartCapture: false,
                recommendedHistogramHz: thermalState == .serious ? budget.seriousThermalHistogramHz : budget.nominalHistogramHz,
                allowFocusPeakingOverlay: thermalState != .serious,
                warningBanner: "Processing previous captures (\(clampedInFlight)/\(budget.maxInFlightBuffers) in flight)."
            )
        }

        if thermalState == .serious {
            return ProCaptureGuardDecision(
                canStartCapture: !isMultiFrameBurst,
                recommendedHistogramHz: budget.seriousThermalHistogramHz,
                allowFocusPeakingOverlay: false,
                warningBanner: isMultiFrameBurst
                    ? "Device is warm: multi-frame bursts paused; single-frame capture remains available."
                    : "Device is warm: live histogram throttled to \(budget.seriousThermalHistogramHz) Hz."
            )
        }

        return ProCaptureGuardDecision(
            canStartCapture: true,
            recommendedHistogramHz: budget.nominalHistogramHz,
            allowFocusPeakingOverlay: true,
            warningBanner: nil
        )
    }
}
