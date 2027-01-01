import CoreGraphics
import Foundation

/// Front-camera sensor resolution preset (runtime-verified against supportedMaxPhotoDimensions).
public enum FrontResolutionPreset: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case standard
    case mp18Square

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .standard: return "Auto MP"
        case .mp18Square: return "18 MP 1:1"
        }
    }
}

/// Dynamic framing aspect ratio supported by Smart Framing on square/wide front sensors.
public enum DynamicFramingAspect: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case portrait4x3
    case landscape4x3
    case square1x1
    case cinematic16x9

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .portrait4x3: return "3:4"
        case .landscape4x3: return "4:3"
        case .square1x1: return "1:1"
        case .cinematic16x9: return "16:9"
        }
    }

    public var mappedCropAspectRatio: CropAspectRatio {
        switch self {
        case .portrait4x3, .landscape4x3: return .fourByThree
        case .square1x1: return .square
        case .cinematic16x9: return .sixteenByNine
        }
    }
}

/// Smart Framing recommendation derived from detected subject/face group geometry.
public struct SmartFramingRecommendation: Sendable, Equatable, Codable {
    public let recommendedAspect: DynamicFramingAspect
    public let suggestedZoomMultiplier: Double
    public let subjectCount: Int
    public let reason: String

    public init(
        recommendedAspect: DynamicFramingAspect,
        suggestedZoomMultiplier: Double,
        subjectCount: Int,
        reason: String
    ) {
        self.recommendedAspect = recommendedAspect
        self.suggestedZoomMultiplier = min(max(suggestedZoomMultiplier, 0.5), 2.0)
        self.subjectCount = max(0, subjectCount)
        self.reason = reason
    }
}

/// Pure smart-framing evaluator for Center Stage / dynamic aspect switching without hardcoding device models.
public enum SmartFramingEvaluator {
    /// Evaluates normalized subject bounding boxes (`0...1`) to recommend portrait, square, or landscape framing.
    public static func recommendFraming(
        subjectBoundingBoxes: [CGRect],
        supportsSquareSensor: Bool
    ) -> SmartFramingRecommendation {
        guard !subjectBoundingBoxes.isEmpty else {
            return SmartFramingRecommendation(
                recommendedAspect: supportsSquareSensor ? .square1x1 : .portrait4x3,
                suggestedZoomMultiplier: 1.0,
                subjectCount: 0,
                reason: "No subjects detected; keeping default framing."
            )
        }

        let unionRect = subjectBoundingBoxes.dropFirst().reduce(subjectBoundingBoxes[0]) { $0.union($1) }
        let spanW = Double(unionRect.width)
        let spanH = Double(unionRect.height)

        if subjectBoundingBoxes.count >= 2 && spanW > spanH * 1.15 {
            return SmartFramingRecommendation(
                recommendedAspect: .landscape4x3,
                suggestedZoomMultiplier: spanW > 0.72 ? 0.75 : 0.9,
                subjectCount: subjectBoundingBoxes.count,
                reason: "Wide group detected — switching to landscape 4:3 framing."
            )
        }

        if supportsSquareSensor && abs(spanW - spanH) < 0.15 && subjectBoundingBoxes.count >= 2 {
            return SmartFramingRecommendation(
                recommendedAspect: .square1x1,
                suggestedZoomMultiplier: 0.85,
                subjectCount: subjectBoundingBoxes.count,
                reason: "Balanced multi-subject composition — 1:1 square framing fits all faces."
            )
        }

        return SmartFramingRecommendation(
            recommendedAspect: .portrait4x3,
            suggestedZoomMultiplier: 1.0,
            subjectCount: subjectBoundingBoxes.count,
            reason: "Single subject centered — portrait 3:4 framing."
        )
    }
}
