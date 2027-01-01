import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ISO 21496-1 compliant HDR gain-map metadata parameters.
public struct ISO21496GainMapMetadata: Sendable, Equatable, Codable {
    public let version: String
    public let gainMapMin: Float
    public let gainMapMax: Float
    public let gamma: Float
    public let offsetSDR: Float
    public let offsetHDR: Float
    public let hdrCapacityMin: Float
    public let hdrCapacityMax: Float
    public let baseRenditionIsHDR: Bool

    public init(
        version: String = "1.0",
        gainMapMin: Float,
        gainMapMax: Float,
        gamma: Float = 1.0,
        offsetSDR: Float = 1.0 / 64.0,
        offsetHDR: Float = 1.0 / 64.0,
        hdrCapacityMin: Float = 0.0,
        hdrCapacityMax: Float,
        baseRenditionIsHDR: Bool = false
    ) {
        self.version = version
        self.gainMapMin = gainMapMin
        self.gainMapMax = max(gainMapMin, gainMapMax)
        self.gamma = max(0.01, gamma)
        self.offsetSDR = max(1e-5, offsetSDR)
        self.offsetHDR = max(1e-5, offsetHDR)
        self.hdrCapacityMin = max(0.0, hdrCapacityMin)
        self.hdrCapacityMax = max(self.hdrCapacityMin, hdrCapacityMax)
        self.baseRenditionIsHDR = baseRenditionIsHDR
    }
}

/// Generated monochrome 8-bit ISO 21496-1 gain map paired with its metadata.
public struct ISO21496GainMapPayload: Sendable, Equatable {
    public let gainMapBytes: [UInt8]
    public let width: Int
    public let height: Int
    public let metadata: ISO21496GainMapMetadata

    public init(
        gainMapBytes: [UInt8],
        width: Int,
        height: Int,
        metadata: ISO21496GainMapMetadata
    ) {
        self.gainMapBytes = gainMapBytes
        self.width = width
        self.height = height
        self.metadata = metadata
    }
}

/// Validation report for an ISO 21496-1 gain-map payload or exported container.
public struct ISO21496ValidationReport: Sendable, Equatable {
    public let isValid: Bool
    public let maxReconstructionErrorStops: Float
    public let hasAuxiliaryGainMapInContainer: Bool
    public let issues: [String]

    public init(
        isValid: Bool,
        maxReconstructionErrorStops: Float,
        hasAuxiliaryGainMapInContainer: Bool,
        issues: [String]
    ) {
        self.isValid = isValid
        self.maxReconstructionErrorStops = maxReconstructionErrorStops
        self.hasAuxiliaryGainMapInContainer = hasAuxiliaryGainMapInContainer
        self.issues = issues
    }
}

/// Generates and exports ISO 21496-1 XDR HDR gain maps using public CoreGraphics & ImageIO APIs.
public struct ISO21496GainMapExporter: Sendable {
    public init() {}

    /// Computes a monochrome ISO 21496-1 log2 gain map from linear HDR radiance (`width*height*3`)
    /// and its SDR tone-mapped RGBA8 rendition (`width*height*4`).
    public func generateGainMap(
        linearHDRRGB: [Float],
        sdrRGBABytes: [UInt8],
        width: Int,
        height: Int,
        offset: Float = 1.0 / 64.0
    ) throws -> ISO21496GainMapPayload {
        guard width > 0, height > 0 else {
            throw MetalProcessingError.invalidDimensions(width: width, height: height)
        }
        let pixelCount = width * height
        guard linearHDRRGB.count == pixelCount * 3 else {
            throw MetalProcessingError.invalidInputBufferLength(expected: pixelCount * 3, actual: linearHDRRGB.count)
        }
        guard sdrRGBABytes.count == pixelCount * 4 else {
            throw MetalProcessingError.invalidInputBufferLength(expected: pixelCount * 4, actual: sdrRGBABytes.count)
        }

        let eps = max(offset, 1e-5)
        var logRatios = [Float](repeating: 0.0, count: pixelCount)
        var minLog: Float = 0.0
        var maxLog: Float = 0.0

        for i in 0..<pixelCount {
            let hdrR = max(linearHDRRGB[i * 3], 0.0)
            let hdrG = max(linearHDRRGB[i * 3 + 1], 0.0)
            let hdrB = max(linearHDRRGB[i * 3 + 2], 0.0)
            let hdrLuma = 0.2126 * hdrR + 0.7152 * hdrG + 0.0722 * hdrB

            let sdrR = AdvancedHDRAlignment.srgbToLinear(Float(sdrRGBABytes[i * 4]) / 255.0)
            let sdrG = AdvancedHDRAlignment.srgbToLinear(Float(sdrRGBABytes[i * 4 + 1]) / 255.0)
            let sdrB = AdvancedHDRAlignment.srgbToLinear(Float(sdrRGBABytes[i * 4 + 2]) / 255.0)
            let sdrLuma = 0.2126 * sdrR + 0.7152 * sdrG + 0.0722 * sdrB

            let ratio = log2((hdrLuma + eps) / (sdrLuma + eps))
            logRatios[i] = ratio
            if i == 0 {
                minLog = ratio
                maxLog = ratio
            } else {
                minLog = min(minLog, ratio)
                maxLog = max(maxLog, ratio)
            }
        }

        let clampedMin = min(minLog, 0.0)
        let clampedMax = max(maxLog, clampedMin + 0.25)
        let span = max(clampedMax - clampedMin, 1e-4)

        var gainBytes = [UInt8](repeating: 0, count: pixelCount)
        for i in 0..<pixelCount {
            let norm = min(max((logRatios[i] - clampedMin) / span, 0.0), 1.0)
            gainBytes[i] = UInt8((norm * 255.0).rounded())
        }

        let metadata = ISO21496GainMapMetadata(
            gainMapMin: clampedMin,
            gainMapMax: clampedMax,
            gamma: 1.0,
            offsetSDR: eps,
            offsetHDR: eps,
            hdrCapacityMin: 0.0,
            hdrCapacityMax: max(0.0, clampedMax),
            baseRenditionIsHDR: false
        )
        return ISO21496GainMapPayload(
            gainMapBytes: gainBytes,
            width: width,
            height: height,
            metadata: metadata
        )
    }

    /// Reconstructs linear HDR luminance at full display headroom (`weight = 1.0`) to verify round-trip accuracy.
    public func reconstructHDRLuminance(
        sdrRGBABytes: [UInt8],
        payload: ISO21496GainMapPayload,
        headroomWeight: Float = 1.0
    ) -> [Float] {
        let count = payload.width * payload.height
        let m = payload.metadata
        let w = min(max(headroomWeight, 0.0), 1.0)
        var out = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            let sdrR = AdvancedHDRAlignment.srgbToLinear(Float(sdrRGBABytes[i * 4]) / 255.0)
            let sdrG = AdvancedHDRAlignment.srgbToLinear(Float(sdrRGBABytes[i * 4 + 1]) / 255.0)
            let sdrB = AdvancedHDRAlignment.srgbToLinear(Float(sdrRGBABytes[i * 4 + 2]) / 255.0)
            let sdrLuma = 0.2126 * sdrR + 0.7152 * sdrG + 0.0722 * sdrB

            let gNorm = pow(Float(payload.gainMapBytes[i]) / 255.0, 1.0 / m.gamma)
            let logBoost = (m.gainMapMin + gNorm * (m.gainMapMax - m.gainMapMin)) * w
            out[i] = max(0.0, (sdrLuma + m.offsetSDR) * pow(2.0, logBoost) - m.offsetHDR)
        }
        return out
    }

    /// Exports an interoperable JPEG (or HEIC when available) containing the SDR base rendition
    /// plus the auxiliary `kCGImageAuxiliaryDataTypeHDRGainMap` payload via `ImageIO`.
    public func exportContainerWithGainMap(
        sdrRGBABytes: [UInt8],
        payload: ISO21496GainMapPayload,
        preferHEIC: Bool = true
    ) -> Data? {
        guard let baseImage = Self.makeCGImageRGBA8(bytes: sdrRGBABytes, width: payload.width, height: payload.height) else {
            return nil
        }

        let destinationData = NSMutableData()
        let targetUTI: CFString = (preferHEIC ? UTType.heic.identifier : UTType.jpeg.identifier) as CFString
        guard let dest = CGImageDestinationCreateWithData(destinationData, targetUTI, 1, nil)
                ?? CGImageDestinationCreateWithData(destinationData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }

        let imageProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92
        ]
        CGImageDestinationAddImage(dest, baseImage, imageProps as CFDictionary)

        // Attach monochrome 8-bit auxiliary HDR gain map using public ImageIO keys
        let dataDescription: [CFString: Any] = [
            kCGImagePropertyWidth: payload.width,
            kCGImagePropertyHeight: payload.height,
            kCGImagePropertyBytesPerRow: payload.width,
            kCGImagePropertyPixelFormat: Int(kCVPixelFormatType_OneComponent8)
        ]

        var auxInfo: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: Data(payload.gainMapBytes),
            kCGImageAuxiliaryDataInfoDataDescription: dataDescription
        ]

        // Populate standard Apple HDRGainMap + ISO 21496-1 (hdrgm) XMP metadata so Photos/viewers render HDR.
        let metadata = CGImageMetadataCreateMutable()
        let appleNS = "http://ns.apple.com/HDRGainMap/1.0/" as CFString
        let applePrefix = "HDRGainMap" as CFString
        let hdrgmNS = "http://ns.adobe.com/hdr-gain-map/1.0/" as CFString
        let hdrgmPrefix = "hdrgm" as CFString
        _ = CGImageMetadataRegisterNamespaceForPrefix(metadata, appleNS, applePrefix, nil)
        _ = CGImageMetadataRegisterNamespaceForPrefix(metadata, hdrgmNS, hdrgmPrefix, nil)

        let m = payload.metadata
        let headroomLinear = pow(2.0, Double(max(0.0, m.hdrCapacityMax)))
        func setTag(_ ns: CFString, _ prefix: CFString, _ name: String, _ value: Any) {
            if let tag = CGImageMetadataTagCreate(ns, prefix, name as CFString, .default, value as CFTypeRef) {
                _ = CGImageMetadataSetTagWithPath(metadata, nil, "\(prefix):\(name)" as CFString, tag)
            }
        }
        setTag(appleNS, applePrefix, "HDRGainMapVersion", NSNumber(value: 131072))
        setTag(appleNS, applePrefix, "HDRGainMapHeadroom", NSNumber(value: headroomLinear))
        setTag(hdrgmNS, hdrgmPrefix, "Version", "1.0")
        setTag(hdrgmNS, hdrgmPrefix, "GainMapMin", NSNumber(value: Double(m.gainMapMin)))
        setTag(hdrgmNS, hdrgmPrefix, "GainMapMax", NSNumber(value: Double(m.gainMapMax)))
        setTag(hdrgmNS, hdrgmPrefix, "Gamma", NSNumber(value: Double(m.gamma)))
        setTag(hdrgmNS, hdrgmPrefix, "OffsetSDR", NSNumber(value: Double(m.offsetSDR)))
        setTag(hdrgmNS, hdrgmPrefix, "OffsetHDR", NSNumber(value: Double(m.offsetHDR)))
        setTag(hdrgmNS, hdrgmPrefix, "HDRCapacityMin", NSNumber(value: Double(m.hdrCapacityMin)))
        setTag(hdrgmNS, hdrgmPrefix, "HDRCapacityMax", NSNumber(value: Double(m.hdrCapacityMax)))
        setTag(hdrgmNS, hdrgmPrefix, "BaseRenditionIsHDR", m.baseRenditionIsHDR ? "True" : "False")

        auxInfo[kCGImageAuxiliaryDataInfoMetadata] = metadata
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)

        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return destinationData as Data
    }

    /// Validates gain-map metadata invariants and optionally inspects an exported container for readback.
    public func validate(
        payload: ISO21496GainMapPayload,
        exportedContainer: Data? = nil
    ) -> ISO21496ValidationReport {
        var issues: [String] = []
        let m = payload.metadata

        if payload.gainMapBytes.count != payload.width * payload.height {
            issues.append("Gain-map byte length does not match width * height.")
        }
        if !m.gainMapMin.isFinite || !m.gainMapMax.isFinite || m.gainMapMax < m.gainMapMin {
            issues.append("Invalid gainMapMin/gainMapMax range.")
        }
        if !m.gamma.isFinite || m.gamma <= 0.0 {
            issues.append("Gain-map gamma must be positive and finite.")
        }
        if m.hdrCapacityMax < m.hdrCapacityMin {
            issues.append("hdrCapacityMax must be >= hdrCapacityMin.")
        }

        var hasAuxInContainer = false
        if let container = exportedContainer,
           let src = CGImageSourceCreateWithData(container as CFData, nil) {
            if CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil {
                hasAuxInContainer = true
            }
        }

        // Quantization error bound for 8-bit uniform encoding is half a code step: (max - min) / 510 stops
        let quantizationErrorStops = (m.gainMapMax - m.gainMapMin) / 510.0

        return ISO21496ValidationReport(
            isValid: issues.isEmpty,
            maxReconstructionErrorStops: quantizationErrorStops,
            hasAuxiliaryGainMapInContainer: hasAuxInContainer,
            issues: issues
        )
    }

    private static func makeCGImageRGBA8(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
