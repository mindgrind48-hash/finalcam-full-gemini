import Foundation

/// Per-model on-disk footprint entry measured from the local filesystem.
public struct InstalledModelDiskEntry: Identifiable, Sendable, Equatable, Codable {
    public var id: String { modelID }
    public let modelID: String
    public let fileURL: URL
    public let byteCount: Int64

    public init(modelID: String, fileURL: URL, byteCount: Int64) {
        self.modelID = modelID
        self.fileURL = fileURL
        self.byteCount = Swift.max(0, byteCount)
    }
}

/// Real on-disk storage summary for Model Lab optional packages and orphaned staging files.
public struct ModelStorageSummary: Sendable, Equatable, Codable {
    public let installedEntries: [InstalledModelDiskEntry]
    public let totalInstalledBytes: Int64
    public let orphanedStagingFileCount: Int
    public let orphanedStagingBytes: Int64
    public let quotaBytes: Int64

    public var quotaUtilizationFraction: Double {
        guard quotaBytes > 0 else { return 0.0 }
        return min(max(Double(totalInstalledBytes) / Double(quotaBytes), 0.0), 1.0)
    }

    public init(
        installedEntries: [InstalledModelDiskEntry],
        totalInstalledBytes: Int64,
        orphanedStagingFileCount: Int,
        orphanedStagingBytes: Int64,
        quotaBytes: Int64
    ) {
        self.installedEntries = installedEntries
        self.totalInstalledBytes = Swift.max(0, totalInstalledBytes)
        self.orphanedStagingFileCount = Swift.max(0, orphanedStagingFileCount)
        self.orphanedStagingBytes = Swift.max(0, orphanedStagingBytes)
        self.quotaBytes = Swift.max(1, quotaBytes)
    }
}

/// Actor auditing on-disk Model Lab storage, pruning orphaned `.part` staging files,
/// and reclaiming storage cleanly when optional models are deleted.
public actor ModelStorageInventory {
    private let storageDirectory: URL
    private let quota: ModelStorageQuota

    public init(
        storageDirectory: URL? = nil,
        quota: ModelStorageQuota = ModelStorageQuota()
    ) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = support.appendingPathComponent("FinalCamModels", isDirectory: true)
        }
        self.quota = quota
    }

    /// Scans the local storage directory and reports real on-disk byte counts.
    public func scan() -> ModelStorageSummary {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ModelStorageSummary(
                installedEntries: [],
                totalInstalledBytes: 0,
                orphanedStagingFileCount: 0,
                orphanedStagingBytes: 0,
                quotaBytes: quota.maxTotalBytes
            )
        }

        var entries: [InstalledModelDiskEntry] = []
        var totalInstalled: Int64 = 0
        var orphanCount = 0
        var orphanBytes: Int64 = 0

        for url in urls {
            let size = Self.measuredBytes(at: url)
            if url.pathExtension.lowercased() == "part" {
                orphanCount += 1
                orphanBytes += size
            } else if url.lastPathComponent.hasSuffix(".mlpackage.bin") {
                let modelID = String(url.lastPathComponent.dropLast(".mlpackage.bin".count))
                entries.append(InstalledModelDiskEntry(modelID: modelID, fileURL: url, byteCount: size))
                totalInstalled += size
            }
        }

        entries.sort { $0.modelID < $1.modelID }
        return ModelStorageSummary(
            installedEntries: entries,
            totalInstalledBytes: totalInstalled,
            orphanedStagingFileCount: orphanCount,
            orphanedStagingBytes: orphanBytes,
            quotaBytes: quota.maxTotalBytes
        )
    }

    /// Removes orphaned `.part` staging files left behind by interrupted downloads and returns bytes reclaimed.
    @discardableResult
    public func pruneOrphanedStagingFiles() -> Int64 {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var reclaimed: Int64 = 0
        for url in urls where url.pathExtension.lowercased() == "part" {
            let size = Self.measuredBytes(at: url)
            if (try? FileManager.default.removeItem(at: url)) != nil {
                reclaimed += size
            }
        }
        return reclaimed
    }

    /// Removes a specific installed optional model by ID.
    public func deleteModel(modelID: String) throws {
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        let target = storageDirectory.appendingPathComponent("\(safeName).mlpackage.bin")
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
    }

    /// Deletes all installed optional model packages and staging files, returning total bytes reclaimed.
    @discardableResult
    public func purgeAllOptionalModels() throws -> Int64 {
        let summary = scan()
        let total = summary.totalInstalledBytes + summary.orphanedStagingBytes
        if FileManager.default.fileExists(atPath: storageDirectory.path) {
            let urls = try FileManager.default.contentsOfDirectory(at: storageDirectory, includingPropertiesForKeys: nil)
            for url in urls {
                try FileManager.default.removeItem(at: url)
            }
        }
        return total
    }

    private static func measuredBytes(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
           values.isDirectory != true {
            return Int64(values.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var sum: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sum += Int64(size)
            }
        }
        return sum
    }
}
