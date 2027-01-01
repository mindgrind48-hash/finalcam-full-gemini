@preconcurrency import CoreImage
import CoreGraphics
import Foundation

/// 9 built-in analytic film stock looks plus custom `.cube` 3D LUT support.
public enum FilmLookPreset: String, CaseIterable, Sendable, Equatable, Codable, Hashable, Identifiable {
    case none
    case gold200
    case portraitSoft
    case jade400
    case cineAmber
    case silverBleach
    case monoClassic
    case monoRed
    case monoOrange
    case customCube

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .gold200: return "Gold 200"
        case .portraitSoft: return "Portrait Soft"
        case .jade400: return "Jade 400"
        case .cineAmber: return "Cine Amber"
        case .silverBleach: return "Silver Bleach"
        case .monoClassic: return "Mono Classic"
        case .monoRed: return "Mono Red"
        case .monoOrange: return "Mono Orange"
        case .customCube: return "Custom .cube"
        }
    }

    public static var builtInLooks: [FilmLookPreset] {
        allCases.filter { $0 != .customCube }
    }
}

/// Non-destructive film look and warm highlight halation parameters stored in `ImageEditRecipe`.
public struct FilmLookParameters: Sendable, Equatable, Codable, Hashable {
    public var preset: FilmLookPreset
    public var intensity: Double          // 0.0 ... 1.0
    public var halationStrength: Double   // 0.0 ... 1.0
    public var customLUTName: String?

    public init(
        preset: FilmLookPreset = .none,
        intensity: Double = 0.85,
        halationStrength: Double = 0.0,
        customLUTName: String? = nil
    ) {
        self.preset = preset
        self.intensity = min(max(intensity.isFinite ? intensity : 0.85, 0.0), 1.0)
        self.halationStrength = min(max(halationStrength.isFinite ? halationStrength : 0.0, 0.0), 1.0)
        self.customLUTName = customLUTName
    }

    public var isEffectivelyActive: Bool {
        (preset != .none && intensity >= 0.01) || halationStrength >= 0.01
    }
}

/// Parsed Adobe `.cube` 3D LUT ready for `CIColorCubeWithColorSpace`.
public struct ParsedCubeLUT: Sendable, Equatable {
    public let title: String
    public let dimension: Int
    public let domainMin: (Float, Float, Float)
    public let domainMax: (Float, Float, Float)
    public let cubeData: Data

    public static func == (lhs: ParsedCubeLUT, rhs: ParsedCubeLUT) -> Bool {
        lhs.title == rhs.title
        && lhs.dimension == rhs.dimension
        && lhs.domainMin.0 == rhs.domainMin.0
        && lhs.domainMin.1 == rhs.domainMin.1
        && lhs.domainMin.2 == rhs.domainMin.2
        && lhs.domainMax.0 == rhs.domainMax.0
        && lhs.domainMax.1 == rhs.domainMax.1
        && lhs.domainMax.2 == rhs.domainMax.2
        && lhs.cubeData == rhs.cubeData
    }

    /// Parses standard Adobe `.cube` 3D LUT text (`LUT_3D_SIZE`, `DOMAIN_MIN`, `DOMAIN_MAX`, RGB float rows).
    public static func parse(cubeText: String, fallbackTitle: String = "Custom LUT") -> ParsedCubeLUT? {
        var title = fallbackTitle
        var dimension = 0
        var dMin: (Float, Float, Float) = (0, 0, 0)
        var dMax: (Float, Float, Float) = (1, 1, 1)
        var floats: [Float] = []

        for rawLine in cubeText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.uppercased().hasPrefix("TITLE") {
                let rest = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                if !rest.isEmpty { title = rest }
                continue
            }
            if line.uppercased().hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, let n = Int(parts[1]), n >= 2, n <= 65 {
                    dimension = n
                    floats.reserveCapacity(n * n * n * 4)
                }
                continue
            }
            if line.uppercased().hasPrefix("DOMAIN_MIN") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 4, let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                    dMin = (r, g, b)
                }
                continue
            }
            if line.uppercased().hasPrefix("DOMAIN_MAX") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 4, let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                    dMax = (r, g, b)
                }
                continue
            }

            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                let nr = normalize(r, minV: dMin.0, maxV: dMax.0)
                let ng = normalize(g, minV: dMin.1, maxV: dMax.1)
                let nb = normalize(b, minV: dMin.2, maxV: dMax.2)
                floats.append(nr)
                floats.append(ng)
                floats.append(nb)
                floats.append(1.0)
            }
        }

        let expectedEntries = dimension * dimension * dimension
        guard dimension >= 2, floats.count == expectedEntries * 4 else { return nil }

        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return ParsedCubeLUT(
            title: title,
            dimension: dimension,
            domainMin: dMin,
            domainMax: dMax,
            cubeData: data
        )
    }

    private static func normalize(_ v: Float, minV: Float, maxV: Float) -> Float {
        let span = maxV - minV
        guard span > 1e-6 else { return min(max(v, 0.0), 1.0) }
        return min(max((v - minV) / span, 0.0), 1.0)
    }
}

/// Core Image film look renderer supporting 9 analytic 17³ 3D LUTs, custom `.cube` LUTs,
/// and warm highlight halation bloom.
public enum FilmLookEngine {
    public static let analyticCubeDimension: Int = 17

    /// Generates an analytic 17³ RGBA Float32 LUT cube for any built-in `FilmLookPreset`.
    public static func buildAnalyticCubeData(for preset: FilmLookPreset) -> Data {
        let n = analyticCubeDimension
        var data = [Float]()
        data.reserveCapacity(n * n * n * 4)
        let inv = 1.0 / Float(n - 1)

        // Core Image CIColorCube expects B slowest, G middle, R fastest.
        for bi in 0..<n {
            let b = Float(bi) * inv
            for gi in 0..<n {
                let g = Float(gi) * inv
                for ri in 0..<n {
                    let r = Float(ri) * inv
                    let (or, og, ob) = transformRGB(r: r, g: g, b: b, preset: preset)
                    data.append(min(max(or, 0.0), 1.0))
                    data.append(min(max(og, 0.0), 1.0))
                    data.append(min(max(ob, 0.0), 1.0))
                    data.append(1.0)
                }
            }
        }
        return data.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Applies the selected film look (blended by `intensity`) and optional warm highlight halation to `image`.
    public static func apply(
        to image: CIImage,
        parameters: FilmLookParameters,
        customLUT: ParsedCubeLUT? = nil
    ) -> CIImage {
        guard parameters.isEffectivelyActive else { return image }
        let extent = image.extent
        var current = image

        // 1. 3D Color Cube Look
        if parameters.preset != .none && parameters.intensity >= 0.01 {
            let cubeData: Data?
            let cubeDim: Int
            if parameters.preset == .customCube, let customLUT {
                cubeData = customLUT.cubeData
                cubeDim = customLUT.dimension
            } else if parameters.preset != .customCube {
                cubeData = buildAnalyticCubeData(for: parameters.preset)
                cubeDim = analyticCubeDimension
            } else {
                cubeData = nil
                cubeDim = 0
            }

            if let cubeData, cubeDim >= 2,
               let filter = CIFilter(name: "CIColorCubeWithColorSpace") {
                filter.setValue(current, forKey: kCIInputImageKey)
                filter.setValue(cubeDim, forKey: "inputCubeDimension")
                filter.setValue(cubeData, forKey: "inputCubeData")
                filter.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
                if let graded = filter.outputImage?.cropped(to: extent) {
                    if parameters.intensity >= 0.99 {
                        current = graded
                    } else {
                        let dissolve = CIFilter(name: "CIDissolveTransition")
                        dissolve?.setValue(current, forKey: kCIInputImageKey)
                        dissolve?.setValue(graded, forKey: kCIInputTargetImageKey)
                        dissolve?.setValue(Float(parameters.intensity), forKey: kCIInputTimeKey)
                        if let blended = dissolve?.outputImage?.cropped(to: extent) {
                            current = blended
                        }
                    }
                }
            }
        }

        // 2. Warm Highlight Halation Bloom
        if parameters.halationStrength >= 0.01 {
            let strength = Float(parameters.halationStrength)
            // Extract bright highlights (> ~0.78) and tint warm red-orange
            let thresholded = current.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 2.2, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.75, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.2, w: 0),
                "inputBiasVector": CIVector(x: -1.65, y: -0.60, z: -0.18, w: 0)
            ])
            let clampedHighlight = thresholded.applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
            ])
            let blurred = clampedHighlight
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 12.0 * Double(strength) + 4.0])
                .cropped(to: extent)
            let scaledBloom = blurred.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(0.45 * strength), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(0.20 * strength), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(0.08 * strength), w: 0)
            ])
            current = scaledBloom
                .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: current])
                .cropped(to: extent)
        }

        return current
    }

    private static func transformRGB(r: Float, g: Float, b: Float, preset: FilmLookPreset) -> (Float, Float, Float) {
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        switch preset {
        case .none, .customCube:
            return (r, g, b)
        case .gold200:
            // Warm golden highlights, gentle lifted shadows
            let nr = powf(r, 0.94) * 1.05 + 0.015
            let ng = powf(g, 0.97) * 1.01 + 0.010
            let nb = powf(b, 1.05) * 0.92 + 0.020
            return (nr, ng, nb)
        case .portraitSoft:
            // Smooth pastel roll-off with flattering neutral-warm skin tones
            let sat: Float = 0.90
            let nr = luma + (r - luma) * sat + 0.012
            let ng = luma + (g - luma) * sat + 0.008
            let nb = luma + (b - luma) * sat + 0.010
            return (nr * 0.98 + 0.015, ng * 0.98 + 0.015, nb * 0.97 + 0.015)
        case .jade400:
            // Cool emerald shadows, crisp neutral highlights
            let nr = r * 0.96 + 0.005
            let ng = powf(g, 0.95) * 1.03 + 0.012
            let nb = b * 1.02 + 0.015
            return (nr, ng, nb)
        case .cineAmber:
            // Teal shadows + warm amber highlights split-tone
            let shadowWeight = max(0.0, 1.0 - luma * 1.4)
            let highWeight = max(0.0, luma * 1.3 - 0.3)
            let nr = r + highWeight * 0.08 - shadowWeight * 0.03
            let ng = g + highWeight * 0.03 + shadowWeight * 0.02
            let nb = b - highWeight * 0.07 + shadowWeight * 0.06
            return (nr, ng, nb)
        case .silverBleach:
            // Desaturated high-contrast bleach-bypass look
            let sat: Float = 0.45
            let sr = luma + (r - luma) * sat
            let sg = luma + (g - luma) * sat
            let sb = luma + (b - luma) * sat
            let cr = smoothContrast(sr, strength: 1.28)
            let cg = smoothContrast(sg, strength: 1.28)
            let cb = smoothContrast(sb, strength: 1.28)
            return (cr, cg, cb)
        case .monoClassic:
            let y = smoothContrast(luma, strength: 1.15)
            return (y, y, y)
        case .monoRed:
            // Red-filter B&W (darkens blue skies, brightens skin/foliage)
            let y = smoothContrast(0.58 * r + 0.32 * g + 0.10 * b, strength: 1.22)
            return (y, y, y)
        case .monoOrange:
            // Orange-filter B&W (balanced architectural contrast)
            let y = smoothContrast(0.45 * r + 0.42 * g + 0.13 * b, strength: 1.18)
            return (y, y, y)
        }
    }

    private static func smoothContrast(_ v: Float, strength: Float) -> Float {
        let centered = (v - 0.5) * strength + 0.5
        return min(max(centered, 0.0), 1.0)
    }
}
