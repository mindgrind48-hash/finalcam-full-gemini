import CoreGraphics
@preconcurrency import CoreImage
import Foundation
@preconcurrency import Metal
import SharedCore

/// Struct matching `FinalCamLinearGainParams` in `FoundationKernels.metal`.
private struct LinearGainUniforms {
    var gainR: Float
    var gainG: Float
    var gainB: Float
    var offset: Float
}

/// Safe, thermal-aware Metal compute engine with automatic CPU/Core Image fallback
/// and honest execution-path telemetry.
public actor MetalComputeEngine {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let shaderRegistry: MetalShaderRegistry?
    private let resourcePool: MetalResourcePool?
    private let forceCPUFallback: Bool

    public let capabilities: MetalCapabilities

    public init(
        maxPooledBytes: Int = 64 * 1024 * 1024,
        forceCPUFallback: Bool = false
    ) {
        self.forceCPUFallback = forceCPUFallback

        if forceCPUFallback {
            self.device = nil
            self.commandQueue = nil
            self.shaderRegistry = nil
            self.resourcePool = nil
            self.capabilities = .unavailable
            return
        }

        let detectedDevice = MTLCreateSystemDefaultDevice()
        self.device = detectedDevice
        self.capabilities = MetalCapabilities.detect(from: detectedDevice)

        if let dev = detectedDevice {
            self.commandQueue = dev.makeCommandQueue()
            self.shaderRegistry = MetalShaderRegistry(device: dev)
            self.resourcePool = MetalResourcePool(device: dev, maxPooledBytes: maxPooledBytes)
        } else {
            self.commandQueue = nil
            self.shaderRegistry = nil
            self.resourcePool = nil
        }
    }

    /// Returns whether the compiled framework Metal library is loaded and ready.
    public var isDefaultLibraryLoaded: Bool {
        shaderRegistry?.hasLoadedDefaultLibrary ?? false
    }

    /// Returns live pool statistics, or a zeroed snapshot if running in CPU fallback mode.
    public func resourcePoolStats() -> MetalResourcePoolStats {
        resourcePool?.stats() ?? MetalResourcePoolStats(
            pooledTextureCount: 0,
            pooledBufferCount: 0,
            pooledEstimatedBytes: 0,
            maxPooledBytes: 0,
            textureCacheHits: 0,
            textureCacheMisses: 0,
            bufferCacheHits: 0,
            bufferCacheMisses: 0
        )
    }

    /// Releases all pooled textures/buffers and clears compiled pipeline caches.
    public func purgeResources() {
        resourcePool?.purgeAll()
        shaderRegistry?.clearCache()
    }

    /// Validates that a named compute kernel can be compiled into a pipeline state on the active GPU.
    public func verifyPipelineAvailable(functionName: String) throws -> Bool {
        guard let registry = shaderRegistry else {
            throw MetalProcessingError.deviceUnavailable
        }
        _ = try registry.pipelineState(for: functionName)
        return true
    }

    /// Applies linear gain and offset to an RGBA8 pixel buffer using Metal GPU when available,
    /// falling back transparently and honestly to deterministic CPU execution when unavailable.
    public func applyLinearGain(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        parameters: LinearGainParameters,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> LinearGainPassResult {
        try validateInputs(rgbaBytes: rgbaBytes, width: width, height: height, thermalState: thermalState)
        let start = ContinuousClock.now

        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let pipeline = try registry.pipelineState(for: MetalKernelName.linearGainAndClamp.rawValue)
                let output = try executeLinearGainOnGPU(
                    rgbaBytes: rgbaBytes,
                    width: width,
                    height: height,
                    parameters: parameters,
                    pipeline: pipeline,
                    queue: queue,
                    pool: pool
                )
                return LinearGainPassResult(
                    rgbaBytes: output,
                    width: width,
                    height: height,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                // Honest fallback to CPU if GPU library/pipeline fails on this runtime.
                let cpuOutput = executeLinearGainOnCPU(
                    rgbaBytes: rgbaBytes,
                    parameters: parameters
                )
                return LinearGainPassResult(
                    rgbaBytes: cpuOutput,
                    width: width,
                    height: height,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let cpuOutput = executeLinearGainOnCPU(
            rgbaBytes: rgbaBytes,
            parameters: parameters
        )
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return LinearGainPassResult(
            rgbaBytes: cpuOutput,
            width: width,
            height: height,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    /// Computes a 64-bin Rec. 709 luminance histogram from an RGBA8 pixel buffer on GPU,
    /// with deterministic CPU fallback when Metal is unavailable.
    public func computeLuminanceHistogram64(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) throws -> LuminanceHistogramResult {
        try validateInputs(rgbaBytes: rgbaBytes, width: width, height: height, thermalState: thermalState)
        let start = ContinuousClock.now
        let pixelCount = width * height

        if !forceCPUFallback,
           let queue = commandQueue,
           let registry = shaderRegistry,
           let pool = resourcePool {
            do {
                let pipeline = try registry.pipelineState(for: MetalKernelName.luminanceHistogram64.rawValue)
                let bins = try executeHistogramOnGPU(
                    rgbaBytes: rgbaBytes,
                    width: width,
                    height: height,
                    pipeline: pipeline,
                    queue: queue,
                    pool: pool
                )
                return LuminanceHistogramResult(
                    bins: bins,
                    pixelCount: pixelCount,
                    executionPath: .metalGPU,
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            } catch {
                let bins = executeHistogramOnCPU(rgbaBytes: rgbaBytes)
                return LuminanceHistogramResult(
                    bins: bins,
                    pixelCount: pixelCount,
                    executionPath: .coreImageCPUFallback(reason: error.localizedDescription),
                    measuredMilliseconds: Self.millisecondsSince(start)
                )
            }
        }

        let bins = executeHistogramOnCPU(rgbaBytes: rgbaBytes)
        let reason = forceCPUFallback ? "CPU fallback explicitly requested" : "Metal GPU unavailable"
        return LuminanceHistogramResult(
            bins: bins,
            pixelCount: pixelCount,
            executionPath: .coreImageCPUFallback(reason: reason),
            measuredMilliseconds: Self.millisecondsSince(start)
        )
    }

    // MARK: - Private Validation & Dispatch Helpers

    private static func millisecondsSince(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private func validateInputs(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        thermalState: ProcessInfo.ThermalState
    ) throws {
        if Task.isCancelled {
            throw MetalProcessingError.cancelled
        }
        if thermalState == .critical {
            throw MetalProcessingError.thermalThrottled
        }
        guard width > 0, height > 0 else {
            throw MetalProcessingError.invalidDimensions(width: width, height: height)
        }
        let expected = width * height * 4
        guard rgbaBytes.count == expected else {
            throw MetalProcessingError.invalidInputBufferLength(expected: expected, actual: rgbaBytes.count)
        }
    }

    private func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let w = max(1, min(pipeline.threadExecutionWidth, width))
        let maxTotal = max(1, pipeline.maxTotalThreadsPerThreadgroup)
        let h = max(1, min(maxTotal / w, height))
        let threadsPerThreadgroup = MTLSize(width: w, height: h, depth: 1)

        if capabilities.supportsNonUniformThreadgroups {
            let threadsPerGrid = MTLSize(width: width, height: height, depth: 1)
            encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup)
        } else {
            let groups = MTLSize(
                width: (width + w - 1) / w,
                height: (height + h - 1) / h,
                depth: 1
            )
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threadsPerThreadgroup)
        }
    }

    // MARK: - GPU Execution

    private func executeLinearGainOnGPU(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        parameters: LinearGainParameters,
        pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [UInt8] {
        let inTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderRead])
        let outTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderWrite])
        defer {
            pool.recycleTexture(inTex)
            pool.recycleTexture(outTex)
        }

        let bytesPerRow = width * 4
        let region = MTLRegionMake2D(0, 0, width, height)
        rgbaBytes.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                inTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            }
        }

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create command buffer or compute encoder.")
        }

        var uniforms = LinearGainUniforms(
            gainR: parameters.gainR,
            gainG: parameters.gainG,
            gainB: parameters.gainB,
            offset: parameters.offset
        )

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<LinearGainUniforms>.stride, index: 0)
        dispatch2D(encoder: encoder, pipeline: pipeline, width: width, height: height)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error {
            throw MetalProcessingError.commandBufferFailed(error.localizedDescription)
        }

        var result = [UInt8](repeating: 0, count: width * height * 4)
        result.withUnsafeMutableBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                outTex.getBytes(base, bytesPerRow: bytesPerRow, from: region, mipmapLevel: 0)
            }
        }
        return result
    }

    private func executeHistogramOnGPU(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int,
        pipeline: MTLComputePipelineState,
        queue: MTLCommandQueue,
        pool: MetalResourcePool
    ) throws -> [UInt32] {
        let inTex = try pool.acquireTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderRead])
        let binByteCount = 64 * MemoryLayout<UInt32>.stride
        let binBuffer = try pool.acquireBuffer(length: binByteCount)
        defer {
            pool.recycleTexture(inTex)
            pool.recycleBuffer(binBuffer)
        }

        // Zero out the 64 atomic uint32 bins before dispatch without C-header memset dependency
        binBuffer.contents().initializeMemory(as: UInt32.self, repeating: 0, count: 64)

        let bytesPerRow = width * 4
        let region = MTLRegionMake2D(0, 0, width, height)
        rgbaBytes.withUnsafeBytes { rawPtr in
            if let base = rawPtr.baseAddress {
                inTex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            }
        }

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MetalProcessingError.commandBufferFailed("Unable to create histogram command buffer.")
        }

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setBuffer(binBuffer, offset: 0, index: 0)
        dispatch2D(encoder: encoder, pipeline: pipeline, width: width, height: height)
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if let error = commandBuffer.error {
            throw MetalProcessingError.commandBufferFailed(error.localizedDescription)
        }

        let ptr = binBuffer.contents().bindMemory(to: UInt32.self, capacity: 64)
        return Array(UnsafeBufferPointer(start: ptr, count: 64))
    }

    // MARK: - Deterministic CPU Fallback

    private func executeLinearGainOnCPU(
        rgbaBytes: [UInt8],
        parameters: LinearGainParameters
    ) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: rgbaBytes.count)
        let count = rgbaBytes.count / 4
        for idx in 0..<count {
            let base = idx * 4
            let r = (Float(rgbaBytes[base]) / 255.0) * parameters.gainR + parameters.offset
            let g = (Float(rgbaBytes[base + 1]) / 255.0) * parameters.gainG + parameters.offset
            let b = (Float(rgbaBytes[base + 2]) / 255.0) * parameters.gainB + parameters.offset

            out[base] = UInt8((min(max(r, 0.0), 1.0) * 255.0).rounded())
            out[base + 1] = UInt8((min(max(g, 0.0), 1.0) * 255.0).rounded())
            out[base + 2] = UInt8((min(max(b, 0.0), 1.0) * 255.0).rounded())
            out[base + 3] = rgbaBytes[base + 3]
        }
        return out
    }

    private func executeHistogramOnCPU(rgbaBytes: [UInt8]) -> [UInt32] {
        var bins = [UInt32](repeating: 0, count: 64)
        let count = rgbaBytes.count / 4
        for idx in 0..<count {
            let base = idx * 4
            let r = Float(rgbaBytes[base]) / 255.0
            let g = Float(rgbaBytes[base + 1]) / 255.0
            let b = Float(rgbaBytes[base + 2]) / 255.0
            let luma = min(max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0.0), 1.0)
            let bin = min(Int(luma * 63.999), 63)
            bins[bin] &+= 1
        }
        return bins
    }
}
