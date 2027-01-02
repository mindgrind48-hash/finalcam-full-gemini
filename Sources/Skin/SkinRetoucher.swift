import CoreImage
import CoreML
import ImageIO
import Metal
import MetalPerformanceShaders
import Vision

struct SkinSettings {
    var smoothing: Float = 0.4
    var texture: Float = 0
}

/// Finds faces with Vision, labels each with BiSeNet, then retouches only skin.
final class SkinRetoucher {
    func render(_ data: Data, settings: SkinSettings) throws -> (data: Data, note: String) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let source = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw MergeError("Skin processing is unavailable")
        }
        let context = CIContext(mtlCommandQueue: queue)
        guard let upright = context.createCGImage(source, from: source.extent) else {
            throw MergeError("The photo could not be decoded")
        }
        let faces = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: upright).perform([faces])
        guard let found = faces.results, !found.isEmpty else { return (data, "No face found, skin left as is") }

        let width = upright.width, height = upright.height
        let scale = 1024 / Float(max(width, height))
        var mask = GrayMap(values: [], width: max(1, Int(Float(width) * scale)),
                           height: max(1, Int(Float(height) * scale)))
        mask.values = [Float](repeating: 0, count: mask.width * mask.height)

        let model = try PortraitModels.load("FaceParsing")
        var largest: CGFloat = 0
        for face in found {
            let box = face.boundingBox  // normalized, origin bottom-left
            let size = max(box.width * CGFloat(width), box.height * CGFloat(height))
            largest = max(largest, size)
            let centre = CGPoint(x: box.midX * CGFloat(width), y: (1 - box.midY) * CGFloat(height))
            let side = size * 1.8
            let crop = CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
            guard let part = upright.cropping(to: crop) else { continue }
            let skin = try parse(part, model: model, context: context)
            paste(skin, from: crop, into: &mask, scale: CGFloat(scale))
        }

        guard let output = try retouch(source, mask: mask, face: Float(largest), settings: settings,
                                       device: device, queue: queue, library: library, context: context)
        else { throw MergeError("Could not read the retouched photo") }
        return (output, "Skin retouched on \(found.count) face(s)")
    }

    /// 1 on skin, nose, ears and neck; 0 on eyes, brows, lips, glasses, hair and background.
    private func parse(_ image: CGImage, model: MLModel, context: CIContext) throws -> GrayMap {
        guard let input = model.modelDescription.inputDescriptionsByName.first else {
            throw MergeError("Unexpected face model")
        }
        let value = try PortraitModels.feature(image, side: 512, type: input.value.type, context: context)
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [input.key: value]))
        let skinClasses: Set<Int> = [1, 7, 8, 10, 14]
        for name in model.modelDescription.outputDescriptionsByName.keys.sorted() {
            guard let array = output.featureValue(for: name)?.multiArrayValue else { continue }
            let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
            guard shape.count >= 2 else { continue }
            let height = shape[shape.count - 2], width = shape[shape.count - 1]
            let row = strides[strides.count - 2], column = strides[strides.count - 1]
            var values = [Float](repeating: 0, count: width * height)
            if shape.count == 4, shape[1] == 19 {  // per-class scores
                for y in 0..<height {
                    for x in 0..<width {
                        var best = 0, top = -Float.greatestFiniteMagnitude
                        for c in 0..<19 {
                            let score = array[c * strides[1] + y * row + x * column].floatValue
                            if score > top { top = score; best = c }
                        }
                        values[y * width + x] = skinClasses.contains(best) ? 1 : 0
                    }
                }
            } else {  // class numbers
                for y in 0..<height {
                    for x in 0..<width {
                        values[y * width + x] = skinClasses.contains(array[y * row + x * column].intValue) ? 1 : 0
                    }
                }
            }
            return GrayMap(values: values, width: width, height: height)
        }
        throw MergeError("The face model returned nothing usable")
    }

    private func paste(_ part: GrayMap, from crop: CGRect, into mask: inout GrayMap, scale: CGFloat) {
        let left = Int(crop.minX * scale), top = Int(crop.minY * scale)
        let width = Int(crop.width * scale), height = Int(crop.height * scale)
        guard width > 0, height > 0 else { return }
        for y in 0..<height where top + y < mask.height {
            for x in 0..<width where left + x < mask.width {
                let value = part.values[(y * part.height / height) * part.width + x * part.width / width]
                let index = (top + y) * mask.width + left + x
                mask.values[index] = max(mask.values[index], value)
            }
        }
    }

    private func retouch(_ source: CIImage, mask: GrayMap, face: Float, settings: SkinSettings,
                         device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary,
                         context: CIContext) throws -> Data? {
        let width = Int(source.extent.width), height = Int(source.extent.height)
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            guard let made = device.makeTexture(descriptor: descriptor) else { throw MergeError("Out of memory") }
            return made
        }
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let colour = try texture(.rgba16Float), result = try texture(.rgba16Float)
        let luma = try texture(.rg32Float), mean = try texture(.rg32Float)
        let raw = try texture(.rg32Float), smooth = try texture(.rg32Float)
        let fine = try texture(.rg32Float), maskTexture = try texture(.r16Float)
        guard let buffer = queue.makeCommandBuffer() else { throw MergeError("GPU buffer failed") }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.render(source, to: colour, commandBuffer: buffer, bounds: bounds, colorSpace: linear)
        let soft = mask.image.clampedToExtent()
            .applyingGaussianBlur(sigma: 2)
            .cropped(to: mask.image.extent)
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / CGFloat(mask.width),
                                               y: CGFloat(height) / CGFloat(mask.height)))
        let maskContext = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: NSNull()])
        maskContext.render(soft, to: maskTexture, commandBuffer: buffer, bounds: bounds,
                           colorSpace: CGColorSpaceCreateDeviceRGB())

        func run(_ name: String, _ textures: [MTLTexture], _ params: SIMD4<Float> = .zero) throws {
            guard let function = library.makeFunction(name: name),
                  let encoder = buffer.makeComputeCommandEncoder() else { throw MergeError("Missing \(name)") }
            let state = try device.makeComputePipelineState(function: function)
            encoder.setComputePipelineState(state)
            for (index, item) in textures.enumerated() { encoder.setTexture(item, index: index) }
            var copy = params
            encoder.setBytes(&copy, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            let w = state.threadExecutionWidth
            encoder.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: w, height: state.maxTotalThreadsPerThreadgroup / w, depth: 1))
            encoder.endEncoding()
        }
        func blur(_ sigma: Float, _ from: MTLTexture, _ to: MTLTexture) {
            let filter = MPSImageGaussianBlur(device: device, sigma: sigma)
            filter.edgeMode = .clamp
            filter.encode(commandBuffer: buffer, sourceTexture: from, destinationTexture: to)
        }

        let large = max(face / 30, 4)
        try run("fc_skin_luma", [colour, luma])
        blur(large, luma, mean)
        try run("fc_skin_coefficients", [mean, raw], SIMD4(0.04, 0, 0, 0))
        blur(large, raw, smooth)
        blur(max(face / 400, 1), luma, fine)
        try run("fc_skin_apply", [colour, luma, smooth, fine, maskTexture, result],
                SIMD4(settings.smoothing, settings.texture, 0, 0))
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }

        guard var output = CIImage(mtlTexture: result, options: [.colorSpace: linear]) else { return nil }
        var properties = source.properties
        properties[kCGImagePropertyOrientation as String] = 1
        output = output.settingProperties(properties)
        return try context.heif10Representation(
            of: output, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, options: [:])
    }
}
