import CryptoKit
import Foundation
import SharedCore

/// Installation state for an optional on-demand Model Lab package.
public enum ModelInstallState: Sendable, Equatable {
    case builtIn
    case notInstalled
    case downloading(progress: Double)
    case installed(localURL: URL, verifiedSHA256: String)
    case failed(message: String)
}

/// Actor managing on-demand local storage, SHA-256 verification, and cleanup of optional
/// Core ML model packages so the initial FinalCam IPA remains lean.
public actor ModelDownloadManager {
    private let storageDirectory: URL
    private var states: [String: ModelInstallState] = [:]

    public init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let caches = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = caches.appendingPathComponent("FinalCamModels", isDirectory: true)
        }
    }

    /// Computes a lowercase hexadecimal SHA-256 digest for arbitrary bytes.
    public static func sha256Hex(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies that `data` matches an expected hexadecimal SHA-256 checksum (case-insensitive).
    public static func verifySHA256(data: Data, expectedHex: String) -> Bool {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedExpected.count == 64 else { return false }
        return sha256Hex(for: data) == normalizedExpected
    }

    /// Returns the current install state for a model descriptor.
    public func state(for model: ModelDescriptor) -> ModelInstallState {
        if !model.requiresDownload {
            return .builtIn
        }
        if let cached = states[model.id] {
            return cached
        }
        let expectedFile = localFileURL(for: model.id)
        if FileManager.default.fileExists(atPath: expectedFile.path),
           let data = try? Data(contentsOf: expectedFile) {
            let digest = Self.sha256Hex(for: data)
            let state = ModelInstallState.installed(localURL: expectedFile, verifiedSHA256: digest)
            states[model.id] = state
            return state
        }
        return .notInstalled
    }

    /// Installs verified model payload bytes locally after enforcing license and SHA-256 integrity checks.
    public func installVerifiedModel(
        _ model: ModelDescriptor,
        payloadData: Data,
        expectedSHA256: String
    ) throws -> ModelInstallState {
        guard ModelLicenseGuard.isPermitted(licenseIdentifier: model.license.rawValue) else {
            let msg = "Rejected model \(model.displayName): unpermitted license."
            states[model.id] = .failed(message: msg)
            throw CameraError.unsupportedFormat(reason: msg)
        }

        guard Self.verifySHA256(data: payloadData, expectedHex: expectedSHA256) else {
            let msg = "SHA-256 verification failed for \(model.displayName)."
            states[model.id] = .failed(message: msg)
            throw CameraError.captureFailed(reason: msg)
        }

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let targetURL = localFileURL(for: model.id)
        try payloadData.write(to: targetURL, options: .atomic)

        let digest = Self.sha256Hex(for: payloadData)
        let installed = ModelInstallState.installed(localURL: targetURL, verifiedSHA256: digest)
        states[model.id] = installed
        return installed
    }

    /// Deletes a locally installed optional model to reclaim device storage.
    public func deleteModel(_ model: ModelDescriptor) throws {
        guard model.requiresDownload else { return }
        let targetURL = localFileURL(for: model.id)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
        states[model.id] = .notInstalled
    }

    private func localFileURL(for modelID: String) -> URL {
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        return storageDirectory.appendingPathComponent("\(safeName).mlpackage.bin")
    }
}
