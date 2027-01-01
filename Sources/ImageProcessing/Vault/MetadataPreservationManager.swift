import Foundation
@preconcurrency import ImageIO
import UniformTypeIdentifiers

/// Clean-room EXIF, TIFF, and opt-in `{GPS}` metadata preservation utility for exported JPEG/HEIC images.
public enum MetadataPreservationManager {
    /// Extracts top-level ImageIO properties (`{Exif}`, `{TIFF}`, `{GPS}`, orientation) from source image bytes.
    public static func extractMetadata(from imageData: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return [:]
        }
        return props
    }

    /// Re-embeds preserved EXIF/TIFF metadata (and optional `{GPS}` dictionary) into rendered JPEG or HEIC bytes
    /// without re-encoding pixel quality unnecessarily, or stripping `{GPS}` when `stripGPS` is `true`.
    public static func embedMetadata(
        into renderedImageData: Data,
        sourceMetadata: [String: Any],
        gpsDictionary: [String: Any]? = nil,
        stripGPS: Bool = false,
        outputTypeIdentifier: String = UTType.jpeg.identifier
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(renderedImageData as CFData, nil) else {
            return nil
        }

        var merged: [String: Any] = [:]
        let keysToPreserve: [String] = [
            kCGImagePropertyExifDictionary as String,
            kCGImagePropertyTIFFDictionary as String,
            kCGImagePropertyExifAuxDictionary as String,
            kCGImagePropertyIPTCDictionary as String
        ]
        for key in keysToPreserve {
            if let val = sourceMetadata[key] {
                merged[key] = val
            }
        }

        if stripGPS {
            merged.removeValue(forKey: kCGImagePropertyGPSDictionary as String)
        } else if let gpsDictionary {
            merged[kCGImagePropertyGPSDictionary as String] = gpsDictionary
        } else if let existingGPS = sourceMetadata[kCGImagePropertyGPSDictionary as String] {
            merged[kCGImagePropertyGPSDictionary as String] = existingGPS
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            outputTypeIdentifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        CGImageDestinationAddImageFromSource(destination, source, 0, merged as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }
}
