import CoreGraphics
@preconcurrency import CoreImage
import Foundation

/// Normalized crop rectangle in `[0.0, 1.0]` coordinates.
public struct NormalizedCropRect: Sendable, Equatable, Codable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = NormalizedCropRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)

    public init(x: Double = 0.0, y: Double = 0.0, width: Double = 1.0, height: Double = 1.0) {
        let sx = min(max(x.isFinite ? x : 0.0, 0.0), 0.95)
        let sy = min(max(y.isFinite ? y : 0.0, 0.0), 0.95)
        let sw = min(max(width.isFinite ? width : 1.0, 0.05), 1.0 - sx)
        let sh = min(max(height.isFinite ? height : 1.0, 0.05), 1.0 - sy)
        self.x = sx
        self.y = sy
        self.width = sw
        self.height = sh
    }

    public var isFull: Bool {
        abs(x) < 0.001 && abs(y) < 0.001 && abs(width - 1.0) < 0.001 && abs(height - 1.0) < 0.001
    }
}

/// Non-destructive crop, straighten (`-15°...+15°`), and vertical/horizontal perspective parameters.
public struct GeometryEditParameters: Sendable, Equatable, Codable, Hashable {
    public var straightenDegrees: Double       // -15.0 ... +15.0
    public var verticalPerspective: Double     // -1.0 ... +1.0
    public var horizontalPerspective: Double   // -1.0 ... +1.0
    public var cropRect: NormalizedCropRect

    public static let identity = GeometryEditParameters()

    public init(
        straightenDegrees: Double = 0.0,
        verticalPerspective: Double = 0.0,
        horizontalPerspective: Double = 0.0,
        cropRect: NormalizedCropRect = .full
    ) {
        self.straightenDegrees = min(max(straightenDegrees.isFinite ? straightenDegrees : 0.0, -15.0), 15.0)
        self.verticalPerspective = min(max(verticalPerspective.isFinite ? verticalPerspective : 0.0, -1.0), 1.0)
        self.horizontalPerspective = min(max(horizontalPerspective.isFinite ? horizontalPerspective : 0.0, -1.0), 1.0)
        self.cropRect = cropRect
    }

    public var isIdentity: Bool {
        abs(straightenDegrees) < 0.05
        && abs(verticalPerspective) < 0.005
        && abs(horizontalPerspective) < 0.005
        && cropRect.isFull
    }
}

/// Core Image geometry engine applying inscribed straighten rotation, `CIPerspectiveCorrection`,
/// and normalized cropping without leaving black corners.
public enum GeometryTransformEngine {
    /// Computes the inscribed scale factor needed to eliminate empty corners when rotating a rectangle
    /// of size `(width, height)` by `degrees`.
    public static func inscribedScaleFactor(width: CGFloat, height: CGFloat, degrees: Double) -> CGFloat {
        guard width > 0, height > 0, width.isFinite, height.isFinite, degrees.isFinite else { return 1.0 }
        let rad = abs(degrees) * .pi / 180.0
        guard rad > 1e-5 else { return 1.0 }
        let cosA = cos(rad)
        let sinA = sin(rad)
        let scaleX = cosA + (height / width) * sinA
        let scaleY = cosA + (width / height) * sinA
        return CGFloat(max(scaleX, scaleY))
    }

    /// Applies straighten, perspective keystone correction, and normalized crop to `image`.
    public static func apply(to image: CIImage, parameters: GeometryEditParameters) -> CIImage {
        guard !parameters.isIdentity else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }

        var current = image

        // 1. Inscribed Straighten Rotation (-15° ... +15°)
        if abs(parameters.straightenDegrees) >= 0.05 {
            let rad = CGFloat(parameters.straightenDegrees * .pi / 180.0)
            let scale = inscribedScaleFactor(
                width: extent.width,
                height: extent.height,
                degrees: parameters.straightenDegrees
            )
            let cx = extent.midX
            let cy = extent.midY
            let transform = CGAffineTransform(translationX: cx, y: cy)
                .scaledBy(x: scale, y: scale)
                .rotated(by: rad)
                .translatedBy(x: -cx, y: -cy)
            current = current
                .clampedToExtent()
                .transformed(by: transform)
                .cropped(to: extent)
        }

        // 2. Vertical & Horizontal Keystone Perspective Correction (CIPerspectiveCorrection)
        if abs(parameters.verticalPerspective) >= 0.005 || abs(parameters.horizontalPerspective) >= 0.005 {
            let w = extent.width
            let h = extent.height
            let vInset = CGFloat(abs(parameters.verticalPerspective)) * w * 0.14
            let hInset = CGFloat(abs(parameters.horizontalPerspective)) * h * 0.14

            var topLeft = CGPoint(x: extent.minX, y: extent.maxY)
            var topRight = CGPoint(x: extent.maxX, y: extent.maxY)
            var bottomLeft = CGPoint(x: extent.minX, y: extent.minY)
            var bottomRight = CGPoint(x: extent.maxX, y: extent.minY)

            if parameters.verticalPerspective > 0 {
                topLeft.x += vInset
                topRight.x -= vInset
            } else if parameters.verticalPerspective < 0 {
                bottomLeft.x += vInset
                bottomRight.x -= vInset
            }

            if parameters.horizontalPerspective > 0 {
                topRight.y -= hInset
                bottomRight.y += hInset
            } else if parameters.horizontalPerspective < 0 {
                topLeft.y -= hInset
                bottomLeft.y += hInset
            }

            if let filter = CIFilter(name: "CIPerspectiveCorrection") {
                filter.setValue(current, forKey: kCIInputImageKey)
                filter.setValue(CIVector(cgPoint: topLeft), forKey: "inputTopLeft")
                filter.setValue(CIVector(cgPoint: topRight), forKey: "inputTopRight")
                filter.setValue(CIVector(cgPoint: bottomLeft), forKey: "inputBottomLeft")
                filter.setValue(CIVector(cgPoint: bottomRight), forKey: "inputBottomRight")
                if let corrected = filter.outputImage {
                    current = corrected
                }
            }
        }

        // 3. Normalized Crop
        if !parameters.cropRect.isFull {
            let curExtent = current.extent
            let crop = CGRect(
                x: curExtent.minX + CGFloat(parameters.cropRect.x) * curExtent.width,
                y: curExtent.minY + CGFloat(parameters.cropRect.y) * curExtent.height,
                width: max(1.0, CGFloat(parameters.cropRect.width) * curExtent.width),
                height: max(1.0, CGFloat(parameters.cropRect.height) * curExtent.height)
            ).intersection(curExtent)
            if !crop.isEmpty {
                current = current.cropped(to: crop)
            }
        }

        return current
    }
}
