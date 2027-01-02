@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import ImageIO

/// Lossless extracted depth or disparity map from `AVDepthData` (stride-normalized IEEE-754 Float32).
public struct CapturedDepthMap: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let isDisparity: Bool
    public let isFiltered: Bool
    public let isAbsoluteAccuracy: Bool
    public let values: [Float]
    public let minFiniteValue: Float
    public let maxFiniteValue: Float

    public init(
        width: Int,
        height: Int,
        isDisparity: Bool,
        isFiltered: Bool,
        isAbsoluteAccuracy: Bool,
        values: [Float]
    ) {
        self.width = width
        self.height = height
        self.isDisparity = isDisparity
        self.isFiltered = isFiltered
        self.isAbsoluteAccuracy = isAbsoluteAccuracy
        self.values = values

        var lo = Float.greatestFiniteMagnitude
        var hi = -Float.greatestFiniteMagnitude
        var found = false
        for v in values where v.isFinite {
            lo = min(lo, v)
            hi = max(hi, v)
            found = true
        }
        self.minFiniteValue = found ? lo : 0.0
        self.maxFiniteValue = found ? hi : 0.0
    }

    /// Returns depth values in meters (larger = farther), converting inverse-meter disparity maps cleanly.
    public func depthValuesInMeters() -> [Float] {
        guard isDisparity else { return values }
        return values.map { disp in
            guard disp.isFinite, disp > 1e-4 else { return 0.0 }
            return min(1.0 / disp, 100.0)
        }
    }
}

/// Lossless extracted 8-bit matte plane (`AVPortraitEffectsMatte` or `AVSemanticSegmentationMatte`).
public struct CapturedMattePlane: Sendable, Equatable {
    public let kind: SemanticMatteKind
    public let width: Int
    public let height: Int
    public let alphaBytes: [UInt8]

    public init(kind: SemanticMatteKind, width: Int, height: Int, alphaBytes: [UInt8]) {
        self.kind = kind
        self.width = width
        self.height = height
        self.alphaBytes = alphaBytes
    }
}

/// Complete native depth and matte payload extracted from an `AVCapturePhoto`.
public struct CapturedDepthPayload: Sendable, Equatable {
    public let depthMap: CapturedDepthMap?
    public let portraitEffectsMatte: CapturedMattePlane?
    public let semanticMattes: [CapturedMattePlane]

    public init(
        depthMap: CapturedDepthMap?,
        portraitEffectsMatte: CapturedMattePlane?,
        semanticMattes: [CapturedMattePlane]
    ) {
        self.depthMap = depthMap
        self.portraitEffectsMatte = portraitEffectsMatte
        self.semanticMattes = semanticMattes
    }

    public var isEmpty: Bool {
        depthMap == nil && portraitEffectsMatte == nil && semanticMattes.isEmpty
    }
}

/// Extracts `AVDepthData`, `AVPortraitEffectsMatte`, and `AVSemanticSegmentationMatte`
/// from `AVCapturePhoto` using EXIF-orientation alignment and stride-aware `CVPixelBuffer` locking.
public struct DepthCaptureExtractor: Sendable {
    public init() {}

    /// Extracts all available native depth and matte planes from a captured `AVCapturePhoto`,
    /// applying the photo's EXIF orientation so depth and mattes align with the displayed RGB photo.
    public func extract(from photo: AVCapturePhoto) -> CapturedDepthPayload {
        let exifOrientation: CGImagePropertyOrientation? = {
            if let raw = photo.metadata[kCGImagePropertyOrientation as String] as? UInt32 {
                return CGImagePropertyOrientation(rawValue: raw)
            }
            if let rawInt = photo.metadata[kCGImagePropertyOrientation as String] as? Int,
               rawInt >= 1, rawInt <= 8 {
                return CGImagePropertyOrientation(rawValue: UInt32(rawInt))
            }
            return nil
        }()

        let depthMap = photo.depthData.flatMap {
            Self.extractDepthMap(from: $0, exifOrientation: exifOrientation)
        }
        let portraitMatte = photo.portraitEffectsMatte.flatMap { matte -> CapturedMattePlane? in
            let oriented = exifOrientation.map { matte.applyingExifOrientation($0) } ?? matte
            return Self.extractMattePlane(from: oriented.mattingImage, kind: .portraitEffects)
        }

        let semanticKinds: [SemanticMatteKind] = [.hair, .skin, .teeth, .glasses]
        var semanticMattes: [CapturedMattePlane] = []
        for kind in semanticKinds {
            guard let avType = kind.avMatteType,
                  let matte = photo.semanticSegmentationMatte(for: avType) else {
                continue
            }
            let oriented = exifOrientation.map { matte.applyingExifOrientation($0) } ?? matte
            guard let plane = Self.extractMattePlane(from: oriented.mattingImage, kind: kind) else {
                continue
            }
            semanticMattes.append(plane)
        }

        return CapturedDepthPayload(
            depthMap: depthMap,
            portraitEffectsMatte: portraitMatte,
            semanticMattes: semanticMattes
        )
    }

    /// Converts `AVDepthData` to Float32 disparity (or depth), applies optional EXIF orientation,
    /// and reads every row respecting `bytesPerRow`.
    public static func extractDepthMap(
        from rawDepthData: AVDepthData,
        exifOrientation: CGImagePropertyOrientation? = nil
    ) -> CapturedDepthMap? {
        let orientedDepth = exifOrientation.map { rawDepthData.applyingExifOrientation($0) } ?? rawDepthData

        let targetType: OSType
        let isDisparity: Bool
        switch orientedDepth.depthDataType {
        case kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DisparityFloat32:
            targetType = kCVPixelFormatType_DisparityFloat32
            isDisparity = true
        default:
            targetType = kCVPixelFormatType_DepthFloat32
            isDisparity = false
        }

        let converted = orientedDepth.converting(toDepthDataType: targetType)
        let buffer = converted.depthDataMap
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let baseAddr = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var values = [Float](repeating: 0.0, count: width * height)

        for y in 0..<height {
            let rowPtr = baseAddr.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
            for x in 0..<width {
                let v = rowPtr[x]
                values[y * width + x] = v.isFinite ? v : 0.0
            }
        }

        return CapturedDepthMap(
            width: width,
            height: height,
            isDisparity: isDisparity,
            isFiltered: converted.isDepthDataFiltered,
            isAbsoluteAccuracy: converted.depthDataAccuracy == .absolute,
            values: values
        )
    }

    /// Reads an 8-bit single-component matte `CVPixelBuffer` respecting `bytesPerRow`.
    public static func extractMattePlane(
        from pixelBuffer: CVPixelBuffer,
        kind: SemanticMatteKind
    ) -> CapturedMattePlane? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_OneComponent8 else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        var bytes = [UInt8](repeating: 0, count: width * height)

        for y in 0..<height {
            let rowPtr = baseAddr.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                bytes[y * width + x] = rowPtr[x]
            }
        }

        return CapturedMattePlane(kind: kind, width: width, height: height, alphaBytes: bytes)
    }
}
