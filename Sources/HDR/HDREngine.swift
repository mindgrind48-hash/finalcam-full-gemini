/// Selectable merge recipes. Exposure values are EV offsets from the metered exposure.
enum HDREngine: String, CaseIterable, Identifiable {
    case apple = "Apple"
    case auto = "Auto"
    case burst = "HDR+ Burst"
    case deep = "Deep Stack"
    case bracket = "Max DR"
    case rescue = "Highlight Rescue"
    case night = "Night Stack"
    case water = "Water Smooth"
    case trails = "Light Trails"
    case select = "Pixel Select"

    var id: String { rawValue }

    var exposures: [Float] {
        switch self {
        case .apple, .auto: return []
        case .burst: return Array(repeating: -1.3, count: 6)
        case .deep: return Array(repeating: -0.7, count: 12)
        case .bracket: return [0, -2.5, 1.5]
        case .rescue: return [0, -2.5]
        case .night: return Array(repeating: 0, count: 10)
        case .water: return Array(repeating: 0, count: 16)
        case .trails: return Array(repeating: -1, count: 16)
        case .select: return [0, -2.5, 1.5]
        }
    }

    var shadowLift: Float { self == .night ? 1.35 : 1.0 }

    /// 0 = deghosted merge, 1 = plain average (keeps motion blur), 2 = brightest pixel,
    /// 3 = per pixel, take the longest exposure that is not clipped.
    var mergeMode: Float {
        switch self {
        case .water: return 1
        case .trails: return 2
        case .select: return 3
        default: return 0
        }
    }
}

/// FinalCam's own colour and tone looks. Phone makers do not publish their colour science,
/// so these are not copies of any vendor's rendering.
enum Look: String, CaseIterable, Identifiable {
    case natural = "Natural", vivid = "Vivid", soft = "Soft", rich = "Rich", warm = "Warm"
    var id: String { rawValue }

    /// compression of large-scale contrast, local detail, saturation, warmth
    var parameters: (compression: Float, detail: Float, saturation: Float, warmth: Float) {
        switch self {
        case .natural: return (0.75, 1.0, 1.0, 0)
        case .vivid: return (0.68, 1.15, 1.18, 0.01)
        case .soft: return (0.65, 0.9, 0.95, 0.02)
        case .rich: return (0.88, 1.1, 1.08, 0)
        case .warm: return (0.75, 1.0, 1.05, 0.05)
        }
    }
}

/// Published highlight curves. `filmic` is Hable's curve; `logistic` is a Reinhard-style log-logistic.
enum ToneMapper: String, CaseIterable, Identifiable {
    case natural = "Natural curve", filmic = "Filmic", logistic = "Log-logistic"
    var id: String { rawValue }
    var shaderIndex: Float { self == .natural ? 0 : (self == .filmic ? 1 : 2) }
}
