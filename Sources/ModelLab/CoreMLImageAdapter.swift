@preconcurrency import CoreML
import Foundation

/// Tensor memory layout expected by an optional Core ML vision model.
public enum CoreMLTensorLayout: String, Sendable, Equatable, Codable {
    case nchw
    case nhwc
}

/// Output normalization mode for single-channel depth or matte tensors.
public enum CoreMLScalarNormalization: String, Sendable, Equatable, Codable {
    case clampUnitInterval
    case minMaxRescale
    case sigmoid
}

/// Preprocessing specification mapping an interleaved RGBA Float32 image to a Core ML tensor.
public struct CoreMLImagePreprocessSpec: Sendable, Equatable, Codable {
    public let targetWidth: Int
    public let targetHeight: Int
    public let layout: CoreMLTensorLayout
    /// Per-channel RGB normalization means (e.g. ImageNet `[0.485, 0.456, 0.406]` or `[0, 0, 0]`).
    public let channelMean: [Float]
    /// Per-channel RGB normalization standard deviations (must be > 0).
    public let channelStd: [Float]

    public init(
        targetWidth: Int,
        targetHeight: Int,
        layout: CoreMLTensorLayout = .nchw,
        channelMean: [Float] = [0.485, 0.456, 0.406],
        channelStd: [Float] = [0.229, 0.224, 0.225]
    ) {
        self.targetWidth = max(1, targetWidth)
        self.targetHeight = max(1, targetHeight)
        self.layout = layout
        self.channelMean = channelMean.count == 3 ? channelMean : [0.0, 0.0, 0.0]
        self.channelStd = channelStd.count == 3
            ? channelStd.map { ($0.isFinite && abs($0) > 1e-6) ? $0 : 1.0 }
            : [1.0, 1.0, 1.0]
    }
}

/// Errors raised during Core ML tensor preprocessing or postprocessing.
public enum CoreMLImageAdapterError: Error, Sendable, Equatable, LocalizedError {
    case invalidInputDimensions(width: Int, height: Int)
    case invalidRGBAFloatCount(expected: Int, actual: Int)
    case multiArrayAllocationFailed(reason: String)
    case unsupportedOutputShape(shape: [Int])

    public var errorDescription: String? {
        switch self {
        case .invalidInputDimensions(let w, let h):
            return "Invalid image dimensions (\(w)x\(h)) for Core ML preprocessing."
        case .invalidRGBAFloatCount(let expected, let actual):
            return "Expected \(expected) RGBA Float32 values, received \(actual)."
        case .multiArrayAllocationFailed(let reason):
            return "Failed to allocate MLMultiArray: \(reason)"
        case .unsupportedOutputShape(let shape):
            return "Unsupported Core ML scalar map output shape: \(shape)."
        }
    }
}

/// Deterministic RGBA Float32 <-> `MLMultiArray` adapter for optional Core ML depth,
/// matting, and restoration models.
public struct CoreMLImageAdapter: Sendable {
    public init() {}

    /// Resamples an interleaved RGBA Float32 buffer (`[0, 1]`) with bilinear filtering and
    /// writes a normalized `Float32` `MLMultiArray` in either NCHW `[1, 3, H, W]` or NHWC `[1, H, W, 3]`.
    public func makeInputMultiArray(
        rgbaFloat: [Float],
        width: Int,
        height: Int,
        spec: CoreMLImagePreprocessSpec
    ) throws -> MLMultiArray {
        guard width > 0, height > 0 else {
            throw CoreMLImageAdapterError.invalidInputDimensions(width: width, height: height)
        }
        let expectedCount = width * height * 4
        guard rgbaFloat.count == expectedCount else {
            throw CoreMLImageAdapterError.invalidRGBAFloatCount(expected: expectedCount, actual: rgbaFloat.count)
        }

        let dstW = spec.targetWidth
        let dstH = spec.targetHeight
        let shape: [NSNumber] = spec.layout == .nchw
            ? [1, 3, NSNumber(value: dstH), NSNumber(value: dstW)]
            : [1, NSNumber(value: dstH), NSNumber(value: dstW), 3]

        let array: MLMultiArray
        do {
            array = try MLMultiArray(shape: shape, dataType: .float32)
        } catch {
            throw CoreMLImageAdapterError.multiArrayAllocationFailed(reason: error.localizedDescription)
        }

        let ptr = array.dataPointer.bindMemory(to: Float.self, capacity: 3 * dstH * dstW)
        let stride0 = array.strides[0].intValue
        let stride1 = array.strides[1].intValue
        let stride2 = array.strides[2].intValue
        let stride3 = array.strides[3].intValue

        let scaleX = dstW > 1 ? Float(width - 1) / Float(dstW - 1) : 0.0
        let scaleY = dstH > 1 ? Float(height - 1) / Float(dstH - 1) : 0.0
        let mean = spec.channelMean
        let std = spec.channelStd

        for y in 0..<dstH {
            let fy = Float(y) * scaleY
            let y0 = min(Int(floor(fy)), height - 1)
            let y1 = min(y0 + 1, height - 1)
            let ty = fy - Float(y0)

            for x in 0..<dstW {
                let fx = Float(x) * scaleX
                let x0 = min(Int(floor(fx)), width - 1)
                let x1 = min(x0 + 1, width - 1)
                let tx = fx - Float(x0)

                let i00 = (y0 * width + x0) * 4
                let i10 = (y0 * width + x1) * 4
                let i01 = (y1 * width + x0) * 4
                let i11 = (y1 * width + x1) * 4

                for c in 0..<3 {
                    let top = rgbaFloat[i00 + c] + (rgbaFloat[i10 + c] - rgbaFloat[i00 + c]) * tx
                    let bot = rgbaFloat[i01 + c] + (rgbaFloat[i11 + c] - rgbaFloat[i01 + c]) * tx
                    let sampled = top + (bot - top) * ty
                    let clamped = sampled.isFinite ? min(max(sampled, 0.0), 1.0) : 0.0
                    let normalized = (clamped - mean[c]) / std[c]

                    let offset: Int
                    switch spec.layout {
                    case .nchw:
                        offset = 0 * stride0 + c * stride1 + y * stride2 + x * stride3
                    case .nhwc:
                        offset = 0 * stride0 + y * stride1 + x * stride2 + c * stride3
                    }
                    ptr[offset] = normalized
                }
            }
        }

        return array
    }

    /// Decodes a single-channel 2D/3D/4D `MLMultiArray` (`[H, W]`, `[1, H, W]`, `[1, 1, H, W]`, or `[1, H, W, 1]`)
    /// into a row-major `[0, 1]` normalized Float32 map with NaN/Inf sanitization.
    public func decodeSingleChannelMap(
        from array: MLMultiArray,
        normalization: CoreMLScalarNormalization = .minMaxRescale
    ) throws -> (values: [Float], width: Int, height: Int) {
        let dims = array.shape.map { $0.intValue }
        let height: Int
        let width: Int

        switch dims.count {
        case 2:
            height = dims[0]
            width = dims[1]
        case 3 where dims[0] == 1:
            height = dims[1]
            width = dims[2]
        case 4 where dims[0] == 1 && dims[1] == 1:
            height = dims[2]
            width = dims[3]
        case 4 where dims[0] == 1 && dims[3] == 1:
            height = dims[1]
            width = dims[2]
        default:
            throw CoreMLImageAdapterError.unsupportedOutputShape(shape: dims)
        }

        guard width > 0, height > 0 else {
            throw CoreMLImageAdapterError.unsupportedOutputShape(shape: dims)
        }

        let count = width * height
        var raw = [Float](repeating: 0.0, count: count)

        if array.dataType == .float32 {
            let ptr = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
            for i in 0..<min(count, array.count) {
                let v = ptr[i]
                raw[i] = v.isFinite ? v : 0.0
            }
        } else {
            for i in 0..<min(count, array.count) {
                let v = array[i].floatValue
                raw[i] = v.isFinite ? v : 0.0
            }
        }

        switch normalization {
        case .clampUnitInterval:
            for i in 0..<count {
                raw[i] = min(max(raw[i], 0.0), 1.0)
            }
        case .sigmoid:
            for i in 0..<count {
                let clamped = min(max(raw[i], -20.0), 20.0)
                raw[i] = 1.0 / (1.0 + exp(-clamped))
            }
        case .minMaxRescale:
            var lo = Float.greatestFiniteMagnitude
            var hi = -Float.greatestFiniteMagnitude
            for v in raw {
                if v < lo { lo = v }
                if v > hi { hi = v }
            }
            let span = hi - lo
            if span > 1e-6 {
                let invSpan = 1.0 / span
                for i in 0..<count {
                    raw[i] = min(max((raw[i] - lo) * invSpan, 0.0), 1.0)
                }
            } else {
                for i in 0..<count {
                    raw[i] = 0.0
                }
            }
        }

        return (raw, width, height)
    }
}
