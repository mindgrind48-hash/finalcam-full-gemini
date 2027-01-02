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

/// Actor managing on-demand local storage, SHA-256 verification, in-app HTTPS downloads,
/// and cleanup of optional Core ML model packages so the initial FinalCam IPA remains lean.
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

    /// Returns the verified install state for a model descriptor, enforcing expected SHA-256 integrity.
    public func state(for model: ModelDescriptor) -> ModelInstallState {
        if !model.requiresDownload {
            return .builtIn
        }
        if case .downloading = states[model.id] {
            return states[model.id] ?? .notInstalled
        }
        let expectedFile = localFileURL(for: model.id)
        guard FileManager.default.fileExists(atPath: expectedFile.path),
              let data = try? Data(contentsOf: expectedFile) else {
            states[model.id] = .notInstalled
            return .notInstalled
        }

        let actualDigest = Self.sha256Hex(for: data)
        let expectedHash: String? = {
            if let pinned = model.expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pinned.isEmpty {
                return pinned.lowercased()
            }
            if let sidecar = try? String(contentsOf: checksumURL(for: model.id), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               sidecar.count == 64 {
                return sidecar.lowercased()
            }
            return nil
        }()

        guard let expectedHash, actualDigest == expectedHash else {
            let msg = expectedHash == nil
                ? "Unverified model file on disk (missing expected SHA-256)."
                : "SHA-256 mismatch for \(model.displayName); re-download required."
            let failed = ModelInstallState.failed(message: msg)
            states[model.id] = failed
            return failed
        }

        let installed = ModelInstallState.installed(localURL: expectedFile, verifiedSHA256: actualDigest)
        states[model.id] = installed
        return installed
    }

    /// Downloads an optional model from its configured HTTPS URL, verifies SHA-256, and installs it atomically.
    public func downloadAndInstall(
        _ model: ModelDescriptor,
        session: URLSession = .shared,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ModelInstallState {
        guard model.requiresDownload else { return .builtIn }
        guard ModelLicenseGuard.isPermitted(licenseIdentifier: model.license.rawValue) else {
            let msg = "Rejected model \(model.displayName): unpermitted license."
            states[model.id] = .failed(message: msg)
            throw CameraError.modelError(reason: msg)
        }
        guard let urlString = model.downloadURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString),
              url.scheme?.lowercased() == "https" else {
            let msg = "No HTTPS download URL is configured for \(model.displayName)."
            states[model.id] = .failed(message: msg)
            throw CameraError.modelError(reason: msg)
        }

        states[model.id] = .downloading(progress: 0.05)
        onProgress?(0.05)

        do {
            let (tempURL, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let msg = "Download failed with HTTP \(http.statusCode) for \(model.displayName)."
                states[model.id] = .failed(message: msg)
                throw CameraError.modelError(reason: msg)
            }

            states[model.id] = .downloading(progress: 0.85)
            onProgress?(0.85)

            let payloadData = try Data(contentsOf: tempURL)
            guard !payloadData.isEmpty else {
                let msg = "Downloaded file for \(model.displayName) was empty."
                states[model.id] = .failed(message: msg)
                throw CameraError.modelError(reason: msg)
            }

            let expectedHash: String
            if let pinned = model.expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
               !pinned.isEmpty {
                expectedHash = pinned
            } else {
                let msg = "Missing expected SHA-256 checksum for \(model.displayName); refusing unverified install."
                states[model.id] = .failed(message: msg)
                throw CameraError.modelError(reason: msg)
            }

            let installed = try installVerifiedModel(model, payloadData: payloadData, expectedSHA256: expectedHash)
            onProgress?(1.0)
            return installed
        } catch let err as CameraError {
            throw err
        } catch {
            let msg = "Download failed for \(model.displayName): \(error.localizedDescription)"
            states[model.id] = .failed(message: msg)
            throw CameraError.modelError(reason: msg)
        }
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
            throw CameraError.modelError(reason: msg)
        }

        guard Self.verifySHA256(data: payloadData, expectedHex: expectedSHA256) else {
            let msg = "SHA-256 verification failed for \(model.displayName)."
            states[model.id] = .failed(message: msg)
            throw CameraError.modelError(reason: msg)
        }

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let targetURL = localFileURL(for: model.id)
        try payloadData.write(to: targetURL, options: .atomic)

        let digest = Self.sha256Hex(for: payloadData)
        try digest.write(to: checksumURL(for: model.id), atomically: true, encoding: .utf8)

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
        let hashURL = checksumURL(for: model.id)
        if FileManager.default.fileExists(atPath: hashURL.path) {
            try? FileManager.default.removeItem(at: hashURL)
        }
        states[model.id] = .notInstalled
    }

    private func localFileURL(for modelID: String) -> URL {
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        return storageDirectory.appendingPathComponent("\(safeName).mlpackage.bin")
    }

    private func checksumURL(for modelID: String) -> URL {
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        return storageDirectory.appendingPathComponent("\(safeName).sha256")
    }
}
