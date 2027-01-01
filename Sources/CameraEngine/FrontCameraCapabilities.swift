import Foundation

/// Runtime-discovered front-camera capabilities (e.g., 18MP Center Stage on iPhone 17 Pro Max,
/// or 12MP TrueDepth on earlier iPhones), never hardcoded.
public struct FrontCameraCapabilities: Sendable, Equatable, Codable {
    public let supportsCenterStage: Bool
    public let isCenterStageEnabled: Bool
    public let isCenterStageActive: Bool
    public let supportsAutofocus: Bool
    public let maxPhotoWidth: Int
    public let maxPhotoHeight: Int
    public let isMirrorFrontPhotosEnabled: Bool

    public init(
        supportsCenterStage: Bool = false,
        isCenterStageEnabled: Bool = false,
        isCenterStageActive: Bool = false,
        supportsAutofocus: Bool = false,
        maxPhotoWidth: Int = 0,
        maxPhotoHeight: Int = 0,
        isMirrorFrontPhotosEnabled: Bool = true
    ) {
        self.supportsCenterStage = supportsCenterStage
        self.isCenterStageEnabled = isCenterStageEnabled
        self.isCenterStageActive = isCenterStageActive
        self.supportsAutofocus = supportsAutofocus
        self.maxPhotoWidth = max(0, maxPhotoWidth)
        self.maxPhotoHeight = max(0, maxPhotoHeight)
        self.isMirrorFrontPhotosEnabled = isMirrorFrontPhotosEnabled
    }

    /// Total megapixels of the largest runtime-reported photo dimension.
    public var maxMegapixels: Double {
        guard maxPhotoWidth > 0, maxPhotoHeight > 0 else { return 0.0 }
        return Double(maxPhotoWidth * maxPhotoHeight) / 1_000_000.0
    }

    /// Human-readable megapixel badge derived from runtime sensor dimensions (e.g., `"18 MP"`, `"12 MP"`).
    public var formattedMaxResolution: String? {
        let mp = maxMegapixels
        guard mp >= 1.0 else { return nil }
        return "\(Int(mp.rounded())) MP"
    }

    /// Indicates whether the largest reported photo dimension is nearly square (aspect ratio within 10% of 1:1).
    public var isNearSquareMaxDimension: Bool {
        guard maxPhotoWidth > 0, maxPhotoHeight > 0 else { return false }
        let ratio = Double(max(maxPhotoWidth, maxPhotoHeight)) / Double(min(maxPhotoWidth, maxPhotoHeight))
        return ratio <= 1.10
    }
}
