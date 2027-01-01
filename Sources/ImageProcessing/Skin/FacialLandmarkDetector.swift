import Foundation
import CoreGraphics
import CoreVideo
import Vision

/// A normalized 2D image-space landmark point in `[0.0, 1.0]^2` with top-left origin `(0, 0)`
/// so coordinates align directly with Metal textures and row-major pixel buffers.
public struct NormalizedLandmarkPoint: Sendable, Equatable, Codable, Hashable {
    public let x: Float
    public let y: Float

    public init(x: Float, y: Float) {
        self.x = min(max(x.isFinite ? x : 0.0, 0.0), 1.0)
        self.y = min(max(y.isFinite ? y : 0.0, 0.0), 1.0)
    }
}

/// Normalized top-left-origin bounding rectangle in `[0.0, 1.0]^2`.
public struct NormalizedImageRect: Sendable, Equatable, Codable, Hashable {
    public let x: Float
    public let y: Float
    public let width: Float
    public let height: Float

    public init(x: Float, y: Float, width: Float, height: Float) {
        self.x = min(max(x.isFinite ? x : 0.0, 0.0), 1.0)
        self.y = min(max(y.isFinite ? y : 0.0, 0.0), 1.0)
        self.width = min(max(width.isFinite ? width : 0.0, 0.0), 1.0)
        self.height = min(max(height.isFinite ? height : 0.0, 0.0), 1.0)
    }
}

/// Facial landmark regions extracted from Vision `VNFaceObservation` in top-left normalized image coordinates.
/// Does not assume Vision always returns a fixed point count.
public struct DetectedFaceLandmarks: Sendable, Equatable, Codable, Hashable {
    public let boundingBox: NormalizedImageRect
    public let leftEye: [NormalizedLandmarkPoint]
    public let rightEye: [NormalizedLandmarkPoint]
    public let leftEyebrow: [NormalizedLandmarkPoint]
    public let rightEyebrow: [NormalizedLandmarkPoint]
    public let outerLips: [NormalizedLandmarkPoint]
    public let innerLips: [NormalizedLandmarkPoint]
    public let faceContour: [NormalizedLandmarkPoint]
    public let nose: [NormalizedLandmarkPoint]

    public var totalLandmarkPointCount: Int {
        leftEye.count + rightEye.count + leftEyebrow.count + rightEyebrow.count
            + outerLips.count + innerLips.count + faceContour.count + nose.count
    }

    public init(
        boundingBox: NormalizedImageRect,
        leftEye: [NormalizedLandmarkPoint] = [],
        rightEye: [NormalizedLandmarkPoint] = [],
        leftEyebrow: [NormalizedLandmarkPoint] = [],
        rightEyebrow: [NormalizedLandmarkPoint] = [],
        outerLips: [NormalizedLandmarkPoint] = [],
        innerLips: [NormalizedLandmarkPoint] = [],
        faceContour: [NormalizedLandmarkPoint] = [],
        nose: [NormalizedLandmarkPoint] = []
    ) {
        self.boundingBox = boundingBox
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.leftEyebrow = leftEyebrow
        self.rightEyebrow = rightEyebrow
        self.outerLips = outerLips
        self.innerLips = innerLips
        self.faceContour = faceContour
        self.nose = nose
    }
}

/// Detects facial landmarks using Apple's public Vision `VNDetectFaceLandmarksRequest`
/// and maps Vision's bottom-left coordinates into top-left image-space coordinates.
public struct FacialLandmarkDetector: Sendable {
    public init() {}

    /// Converts a Vision bottom-left normalized face bounding box and region-local point
    /// into a top-left normalized image-space point.
    public static func convertVisionPoint(
        regionPoint: CGPoint,
        visionBoundingBox: CGRect
    ) -> NormalizedLandmarkPoint {
        let imgX = visionBoundingBox.origin.x + regionPoint.x * visionBoundingBox.size.width
        let imgYBottomUp = visionBoundingBox.origin.y + regionPoint.y * visionBoundingBox.size.height
        let imgYTopDown = 1.0 - imgYBottomUp
        return NormalizedLandmarkPoint(x: Float(imgX), y: Float(imgYTopDown))
    }

    /// Converts a Vision bottom-left normalized bounding box into a top-left normalized rect.
    public static func convertVisionBoundingBox(_ bbox: CGRect) -> NormalizedImageRect {
        let topY = 1.0 - (bbox.origin.y + bbox.size.height)
        return NormalizedImageRect(
            x: Float(bbox.origin.x),
            y: Float(topY),
            width: Float(bbox.size.width),
            height: Float(bbox.size.height)
        )
    }

    /// Runs `VNDetectFaceLandmarksRequest` synchronously on a `CGImage`.
    public func detectLandmarks(in cgImage: CGImage) throws -> [DetectedFaceLandmarks] {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        return try runRequest(with: handler)
    }

    /// Runs `VNDetectFaceLandmarksRequest` synchronously on a `CVPixelBuffer`.
    public func detectLandmarks(in pixelBuffer: CVPixelBuffer) throws -> [DetectedFaceLandmarks] {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        return try runRequest(with: handler)
    }

    private func runRequest(with handler: VNImageRequestHandler) throws -> [DetectedFaceLandmarks] {
        let request = VNDetectFaceLandmarksRequest()
        try handler.perform([request])
        guard let observations = request.results else { return [] }
        return observations.map { mapObservation($0) }
    }

    private func mapObservation(_ observation: VNFaceObservation) -> DetectedFaceLandmarks {
        let bbox = observation.boundingBox
        let landmarks = observation.landmarks

        func convert(_ region: VNFaceLandmarkRegion2D?) -> [NormalizedLandmarkPoint] {
            guard let region else { return [] }
            return region.normalizedPoints.map {
                Self.convertVisionPoint(regionPoint: $0, visionBoundingBox: bbox)
            }
        }

        return DetectedFaceLandmarks(
            boundingBox: Self.convertVisionBoundingBox(bbox),
            leftEye: convert(landmarks?.leftEye),
            rightEye: convert(landmarks?.rightEye),
            leftEyebrow: convert(landmarks?.leftEyebrow),
            rightEyebrow: convert(landmarks?.rightEyebrow),
            outerLips: convert(landmarks?.outerLips),
            innerLips: convert(landmarks?.innerLips),
            faceContour: convert(landmarks?.faceContour),
            nose: convert(landmarks?.nose)
        )
    }
}
