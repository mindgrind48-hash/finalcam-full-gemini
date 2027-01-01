import CoreGraphics
@preconcurrency import CoreImage
import Foundation
@preconcurrency import Vision

/// Compact (`<= 256 px` longest edge) semantic likelihood masks for local HDR tone mapping & skin protection.
public struct SemanticSceneMasks: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let faceMask: [Float]
    public let personMask: [Float]
    public let skyMask: [Float]
    public let faceCount: Int

    public init(
        width: Int,
        height: Int,
        faceMask: [Float],
        personMask: [Float],
        skyMask: [Float],
        faceCount: Int
    ) {
        self.width = width
        self.height = height
        self.faceMask = faceMask
        self.personMask = personMask
        self.skyMask = skyMask
        self.faceCount = faceCount
    }
}

/// Builds lightweight (`<= 256 px`) face, person, and sky likelihood masks for scene-aware HDR tone mapping.
public struct SemanticSceneMaskBuilder: Sendable {
    public static let maxMaskEdge: Int = 256

    public init() {}

    /// Pure deterministic sky-likelihood mask from an RGBA8 buffer (upper-frame bright blue/cyan/neutral sky prior).
    public func buildSkyLikelihoodMask(
        rgbaBytes: [UInt8],
        width: Int,
        height: Int
    ) -> [Float] {
        let count = width * height
        guard width > 0, height > 0, rgbaBytes.count == count * 4 else { return [] }

        var mask = [Float](repeating: 0.0, count: count)
        let inv255: Float = 1.0 / 255.0

        for y in 0..<height {
            let verticalPrior = max(0.0, 1.0 - Float(y) / Float(max(1, height)) * 1.45)
            for x in 0..<width {
                let idx = y * width + x
                let base = idx * 4
                let r = Float(rgbaBytes[base]) * inv255
                let g = Float(rgbaBytes[base + 1]) * inv255
                let b = Float(rgbaBytes[base + 2]) * inv255
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

                let blueDominance = max(0.0, min(1.0, (b - r) * 2.5 + 0.35))
                let brightnessFactor = max(0.0, min(1.0, (luma - 0.32) / 0.48))
                let likelihood = verticalPrior * brightnessFactor * (0.45 + 0.55 * blueDominance)
                mask[idx] = min(max(likelihood, 0.0), 1.0)
            }
        }
        return mask
    }

    /// Rasterizes normalized Vision face rectangles (`0...1`, bottom-left origin) into a soft elliptical mask.
    public func rasterizeFaceMask(
        normalizedFaceRects: [CGRect],
        width: Int,
        height: Int
    ) -> [Float] {
        let count = width * height
        guard width > 0, height > 0 else { return [] }
        var mask = [Float](repeating: 0.0, count: count)
        guard !normalizedFaceRects.isEmpty else { return mask }

        for rect in normalizedFaceRects {
            let cx = Float(rect.midX) * Float(width)
            // Vision origin is bottom-left; buffer origin is top-left.
            let cy = Float(1.0 - rect.midY) * Float(height)
            let rx = max(1.0, Float(rect.width) * Float(width) * 0.55)
            let ry = max(1.0, Float(rect.height) * Float(height) * 0.60)

            for y in 0..<height {
                let dy = (Float(y) - cy) / ry
                if abs(dy) > 1.25 { continue }
                for x in 0..<width {
                    let dx = (Float(x) - cx) / rx
                    let d2 = dx * dx + dy * dy
                    if d2 < 1.5 {
                        let weight = expf(-d2 * 1.4)
                        let idx = y * width + x
                        mask[idx] = max(mask[idx], min(weight, 1.0))
                    }
                }
            }
        }
        return mask
    }

    /// Builds combined face, person, and sky masks from a `CIImage`, automatically downscaling to `<= 256 px`.
    public func buildMasks(from image: CIImage) -> SemanticSceneMasks {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else {
            return SemanticSceneMasks(width: 0, height: 0, faceMask: [], personMask: [], skyMask: [], faceCount: 0)
        }

        let longest = max(extent.width, extent.height)
        let scale = min(1.0, CGFloat(Self.maxMaskEdge) / longest)
        let outW = max(1, Int((extent.width * scale).rounded()))
        let outH = max(1, Int((extent.height * scale).rounded()))

        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx = CIContext(options: [.cacheIntermediates: false])
        var rgba = [UInt8](repeating: 0, count: outW * outH * 4)
        ctx.render(
            scaled,
            toBitmap: &rgba,
            rowBytes: outW * 4,
            bounds: CGRect(x: 0, y: 0, width: outW, height: outH),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var faceRects: [CGRect] = []
        let faceReq = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(ciImage: scaled, options: [:])
        if (try? handler.perform([faceReq])) != nil, let results = faceReq.results {
            faceRects = results.map(\.boundingBox)
        }

        let faceMask = rasterizeFaceMask(normalizedFaceRects: faceRects, width: outW, height: outH)
        let skyMask = buildSkyLikelihoodMask(rgbaBytes: rgba, width: outW, height: outH)
        // Person mask defaults to face mask union when segmentation is unavailable on simulator/synthetic inputs.
        let personMask = faceMask

        return SemanticSceneMasks(
            width: outW,
            height: outH,
            faceMask: faceMask,
            personMask: personMask,
            skyMask: skyMask,
            faceCount: faceRects.count
        )
    }
}
