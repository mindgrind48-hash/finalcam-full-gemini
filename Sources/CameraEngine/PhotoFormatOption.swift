import Foundation

/// Supported still-photo output container formats, dynamically gated by hardware support.
public enum PhotoFormatOption: String, CaseIterable, Sendable, Equatable, Codable {
    case heif
    case jpeg
    case bayerRAW
    case appleProRAW

    public var displayLabel: String {
        switch self {
        case .heif: return "HEIF"
        case .jpeg: return "JPEG"
        case .bayerRAW: return "RAW"
        case .appleProRAW: return "ProRAW"
        }
    }

    public var fileExtension: String {
        switch self {
        case .heif: return "heic"
        case .jpeg: return "jpg"
        case .bayerRAW, .appleProRAW: return "dng"
        }
    }

    public var isRawContainer: Bool {
        switch self {
        case .bayerRAW, .appleProRAW:
            return true
        case .heif, .jpeg:
            return false
        }
    }
}

/// Runtime-discovered still-photo format capabilities for the active lens and `AVCapturePhotoOutput`.
public struct PhotoFormatCapabilities: Sendable, Equatable, Codable {
    public let supportedFormats: [PhotoFormatOption]
    public let activeFormat: PhotoFormatOption
    public let supportsBayerRAW: Bool
    public let supportsAppleProRAW: Bool

    public init(
        supportedFormats: [PhotoFormatOption] = [.heif, .jpeg],
        activeFormat: PhotoFormatOption = .heif,
        supportsBayerRAW: Bool = false,
        supportsAppleProRAW: Bool = false
    ) {
        let nonEmpty = supportedFormats.isEmpty ? [.jpeg] : supportedFormats
        self.supportedFormats = nonEmpty
        self.activeFormat = nonEmpty.contains(activeFormat) ? activeFormat : nonEmpty[0]
        self.supportsBayerRAW = supportsBayerRAW
        self.supportsAppleProRAW = supportsAppleProRAW
    }
}

/// Inspects actual captured photo file headers and `AVCapturePhoto.isRawPhoto` metadata
/// so ordinary processed images are never mislabeled as Bayer RAW or Apple ProRAW.
public enum PhotoFormatMetadataVerifier {
    /// Checks for a valid TIFF/DNG little-endian (`II*\0`) or big-endian (`MM\0*`) header.
    public static func isValidDNGHeader(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        let isLittleEndianTIFF = (b0 == 0x49 && b1 == 0x49 && b2 == 0x2A && b3 == 0x00)
        let isBigEndianTIFF = (b0 == 0x4D && b1 == 0x4D && b2 == 0x00 && b3 == 0x2A)
        return isLittleEndianTIFF || isBigEndianTIFF
    }

    /// Checks for a valid JPEG SOI marker (`FF D8 FF`).
    public static func isValidJPEGHeader(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        return b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF
    }

    /// Checks for an ISOBMFF `ftyp` box with a HEIF/HEIC brand (`heic`, `heix`, `mif1`, `msf1`).
    public static func isValidHEIFHeader(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let ftypRange = (data.startIndex + 4)..<(data.startIndex + 8)
        let brandRange = (data.startIndex + 8)..<(data.startIndex + 12)
        guard let ftyp = String(data: data[ftypRange], encoding: .ascii), ftyp == "ftyp" else {
            return false
        }
        guard let brand = String(data: data[brandRange], encoding: .ascii) else {
            return false
        }
        return ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand)
    }

    /// Verifies the actual captured container format from file bytes and AVFoundation raw metadata.
    /// Never returns `.bayerRAW` or `.appleProRAW` unless both `isRawPhotoFlag == true` AND
    /// the payload starts with a valid TIFF/DNG header.
    public static func verifyCapturedFormat(
        data: Data,
        isRawPhotoFlag: Bool,
        wasProRAWRequested: Bool,
        fallback: PhotoFormatOption
    ) -> PhotoFormatOption {
        if isRawPhotoFlag && isValidDNGHeader(data) {
            return wasProRAWRequested ? .appleProRAW : .bayerRAW
        }
        if isValidHEIFHeader(data) {
            return .heif
        }
        if isValidJPEGHeader(data) {
            return .jpeg
        }
        return fallback.isRawContainer ? .jpeg : fallback
    }
}
