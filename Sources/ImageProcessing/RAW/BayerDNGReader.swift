import CoreGraphics
import Foundation
import ImageIO

/// Validated Bayer DNG reader, metadata parser, and 14-bit / 16-bit Bayer unpacker.
/// Rejects non-Bayer or unsupported inputs explicitly rather than fabricating RAW output.
public struct BayerDNGReader: Sendable {
    public init() {}

    /// Parses DNG/TIFF metadata via `ImageIO` without modifying the original source bytes.
    public func readMetadata(from dngData: Data) throws -> BayerRAWMetadata {
        guard !dngData.isEmpty else {
            throw BayerRAWError.truncatedData
        }
        guard let source = CGImageSourceCreateWithData(dngData as CFData, nil) else {
            throw BayerRAWError.unreadableImageSource
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw BayerRAWError.notBayerDNG(reason: "Missing image properties dictionary.")
        }

        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else {
            throw BayerRAWError.invalidDimensions(width: width, height: height)
        }

        let dngDict = props[kCGImagePropertyDNGDictionary] as? [CFString: Any]
        let tiffDict = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exifDict = props[kCGImagePropertyExifDictionary] as? [CFString: Any]

        // Validate bit depth (defaulting to 14 if DNG metadata omits depth but depth tag exists)
        let rawDepth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue
            ?? (dngDict?["BitsPerSample" as CFString] as? NSNumber)?.intValue
            ?? 16
        guard let bitDepth = BayerBitDepth(rawValue: rawDepth) else {
            throw BayerRAWError.unsupportedBitDepth(rawDepth)
        }

        // Parse CFA pattern from DNG dictionary if present; reject explicitly unsupported patterns.
        let cfaPattern: BayerCFAPattern
        if let patternArray = dngDict?["CFAPattern" as CFString] as? [NSNumber] {
            let bytes = patternArray.map { $0.uint8Value }
            if bytes.count == 16 {
                // 4x4 Quad-Bayer CFA pattern detected
                let collapsed: [UInt8] = [bytes[0], bytes[2], bytes[8], bytes[10]]
                guard let parsed = BayerCFAPattern.fromDNGPatternBytes(collapsed) else {
                    throw BayerRAWError.unsupportedCFAPattern(bytes)
                }
                cfaPattern = parsed
            } else {
                guard let parsed = BayerCFAPattern.fromDNGPatternBytes(bytes) else {
                    throw BayerRAWError.unsupportedCFAPattern(bytes)
                }
                cfaPattern = parsed
            }
        } else {
            // Do NOT silently guess RGGB when CFAPattern is absent; require explicit CFAPattern metadata.
            let uti = CGImageSourceGetType(source) as String? ?? ""
            let isDNGUTI = uti.lowercased().contains("dng") || uti.lowercased().contains("raw")
            if !isDNGUTI && dngDict == nil {
                throw BayerRAWError.notBayerDNG(reason: "Container UTI '\(uti)' does not declare DNG/RAW metadata.")
            }
            throw BayerRAWError.notBayerDNG(reason: "DNG metadata is missing required CFAPattern tag; refusing to guess RGGB.")
        }

        let isQuadBayer: Bool = {
            guard let patternArray = dngDict?["CFAPattern" as CFString] as? [NSNumber] else {
                return false
            }
            return patternArray.count == 16
        }()

        let blackLevel = Self.parseFloat(dngDict?[kCGImagePropertyDNGBlackLevel]) ?? 0.0
        let whiteLevel = Self.parseFloat(dngDict?[kCGImagePropertyDNGWhiteLevel]) ?? bitDepth.maxIntegerValue
        let (gainR, gainG, gainB) = Self.parseWhiteBalanceGains(from: dngDict)
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let make = tiffDict?[kCGImagePropertyTIFFMake] as? String
        let model = tiffDict?[kCGImagePropertyTIFFModel] as? String
        let iso = (exifDict?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue
        let exposureDuration = (exifDict?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue

        return BayerRAWMetadata(
            width: width,
            height: height,
            cfaPattern: cfaPattern,
            bitDepth: bitDepth,
            blackLevel: blackLevel,
            whiteLevel: whiteLevel,
            gainR: gainR,
            gainG: gainG,
            gainB: gainB,
            orientation: orientation,
            isQuadBayer: isQuadBayer,
            cameraMake: make,
            cameraModel: model,
            iso: iso,
            exposureDurationSeconds: exposureDuration
        )
    }

    /// Unpacks tightly packed 14-bit MSB-first Bayer RAW samples into `UInt16` photosite values.
    /// Every 4 pixels consume exactly 7 bytes (56 bits).
    public static func unpack14BitPacked(
        packedBytes: [UInt8],
        width: Int,
        height: Int
    ) throws -> [UInt16] {
        guard width > 0, height > 0 else {
            throw BayerRAWError.invalidDimensions(width: width, height: height)
        }
        let pixelCount = width * height
        let requiredBits = pixelCount * 14
        let requiredBytes = (requiredBits + 7) / 8
        guard packedBytes.count >= requiredBytes else {
            throw BayerRAWError.truncatedData
        }

        var output = [UInt16](repeating: 0, count: pixelCount)
        var bitBuffer: UInt64 = 0
        var bitsInBuffer = 0
        var byteIndex = 0

        for idx in 0..<pixelCount {
            while bitsInBuffer < 14 {
                bitBuffer = (bitBuffer << 8) | UInt64(packedBytes[byteIndex])
                byteIndex += 1
                bitsInBuffer += 8
            }
            bitsInBuffer -= 14
            let sample = UInt16((bitBuffer >> bitsInBuffer) & 0x3FFF)
            output[idx] = sample
        }
        return output
    }

    /// Unpacks 16-bit Bayer RAW samples (little-endian by default, matching DNG/iOS TIFF payloads).
    public static func unpack16Bit(
        rawBytes: [UInt8],
        width: Int,
        height: Int,
        bigEndian: Bool = false
    ) throws -> [UInt16] {
        guard width > 0, height > 0 else {
            throw BayerRAWError.invalidDimensions(width: width, height: height)
        }
        let pixelCount = width * height
        let requiredBytes = pixelCount * 2
        guard rawBytes.count >= requiredBytes else {
            throw BayerRAWError.truncatedData
        }

        var output = [UInt16](repeating: 0, count: pixelCount)
        for idx in 0..<pixelCount {
            let b0 = UInt16(rawBytes[idx * 2])
            let b1 = UInt16(rawBytes[idx * 2 + 1])
            output[idx] = bigEndian ? ((b0 << 8) | b1) : ((b1 << 8) | b0)
        }
        return output
    }

    /// Performs deterministic 2x2 quad-Bayer merging on the CPU, returning a half-resolution standard Bayer frame.
    public static func mergeQuadBayerCPU(_ frame: BayerRAWFrame) throws -> BayerRAWFrame {
        let srcW = frame.metadata.width
        let srcH = frame.metadata.height
        guard srcW >= 2, srcH >= 2, srcW.isMultiple(of: 2), srcH.isMultiple(of: 2) else {
            throw BayerRAWError.quadMergeRequiresEvenDimensions(width: srcW, height: srcH)
        }
        let expected = srcW * srcH
        guard frame.samples.count == expected else {
            throw BayerRAWError.bufferSizeMismatch(expected: expected, actual: frame.samples.count)
        }

        let dstW = srcW / 2
        let dstH = srcH / 2
        var merged = [UInt16](repeating: 0, count: dstW * dstH)

        for dy in 0..<dstH {
            for dx in 0..<dstW {
                let sx = dx * 2
                let sy = dy * 2
                let p00 = UInt32(frame.samples[sy * srcW + sx])
                let p10 = UInt32(frame.samples[sy * srcW + sx + 1])
                let p01 = UInt32(frame.samples[(sy + 1) * srcW + sx])
                let p11 = UInt32(frame.samples[(sy + 1) * srcW + sx + 1])
                merged[dy * dstW + dx] = UInt16((p00 + p10 + p01 + p11 + 2) / 4)
            }
        }

        let updatedMeta = BayerRAWMetadata(
            width: dstW,
            height: dstH,
            cfaPattern: frame.metadata.cfaPattern,
            bitDepth: frame.metadata.bitDepth,
            blackLevel: frame.metadata.blackLevel,
            whiteLevel: frame.metadata.whiteLevel,
            gainR: frame.metadata.gainR,
            gainG: frame.metadata.gainG,
            gainB: frame.metadata.gainB,
            orientation: frame.metadata.orientation,
            isQuadBayer: false,
            cameraMake: frame.metadata.cameraMake,
            cameraModel: frame.metadata.cameraModel,
            iso: frame.metadata.iso,
            exposureDurationSeconds: frame.metadata.exposureDurationSeconds
        )
        return BayerRAWFrame(samples: merged, metadata: updatedMeta)
    }

    // MARK: - Private Helpers

    private static func parseFloat(_ value: Any?) -> Float? {
        if let num = value as? NSNumber {
            return num.floatValue
        }
        if let arr = value as? [NSNumber], !arr.isEmpty {
            let sum = arr.reduce(Float(0)) { $0 + $1.floatValue }
            return sum / Float(arr.count)
        }
        return nil
    }

    private static func parseWhiteBalanceGains(from dngDict: [CFString: Any]?) -> (Float, Float, Float) {
        guard let neutral = dngDict?[kCGImagePropertyDNGAsShotNeutral] as? [NSNumber],
              neutral.count == 3,
              neutral[0].floatValue > 0,
              neutral[1].floatValue > 0,
              neutral[2].floatValue > 0 else {
            return (1.0, 1.0, 1.0)
        }
        let g = neutral[1].floatValue
        return (g / neutral[0].floatValue, 1.0, g / neutral[2].floatValue)
    }
}
