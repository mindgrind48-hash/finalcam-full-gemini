import Foundation
import simd

/// Exact Bradford chromatic adaptation and DNG `Camera RGB -> CIE XYZ D50 -> Display P3` 3×3 color matrix math.
public enum BradfordDNGColorMatrix {
    /// Standard Bradford chromatic adaptation matrix from CIE D50 to D65 (row-major).
    public static let bradfordD50toD65: simd_float3x3 = simd_float3x3(rows: [
        SIMD3<Float>(0.9555766, -0.0230393, 0.0631636),
        SIMD3<Float>(-0.0282895, 1.0099416, 0.0210077),
        SIMD3<Float>(0.0122982, -0.0204830, 1.3299098)
    ])

    /// CIE XYZ D65 to Linear Display P3 matrix (SMPTE EG 432-1 / Apple Display P3 primaries, row-major).
    public static let xyzD65toLinearDisplayP3: simd_float3x3 = simd_float3x3(rows: [
        SIMD3<Float>(2.4934969, -0.9313836, -0.4027108),
        SIMD3<Float>(-0.8294890, 1.7626641, 0.0236247),
        SIMD3<Float>(0.0358458, -0.0761724, 0.9568845)
    ])

    /// Combined CIE XYZ D50 -> Linear Display P3 transform (`xyzD65toLinearDisplayP3 * bradfordD50toD65`).
    public static let xyzD50toLinearDisplayP3: simd_float3x3 = xyzD65toLinearDisplayP3 * bradfordD50toD65

    /// Builds a row-major 3×3 `Camera RGB -> Linear Display P3` matrix from a 9-element row-major
    /// DNG `ForwardMatrix1` (already `Camera RGB -> XYZ D50`) or `ColorMatrix1` (`XYZ D50 -> Camera RGB`).
    public static func cameraToLinearDisplayP3(
        forwardMatrix1: [Float]? = nil,
        colorMatrix1: [Float]? = nil
    ) -> simd_float3x3 {
        if let fm = forwardMatrix1, fm.count == 9, fm.allSatisfy(\.isFinite) {
            let camToXYZD50 = matrixFromRowMajor9(fm)
            return xyzD50toLinearDisplayP3 * camToXYZD50
        }

        if let cm = colorMatrix1, cm.count == 9, cm.allSatisfy(\.isFinite) {
            let xyzD50ToCam = matrixFromRowMajor9(cm)
            if abs(xyzD50ToCam.determinant) > 1e-6 {
                let camToXYZD50 = xyzD50ToCam.inverse
                return xyzD50toLinearDisplayP3 * camToXYZD50
            }
        }

        // Safe fallback: identity in XYZ D50 mapped to Linear Display P3.
        return xyzD50toLinearDisplayP3
    }

    /// Applies a 3×3 color matrix to an RGB triplet and clamps negative out-of-gamut excursions cleanly.
    public static func transformRGB(
        _ rgb: SIMD3<Float>,
        matrix: simd_float3x3,
        clampNegative: Bool = true
    ) -> SIMD3<Float> {
        let out = matrix * rgb
        if clampNegative {
            return SIMD3<Float>(max(0.0, out.x), max(0.0, out.y), max(0.0, out.z))
        }
        return out
    }

    private static func matrixFromRowMajor9(_ values: [Float]) -> simd_float3x3 {
        simd_float3x3(rows: [
            SIMD3<Float>(values[0], values[1], values[2]),
            SIMD3<Float>(values[3], values[4], values[5]),
            SIMD3<Float>(values[6], values[7], values[8])
        ])
    }
}
