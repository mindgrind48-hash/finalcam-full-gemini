import Foundation

/// Exposure and monotonic timestamp metadata captured alongside each burst frame.
public struct BurstFrameCaptureMetadata: Sendable, Equatable, Codable {
    public let frameIndex: Int
    public let timestampSeconds: Double
    public let exposureDurationSeconds: Double
    public let iso: Double
    public let exposureBiasEV: Float
    public let sharpnessScore: Double
    public let width: Int
    public let height: Int

    public init(
        frameIndex: Int,
        timestampSeconds: Double,
        exposureDurationSeconds: Double,
        iso: Double,
        exposureBiasEV: Float = 0.0,
        sharpnessScore: Double = 1.0,
        width: Int,
        height: Int
    ) {
        self.frameIndex = frameIndex
        self.timestampSeconds = timestampSeconds
        self.exposureDurationSeconds = max(0.0, exposureDurationSeconds)
        self.iso = max(1.0, iso)
        self.exposureBiasEV = exposureBiasEV.isFinite ? exposureBiasEV : 0.0
        self.sharpnessScore = sharpnessScore.isFinite ? max(0.0, sharpnessScore) : 0.0
        self.width = width
        self.height = height
    }
}

/// Single RGBA8 burst frame paired with its capture metadata.
public struct MFSRBurstFrame: Sendable, Equatable {
    public let rgbaBytes: [UInt8]
    public let metadata: BurstFrameCaptureMetadata

    public init(rgbaBytes: [UInt8], metadata: BurstFrameCaptureMetadata) {
        self.rgbaBytes = rgbaBytes
        self.metadata = metadata
    }
}

/// Configuration for Wronski-style tiled Multi-Frame Super-Resolution.
public struct MFSRConfiguration: Sendable, Equatable, Codable {
    /// Target super-resolution scale factor (default 1.5x; clamped to 1.0...2.0).
    public let scaleFactor: Double
    /// Tile edge length in output pixels to bound GPU/CPU peak memory usage.
    public let tileSize: Int
    /// Maximum allowed global shift in source pixels before rejecting a frame for excessive motion.
    public let maxAllowedMotionPixels: Double
    /// Maximum allowed mean photometric residual (0...1) before rejecting a frame as a ghost/outlier.
    public let maxAllowedPhotometricResidual: Double
    /// Gaussian radial-basis kernel width in source pixel units.
    public let kernelSigma: Float
    /// Per-pixel robustness threshold suppressing local moving objects relative to reference.
    public let robustnessThreshold: Float
    /// Maximum burst frames accepted in a single merge pass.
    public let maxFrameCount: Int

    public init(
        scaleFactor: Double = 1.5,
        tileSize: Int = 256,
        maxAllowedMotionPixels: Double = 12.0,
        maxAllowedPhotometricResidual: Double = 0.22,
        kernelSigma: Float = 0.65,
        robustnessThreshold: Float = 0.14,
        maxFrameCount: Int = 9
    ) {
        self.scaleFactor = min(max(scaleFactor.isFinite ? scaleFactor : 1.5, 1.0), 2.0)
        self.tileSize = max(8, min(tileSize, 1024))
        self.maxAllowedMotionPixels = max(0.5, maxAllowedMotionPixels)
        self.maxAllowedPhotometricResidual = min(max(maxAllowedPhotometricResidual, 0.02), 1.0)
        self.kernelSigma = min(max(kernelSigma, 0.25), 2.0)
        self.robustnessThreshold = min(max(robustnessThreshold, 0.02), 1.0)
        self.maxFrameCount = max(1, min(maxFrameCount, 15))
    }

    /// Computes source-resolution-dependent output dimensions (never hardcoded).
    public func outputDimensions(forSourceWidth srcW: Int, height srcH: Int) -> (width: Int, height: Int) {
        let outW = max(1, Int((Double(srcW) * scaleFactor).rounded()))
        let outH = max(1, Int((Double(srcH) * scaleFactor).rounded()))
        return (outW, outH)
    }
}

/// Sub-pixel alignment and motion-rejection telemetry for a single burst frame.
public struct MFSRAlignmentVector: Sendable, Equatable, Codable {
    public let frameIndex: Int
    public let shiftX: Double
    public let shiftY: Double
    public let photometricResidual: Double
    public let isRejectedForMotion: Bool

    public init(
        frameIndex: Int,
        shiftX: Double,
        shiftY: Double,
        photometricResidual: Double,
        isRejectedForMotion: Bool
    ) {
        self.frameIndex = frameIndex
        self.shiftX = shiftX
        self.shiftY = shiftY
        self.photometricResidual = photometricResidual
        self.isRejectedForMotion = isRejectedForMotion
    }
}

/// Output of the Wronski-style MFSR pipeline with honest execution path and telemetry.
public struct MFSRResult: Sendable, Equatable {
    public let rgbaBytes: [UInt8]
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let outputWidth: Int
    public let outputHeight: Int
    public let scaleFactor: Double
    public let referenceFrameIndex: Int
    public let acceptedFrameCount: Int
    public let rejectedFrameCount: Int
    public let tilesProcessed: Int
    public let alignments: [MFSRAlignmentVector]
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        rgbaBytes: [UInt8],
        sourceWidth: Int,
        sourceHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        scaleFactor: Double,
        referenceFrameIndex: Int,
        acceptedFrameCount: Int,
        rejectedFrameCount: Int,
        tilesProcessed: Int,
        alignments: [MFSRAlignmentVector],
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.rgbaBytes = rgbaBytes
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.scaleFactor = scaleFactor
        self.referenceFrameIndex = referenceFrameIndex
        self.acceptedFrameCount = acceptedFrameCount
        self.rejectedFrameCount = rejectedFrameCount
        self.tilesProcessed = tilesProcessed
        self.alignments = alignments
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

/// Errors thrown by the Multi-Frame Super-Resolution pipeline.
public enum MFSRError: Error, Sendable, Equatable, LocalizedError {
    case emptyBurst
    case mismatchedFrameDimensions
    case invalidFrameBuffer(frameIndex: Int, expected: Int, actual: Int)
    case thermalThrottled
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .emptyBurst:
            return "MFSR requires at least one valid burst frame."
        case .mismatchedFrameDimensions:
            return "All frames in an MFSR burst must share the same source dimensions."
        case .invalidFrameBuffer(let idx, let expected, let actual):
            return "Burst frame \(idx) buffer mismatch (expected \(expected) bytes, got \(actual))."
        case .thermalThrottled:
            return "MFSR aborted because device thermal state is critical."
        case .cancelled:
            return "MFSR operation was cancelled."
        }
    }
}
