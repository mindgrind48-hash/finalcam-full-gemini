import CoreImage
import ImageIO
import Metal
import MetalPerformanceShaders
import Vision

struct MergeError: Error, LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Aligns (global, then per tile), deghosts and merges processed frames, then tone maps to 10-bit HEIF.
/// Input is processed HEVC frames, or DNGs developed to linear RGB. The merge itself is not Bayer-domain.
final class HDRMerger {
    private let device = MTLCreateSystemDefaultDevice()
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// `frames[i]` was shot at `exposures[i]`. Index 0 is the reference.
    func merge(frames: [Data], exposures: [Float], look: Look, shadowLift: Float,
               mode: Float, curve: ToneMapper, raw: Bool, gainMap: Bool) throws -> Data {
        guard let device, let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
            throw MergeError("Metal is unavailable")
        }
        guard !frames.isEmpty, frames.count == exposures.count else { throw MergeError("No frames") }
        let context = CIContext(mtlCommandQueue: queue)
        let reference = try decode(frames[0], raw: raw)
        let extent = reference.extent
        let width = Int(extent.width), height = Int(extent.height)

        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw MergeError("Missing \(name)") }
            return try device.makeComputePipelineState(function: function)
        }
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            guard let made = device.makeTexture(descriptor: descriptor) else { throw MergeError("Out of memory") }
            return made
        }
        func run(_ state: MTLComputePipelineState, _ buffer: MTLCommandBuffer,
                 _ textures: [MTLTexture], _ values: [SIMD4<Float>] = [], grid: MTLSize? = nil) throws {
            guard let encoder = buffer.makeComputeCommandEncoder() else { throw MergeError("GPU encoder failed") }
            encoder.setComputePipelineState(state)
            for (index, item) in textures.enumerated() { encoder.setTexture(item, index: index) }
            for (index, value) in values.enumerated() {
                var copy = value
                encoder.setBytes(&copy, length: MemoryLayout<SIMD4<Float>>.stride, index: index)
            }
            let w = state.threadExecutionWidth
            let h = state.maxTotalThreadsPerThreadgroup / w
            encoder.dispatchThreads(grid ?? MTLSize(width: width, height: height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
            encoder.endEncoding()
        }
        func finish(_ buffer: MTLCommandBuffer) throws {
            buffer.commit()
            buffer.waitUntilCompleted()
            if let error = buffer.error { throw error }
        }

        let accumulate = try pipeline("fc_accumulate")
        let referenceTexture = try texture(.rgba16Float)
        let frameTexture = try texture(.rgba16Float)
        var sum = try texture(.rgba16Float)
        var spare = try texture(.rgba16Float)

        let alignPipeline = try pipeline("fc_align")
        let grid = MTLSize(width: (width + 31) / 32, height: (height + 31) / 32, depth: 1)
        let offsetsDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: grid.width, height: grid.height, mipmapped: false)
        offsetsDescriptor.usage = [.shaderRead, .shaderWrite]
        offsetsDescriptor.storageMode = .private
        guard let offsets = device.makeTexture(descriptor: offsetsDescriptor) else { throw MergeError("Out of memory") }

        for (index, data) in frames.enumerated() {
            try autoreleasepool {
                guard let buffer = queue.makeCommandBuffer() else { throw MergeError("GPU buffer failed") }
                let target = index == 0 ? referenceTexture : frameTexture
                let image = index == 0 ? reference
                    : align(try decode(data, raw: raw), to: reference, ev: exposures[index] - exposures[0])
                context.render(image, to: target, commandBuffer: buffer, bounds: extent, colorSpace: linear)
                let values = [SIMD4<Float>(exposures[index], exposures[0], index == 0 ? 1 : 0, mode)]
                if index > 0, mode == 0 || mode == 3 {
                    try run(alignPipeline, buffer, [target, referenceTexture, offsets], values, grid: grid)
                }
                try run(accumulate, buffer, [target, referenceTexture, sum, spare, offsets], values)
                try finish(buffer)
                swap(&sum, &spare)
            }
        }

        // `frameTexture` and `spare` are free again and are reused below.
        let logLuma = try texture(.r16Float)
        let blurred = try texture(.r16Float)
        guard let buffer = queue.makeCommandBuffer() else { throw MergeError("GPU buffer failed") }
        try run(try pipeline("fc_resolve"), buffer, [sum, spare, logLuma])
        let blur = MPSImageGaussianBlur(device: device, sigma: Float(max(width, height)) / 120)
        blur.edgeMode = .clamp
        blur.encode(commandBuffer: buffer, sourceTexture: logLuma, destinationTexture: blurred)
        let p = look.parameters
        try run(try pipeline("fc_tonemap"), buffer, [spare, logLuma, blurred, frameTexture],
                [SIMD4(p.compression, p.detail, p.saturation, p.warmth), SIMD4(shadowLift, curve.shaderIndex, 0, 0)])
        try finish(buffer)

        var hdrImage: CIImage?
        if gainMap {
            let hdrTexture = try texture(.rgba16Float)
            guard let second = queue.makeCommandBuffer() else { throw MergeError("GPU buffer failed") }
            try run(try pipeline("fc_tonemap"), second, [spare, logLuma, blurred, hdrTexture],
                    [SIMD4(p.compression, p.detail, p.saturation, p.warmth), SIMD4(shadowLift, 0, 1, 0)])
            try finish(second)
            hdrImage = CIImage(mtlTexture: hdrTexture, options: [.colorSpace: linear])
        }

        guard var result = CIImage(mtlTexture: frameTexture, options: [.colorSpace: linear]) else {
            throw MergeError("Could not read the merged image")
        }
        // Metadata comes from the file: a developed RAW image may carry none.
        var properties = CIImage(data: frames[0])?.properties ?? [:]
        properties[kCGImagePropertyOrientation as String] = 1
        result = result.settingProperties(properties)
        if let hdrImage {
            // Core Image derives the gain map from the SDR and HDR renditions.
            guard let data = context.heifRepresentation(
                of: result, format: .RGBA8, colorSpace: p3, options: [.hdrImage: hdrImage]) else {
                throw MergeError("HDR encoding failed")
            }
            return data
        }
        return try context.heif10Representation(of: result, colorSpace: p3, options: [:])
    }

    private func decode(_ data: Data, raw: Bool) throws -> CIImage {
        if raw {
            let filter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image")
            filter?.boostAmount = 0  // linear response, so exposure ratios stay true
            guard let image = filter?.outputImage else { throw MergeError("A RAW frame could not be developed") }
            return image
        }
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw MergeError("A frame could not be decoded")
        }
        return image
    }

    private func align(_ image: CIImage, to reference: CIImage, ev: Float) -> CIImage {
        // Match brightness first so that bracketed frames can be registered.
        let matched = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -ev])
        let request = VNTranslationalImageRegistrationRequest(targetedCIImage: matched)
        try? VNImageRequestHandler(ciImage: reference).perform([request])
        guard let shift = request.results?.first?.alignmentTransform else { return image }
        return image.clampedToExtent().transformed(by: shift).cropped(to: reference.extent)
    }
}
