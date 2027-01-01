import Foundation

/// Curated, restrained DSLR-inspired processing presets that populate `ImageEditRecipe`
/// non-destructively without mutating original captures.
public enum ProcessingPreset: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case natural
    case crispDetail
    case softPortrait
    case filmicNeutral

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .natural: return "Natural"
        case .crispDetail: return "Crisp"
        case .softPortrait: return "Portrait"
        case .filmicNeutral: return "Filmic"
        }
    }

    public var recipe: ImageEditRecipe {
        switch self {
        case .natural:
            return .identity
        case .crispDetail:
            return ImageEditRecipe(
                exposureEV: 0.0,
                highlights: -0.15,
                shadows: 0.12,
                contrast: 1.06,
                vibrance: 0.10,
                sharpening: 0.30,
                noiseReduction: 0.12,
                filmGrain: 0.0,
                skinSmoothing: 0.0,
                textureProtection: 0.90
            )
        case .softPortrait:
            return ImageEditRecipe(
                exposureEV: 0.05,
                highlights: -0.20,
                shadows: 0.18,
                contrast: 1.02,
                vibrance: 0.06,
                warmthKelvinShift: 150.0,
                sharpening: 0.15,
                noiseReduction: 0.20,
                filmGrain: 0.08,
                skinSmoothing: 0.28,
                textureProtection: 0.85
            )
        case .filmicNeutral:
            return ImageEditRecipe(
                exposureEV: -0.05,
                highlights: -0.25,
                shadows: 0.10,
                contrast: 1.08,
                vibrance: -0.05,
                warmthKelvinShift: 100.0,
                sharpening: 0.12,
                noiseReduction: 0.10,
                filmGrain: 0.22,
                skinSmoothing: 0.0,
                textureProtection: 0.90
            )
        }
    }
}
