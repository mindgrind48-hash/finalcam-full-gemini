import Foundation

/// Five-frame AuraHDR-style exposure bracket schedule spanning -3.0 EV to +2.0 EV,
/// with thermal-state and RAW mutual-exclusion degradation.
public struct AuraHDRBracketSchedule: Sendable, Equatable, Codable {
    public let evOffsets: [Float]
    public let referenceIndex: Int
    public let isDegradedByThermalState: Bool
    public let notice: String?

    public init(
        evOffsets: [Float],
        referenceIndex: Int,
        isDegradedByThermalState: Bool = false,
        notice: String? = nil
    ) {
        self.evOffsets = evOffsets
        self.referenceIndex = referenceIndex
        self.isDegradedByThermalState = isDegradedByThermalState
        self.notice = notice
    }

    /// Generates the runtime bracket ladder respecting device thermal state and RAW constraints.
    public static func schedule(
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        isBayerRawActive: Bool = false
    ) -> AuraHDRBracketSchedule {
        if isBayerRawActive {
            return AuraHDRBracketSchedule(
                evOffsets: [0.0],
                referenceIndex: 0,
                isDegradedByThermalState: false,
                notice: "5-frame HDR bracketing is mutually exclusive with single-frame Bayer RAW."
            )
        }
        switch thermalState {
        case .nominal, .fair:
            return AuraHDRBracketSchedule(
                evOffsets: [-3.0, -1.5, 0.0, 1.0, 2.0],
                referenceIndex: 2,
                isDegradedByThermalState: false,
                notice: nil
            )
        case .serious:
            return AuraHDRBracketSchedule(
                evOffsets: [-2.0, 0.0, 1.5],
                referenceIndex: 1,
                isDegradedByThermalState: true,
                notice: "Reduced to 3-frame HDR bracket under serious thermal pressure."
            )
        case .critical:
            return AuraHDRBracketSchedule(
                evOffsets: [0.0],
                referenceIndex: 0,
                isDegradedByThermalState: true,
                notice: "HDR bracketing paused under critical thermal pressure."
            )
        @unknown default:
            return AuraHDRBracketSchedule(
                evOffsets: [-2.0, 0.0, 1.5],
                referenceIndex: 1,
                isDegradedByThermalState: true,
                notice: nil
            )
        }
    }
}

/// Sequential ProRAW highlight-rescue plan using a -2.5 EV secondary capture where supported.
public struct ProRAWRescuePlan: Sendable, Equatable, Codable {
    public let isSupported: Bool
    public let rescueEVOffset: Float
    public let highlightBlendStart: Float
    public let highlightBlendEnd: Float
    public let reason: String?

    public init(
        isSupported: Bool,
        rescueEVOffset: Float = -2.5,
        highlightBlendStart: Float = 0.85,
        highlightBlendEnd: Float = 0.98,
        reason: String? = nil
    ) {
        self.isSupported = isSupported
        self.rescueEVOffset = rescueEVOffset
        self.highlightBlendStart = highlightBlendStart
        self.highlightBlendEnd = highlightBlendEnd
        self.reason = reason
    }

    public static func plan(
        isAppleProRAWSupported: Bool,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) -> ProRAWRescuePlan {
        guard isAppleProRAWSupported else {
            return ProRAWRescuePlan(
                isSupported: false,
                reason: "Active camera format does not report Apple ProRAW support."
            )
        }
        guard thermalState != .critical else {
            return ProRAWRescuePlan(
                isSupported: false,
                reason: "Sequential ProRAW -2.5 EV rescue disabled under critical thermal pressure."
            )
        }
        return ProRAWRescuePlan(isSupported: true)
    }
}

/// Single exposure-bracketed RGBA8 frame for two-stage HDR fusion or ProRAW rescue.
public struct HDRBracketFrame: Sendable, Equatable {
    public let rgbaBytes: [UInt8]
    public let width: Int
    public let height: Int
    public let exposureBiasEV: Float
    public let iso: Double
    public let exposureDurationSeconds: Double

    public init(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        exposureBiasEV: Float,
        iso: Double = 100.0,
        exposureDurationSeconds: Double = 1.0 / 120.0
    ) {
        self.rgbaBytes = rgbaBytes
        self.width = width
        self.height = height
        self.exposureBiasEV = exposureBiasEV.isFinite ? exposureBiasEV : 0.0
        self.iso = max(1.0, iso)
        self.exposureDurationSeconds = max(0.0, exposureDurationSeconds)
    }
}

/// Output of two-stage HDR fusion containing unbounded linear HDR radiance (RGB Float32)
/// and a preview-ready display buffer with full telemetry.
public struct TwoStageHDRResult: Sendable, Equatable {
    /// Unbounded linear HDR RGB floats (`width * height * 3`), where `1.0` represents reference white
    /// and highlights recovered from `-3.0 EV` brackets can reach `8.0+`.
    public let linearRGBFloats: [Float]
    public let previewRGBABytes: [UInt8]
    public let width: Int
    public let height: Int
    public let bracketCount: Int
    public let peakLinearRadiance: Float
    public let ghostSuppressedPixelRatio: Double
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        linearRGBFloats: [Float],
        previewRGBABytes: [UInt8],
        width: Int,
        height: Int,
        bracketCount: Int,
        peakLinearRadiance: Float,
        ghostSuppressedPixelRatio: Double,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.linearRGBFloats = linearRGBFloats
        self.previewRGBABytes = previewRGBABytes
        self.width = width
        self.height = height
        self.bracketCount = bracketCount
        self.peakLinearRadiance = peakLinearRadiance
        self.ghostSuppressedPixelRatio = ghostSuppressedPixelRatio
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

/// Errors thrown by the Advanced HDR fusion engine.
public enum AdvancedHDRError: Error, Sendable, Equatable, LocalizedError {
    case emptyBrackets
    case mismatchedDimensions
    case invalidBufferLength(expected: Int, actual: Int)
    case thermalThrottled
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .emptyBrackets:
            return "Advanced HDR fusion requires at least one exposure bracket."
        case .mismatchedDimensions:
            return "All HDR brackets must share identical width and height."
        case .invalidBufferLength(let expected, let actual):
            return "HDR bracket buffer mismatch (expected \(expected) bytes, got \(actual))."
        case .thermalThrottled:
            return "Advanced HDR fusion aborted under critical thermal pressure."
        case .cancelled:
            return "Advanced HDR fusion was cancelled."
        }
    }
}
