import Foundation

/// Live scene telemetry measured from viewfinder statistics and active camera capabilities.
public struct SceneAnalysisTelemetry: Sendable, Equatable, Codable {
    public let estimatedDynamicRangeEV: Float
    public let highlightClipFraction: Float
    public let shadowCrushFraction: Float
    public let motionMagnitude: Float
    public let iso: Double
    public let isProRAWSupported: Bool
    public let isProRAWSelected: Bool
    public let isBayerRAWSelected: Bool
    public let zoomFactor: Double
    public let thermalStateRawValue: Int

    public init(
        estimatedDynamicRangeEV: Float,
        highlightClipFraction: Float,
        shadowCrushFraction: Float,
        motionMagnitude: Float = 0.0,
        iso: Double = 100.0,
        isProRAWSupported: Bool = false,
        isProRAWSelected: Bool = false,
        isBayerRAWSelected: Bool = false,
        zoomFactor: Double = 1.0,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) {
        self.estimatedDynamicRangeEV = max(0.0, estimatedDynamicRangeEV)
        self.highlightClipFraction = min(max(highlightClipFraction, 0.0), 1.0)
        self.shadowCrushFraction = min(max(shadowCrushFraction, 0.0), 1.0)
        self.motionMagnitude = max(0.0, motionMagnitude)
        self.iso = max(1.0, iso)
        self.isProRAWSupported = isProRAWSupported
        self.isProRAWSelected = isProRAWSelected
        self.isBayerRAWSelected = isBayerRAWSelected
        self.zoomFactor = max(0.5, zoomFactor)
        self.thermalStateRawValue = thermalState.rawValue
    }
}

/// Selected computational processing route for a capture.
public enum SceneProcessingRoute: String, Sendable, Equatable, Codable {
    case singleFrameStandard
    case proRAWMinus2_5Rescue
    case twoStageAuraHDR5Frame
    case mfsrSuperResolution
    case nightMultiFrameBurst
}

/// Honest routing decision produced by `AISceneRouter` with explicit rationale.
public struct SceneRoutingDecision: Sendable, Equatable, Codable {
    public let route: SceneProcessingRoute
    public let enableGainMapExport: Bool
    public let isThermallyDegraded: Bool
    public let rationale: String

    public init(
        route: SceneProcessingRoute,
        enableGainMapExport: Bool,
        isThermallyDegraded: Bool,
        rationale: String
    ) {
        self.route = route
        self.enableGainMapExport = enableGainMapExport
        self.isThermallyDegraded = isThermallyDegraded
        self.rationale = rationale
    }
}

/// Deterministic, capability-aware scene router for HDR, ProRAW rescue, MFSR, and Night processing.
/// Never claims neural inference when using live exposure/histogram telemetry.
public struct AISceneRouter: Sendable {
    public init() {}

    public func selectRoute(for telemetry: SceneAnalysisTelemetry) -> SceneRoutingDecision {
        // 1. Critical thermal state always forces single-frame safe capture
        if telemetry.thermalStateRawValue == ProcessInfo.ThermalState.critical.rawValue {
            return SceneRoutingDecision(
                route: .singleFrameStandard,
                enableGainMapExport: false,
                isThermallyDegraded: true,
                rationale: "Critical thermal pressure detected; routing to single-frame capture."
            )
        }

        // 2. Bayer RAW is single-frame exclusive
        if telemetry.isBayerRAWSelected {
            return SceneRoutingDecision(
                route: .singleFrameStandard,
                enableGainMapExport: false,
                isThermallyDegraded: false,
                rationale: "Single-frame Bayer RAW selected; multi-frame bracketing bypassed."
            )
        }

        // 3. ProRAW with clipped highlights triggers sequential -2.5 EV highlight rescue
        if telemetry.isProRAWSelected && telemetry.isProRAWSupported {
            if telemetry.highlightClipFraction >= 0.03 || telemetry.estimatedDynamicRangeEV >= 10.5 {
                return SceneRoutingDecision(
                    route: .proRAWMinus2_5Rescue,
                    enableGainMapExport: true,
                    isThermallyDegraded: false,
                    rationale: "ProRAW active with clipped highlights; scheduling sequential -2.5 EV highlight rescue."
                )
            }
            return SceneRoutingDecision(
                route: .singleFrameStandard,
                enableGainMapExport: true,
                isThermallyDegraded: false,
                rationale: "ProRAW active with balanced dynamic range; single-frame ProRAW sufficient."
            )
        }

        // 4. Low-light / high-ISO scene routes to Night multi-frame burst
        if telemetry.iso >= 1600.0 && telemetry.shadowCrushFraction >= 0.20 {
            return SceneRoutingDecision(
                route: .nightMultiFrameBurst,
                enableGainMapExport: false,
                isThermallyDegraded: false,
                rationale: "High-ISO low-light scene (ISO \(Int(telemetry.iso))); routing to multi-frame Night denoising."
            )
        }

        // 5. High dynamic range scene routes to 5-frame AuraHDR two-stage fusion (unless heavy motion)
        if (telemetry.estimatedDynamicRangeEV >= 10.0 ||
            (telemetry.highlightClipFraction >= 0.04 && telemetry.shadowCrushFraction >= 0.08))
            && telemetry.motionMagnitude < 0.75 {
            return SceneRoutingDecision(
                route: .twoStageAuraHDR5Frame,
                enableGainMapExport: true,
                isThermallyDegraded: telemetry.thermalStateRawValue == ProcessInfo.ThermalState.serious.rawValue,
                rationale: "High dynamic range (\(String(format: "%.1f", telemetry.estimatedDynamicRangeEV)) EV) with low motion; routing to two-stage AuraHDR + ISO 21496-1 gain map."
            )
        }

        // 6. Digital zoom / telephoto crop with steady scene benefits from 1.5x Wronski MFSR
        if telemetry.zoomFactor >= 1.5 && telemetry.motionMagnitude < 0.45 && telemetry.iso < 1200.0 {
            return SceneRoutingDecision(
                route: .mfsrSuperResolution,
                enableGainMapExport: false,
                isThermallyDegraded: false,
                rationale: "Zoomed steady scene (\(String(format: "%.1f", telemetry.zoomFactor))x); routing to 1.5x Wronski MFSR."
            )
        }

        return SceneRoutingDecision(
            route: .singleFrameStandard,
            enableGainMapExport: false,
            isThermallyDegraded: false,
            rationale: "Standard dynamic range and lighting; single-frame capture selected."
        )
    }
}
