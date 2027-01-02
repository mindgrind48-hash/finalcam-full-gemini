import CoreImage
import CoreML
import Vision

/// A one-channel map, top row first.
struct GrayMap {
    var values: [Float]
    let width: Int
    let height: Int

    var image: CIImage {
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 4,
                       size: CGSize(width: width, height: height), format: .Rf, colorSpace: nil)
    }
}

enum MatteModel: String, CaseIterable, Identifiable {
    case biRefNet = "BiRefNet (hair detail)", vision = "Apple Vision (people)"
    var id: String { rawValue }
}

enum PortraitModels {
    /// Models ship as .mlpackage and are compiled on first use. One is loaded at a time to save memory.
    static func load(_ name: String) throws -> MLModel {
        let files = FileManager.default
        let cache = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(name).mlmodelc")
        if !files.fileExists(atPath: cache.path) {
            guard let package = Bundle.main.url(forResource: name, withExtension: "mlpackage") else {
                throw MergeError("Model \(name) is not in the app")
            }
            try files.moveItem(at: try MLModel.compileModel(at: package), to: cache)
        }
        do {
            return try MLModel(contentsOf: cache)
        } catch {
            try? files.removeItem(at: cache)  // stale after an update: rebuild next time
            throw error
        }
    }

    /// Relative depth from Depth Anything V2 Small, scaled to 0...1 with 1 nearest.
    static func depth(of image: CGImage) throws -> GrayMap {
        let request = VNCoreMLRequest(model: try VNCoreMLModel(for: load("DepthAnythingV2SmallF16")))
        request.imageCropAndScaleOption = .scaleFill
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let buffer = (request.results?.first as? VNPixelBufferObservation)?.pixelBuffer else {
            throw MergeError("The depth model returned nothing")
        }
        var map = try gray(from: buffer)
        let low = map.values.min() ?? 0, high = map.values.max() ?? 1
        let span = max(high - low, 1e-5)
        map.values = map.values.map { ($0 - low) / span }
        return map
    }

    static func matte(of image: CGImage, model: MatteModel, context: CIContext) throws -> GrayMap {
        switch model {
        case .vision:
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try VNImageRequestHandler(cgImage: image).perform([request])
            guard let buffer = request.results?.first?.pixelBuffer else { throw MergeError("No person found") }
            return try gray(from: buffer)
        case .biRefNet:
            return try biRefNet(image, context: context)
        }
    }

    private static func biRefNet(_ image: CGImage, context: CIContext) throws -> GrayMap {
        let model = try load("BiRefNetLite-1024-FP16Compute-FP32IO")
        guard let input = model.modelDescription.inputDescriptionsByName.first else {
            throw MergeError("Unexpected matte model")
        }
        let value = try feature(image, side: 1024, type: input.value.type, context: context)
        let output = try model.prediction(
            from: MLDictionaryFeatureProvider(dictionary: [input.key: value]))
        guard let name = model.modelDescription.outputDescriptionsByName.keys.sorted().last,
              let result = output.featureValue(for: name) else { throw MergeError("No matte produced") }
        if let buffer = result.imageBufferValue { return try gray(from: buffer) }
        guard let array = result.multiArrayValue, array.shape.count >= 2 else {
            throw MergeError("Unreadable matte")
        }
        let shape = array.shape.map(\.intValue), strides = array.strides.map(\.intValue)
        let height = shape[shape.count - 2], width = shape[shape.count - 1]
        let rowStride = strides[strides.count - 2], columnStride = strides[strides.count - 1]
        var values = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                values[y * width + x] = array[y * rowStride + x * columnStride].floatValue
            }
        }
        // Logits need a sigmoid; probabilities are already within 0...1.
        if values.contains(where: { $0 < -0.05 || $0 > 1.05 }) {
            values = values.map { 1 / (1 + exp(-$0)) }
        }
        return GrayMap(values: values, width: width, height: height)
    }

    /// Square model input: a pixel buffer, or an ImageNet-normalized tensor.
    static func feature(_ image: CGImage, side: Int, type: MLFeatureType,
                        context: CIContext) throws -> MLFeatureValue {
        let scaled = CIImage(cgImage: image).transformed(by: CGAffineTransform(
            scaleX: CGFloat(side) / CGFloat(image.width), y: CGFloat(side) / CGFloat(image.height)))
        if type == .image {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw MergeError("Out of memory") }
            context.render(scaled, to: buffer)
            return MLFeatureValue(pixelBuffer: buffer)
        }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        context.render(scaled, toBitmap: &pixels, rowBytes: side * 4,
                       bounds: CGRect(x: 0, y: 0, width: side, height: side),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)],
                                     dataType: .float32)
        let mean: [Float] = [0.485, 0.456, 0.406], deviation: [Float] = [0.229, 0.224, 0.225]
        let strides = array.strides.map(\.intValue)
        let pointer = array.dataPointer.assumingMemoryBound(to: Float32.self)
        for c in 0..<3 {
            for y in 0..<side {
                for x in 0..<side {
                    let v = Float(pixels[(y * side + x) * 4 + c]) / 255
                    pointer[c * strides[1] + y * strides[2] + x * strides[3]] = (v - mean[c]) / deviation[c]
                }
            }
        }
        return MLFeatureValue(multiArray: array)
    }

    private static func gray(from buffer: CVPixelBuffer) throws -> GrayMap {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw MergeError("Unreadable map") }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var values = [Float](repeating: 0, count: width * height)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        for y in 0..<height {
            let line = base + y * row
            for x in 0..<width {
                switch format {
                case kCVPixelFormatType_OneComponent8:
                    values[y * width + x] = Float(line.load(fromByteOffset: x, as: UInt8.self)) / 255
                case kCVPixelFormatType_OneComponent16Half:
                    values[y * width + x] = Float(line.load(fromByteOffset: x * 2, as: Float16.self))
                case kCVPixelFormatType_OneComponent32Float:
                    values[y * width + x] = line.load(fromByteOffset: x * 4, as: Float32.self)
                default:
                    throw MergeError("Unsupported map format")
                }
            }
        }
        return GrayMap(values: values, width: width, height: height)
    }
}
