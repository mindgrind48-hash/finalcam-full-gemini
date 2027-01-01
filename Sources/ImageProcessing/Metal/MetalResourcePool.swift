import Foundation
@preconcurrency import Metal

/// Descriptor key uniquely identifying compatible pooled Metal textures.
struct MetalTexturePoolKey: Hashable {
    let width: Int
    let height: Int
    let pixelFormatRawValue: UInt
    let usageRawValue: UInt
    let storageModeRawValue: UInt
}

/// Bounded reusable pool for `MTLTexture` and `MTLBuffer` allocations to reduce GPU allocation churn
/// while respecting iOS Jetsam memory ceilings. Owned internally by `MetalComputeEngine`.
final class MetalResourcePool {
    private let device: MTLDevice
    private let maxPooledBytes: Int
    private let maxEntriesPerKey: Int

    private var textureBuckets: [MetalTexturePoolKey: [MTLTexture]] = [:]
    private var bufferBuckets: [Int: [MTLBuffer]] = [:]
    private var currentPooledBytes: Int = 0

    private var textureHits: Int = 0
    private var textureMisses: Int = 0
    private var bufferHits: Int = 0
    private var bufferMisses: Int = 0

    /// Default 64 MB ceiling for idle pooled GPU scratch resources.
    init(device: MTLDevice, maxPooledBytes: Int = 64 * 1024 * 1024, maxEntriesPerKey: Int = 4) {
        self.device = device
        self.maxPooledBytes = max(1024 * 1024, maxPooledBytes)
        self.maxEntriesPerKey = max(1, maxEntriesPerKey)
    }

    /// Acquires a matching reusable 2D `MTLTexture` from the pool or allocates a new one.
    func acquireTexture(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .rgba8Unorm,
        usage: MTLTextureUsage = [.shaderRead, .shaderWrite],
        storageMode: MTLStorageMode = .shared
    ) throws -> MTLTexture {
        guard width > 0, height > 0 else {
            throw MetalProcessingError.invalidDimensions(width: width, height: height)
        }

        let key = MetalTexturePoolKey(
            width: width,
            height: height,
            pixelFormatRawValue: pixelFormat.rawValue,
            usageRawValue: usage.rawValue,
            storageModeRawValue: storageMode.rawValue
        )

        if var bucket = textureBuckets[key], let reused = bucket.popLast() {
            if bucket.isEmpty {
                textureBuckets.removeValue(forKey: key)
            } else {
                textureBuckets[key] = bucket
            }
            currentPooledBytes = max(0, currentPooledBytes - Self.estimatedTextureBytes(width: width, height: height, pixelFormat: pixelFormat))
            textureHits += 1
            return reused
        }

        textureMisses += 1
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = usage
        descriptor.storageMode = storageMode

        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw MetalProcessingError.textureAllocationFailed(width: width, height: height)
        }
        return texture
    }

    /// Returns a 2D `MTLTexture` to the pool if within budget; otherwise lets ARC release it immediately.
    func recycleTexture(_ texture: MTLTexture) {
        let estimatedBytes = Self.estimatedTextureBytes(
            width: texture.width,
            height: texture.height,
            pixelFormat: texture.pixelFormat
        )
        guard estimatedBytes > 0, currentPooledBytes + estimatedBytes <= maxPooledBytes else {
            return
        }

        let key = MetalTexturePoolKey(
            width: texture.width,
            height: texture.height,
            pixelFormatRawValue: texture.pixelFormat.rawValue,
            usageRawValue: texture.usage.rawValue,
            storageModeRawValue: texture.storageMode.rawValue
        )

        var bucket = textureBuckets[key] ?? []
        guard bucket.count < maxEntriesPerKey else {
            return
        }
        bucket.append(texture)
        textureBuckets[key] = bucket
        currentPooledBytes += estimatedBytes
    }

    /// Acquires a reusable shared `MTLBuffer` rounded up to a 256-byte alignment bucket.
    func acquireBuffer(length: Int, options: MTLResourceOptions = .storageModeShared) throws -> MTLBuffer {
        guard length > 0 else {
            throw MetalProcessingError.bufferAllocationFailed(length: length)
        }

        let alignedLength = Self.align256(length)
        if var bucket = bufferBuckets[alignedLength], let reused = bucket.popLast() {
            if bucket.isEmpty {
                bufferBuckets.removeValue(forKey: alignedLength)
            } else {
                bufferBuckets[alignedLength] = bucket
            }
            currentPooledBytes = max(0, currentPooledBytes - alignedLength)
            bufferHits += 1
            return reused
        }

        bufferMisses += 1
        guard let buffer = device.makeBuffer(length: alignedLength, options: options) else {
            throw MetalProcessingError.bufferAllocationFailed(length: alignedLength)
        }
        return buffer
    }

    /// Returns a `MTLBuffer` to the pool if within budget.
    func recycleBuffer(_ buffer: MTLBuffer) {
        let len = buffer.length
        guard len > 0, currentPooledBytes + len <= maxPooledBytes else {
            return
        }
        var bucket = bufferBuckets[len] ?? []
        guard bucket.count < maxEntriesPerKey else {
            return
        }
        bucket.append(buffer)
        bufferBuckets[len] = bucket
        currentPooledBytes += len
    }

    /// Releases all pooled textures and buffers immediately (e.g., on memory warning or thermal spike).
    func purgeAll() {
        textureBuckets.removeAll()
        bufferBuckets.removeAll()
        currentPooledBytes = 0
    }

    /// Returns live pool utilization and hit/miss telemetry.
    func stats() -> MetalResourcePoolStats {
        let texCount = textureBuckets.values.reduce(0) { $0 + $1.count }
        let bufCount = bufferBuckets.values.reduce(0) { $0 + $1.count }
        return MetalResourcePoolStats(
            pooledTextureCount: texCount,
            pooledBufferCount: bufCount,
            pooledEstimatedBytes: currentPooledBytes,
            maxPooledBytes: maxPooledBytes,
            textureCacheHits: textureHits,
            textureCacheMisses: textureMisses,
            bufferCacheHits: bufferHits,
            bufferCacheMisses: bufferMisses
        )
    }

    private static func align256(_ length: Int) -> Int {
        ((length + 255) / 256) * 256
    }

    private static func estimatedTextureBytes(width: Int, height: Int, pixelFormat: MTLPixelFormat) -> Int {
        let bpp: Int
        switch pixelFormat {
        case .r8Unorm:
            bpp = 1
        case .r16Uint, .r16Float, .rg8Unorm:
            bpp = 2
        case .rgba8Unorm, .bgra8Unorm, .r32Float, .rg16Float:
            bpp = 4
        case .rgba16Float, .rgba16Unorm:
            bpp = 8
        case .rgba32Float:
            bpp = 16
        default:
            bpp = 4
        }
        return width * height * bpp
    }
}
