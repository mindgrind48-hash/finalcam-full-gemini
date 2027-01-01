import Foundation

/// Optional 8-bit semantic segmentation matte plane (e.g., hair, teeth, glasses from `AVSemanticSegmentationMatte`).
public struct SemanticProtectionMatteInput: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// 8-bit matte coverage values (`0 = absent`, `255 = full feature coverage`).
    public let bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

/// Collection of available semantic mattes for non-skin feature protection.
public struct SemanticProtectionMatteSet: Sendable, Equatable {
    public var hair: SemanticProtectionMatteInput?
    public var teeth: SemanticProtectionMatteInput?
    public var glasses: SemanticProtectionMatteInput?

    public init(
        hair: SemanticProtectionMatteInput? = nil,
        teeth: SemanticProtectionMatteInput? = nil,
        glasses: SemanticProtectionMatteInput? = nil
    ) {
        self.hair = hair
        self.teeth = teeth
        self.glasses = glasses
    }
}

/// Configuration for landmark dilation and feathering when generating skin protection masks.
public struct SkinProtectionMaskConfig: Sendable, Equatable, Codable {
    /// Extra dilation radius around eyes (fraction of face width) to protect upper/lower eyelashes.
    public var eyeAndLashDilationFraction: Float
    /// Extra dilation radius around eyebrows (fraction of face width).
    public var eyebrowDilationFraction: Float
    /// Extra dilation radius around lips and teeth (fraction of face width).
    public var lipDilationFraction: Float
    /// Soft feather transition width (fraction of face width) to avoid hard mask seams.
    public var featherFraction: Float

    public init(
        eyeAndLashDilationFraction: Float = 0.045,
        eyebrowDilationFraction: Float = 0.032,
        lipDilationFraction: Float = 0.025,
        featherFraction: Float = 0.030
    ) {
        self.eyeAndLashDilationFraction = min(max(eyeAndLashDilationFraction, 0.005), 0.15)
        self.eyebrowDilationFraction = min(max(eyebrowDilationFraction, 0.005), 0.12)
        self.lipDilationFraction = min(max(lipDilationFraction, 0.005), 0.12)
        self.featherFraction = min(max(featherFraction, 0.005), 0.12)
    }
}

/// Result of protection mask synthesis (`0.0 = fully protected feature`, `1.0 = editable skin`).
public struct SkinProtectionMaskResult: Sendable, Equatable {
    public let mask: [Float]
    public let width: Int
    public let height: Int
    public let protectedFaceCount: Int
    public let usedVisionLandmarks: Bool
    public let protectedHairMatte: Bool
    public let protectedTeethMatte: Bool
    public let protectedGlassesMatte: Bool
}

/// Synthesizes a smooth per-pixel skin protection mask protecting eyes, eyebrows, eyelashes,
/// lips, teeth, hair, and glasses from skin smoothing and redness adjustments.
public struct SkinProtectionMaskGenerator: Sendable {
    public init() {}

    public func generateMask(
        width: Int,
        height: Int,
        faces: [DetectedFaceLandmarks],
        semanticMattes: SemanticProtectionMatteSet = SemanticProtectionMatteSet(),
        config: SkinProtectionMaskConfig = SkinProtectionMaskConfig()
    ) -> SkinProtectionMaskResult {
        let pixelCount = max(width * height, 0)
        guard width > 0, height > 0 else {
            return SkinProtectionMaskResult(
                mask: [],
                width: width,
                height: height,
                protectedFaceCount: 0,
                usedVisionLandmarks: false,
                protectedHairMatte: false,
                protectedTeethMatte: false,
                protectedGlassesMatte: false
            )
        }

        var mask = [Float](repeating: 1.0, count: pixelCount)
        let fW = Float(width)
        let fH = Float(height)

        var usedLandmarks = false
        for face in faces {
            let facePixelWidth = max(face.boundingBox.width * fW, 12.0)
            let eyePad = max(1.5, config.eyeAndLashDilationFraction * facePixelWidth)
            let lashUpwardShift = max(1.0, eyePad * 0.45)
            let browPad = max(1.2, config.eyebrowDilationFraction * facePixelWidth)
            let lipPad = max(1.2, config.lipDilationFraction * facePixelWidth)
            let feather = max(1.0, config.featherFraction * facePixelWidth)

            if !face.leftEye.isEmpty {
                usedLandmarks = true
                applyProtectedRegion(
                    points: face.leftEye,
                    dilationPx: eyePad,
                    upwardEyelashBiasPx: lashUpwardShift,
                    featherPx: feather,
                    width: width,
                    height: height,
                    mask: &mask
                )
            }
            if !face.rightEye.isEmpty {
                usedLandmarks = true
                applyProtectedRegion(
                    points: face.rightEye,
                    dilationPx: eyePad,
                    upwardEyelashBiasPx: lashUpwardShift,
                    featherPx: feather,
                    width: width,
                    height: height,
                    mask: &mask
                )
            }
            if !face.leftEyebrow.isEmpty {
                usedLandmarks = true
                applyProtectedRegion(
                    points: face.leftEyebrow,
                    dilationPx: browPad,
                    upwardEyelashBiasPx: 0.0,
                    featherPx: feather,
                    width: width,
                    height: height,
                    mask: &mask
                )
            }
            if !face.rightEyebrow.isEmpty {
                usedLandmarks = true
                applyProtectedRegion(
                    points: face.rightEyebrow,
                    dilationPx: browPad,
                    upwardEyelashBiasPx: 0.0,
                    featherPx: feather,
                    width: width,
                    height: height,
                    mask: &mask
                )
            }
            if !face.outerLips.isEmpty {
                usedLandmarks = true
                applyProtectedRegion(
                    points: face.outerLips,
                    dilationPx: lipPad,
                    upwardEyelashBiasPx: 0.0,
                    featherPx: feather,
                    width: width,
                    height: height,
                    mask: &mask
                )
            }
            if !face.innerLips.isEmpty {
                usedLandmarks = true
                applyProtectedRegion(
                    points: face.innerLips,
                    dilationPx: lipPad * 0.85,
                    upwardEyelashBiasPx: 0.0,
                    featherPx: feather * 0.75,
                    width: width,
                    height: height,
                    mask: &mask
                )
            }
        }

        let protectedHair = applySemanticMatte(semanticMattes.hair, width: width, height: height, mask: &mask)
        let protectedTeeth = applySemanticMatte(semanticMattes.teeth, width: width, height: height, mask: &mask)
        let protectedGlasses = applySemanticMatte(semanticMattes.glasses, width: width, height: height, mask: &mask)

        return SkinProtectionMaskResult(
            mask: mask,
            width: width,
            height: height,
            protectedFaceCount: faces.count,
            usedVisionLandmarks: usedLandmarks,
            protectedHairMatte: protectedHair,
            protectedTeethMatte: protectedTeeth,
            protectedGlassesMatte: protectedGlasses
        )
    }

    private func applyProtectedRegion(
        points: [NormalizedLandmarkPoint],
        dilationPx: Float,
        upwardEyelashBiasPx: Float,
        featherPx: Float,
        width: Int,
        height: Int,
        mask: inout [Float]
    ) {
        guard !points.isEmpty else { return }
        let fW = Float(width)
        let fH = Float(height)

        var pixelPts: [(Float, Float)] = []
        pixelPts.reserveCapacity(points.count)
        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude

        for pt in points {
            let px = pt.x * fW
            let py = pt.y * fH
            pixelPts.append((px, py))
            minX = min(minX, px)
            maxX = max(maxX, px)
            minY = min(minY, py)
            maxY = max(maxY, py)
        }

        let totalPad = dilationPx + featherPx
        let x0 = max(0, Int(floor(minX - totalPad)))
        let x1 = min(width - 1, Int(ceil(maxX + totalPad)))
        let y0 = max(0, Int(floor(minY - totalPad - upwardEyelashBiasPx)))
        let y1 = min(height - 1, Int(ceil(maxY + totalPad)))
        guard x0 <= x1, y0 <= y1 else { return }

        let centerY = 0.5 * (minY + maxY)

        for y in y0...y1 {
            let py = Float(y) + 0.5
            // Shift test coordinate slightly downward above eye center to extend protection over upper eyelashes
            let evalY = (upwardEyelashBiasPx > 0.0 && py < centerY)
                ? min(py + upwardEyelashBiasPx, centerY)
                : py
            for x in x0...x1 {
                let px = Float(x) + 0.5
                let inside = pixelPts.count >= 3 && pointInPolygon(px: px, py: evalY, polygon: pixelPts)
                let dist: Float
                if inside {
                    dist = 0.0
                } else {
                    dist = minDistanceToPolyline(px: px, py: evalY, points: pixelPts, closed: pixelPts.count >= 3)
                }

                if dist <= dilationPx {
                    mask[y * width + x] = 0.0
                } else if dist < dilationPx + featherPx {
                    let t = (dist - dilationPx) / max(featherPx, 1e-4)
                    let smooth = t * t * (3.0 - 2.0 * t)
                    mask[y * width + x] = min(mask[y * width + x], smooth)
                }
            }
        }
    }

    private func applySemanticMatte(
        _ matte: SemanticProtectionMatteInput?,
        width: Int,
        height: Int,
        mask: inout [Float]
    ) -> Bool {
        guard let matte,
              matte.width > 0,
              matte.height > 0,
              matte.bytes.count == matte.width * matte.height else {
            return false
        }

        let scaleX = Float(max(matte.width, 1) - 1) / Float(max(width, 2) - 1)
        let scaleY = Float(max(matte.height, 1) - 1) / Float(max(height, 2) - 1)

        for y in 0..<height {
            let sy = Float(y) * scaleY
            let y0 = Int(floor(sy))
            let y1 = min(y0 + 1, matte.height - 1)
            let ty = sy - Float(y0)

            for x in 0..<width {
                let sx = Float(x) * scaleX
                let x0 = Int(floor(sx))
                let x1 = min(x0 + 1, matte.width - 1)
                let tx = sx - Float(x0)

                let v00 = Float(matte.bytes[y0 * matte.width + x0]) / 255.0
                let v10 = Float(matte.bytes[y0 * matte.width + x1]) / 255.0
                let v01 = Float(matte.bytes[y1 * matte.width + x0]) / 255.0
                let v11 = Float(matte.bytes[y1 * matte.width + x1]) / 255.0

                let top = v00 + (v10 - v00) * tx
                let bot = v01 + (v11 - v01) * tx
                let coverage = min(max(top + (bot - top) * ty, 0.0), 1.0)
                let allowSkin = 1.0 - coverage
                mask[y * width + x] = min(mask[y * width + x], allowSkin)
            }
        }
        return true
    }

    private func pointInPolygon(px: Float, py: Float, polygon: [(Float, Float)]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let (xi, yi) = polygon[i]
            let (xj, yj) = polygon[j]
            let intersects = ((yi > py) != (yj > py))
                && (px < (xj - xi) * (py - yi) / ((yj - yi) + 1e-6) + xi)
            if intersects {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    private func minDistanceToPolyline(
        px: Float,
        py: Float,
        points: [(Float, Float)],
        closed: Bool
    ) -> Float {
        guard points.count >= 2 else {
            let dx = px - points[0].0
            let dy = py - points[0].1
            return sqrt(dx * dx + dy * dy)
        }

        var minDistSq = Float.greatestFiniteMagnitude
        let segCount = closed ? points.count : (points.count - 1)
        for i in 0..<segCount {
            let a = points[i]
            let b = points[(i + 1) % points.count]
            let abx = b.0 - a.0
            let aby = b.1 - a.1
            let lenSq = abx * abx + aby * aby
            let t: Float
            if lenSq > 1e-6 {
                t = min(max(((px - a.0) * abx + (py - a.1) * aby) / lenSq, 0.0), 1.0)
            } else {
                t = 0.0
            }
            let cx = a.0 + abx * t
            let cy = a.1 + aby * t
            let dx = px - cx
            let dy = py - cy
            minDistSq = min(minDistSq, dx * dx + dy * dy)
        }
        return sqrt(minDistSq)
    }
}
