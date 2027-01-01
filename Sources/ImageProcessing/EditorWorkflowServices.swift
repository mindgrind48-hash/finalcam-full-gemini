import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import Observation

/// Decodes DNG/ProRAW bytes via `CIRAWFilter` when the user toggles Linear RAW edit source.
public enum LinearRAWDecoder {
    /// Attempts to decode `data` using `CIRAWFilter` in linear mode (`boostAmount = 0`).
    /// Falls back to standard `CIImage(data:)` when the bytes are not a RAW container.
    public static func decode(
        data: Data,
        useLinearRAW: Bool,
        exposureEV: Float = 0.0
    ) -> (image: CIImage?, didUseCIRAWFilter: Bool) {
        if useLinearRAW, let rawFilter = CIRAWFilter(imageData: data, identifierHint: nil) {
            rawFilter.exposure = exposureEV
            rawFilter.boostAmount = 0.0
            rawFilter.boostShadowAmount = 0.0
            if let out = rawFilter.outputImage {
                return (out, true)
            }
        }
        return (CIImage(data: data, options: [.applyOrientationProperty: true]), false)
    }
}

/// Shared main-actor clipboard for copying and pasting non-destructive `ImageEditRecipe` across gallery items.
@MainActor
@Observable
public final class EditRecipeClipboard {
    public static let shared = EditRecipeClipboard()

    public private(set) var copiedRecipe: ImageEditRecipe?

    public init() {}

    public var hasCopiedRecipe: Bool {
        copiedRecipe != nil
    }

    public func copy(_ recipe: ImageEditRecipe) {
        copiedRecipe = recipe.clamped()
    }

    public func paste() -> ImageEditRecipe? {
        copiedRecipe
    }

    public func clear() {
        copiedRecipe = nil
    }
}

/// Metadata & sharpness score for one frame inside a captured burst, powering the Burst Frame Picker.
public struct BurstFrameCandidate: Identifiable, Sendable, Equatable {
    public let id: Int
    public let frameIndex: Int
    public let evOffset: Float
    public let sharpnessScore: Double
    public let isRecommendedSharpest: Bool

    public init(
        frameIndex: Int,
        evOffset: Float,
        sharpnessScore: Double,
        isRecommendedSharpest: Bool = false
    ) {
        self.id = frameIndex
        self.frameIndex = frameIndex
        self.evOffset = evOffset
        self.sharpnessScore = max(0.0, sharpnessScore.isFinite ? sharpnessScore : 0.0)
        self.isRecommendedSharpest = isRecommendedSharpest
    }
}

/// Evaluates burst frame sharpness using spatial gradient variance so users can pick the sharpest
/// un-blinked reference frame and re-merge.
public enum BurstFramePickerEvaluator {
    /// Computes a deterministic Sobel/gradient sharpness metric on a single-channel luminance buffer.
    public static func sharpnessScore(luma: [Float], width: Int, height: Int) -> Double {
        guard width >= 3, height >= 3, luma.count == width * height else { return 0.0 }
        var sumSq: Double = 0.0
        var samples = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let gx = Double(luma[y * width + (x + 1)] - luma[y * width + (x - 1)])
                let gy = Double(luma[(y + 1) * width + x] - luma[(y - 1) * width + x])
                sumSq += gx * gx + gy * gy
                samples += 1
            }
        }
        return samples > 0 ? sumSq / Double(samples) : 0.0
    }

    /// Ranks burst frames by sharpness and flags the sharpest candidate as recommended.
    public static func evaluateCandidates(
        evOffsets: [Float],
        sharpnessScores: [Double]
    ) -> [BurstFrameCandidate] {
        let count = min(evOffsets.count, sharpnessScores.count)
        guard count > 0 else { return [] }
        let bestIdx = (0..<count).max(by: { sharpnessScores[$0] < sharpnessScores[$1] }) ?? 0
        return (0..<count).map { idx in
            BurstFrameCandidate(
                frameIndex: idx,
                evOffset: evOffsets[idx],
                sharpnessScore: sharpnessScores[idx],
                isRecommendedSharpest: idx == bestIdx
            )
        }
    }
}
