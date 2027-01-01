import Foundation

/// Archive format of an on-demand Core ML model package.
public enum ModelPackageFormat: String, Sendable, Equatable, Codable {
    case mlpackageZip = "mlpackage_zip"
    case mlmodelcZip = "mlmodelc_zip"
    case rawBinary = "raw_binary"
}

/// Hardware compute unit preference for Core ML execution.
public enum CoreMLComputePreference: String, CaseIterable, Sendable, Equatable, Codable {
    case cpuAndNeuralEngine = "cpu_and_neural_engine"
    case cpuAndGPU = "cpu_and_gpu"
    case all = "all"
    case cpuOnly = "cpu_only"
}

/// Versioned remote artifact descriptor for an audited, commercially safe optional Core ML model.
public struct ModelPackageArtifact: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let modelID: String
    public let version: String
    public let licenseIdentifier: String
    public let downloadURLString: String
    public let expectedByteCount: Int64
    public let expectedSHA256: String
    public let format: ModelPackageFormat
    public let preferredComputeUnits: CoreMLComputePreference
    public let minimumIOSVersion: String

    public init(
        id: String,
        modelID: String,
        version: String,
        licenseIdentifier: String,
        downloadURLString: String,
        expectedByteCount: Int64,
        expectedSHA256: String,
        format: ModelPackageFormat = .mlpackageZip,
        preferredComputeUnits: CoreMLComputePreference = .cpuAndNeuralEngine,
        minimumIOSVersion: String = "18.0"
    ) {
        self.id = id
        self.modelID = modelID
        self.version = version
        self.licenseIdentifier = licenseIdentifier
        self.downloadURLString = downloadURLString
        self.expectedByteCount = expectedByteCount
        self.expectedSHA256 = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.format = format
        self.preferredComputeUnits = preferredComputeUnits
        self.minimumIOSVersion = minimumIOSVersion
    }

    public var downloadURL: URL? {
        URL(string: downloadURLString)
    }
}

/// Validation errors raised when auditing a remote model manifest or artifact before download.
public enum ModelManifestValidationError: Error, Sendable, Equatable, LocalizedError {
    case unpermittedLicense(modelID: String, license: String)
    case insecureDownloadURL(modelID: String, urlString: String)
    case invalidSHA256(modelID: String)
    case invalidByteCount(modelID: String, byteCount: Int64)
    case duplicateModelID(modelID: String)

    public var errorDescription: String? {
        switch self {
        case .unpermittedLicense(let modelID, let license):
            return "Model '\(modelID)' rejected: unpermitted license '\(license)'."
        case .insecureDownloadURL(let modelID, let urlString):
            return "Model '\(modelID)' rejected: download URL must use HTTPS ('\(urlString)')."
        case .invalidSHA256(let modelID):
            return "Model '\(modelID)' rejected: expected SHA-256 must be a 64-character lowercase hex digest."
        case .invalidByteCount(let modelID, let byteCount):
            return "Model '\(modelID)' rejected: expected byte count (\(byteCount)) must be greater than zero."
        case .duplicateModelID(let modelID):
            return "Manifest rejected: duplicate model ID '\(modelID)'."
        }
    }
}

/// Versioned manifest feed describing verified downloadable Core ML artifacts.
public struct ModelManifestFeed: Sendable, Equatable, Codable {
    public let schemaVersion: Int
    public let publishedAtISO8601: String
    public let artifacts: [ModelPackageArtifact]

    public init(
        schemaVersion: Int = 1,
        publishedAtISO8601: String,
        artifacts: [ModelPackageArtifact]
    ) {
        self.schemaVersion = schemaVersion
        self.publishedAtISO8601 = publishedAtISO8601
        self.artifacts = artifacts
    }

    /// Decodes and strictly validates a JSON manifest feed.
    public static func decodeAndValidate(from jsonData: Data) throws -> ModelManifestFeed {
        let feed = try JSONDecoder().decode(ModelManifestFeed.self, from: jsonData)
        try feed.validate()
        return feed
    }

    /// Enforces license hygiene, HTTPS-only transport, exact 64-hex SHA-256, and positive byte counts.
    public func validate() throws {
        var seenModelIDs: Set<String> = []
        for artifact in artifacts {
            if !seenModelIDs.insert(artifact.modelID).inserted {
                throw ModelManifestValidationError.duplicateModelID(modelID: artifact.modelID)
            }
            try Self.validateArtifact(artifact)
        }
    }

    public static func validateArtifact(_ artifact: ModelPackageArtifact) throws {
        guard ModelLicenseGuard.isPermitted(licenseIdentifier: artifact.licenseIdentifier) else {
            throw ModelManifestValidationError.unpermittedLicense(
                modelID: artifact.modelID,
                license: artifact.licenseIdentifier
            )
        }

        guard let url = artifact.downloadURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.host != nil else {
            throw ModelManifestValidationError.insecureDownloadURL(
                modelID: artifact.modelID,
                urlString: artifact.downloadURLString
            )
        }

        let sha = artifact.expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isValidHex = sha.count == 64 && sha.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
        guard isValidHex else {
            throw ModelManifestValidationError.invalidSHA256(modelID: artifact.modelID)
        }

        guard artifact.expectedByteCount > 0 else {
            throw ModelManifestValidationError.invalidByteCount(
                modelID: artifact.modelID,
                byteCount: artifact.expectedByteCount
            )
        }
    }
}

/// Configurable local storage budget for optional on-demand AI models.
public struct ModelStorageQuota: Sendable, Equatable, Codable {
    /// Maximum total disk footprint allowed for optional downloaded models (default: 512 MB).
    public let maxTotalBytes: Int64

    public init(maxTotalBytes: Int64 = 512 * 1024 * 1024) {
        self.maxTotalBytes = Swift.max(1024 * 1024, maxTotalBytes)
    }

    public func canFit(additionalBytes: Int64, currentUsedBytes: Int64) -> Bool {
        guard additionalBytes >= 0, currentUsedBytes >= 0 else { return false }
        let (sum, overflow) = currentUsedBytes.addingReportingOverflow(additionalBytes)
        return !overflow && sum <= maxTotalBytes
    }
}
