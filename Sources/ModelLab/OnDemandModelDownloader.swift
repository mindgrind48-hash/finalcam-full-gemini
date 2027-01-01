import CryptoKit
import Foundation

/// Progress snapshot emitted while downloading and verifying an on-demand Core ML artifact.
public struct ModelDownloadProgress: Sendable, Equatable {
    public let modelID: String
    public let bytesReceived: Int64
    public let totalExpectedBytes: Int64
    public let fractionCompleted: Double

    public init(modelID: String, bytesReceived: Int64, totalExpectedBytes: Int64) {
        self.modelID = modelID
        self.bytesReceived = Swift.max(0, bytesReceived)
        self.totalExpectedBytes = Swift.max(1, totalExpectedBytes)
        self.fractionCompleted = min(max(Double(self.bytesReceived) / Double(self.totalExpectedBytes), 0.0), 1.0)
    }
}

/// Recoverable errors produced during on-demand model download, verification, or storage promotion.
public enum OnDemandModelDownloadError: Error, Sendable, Equatable, LocalizedError {
    case validationFailed(ModelManifestValidationError)
    case quotaExceeded(requiredBytes: Int64, availableBytes: Int64)
    case downloadAlreadyInProgress(modelID: String)
    case transportFailed(modelID: String, reason: String)
    case byteCountMismatch(modelID: String, expected: Int64, actual: Int64)
    case checksumMismatch(modelID: String, expected: String, actual: String)
    case cancelled(modelID: String)

    public var errorDescription: String? {
        switch self {
        case .validationFailed(let err):
            return err.localizedDescription
        case .quotaExceeded(let required, let available):
            return "Insufficient Model Lab storage quota: need \(required) bytes, \(available) bytes available."
        case .downloadAlreadyInProgress(let modelID):
            return "A download is already in progress for model '\(modelID)'."
        case .transportFailed(let modelID, let reason):
            return "Failed to download model '\(modelID)': \(reason)"
        case .byteCountMismatch(let modelID, let expected, let actual):
            return "Downloaded size mismatch for '\(modelID)': expected \(expected) bytes, received \(actual) bytes."
        case .checksumMismatch(let modelID, let expected, let actual):
            return "SHA-256 verification failed for '\(modelID)': expected \(expected), got \(actual)."
        case .cancelled(let modelID):
            return "Download cancelled for model '\(modelID)'."
        }
    }
}

/// Transport abstraction allowing `OnDemandModelDownloader` to use `URLSession` in production
/// and deterministic in-memory chunk streams in unit tests.
public protocol ModelDownloadTransport: Sendable {
    func download(
        from url: URL,
        to stagingFileURL: URL,
        onProgress: @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64
}

/// Production HTTPS transport backed by `URLSession.shared`.
public struct URLSessionModelDownloadTransport: ModelDownloadTransport {
    public init() {}

    public func download(
        from url: URL,
        to stagingFileURL: URL,
        onProgress: @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64 {
        let (bytesStream, response) = try await URLSession.shared.bytes(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OnDemandModelDownloadError.transportFailed(
                modelID: url.lastPathComponent,
                reason: "HTTP status \(http.statusCode)"
            )
        }

        let expectedLength = response.expectedContentLength > 0 ? response.expectedContentLength : 1
        FileManager.default.createFile(atPath: stagingFileURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: stagingFileURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var received: Int64 = 0

        for try await byte in bytesStream {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 64 * 1024 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                await onProgress(received, expectedLength)
            }
        }

        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
            await onProgress(received, expectedLength)
        }

        return received
    }
}

/// Result of a verified on-demand model package download.
public struct VerifiedModelInstallRecord: Sendable, Equatable, Codable {
    public let modelID: String
    public let version: String
    public let localFileURL: URL
    public let verifiedSHA256: String
    public let byteCount: Int64
    public let installedAtISO8601: String

    public init(
        modelID: String,
        version: String,
        localFileURL: URL,
        verifiedSHA256: String,
        byteCount: Int64,
        installedAtISO8601: String
    ) {
        self.modelID = modelID
        self.version = version
        self.localFileURL = localFileURL
        self.verifiedSHA256 = verifiedSHA256
        self.byteCount = byteCount
        self.installedAtISO8601 = installedAtISO8601
    }
}

/// Actor managing on-demand model downloads with quota enforcement, live progress,
/// clean cancellation, atomic `.part` staging, and mandatory SHA-256 verification.
public actor OnDemandModelDownloader {
    private let storageDirectory: URL
    private let quota: ModelStorageQuota
    private let transport: any ModelDownloadTransport
    private var activeTasks: [String: Task<VerifiedModelInstallRecord, Error>] = [:]
    private var latestProgress: [String: ModelDownloadProgress] = [:]

    public init(
        storageDirectory: URL? = nil,
        quota: ModelStorageQuota = ModelStorageQuota(),
        transport: any ModelDownloadTransport = URLSessionModelDownloadTransport()
    ) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = support.appendingPathComponent("FinalCamModels", isDirectory: true)
        }
        self.quota = quota
        self.transport = transport
    }

    /// Returns the most recent progress snapshot for an active or recently completed download.
    public func progress(for modelID: String) -> ModelDownloadProgress? {
        latestProgress[modelID]
    }

    /// Cancels an in-flight download and removes any partial staging file.
    public func cancelDownload(for modelID: String) {
        if let task = activeTasks.removeValue(forKey: modelID) {
            task.cancel()
        }
        let staging = stagingFileURL(for: modelID)
        try? FileManager.default.removeItem(at: staging)
        latestProgress.removeValue(forKey: modelID)
    }

    /// Downloads, verifies byte count and SHA-256, and atomically installs `artifact`.
    public func downloadAndInstall(
        artifact: ModelPackageArtifact,
        onProgress: (@Sendable (ModelDownloadProgress) async -> Void)? = nil
    ) async throws -> VerifiedModelInstallRecord {
        do {
            try ModelManifestFeed.validateArtifact(artifact)
        } catch let err as ModelManifestValidationError {
            throw OnDemandModelDownloadError.validationFailed(err)
        }

        guard activeTasks[artifact.modelID] == nil else {
            throw OnDemandModelDownloadError.downloadAlreadyInProgress(modelID: artifact.modelID)
        }

        let currentBytes = computeCurrentInstalledBytes(excludingModelID: artifact.modelID)
        guard quota.canFit(additionalBytes: artifact.expectedByteCount, currentUsedBytes: currentBytes) else {
            let available = Swift.max(0, quota.maxTotalBytes - currentBytes)
            throw OnDemandModelDownloadError.quotaExceeded(
                requiredBytes: artifact.expectedByteCount,
                availableBytes: available
            )
        }

        guard let url = artifact.downloadURL else {
            throw OnDemandModelDownloadError.validationFailed(
                .insecureDownloadURL(modelID: artifact.modelID, urlString: artifact.downloadURLString)
            )
        }

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let stagingURL = stagingFileURL(for: artifact.modelID)
        let finalURL = finalFileURL(for: artifact.modelID)
        try? FileManager.default.removeItem(at: stagingURL)

        let transportRef = self.transport
        let expectedBytes = artifact.expectedByteCount
        let expectedSHA = artifact.expectedSHA256
        let modelID = artifact.modelID
        let version = artifact.version

        let downloadTask = Task<VerifiedModelInstallRecord, Error> {
            defer {
                try? FileManager.default.removeItem(at: stagingURL)
            }

            let receivedBytes: Int64
            do {
                receivedBytes = try await transportRef.download(from: url, to: stagingURL) { received, total in
                    let snapshot = ModelDownloadProgress(
                        modelID: modelID,
                        bytesReceived: received,
                        totalExpectedBytes: total > 0 ? total : expectedBytes
                    )
                    await self.recordProgress(snapshot)
                    if let onProgress {
                        await onProgress(snapshot)
                    }
                }
            } catch is CancellationError {
                throw OnDemandModelDownloadError.cancelled(modelID: modelID)
            } catch let err as OnDemandModelDownloadError {
                throw err
            } catch {
                throw OnDemandModelDownloadError.transportFailed(modelID: modelID, reason: error.localizedDescription)
            }

            if Task.isCancelled {
                throw OnDemandModelDownloadError.cancelled(modelID: modelID)
            }

            guard receivedBytes == expectedBytes else {
                throw OnDemandModelDownloadError.byteCountMismatch(
                    modelID: modelID,
                    expected: expectedBytes,
                    actual: receivedBytes
                )
            }

            let actualSHA = try Self.streamingSHA256Hex(ofFileAt: stagingURL)
            guard actualSHA == expectedSHA else {
                throw OnDemandModelDownloadError.checksumMismatch(
                    modelID: modelID,
                    expected: expectedSHA,
                    actual: actualSHA
                )
            }

            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: stagingURL, to: finalURL)

            let formatter = ISO8601DateFormatter()
            return VerifiedModelInstallRecord(
                modelID: modelID,
                version: version,
                localFileURL: finalURL,
                verifiedSHA256: actualSHA,
                byteCount: receivedBytes,
                installedAtISO8601: formatter.string(from: Date())
            )
        }

        activeTasks[modelID] = downloadTask
        defer {
            activeTasks.removeValue(forKey: modelID)
        }

        return try await downloadTask.value
    }

    private func recordProgress(_ snapshot: ModelDownloadProgress) {
        latestProgress[snapshot.modelID] = snapshot
    }

    private func computeCurrentInstalledBytes(excludingModelID: String) -> Int64 {
        let excludedName = finalFileURL(for: excludingModelID).lastPathComponent
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for fileURL in urls where fileURL.lastPathComponent != excludedName && !fileURL.pathExtension.elementsEqual("part") {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func stagingFileURL(for modelID: String) -> URL {
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        return storageDirectory.appendingPathComponent("\(safeName).mlpackage.bin.part")
    }

    private func finalFileURL(for modelID: String) -> URL {
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        return storageDirectory.appendingPathComponent("\(safeName).mlpackage.bin")
    }

    /// Computes lowercase hex SHA-256 by streaming 64 KB chunks so large model files never spike RAM.
    public static func streamingSHA256Hex(ofFileAt fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
