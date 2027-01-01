import Foundation

/// Eight physically configurable optical bokeh PSF profiles modeled after classic photographic and cinema lenses.
public enum OpticalBokehProfile: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    case planar = "planar"
    case sonnar = "sonnar"
    case biotarSwirl = "biotar_swirl"
    case distagonHexagonal = "distagon_hexagonal"
    case bSpeedTriangular = "b_speed_triangular"
    case cinematicOval = "cinematic_oval"
    case cineFlareAnamorphic = "cine_flare_anamorphic"
    case mirotarMirrorRing = "mirotar_mirror_ring"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .planar: return "Planar"
        case .sonnar: return "Sonnar"
        case .biotarSwirl: return "Biotar Swirl"
        case .distagonHexagonal: return "Distagon Hex"
        case .bSpeedTriangular: return "B-Speed Tri"
        case .cinematicOval: return "Cinematic Oval"
        case .cineFlareAnamorphic: return "Cine-Flare"
        case .mirotarMirrorRing: return "Mirotar Ring"
        }
    }

    public var opticalSummary: String {
        switch self {
        case .planar: return "Classic circular double-Gauss disc"
        case .sonnar: return "Creamy center-weighted apodized disc"
        case .biotarSwirl: return "Tangential cat's-eye optical swirl"
        case .distagonHexagonal: return "6-blade hexagonal aperture PSF"
        case .bSpeedTriangular: return "3-blade rounded-triangle cinema iris"
        case .cinematicOval: return "2.0x vertical anamorphic oval"
        case .cineFlareAnamorphic: return "Anamorphic oval + horizontal specular streak"
        case .mirotarMirrorRing: return "Catadioptric annular mirror-ring PSF"
        }
    }

    /// Integer profile index matching `OpticalBokehKernels.metal`.
    public var shaderProfileIndex: UInt32 {
        switch self {
        case .planar: return 0
        case .sonnar: return 1
        case .biotarSwirl: return 2
        case .distagonHexagonal: return 3
        case .bSpeedTriangular: return 4
        case .cinematicOval: return 5
        case .cineFlareAnamorphic: return 6
        case .mirotarMirrorRing: return 7
        }
    }

    /// Returns the default physically configured PSF parameters for this optical profile.
    public var defaultPSFParameters: OpticalBokehPSFParameters {
        switch self {
        case .planar:
            return OpticalBokehPSFParameters(
                profile: .planar,
                bladeCount: 0,
                bladeCurvature: 1.0,
                anamorphicSqueeze: 1.0,
                apodizationPower: 0.25,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: 0.0
            )
        case .sonnar:
            return OpticalBokehPSFParameters(
                profile: .sonnar,
                bladeCount: 0,
                bladeCurvature: 1.0,
                anamorphicSqueeze: 1.0,
                apodizationPower: 1.85,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: 0.0
            )
        case .biotarSwirl:
            return OpticalBokehPSFParameters(
                profile: .biotarSwirl,
                bladeCount: 0,
                bladeCurvature: 1.0,
                anamorphicSqueeze: 1.0,
                apodizationPower: 0.30,
                swirlStrength: 0.72,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: 0.0
            )
        case .distagonHexagonal:
            return OpticalBokehPSFParameters(
                profile: .distagonHexagonal,
                bladeCount: 6,
                bladeCurvature: 0.14,
                anamorphicSqueeze: 1.0,
                apodizationPower: 0.20,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: Float.pi / 6.0
            )
        case .bSpeedTriangular:
            return OpticalBokehPSFParameters(
                profile: .bSpeedTriangular,
                bladeCount: 3,
                bladeCurvature: 0.28,
                anamorphicSqueeze: 1.0,
                apodizationPower: 0.22,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: -Float.pi / 2.0
            )
        case .cinematicOval:
            return OpticalBokehPSFParameters(
                profile: .cinematicOval,
                bladeCount: 0,
                bladeCurvature: 1.0,
                anamorphicSqueeze: 2.0,
                apodizationPower: 0.35,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: 0.0
            )
        case .cineFlareAnamorphic:
            return OpticalBokehPSFParameters(
                profile: .cineFlareAnamorphic,
                bladeCount: 0,
                bladeCurvature: 1.0,
                anamorphicSqueeze: 1.85,
                apodizationPower: 0.30,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.0,
                flareStreakStrength: 0.65,
                flareThreshold: 0.72,
                apertureRotationRadians: 0.0
            )
        case .mirotarMirrorRing:
            return OpticalBokehPSFParameters(
                profile: .mirotarMirrorRing,
                bladeCount: 0,
                bladeCurvature: 1.0,
                anamorphicSqueeze: 1.0,
                apodizationPower: 0.15,
                swirlStrength: 0.0,
                centralObstructionRatio: 0.54,
                flareStreakStrength: 0.0,
                flareThreshold: 0.85,
                apertureRotationRadians: 0.0
            )
        }
    }
}

/// Physically configurable Point Spread Function (PSF) optical parameters.
public struct OpticalBokehPSFParameters: Sendable, Equatable, Codable, Hashable {
    public var profile: OpticalBokehProfile
    public var bladeCount: Int
    public var bladeCurvature: Float
    public var anamorphicSqueeze: Float
    public var apodizationPower: Float
    public var swirlStrength: Float
    public var centralObstructionRatio: Float
    public var flareStreakStrength: Float
    public var flareThreshold: Float
    public var apertureRotationRadians: Float

    public init(
        profile: OpticalBokehProfile,
        bladeCount: Int = 0,
        bladeCurvature: Float = 1.0,
        anamorphicSqueeze: Float = 1.0,
        apodizationPower: Float = 0.25,
        swirlStrength: Float = 0.0,
        centralObstructionRatio: Float = 0.0,
        flareStreakStrength: Float = 0.0,
        flareThreshold: Float = 0.85,
        apertureRotationRadians: Float = 0.0
    ) {
        self.profile = profile
        self.bladeCount = min(max(bladeCount, 0), 12)
        self.bladeCurvature = min(max(bladeCurvature.isFinite ? bladeCurvature : 1.0, 0.0), 1.0)
        self.anamorphicSqueeze = min(max(anamorphicSqueeze.isFinite ? anamorphicSqueeze : 1.0, 1.0), 2.5)
        self.apodizationPower = min(max(apodizationPower.isFinite ? apodizationPower : 0.25, 0.0), 4.0)
        self.swirlStrength = min(max(swirlStrength.isFinite ? swirlStrength : 0.0, 0.0), 1.0)
        self.centralObstructionRatio = min(max(centralObstructionRatio.isFinite ? centralObstructionRatio : 0.0, 0.0), 0.85)
        self.flareStreakStrength = min(max(flareStreakStrength.isFinite ? flareStreakStrength : 0.0, 0.0), 1.5)
        self.flareThreshold = min(max(flareThreshold.isFinite ? flareThreshold : 0.85, 0.2), 1.0)
        self.apertureRotationRadians = apertureRotationRadians.isFinite ? apertureRotationRadians : 0.0
    }
}

/// CPU/reference PSF evaluator mirroring `OpticalBokehKernels.metal` for exact parity and kernel diagnostics.
public struct OpticalBokehPSFGenerator: Sendable {
    public init() {}

    /// Evaluates the unnormalized aperture transmission weight at pupil coordinate `(u, v)` in `[-1, 1]^2`
    /// for a pixel located at normalized frame coordinate `(frameX, frameY)` in `[0, 1]^2`.
    public func evaluatePSFWeight(
        u: Float,
        v: Float,
        frameX: Float,
        frameY: Float,
        parameters: OpticalBokehPSFParameters
    ) -> Float {
        var pu = u
        let pv = v

        // 1. Anamorphic vertical oval squeeze (Cinematic Oval & Cine-Flare Anamorphic)
        if parameters.anamorphicSqueeze > 1.001 {
            pu *= parameters.anamorphicSqueeze
        }

        // 2. Biotar tangential cat's-eye optical vignetting swirl
        if parameters.swirlStrength > 0.001 {
            let fx = (frameX - 0.5) * 2.0
            let fy = (frameY - 0.5) * 2.0
            let radialDist = min(sqrt(fx * fx + fy * fy), 1.41421356)
            if radialDist > 0.01 {
                let cosT = fx / radialDist
                let sinT = fy / radialDist
                // Project pupil point into radial (along frame vector) and tangential axes
                let pRadial = pu * cosT + pv * sinT
                let pTangential = -pu * sinT + pv * cosT
                let compression = 1.0 + parameters.swirlStrength * radialDist * 0.85
                let stretchedRadial = pRadial * compression
                // Cat's-eye dual-circle pupil clipping offset
                let catEyeShift = parameters.swirlStrength * radialDist * 0.32
                let d1 = sqrt((stretchedRadial - catEyeShift) * (stretchedRadial - catEyeShift) + pTangential * pTangential)
                let d2 = sqrt((stretchedRadial + catEyeShift) * (stretchedRadial + catEyeShift) + pTangential * pTangential)
                let effR = max(d1, d2)
                let edge = smoothstep(1.02, 0.86, effR)
                return edge * pow(max(1.0 - effR * effR * 0.35, 0.0), parameters.apodizationPower)
            }
        }

        let r = sqrt(pu * pu + pv * pv)

        // 3. Mirotar catadioptric annular mirror-ring PSF (central obstruction)
        if parameters.centralObstructionRatio > 0.05 {
            let inner = parameters.centralObstructionRatio
            let outerMask = smoothstep(1.02, 0.88, r)
            let innerMask = smoothstep(inner - 0.06, inner + 0.08, r)
            let ringCenter = 0.5 * (inner + 1.0)
            let ringBoost = 0.85 + 0.35 * exp(-pow((r - ringCenter) / 0.14, 2.0))
            return outerMask * innerMask * ringBoost
        }

        // 4. Polygonal iris boundary (Distagon 6-blade hex, B-Speed 3-blade triangle)
        var maxBoundaryRadius: Float = 1.0
        if parameters.bladeCount >= 3 {
            let n = Float(parameters.bladeCount)
            let angle = atan2(pv, pu) - parameters.apertureRotationRadians
            let sector = (2.0 * Float.pi) / n
            let localAngle = abs(fmod(abs(angle) + sector * 0.5, sector) - sector * 0.5)
            let polyRadius = cos(sector * 0.5) / max(cos(localAngle), 0.15)
            maxBoundaryRadius = polyRadius * (1.0 - parameters.bladeCurvature) + 1.0 * parameters.bladeCurvature
        }

        let normalizedR = r / max(maxBoundaryRadius, 0.1)
        let boundaryMask = smoothstep(1.03, 0.86, normalizedR)
        if boundaryMask <= 0.0 {
            return 0.0
        }

        // 5. Apodization falloff (Planar ~ uniform disc vs. Sonnar creamy Gaussian-like center weight)
        let apod = pow(max(1.0 - min(normalizedR * normalizedR, 1.0) * 0.72, 0.05), parameters.apodizationPower)
        return boundaryMask * apod
    }

    /// Generates a normalized `size x size` 2D PSF kernel (sum = 1.0) for inspection, UI preview, or unit testing.
    public func generateNormalizedKernel(
        size: Int,
        frameNormalizedX: Float = 0.5,
        frameNormalizedY: Float = 0.5,
        parameters: OpticalBokehPSFParameters
    ) -> [Float] {
        let dim = max(size | 1, 3)
        let half = Float(dim / 2)
        var kernel = [Float](repeating: 0.0, count: dim * dim)
        var total: Float = 0.0

        for y in 0..<dim {
            let v = (Float(y) - half) / max(half, 1.0)
            for x in 0..<dim {
                let u = (Float(x) - half) / max(half, 1.0)
                let w = evaluatePSFWeight(
                    u: u,
                    v: v,
                    frameX: frameNormalizedX,
                    frameY: frameNormalizedY,
                    parameters: parameters
                )
                kernel[y * dim + x] = w
                total += w
            }
        }

        if total > 1e-6 {
            for i in 0..<kernel.count {
                kernel[i] /= total
            }
        } else {
            kernel[(dim / 2) * dim + (dim / 2)] = 1.0
        }
        return kernel
    }

    private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let denom = edge1 - edge0
        guard abs(denom) > 1e-6 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(max((x - edge0) / denom, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }
}
