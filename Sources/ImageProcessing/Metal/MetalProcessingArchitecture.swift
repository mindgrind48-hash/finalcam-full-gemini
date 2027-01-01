import Foundation
@preconcurrency import Metal

/// Runtime hardware GPU family classification detected from `MTLDevice`.
public enum MetalGPUFamilyTier: String, Sendable, Equatable, Codable {
    case apple9OrNewer
    case apple8
    case apple7
    case appleLegacy
    case simulatorOrGeneric
    case unavailable
}

/// Verified runtime Metal capabilities queried from the active device.
public struct MetalCapabilities: Sendable, Equatable, Codable {
    public let isHardwareGPUAvailable: Bool
    public let deviceName: String
    public let gpuFamilyTier: MetalGPUFamilyTier
    public let supportsNonUniformThreadgroups: Bool
    public let hasUnifiedMemory: Bool
    public let supportsReadWriteTextureTier2: Bool
    public let maxThreadsPerThreadgroupWidth: Int
    public let recommendedMaxWorkingSetSizeBytes: UInt64

    public init(
        isHardwareGPUAvailable: Bool,
        deviceName: String,
        gpuFamilyTier: MetalGPUFamilyTier,
        supportsNonUniformThreadgroups: Bool,
        hasUnifiedMemory: Bool,
        supportsReadWriteTextureTier2: Bool,
        maxThreadsPerThreadgroupWidth: Int,
        recommendedMaxWorkingSetSizeBytes: UInt64
    ) {
        self.isHardwareGPUAvailable = isHardwareGPUAvailable
        self.deviceName = deviceName
        self.gpuFamilyTier = gpuFamilyTier
        self.supportsNonUniformThreadgroups = supportsNonUniformThreadgroups
        self.hasUnifiedMemory = hasUnifiedMemory
        self.supportsReadWriteTextureTier2 = supportsReadWriteTextureTier2
        self.maxThreadsPerThreadgroupWidth = maxThreadsPerThreadgroupWidth
        self.recommendedMaxWorkingSetSizeBytes = recommendedMaxWorkingSetSizeBytes
    }

    public static let unavailable = MetalCapabilities(
        isHardwareGPUAvailable: false,
        deviceName: "Unavailable",
        gpuFamilyTier: .unavailable,
        supportsNonUniformThreadgroups: false,
        hasUnifiedMemory: false,
        supportsReadWriteTextureTier2: false,
        maxThreadsPerThreadgroupWidth: 0,
        recommendedMaxWorkingSetSizeBytes: 0
    )

    /// Queries the live `MTLDevice` for actual runtime capabilities without hardcoding device models.
    public static func detect(from device: MTLDevice?) -> MetalCapabilities {
        guard let device else {
            return .unavailable
        }

        let familyTier: MetalGPUFamilyTier
        if device.supportsFamily(.apple9) {
            familyTier = .apple9OrNewer
        } else if device.supportsFamily(.apple8) {
            familyTier = .apple8
        } else if device.supportsFamily(.apple7) {
            familyTier = .apple7
        } else if device.supportsFamily(.apple4) {
            familyTier = .appleLegacy
        } else {
            familyTier = .simulatorOrGeneric
        }

        let supportsNonUniform = device.supportsFamily(.apple4) || device.supportsFamily(.mac2)
        let supportsRWTier2 = device.readWriteTextureSupport == .tier2

        return MetalCapabilities(
            isHardwareGPUAvailable: true,
            deviceName: device.name,
            gpuFamilyTier: familyTier,
            supportsNonUniformThreadgroups: supportsNonUniform,
            hasUnifiedMemory: device.hasUnifiedMemory,
            supportsReadWriteTextureTier2: supportsRWTier2,
            maxThreadsPerThreadgroupWidth: device.maxThreadsPerThreadgroup.width,
            recommendedMaxWorkingSetSizeBytes: device.recommendedMaxWorkingSetSize
        )
    }
}

/// Honest execution path reported for every compute operation.
public enum MetalExecutionPath: Sendable, Equatable, Codable {
    case metalGPU
    case coreImageCPUFallback(reason: String)
}

/// Recoverable errors produced by the Metal compute foundation.
public enum MetalProcessingError: Error, Sendable, Equatable, LocalizedError {
    case deviceUnavailable
    case commandQueueUnavailable
    case libraryLoadFailed(String)
    case functionNotFound(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed(width: Int, height: Int)
    case bufferAllocationFailed(length: Int)
    case commandBufferFailed(String)
    case thermalThrottled
    case cancelled
    case invalidDimensions(width: Int, height: Int)
    case invalidInputBufferLength(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "Metal GPU device is unavailable on this runtime."
        case .commandQueueUnavailable:
            return "Failed to create Metal command queue."
        case .libraryLoadFailed(let detail):
            return "Failed to load Metal shader library: \(detail)"
        case .functionNotFound(let name):
            return "Metal kernel function '\(name)' was not found in the registered library."
        case .pipelineCreationFailed(let detail):
            return "Failed to compile Metal compute pipeline: \(detail)"
        case .textureAllocationFailed(let width, let height):
            return "Failed to allocate Metal texture (\(width)x\(height))."
        case .bufferAllocationFailed(let length):
            return "Failed to allocate Metal buffer (\(length) bytes)."
        case .commandBufferFailed(let detail):
            return "Metal command buffer execution failed: \(detail)"
        case .thermalThrottled:
            return "GPU compute pass deferred because device thermal state is critical."
        case .cancelled:
            return "Metal compute operation was cancelled."
        case .invalidDimensions(let width, let height):
            return "Invalid image dimensions (\(width)x\(height))."
        case .invalidInputBufferLength(let expected, let actual):
            return "Invalid input byte count (expected \(expected), received \(actual))."
        }
    }
}

/// Parameters for the foundation linear gain + clamp pass.
public struct LinearGainParameters: Sendable, Equatable, Codable {
    public let gainR: Float
    public let gainG: Float
    public let gainB: Float
    public let offset: Float

    public init(gainR: Float = 1.0, gainG: Float = 1.0, gainB: Float = 1.0, offset: Float = 0.0) {
        self.gainR = gainR.isFinite ? gainR : 1.0
        self.gainG = gainG.isFinite ? gainG : 1.0
        self.gainB = gainB.isFinite ? gainB : 1.0
        self.offset = offset.isFinite ? offset : 0.0
    }
}

/// Result of a foundation linear-gain pass with honest path and measured latency.
public struct LinearGainPassResult: Sendable, Equatable {
    public let rgbaBytes: [UInt8]
    public let width: Int
    public let height: Int
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.rgbaBytes = rgbaBytes
        self.width = width
        self.height = height
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

/// Result of a 64-bin luminance histogram pass.
public struct LuminanceHistogramResult: Sendable, Equatable {
    public let bins: [UInt32]
    public let pixelCount: Int
    public let executionPath: MetalExecutionPath
    public let measuredMilliseconds: Double

    public init(
        bins: [UInt32],
        pixelCount: Int,
        executionPath: MetalExecutionPath,
        measuredMilliseconds: Double
    ) {
        self.bins = bins
        self.pixelCount = pixelCount
        self.executionPath = executionPath
        self.measuredMilliseconds = measuredMilliseconds
    }
}

/// Telemetry snapshot of the reusable GPU buffer and texture pool.
public struct MetalResourcePoolStats: Sendable, Equatable, Codable {
    public let pooledTextureCount: Int
    public let pooledBufferCount: Int
    public let pooledEstimatedBytes: Int
    public let maxPooledBytes: Int
    public let textureCacheHits: Int
    public let textureCacheMisses: Int
    public let bufferCacheHits: Int
    public let bufferCacheMisses: Int

    public init(
        pooledTextureCount: Int,
        pooledBufferCount: Int,
        pooledEstimatedBytes: Int,
        maxPooledBytes: Int,
        textureCacheHits: Int,
        textureCacheMisses: Int,
        bufferCacheHits: Int,
        bufferCacheMisses: Int
    ) {
        self.pooledTextureCount = pooledTextureCount
        self.pooledBufferCount = pooledBufferCount
        self.pooledEstimatedBytes = pooledEstimatedBytes
        self.maxPooledBytes = maxPooledBytes
        self.textureCacheHits = textureCacheHits
        self.textureCacheMisses = textureCacheMisses
        self.bufferCacheHits = bufferCacheHits
        self.bufferCacheMisses = bufferCacheMisses
    }
}
