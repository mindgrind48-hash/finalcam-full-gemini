@preconcurrency import AVFoundation
import Foundation

/// Supported Apple semantic segmentation matte categories mapped cleanly to public AVFoundation types.
public enum SemanticMatteKind: String, CaseIterable, Sendable, Equatable, Codable {
    case portraitEffects
    case hair
    case skin
    case teeth
    case glasses

    public var avMatteType: AVSemanticSegmentationMatte.MatteType? {
        switch self {
        case .portraitEffects: return nil
        case .hair: return .hair
        case .skin: return .skin
        case .teeth: return .teeth
        case .glasses: return .glasses
        }
    }

    public static func from(avMatteType: AVSemanticSegmentationMatte.MatteType) -> SemanticMatteKind? {
        switch avMatteType {
        case .hair: return .hair
        case .skin: return .skin
        case .teeth: return .teeth
        case .glasses: return .glasses
        default: return nil
        }
    }
}

/// Verified runtime depth and matte capture capabilities queried from the active camera device and photo output.
/// Never assumes depth support from device marketing names.
public struct DepthCaptureCapabilities: Sendable, Equatable, Codable {
    public let supportsDepthDataDelivery: Bool
    public let supportsPortraitEffectsMatte: Bool
    public let supportedSemanticMattes: [SemanticMatteKind]
    public let hasSupportedDepthFormatsOnActiveDevice: Bool
    public let unavailableReason: String?

    public init(
        supportsDepthDataDelivery: Bool,
        supportsPortraitEffectsMatte: Bool,
        supportedSemanticMattes: [SemanticMatteKind],
        hasSupportedDepthFormatsOnActiveDevice: Bool,
        unavailableReason: String? = nil
    ) {
        self.supportsDepthDataDelivery = supportsDepthDataDelivery
        self.supportsPortraitEffectsMatte = supportsPortraitEffectsMatte
        self.supportedSemanticMattes = supportedSemanticMattes
        self.hasSupportedDepthFormatsOnActiveDevice = hasSupportedDepthFormatsOnActiveDevice
        self.unavailableReason = unavailableReason
    }

    public static let unsupported = DepthCaptureCapabilities(
        supportsDepthDataDelivery: false,
        supportsPortraitEffectsMatte: false,
        supportedSemanticMattes: [],
        hasSupportedDepthFormatsOnActiveDevice: false,
        unavailableReason: "Active camera configuration does not support native AVDepthData delivery."
    )

    /// Indicates whether native hardware depth capture can be enabled right now.
    public var canCaptureNativeDepth: Bool {
        supportsDepthDataDelivery && hasSupportedDepthFormatsOnActiveDevice
    }

    /// Queries the live `AVCaptureDevice` and `AVCapturePhotoOutput` for real depth and matte capabilities.
    public static func detect(
        device: AVCaptureDevice?,
        photoOutput: AVCapturePhotoOutput?
    ) -> DepthCaptureCapabilities {
        guard let device, let photoOutput else {
            return .unsupported
        }

        let hasDeviceDepthFormats = !device.activeFormat.supportedDepthDataFormats.isEmpty
        let outputSupportsDepth = photoOutput.isDepthDataDeliverySupported
        let outputSupportsPortraitMatte = photoOutput.isPortraitEffectsMatteDeliverySupported

        let semanticKinds: [SemanticMatteKind] = photoOutput.availableSemanticSegmentationMatteTypes.compactMap {
            SemanticMatteKind.from(avMatteType: $0)
        }

        let canCapture = outputSupportsDepth && hasDeviceDepthFormats
        let reason: String? = canCapture ? nil : "Active lens or format does not expose AVDepthData formats (for example, single-lens or ProRAW/RAW-exclusive mode)."

        return DepthCaptureCapabilities(
            supportsDepthDataDelivery: outputSupportsDepth,
            supportsPortraitEffectsMatte: outputSupportsPortraitMatte,
            supportedSemanticMattes: semanticKinds,
            hasSupportedDepthFormatsOnActiveDevice: hasDeviceDepthFormats,
            unavailableReason: reason
        )
    }

    /// Safely applies depth and matte flags onto `AVCapturePhotoSettings` strictly within verified capabilities.
    public func configure(
        photoSettings: AVCapturePhotoSettings,
        requestDepth: Bool,
        requestMattes: Bool
    ) {
        let enableDepth = requestDepth && canCaptureNativeDepth
        photoSettings.isDepthDataDeliveryEnabled = enableDepth
        if enableDepth {
            photoSettings.embedsDepthDataInPhoto = true
        }

        let enablePortraitMatte = enableDepth && requestMattes && supportsPortraitEffectsMatte
        photoSettings.isPortraitEffectsMatteDeliveryEnabled = enablePortraitMatte
        if enablePortraitMatte {
            photoSettings.embedsPortraitEffectsMatteInPhoto = true
        }

        if enableDepth && requestMattes {
            let avTypes = supportedSemanticMattes.compactMap { $0.avMatteType }
            photoSettings.enabledSemanticSegmentationMatteTypes = avTypes
            if !avTypes.isEmpty {
                photoSettings.embedsSemanticSegmentationMattesInPhoto = true
            }
        } else {
            photoSettings.enabledSemanticSegmentationMatteTypes = []
        }
    }
}
