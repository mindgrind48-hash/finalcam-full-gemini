import Foundation

/// Color filter array (CFA) layout for a 2x2 Bayer mosaic sensor.
public enum BayerCFAPattern: UInt32, CaseIterable, Sendable, Equatable, Codable {
    case rggb = 0
    case bggr = 1
    case grbg = 2
    case gbrg = 3

    public var displayName: String {
        switch self {
        case .rggb: return "RGGB"
        case .bggr: return "BGGR"
        case .grbg: return "GRBG"
        case .gbrg: return "GBRG"
        }
    }

    /// Returns the color channel (`0 = R, 1 = G, 2 = B`) at pixel coordinate `(x, y)`.
    public func channel(atX x: Int, y: Int) -> Int {
        let px = x & 1
        let py = y & 1
        switch self {
        case .rggb:
            if py == 0 { return px == 0 ? 0 : 1 }
            return px == 0 ? 1 : 2
        case .bggr:
            if py == 0 { return px == 0 ? 2 : 1 }
            return px == 0 ? 1 : 0
        case .grbg:
            if py == 0 { return px == 0 ? 1 : 0 }
            return px == 0 ? 2 : 1
        case .gbrg:
            if py == 0 { return px == 0 ? 1 : 2 }
            return px == 0 ? 0 : 1
        }
    }

    /// Parses standard DNG `CFAPattern` 4-byte descriptors (`0=R, 1=G, 2=B`).
    public static func fromDNGPatternBytes(_ bytes: [UInt8]) -> BayerCFAPattern? {
        guard bytes.count == 4 else { return nil }
        switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
        case (0, 1, 1, 2): return .rggb
        case (2, 1, 1, 0): return .bggr
        case (1, 0, 2, 1): return .grbg
        case (1, 2, 0, 1): return .gbrg
        default: return nil
        }
    }
}

/// Supported Bayer RAW bit depths for unpacking and normalization.
public enum BayerBitDepth: Int, CaseIterable, Sendable, Equatable, Codable {
    case bit10 = 10
    case bit12 = 12
    case bit14 = 14
    case bit16 = 16

    public var maxIntegerValue: Float {
        Float((1 << rawValue) - 1)
    }
}

/// Validated metadata parsed from a Bayer DNG header/IFD.
public struct BayerRAWMetadata: Sendable, Equatable, Codable {
    public let width: Int
    public let height: Int
    public let cfaPattern: BayerCFAPattern
    public let bitDepth: BayerBitDepth
    public let blackLevel: Float
    public let whiteLevel: Float
    public let gainR: Float
    public let gainG: Float
    public let gainB: Float
    public let orientation: Int
    public let isQuadBayer: Bool
    public let cameraMake: String?
    public let cameraModel: String?
    public let iso: Double?
    public let exposureDurationSeconds: Double?

    public init(
        width: Int,
        height: Int,
        cfaPattern: BayerCFAPattern,
        bitDepth: BayerBitDepth,
        blackLevel: Float = 0.0,
        whiteLevel: Float? = nil,
        gainR: Float = 1.0,
        gainG: Float = 1.0,
        gainB: Float = 1.0,
        orientation: Int = 1,
        isQuadBayer: Bool = false,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        iso: Double? = nil,
        exposureDurationSeconds: Double? = nil
    ) {
        self.width = width
        self.height = height
        self.cfaPattern = cfaPattern
        self.bitDepth = bitDepth
        self.blackLevel = blackLevel.isFinite ? max(0.0, blackLevel) : 0.0
        let resolvedWhite = whiteLevel ?? bitDepth.maxIntegerValue
        self.whiteLevel = max(self.blackLevel + 1.0, resolvedWhite.isFinite ? resolvedWhite : bitDepth.maxIntegerValue)
        self.gainR = gainR.isFinite && gainR > 0 ? gainR : 1.0
        self.gainG = gainG.isFinite && gainG > 0 ? gainG : 1.0
        self.gainB = gainB.isFinite && gainB > 0 ? gainB : 1.0
        self.orientation = orientation
        self.isQuadBayer = isQuadBayer
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.iso = iso
        self.exposureDurationSeconds = exposureDurationSeconds
    }
}

/// Unpacked linear single-channel Bayer photosite frame ready for quad-merge or demosaicing.
public struct BayerRAWFrame: Sendable, Equatable {
    public let samples: [UInt16]
    public let metadata: BayerRAWMetadata

    public init(samples: [UInt16], metadata: BayerRAWMetadata) {
        self.samples = samples
        self.metadata = metadata
    }
}

/// Output of Bayer demosaicing with honest execution path and latency telemetry.
public struct BayerDemosaicResult: Sendable, Equatable {
    public let rgbaBytes: [UInt8]
    public let width: Int
    public let height: Int
    public let cfaPattern: BayerCFAPattern
    public let quadBayerMerged: Bool
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        cfaPattern: BayerCFAPattern,
        quadBayerMerged: Bool,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.rgbaBytes = rgbaBytes
        self.width = width
        self.height = height
        self.cfaPattern = cfaPattern
        self.quadBayerMerged = quadBayerMerged
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

/// Explicit errors thrown by the Bayer DNG reader and unpacker.
public enum BayerRAWError: Error, Sendable, Equatable, LocalizedError {
    case unreadableImageSource
    case notBayerDNG(reason: String)
    case unsupportedBitDepth(Int)
    case unsupportedCFAPattern([UInt8])
    case invalidDimensions(width: Int, height: Int)
    case bufferSizeMismatch(expected: Int, actual: Int)
    case quadMergeRequiresEvenDimensions(width: Int, height: Int)
    case truncatedData

    public var errorDescription: String? {
        switch self {
        case .unreadableImageSource:
            return "Unable to open the provided DNG data as a valid image source."
        case .notBayerDNG(let reason):
            return "Input is not a supported Bayer DNG: \(reason)"
        case .unsupportedBitDepth(let bits):
            return "Unsupported Bayer bit depth: \(bits)-bit."
        case .unsupportedCFAPattern(let bytes):
            return "Unsupported CFA pattern bytes: \(bytes)."
        case .invalidDimensions(let width, let height):
            return "Invalid Bayer RAW dimensions: \(width)x\(height)."
        case .bufferSizeMismatch(let expected, let actual):
            return "Bayer sample buffer length mismatch (expected \(expected), got \(actual))."
        case .quadMergeRequiresEvenDimensions(let width, let height):
            return "Quad-Bayer merging requires even width and height (got \(width)x\(height))."
        case .truncatedData:
            return "Packed Bayer RAW byte stream is truncated."
        }
    }
}
