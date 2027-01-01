import Foundation

/// Thermal operating tier mapped from `ProcessInfo.ThermalState`.
public enum ThermalTier: String, Sendable, Equatable, Codable {
    case nominal
    case fair
    case serious
    case critical

    public init(state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal:
            self = .nominal
        case .fair:
            self = .fair
        case .serious:
            self = .serious
        case .critical:
            self = .critical
        @unknown default:
            self = .serious
        }
    }
}

/// Deterministic thermal and memory guardrails derived from current thermal state.
public struct ThermalPolicy: Sendable, Equatable {
    public let tier: ThermalTier
    public let maxBurstFrames: Int
    public let allowsMultiFrameHDR: Bool
    public let allowsAIModelInference: Bool
    public let previewOverlayFPSCap: Int
    public let userNotice: String?

    public init(tier: ThermalTier) {
        self.tier = tier
        switch tier {
        case .nominal, .fair:
            self.maxBurstFrames = 6
            self.allowsMultiFrameHDR = true
            self.allowsAIModelInference = true
            self.previewOverlayFPSCap = 60
            self.userNotice = nil
        case .serious:
            self.maxBurstFrames = 4
            self.allowsMultiFrameHDR = true
            self.allowsAIModelInference = true
            self.previewOverlayFPSCap = 15
            self.userNotice = "Device is warm. Burst depth and live overlays are reduced to maintain stability."
        case .critical:
            self.maxBurstFrames = 1
            self.allowsMultiFrameHDR = false
            self.allowsAIModelInference = false
            self.previewOverlayFPSCap = 10
            self.userNotice = "Device is very hot. Multi-frame HDR and AI models are paused until cooldown."
        }
    }

    public static func current(processInfo: ProcessInfo = .processInfo) -> ThermalPolicy {
        ThermalPolicy(tier: ThermalTier(state: processInfo.thermalState))
    }
}
