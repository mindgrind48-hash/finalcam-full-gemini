import Foundation

/// Execution backend tier in Model Lab.
public enum ModelExecutionTier: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case autoBest
    case appleNative
    case appleVision
    case optionalCoreML

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoBest: return "Auto Best"
        case .appleNative: return "Apple Native"
        case .appleVision: return "Apple Vision"
        case .optionalCoreML: return "Optional AI (Core ML)"
        }
    }
}

/// Functional category of an on-device photography model.
public enum ModelCategory: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case depthEstimation
    case hairAndPortraitMatting
    case faceParsing
    case imageRestoration

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .depthEstimation: return "Depth Estimation"
        case .hairAndPortraitMatting: return "Hair & Portrait Matting"
        case .faceParsing: return "Face Parsing"
        case .imageRestoration: return "Low-Light Restoration"
        }
    }
}

/// Strictly audited permissive open-source licenses permitted in FinalCam Model Lab.
public enum PermittedModelLicense: String, Sendable, Equatable, Codable {
    case mit = "MIT"
    case apache2 = "Apache-2.0"
    case bsd3 = "BSD-3-Clause"
    case appleSystemAPI = "Apple System Framework"
}

/// Runtime license guard ensuring restricted, non-commercial, or AI-restrictive licenses
/// (such as MITNC-1.0, CC-BY-NC-4.0, or research-only weights) can never enter Model Lab.
public enum ModelLicenseGuard {
    private static let allowedIdentifiers: Set<String> = [
        "MIT",
        "Apache-2.0",
        "BSD-3-Clause",
        "BSD-2-Clause",
        "Apple System Framework"
    ]

    public static func isPermitted(licenseIdentifier: String) -> Bool {
        let trimmed = licenseIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return allowedIdentifiers.contains(trimmed)
    }
}

/// Metadata descriptor for a built-in Apple backend or an optional downloadable Core ML model.
public struct ModelDescriptor: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let displayName: String
    public let category: ModelCategory
    public let tier: ModelExecutionTier
    public let license: PermittedModelLicense
    public let sourceRepository: String
    public let estimatedSizeMB: Int
    public let expectedSHA256: String?
    public let downloadURLString: String?
    public let summary: String

    public init(
        id: String,
        displayName: String,
        category: ModelCategory,
        tier: ModelExecutionTier,
        license: PermittedModelLicense,
        sourceRepository: String,
        estimatedSizeMB: Int,
        expectedSHA256: String? = nil,
        downloadURLString: String? = nil,
        summary: String
    ) {
        self.id = id
        self.displayName = displayName
        self.category = category
        self.tier = tier
        self.license = license
        self.sourceRepository = sourceRepository
        self.estimatedSizeMB = Swift.max(0, estimatedSizeMB)
        self.expectedSHA256 = expectedSHA256
        self.downloadURLString = downloadURLString
        self.summary = summary
    }

    public var requiresDownload: Bool {
        tier == .optionalCoreML
    }
}

/// Audited catalog of built-in Apple pipelines and permissive optional Core ML models.
/// Never includes MITNC-1.0, CC-BY-NC-4.0 (e.g. Depth Anything V2 Base/Large/Giant), or research-only weights.
public enum ModelCatalog {
    public static let allModels: [ModelDescriptor] = [
        ModelDescriptor(
            id: "apple.native.depth",
            displayName: "Apple Hardware Depth & Matte",
            category: .depthEstimation,
            tier: .appleNative,
            license: .appleSystemAPI,
            sourceRepository: "AVFoundation",
            estimatedSizeMB: 0,
            summary: "Uses built-in iOS hardware depth and portrait effects mattes with zero extra app size."
        ),
        ModelDescriptor(
            id: "apple.vision.person_segmentation",
            displayName: "Apple Vision Person Matte",
            category: .hairAndPortraitMatting,
            tier: .appleVision,
            license: .appleSystemAPI,
            sourceRepository: "Vision.framework",
            estimatedSizeMB: 0,
            summary: "On-device VNGeneratePersonSegmentationRequest fallback for foreground/hair separation."
        ),
        ModelDescriptor(
            id: "apple.coreml.depth_anything_v2_small",
            displayName: "Depth Anything V2 Small (Core ML)",
            category: .depthEstimation,
            tier: .optionalCoreML,
            license: .apache2,
            sourceRepository: "https://huggingface.co/apple/coreml-depth-anything-v2-small",
            estimatedSizeMB: 49,
            downloadURLString: "https://huggingface.co/apple/coreml-depth-anything-v2-small",
            summary: "Apache-2.0 Small variant only (Base/Large/Giant excluded due to CC-BY-NC-4.0)."
        ),
        ModelDescriptor(
            id: "birefnet.portrait_matting",
            displayName: "BiRefNet Hair & Portrait Matting",
            category: .hairAndPortraitMatting,
            tier: .optionalCoreML,
            license: .mit,
            sourceRepository: "https://github.com/ZhengPeng7/BiRefNet",
            estimatedSizeMB: 92,
            downloadURLString: "https://github.com/ZhengPeng7/BiRefNet",
            summary: "MIT-licensed high-resolution dichotomous foreground and fine-hair matting."
        ),
        ModelDescriptor(
            id: "modnet.portrait_matting",
            displayName: "MODNet Trimap-Free Matting",
            category: .hairAndPortraitMatting,
            tier: .optionalCoreML,
            license: .apache2,
            sourceRepository: "https://github.com/ZHKKKe/MODNet",
            estimatedSizeMB: 26,
            downloadURLString: "https://github.com/ZHKKKe/MODNet",
            summary: "Apache-2.0 lightweight portrait matting optimized for fast mobile execution."
        ),
        ModelDescriptor(
            id: "face_parsing.bisenet",
            displayName: "Face Parsing (Skin/Hair/Eyes)",
            category: .faceParsing,
            tier: .optionalCoreML,
            license: .mit,
            sourceRepository: "https://github.com/zllrunning/face-parsing.PyTorch",
            estimatedSizeMB: 51,
            downloadURLString: "https://github.com/zllrunning/face-parsing.PyTorch",
            summary: "MIT-licensed semantic facial region masks for texture-protected portrait processing."
        ),
        ModelDescriptor(
            id: "nafnet.denoise",
            displayName: "NAFNet Low-Light Denoiser",
            category: .imageRestoration,
            tier: .optionalCoreML,
            license: .mit,
            sourceRepository: "https://github.com/megvii-research/NAFNet",
            estimatedSizeMB: 68,
            downloadURLString: "https://github.com/megvii-research/NAFNet",
            summary: "MIT-licensed nonlinear-activation-free restoration model for natural low-light detail."
        )
    ]

    public static func models(for tier: ModelExecutionTier) -> [ModelDescriptor] {
        switch tier {
        case .autoBest:
            return allModels
        case .appleNative, .appleVision, .optionalCoreML:
            return allModels.filter { $0.tier == tier }
        }
    }
}
