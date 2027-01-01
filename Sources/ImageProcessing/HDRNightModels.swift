import Foundation
import SharedCore

/// Computational multi-frame capture mode for high-dynamic-range and low-light scenes.
public enum ComputationalCaptureMode: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case standard
    case autoHDR
    case night

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .standard: return "Std"
        case .autoHDR: return "HDR"
        case .night: return "Night"
        }
    }

    public func next() -> ComputationalCaptureMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .standard }
        return all[(idx + 1) % all.count]
    }
}

/// Deterministic capture plan for multi-frame HDR bracketing or Night burst photography.
public struct CaptureBracketPlan: Sendable, Equatable {
    public let mode: ComputationalCaptureMode
    public let frameCount: Int
    public let exposureBiasOffsetsEV: [Float]
    public let maxAllowedShiftPixels: Double
    public let isDegradedByThermalState: Bool
    public let mutualExclusionNotice: String?

    public init(
        mode: ComputationalCaptureMode,
        frameCount: Int,
        exposureBiasOffsetsEV: [Float],
        maxAllowedShiftPixels: Double,
        isDegradedByThermalState: Bool = false,
        mutualExclusionNotice: String? = nil
    ) {
        self.mode = mode
        self.frameCount = Swift.max(1, frameCount)
        self.exposureBiasOffsetsEV = exposureBiasOffsetsEV
        self.maxAllowedShiftPixels = Swift.max(0.0, maxAllowedShiftPixels)
        self.isDegradedByThermalState = isDegradedByThermalState
        self.mutualExclusionNotice = mutualExclusionNotice
    }

    /// Computes a safe multi-frame bracket plan respecting AVFoundation RAW/ProRAW mutual exclusion
    /// and current `ProcessInfo.ThermalState` memory/thermal ceilings.
    public static func plan(
        for requestedMode: ComputationalCaptureMode,
        isRawOrProRAWActive: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> CaptureBracketPlan {
        // AVFoundation does not allow combining Apple ProRAW / Bayer RAW with multi-frame bracket fusion.
        if isRawOrProRAWActive && requestedMode != .standard {
            return CaptureBracketPlan(
                mode: .standard,
                frameCount: 1,
                exposureBiasOffsetsEV: [0.0],
                maxAllowedShiftPixels: 0.0,
                isDegradedByThermalState: false,
                mutualExclusionNotice: "Multi-frame \(requestedMode.displayLabel) is unavailable while RAW/ProRAW is active."
            )
        }

        // Abort multi-frame bursts gracefully under critical thermal pressure.
        if thermalState == .critical && requestedMode != .standard {
            return CaptureBracketPlan(
                mode: .standard,
                frameCount: 1,
                exposureBiasOffsetsEV: [0.0],
                maxAllowedShiftPixels: 0.0,
                isDegradedByThermalState: true,
                mutualExclusionNotice: "Device temperature is critical; falling back to single-frame capture."
            )
        }

        let isWarm = (thermalState == .serious)

        switch requestedMode {
        case .standard:
            return CaptureBracketPlan(
                mode: .standard,
                frameCount: 1,
                exposureBiasOffsetsEV: [0.0],
                maxAllowedShiftPixels: 0.0
            )
        case .autoHDR:
            // Bounded 3-frame EV bracket (-1.5, 0.0, +1.5) or 2-frame under serious thermal load.
            let offsets: [Float] = isWarm ? [-1.2, 0.0] : [-1.5, 0.0, 1.5]
            return CaptureBracketPlan(
                mode: .autoHDR,
                frameCount: offsets.count,
                exposureBiasOffsetsEV: offsets,
                maxAllowedShiftPixels: 48.0,
                isDegradedByThermalState: isWarm
            )
        case .night:
            // Bounded 5-frame handheld temporal burst (3-frame under serious thermal load).
            let count = isWarm ? 3 : 5
            return CaptureBracketPlan(
                mode: .night,
                frameCount: count,
                exposureBiasOffsetsEV: Array(repeating: 0.0, count: count),
                maxAllowedShiftPixels: 36.0,
                isDegradedByThermalState: isWarm
            )
        }
    }
}

/// Output of multi-frame HDR exposure fusion or Night temporal denoising with actual measured latency.
public struct MultiFrameFusionOutput: Sendable, Equatable {
    public let jpegData: Data
    public let mode: ComputationalCaptureMode
    public let inputFrameCount: Int
    public let alignedFrameCount: Int
    public let ghostRejectedCount: Int
    public let measuredProcessingMilliseconds: Double

    public init(
        jpegData: Data,
        mode: ComputationalCaptureMode,
        inputFrameCount: Int,
        alignedFrameCount: Int,
        ghostRejectedCount: Int,
        measuredProcessingMilliseconds: Double
    ) {
        self.jpegData = jpegData
        self.mode = mode
        self.inputFrameCount = inputFrameCount
        self.alignedFrameCount = alignedFrameCount
        self.ghostRejectedCount = ghostRejectedCount
        self.measuredProcessingMilliseconds = measuredProcessingMilliseconds
    }
}
