import Foundation
import ModelLab
import Observation

/// Main-actor view model coordinating Model Lab catalog state, real on-disk storage inventory,
/// orphan staging cleanup, and sequential A/B telemetry display.
@MainActor
@Observable
public final class ModelLabViewModel {
    public var selectedTier: ModelExecutionTier = .autoBest
    public private(set) var installStates: [String: ModelInstallState] = [:]
    public private(set) var storageSummary: ModelStorageSummary = ModelStorageSummary(
        installedEntries: [],
        totalInstalledBytes: 0,
        orphanedStagingFileCount: 0,
        orphanedStagingBytes: 0,
        quotaBytes: ModelStorageQuota().maxTotalBytes
    )
    public private(set) var latestComparison: ModelComparisonSessionResult?
    public private(set) var isComparing: Bool = false
    public var statusMessage: String?

    private let downloadManager: ModelDownloadManager
    private let storageInventory: ModelStorageInventory
    private let comparisonRunner: ModelComparisonRunner

    public init(
        downloadManager: ModelDownloadManager = ModelDownloadManager(),
        storageInventory: ModelStorageInventory = ModelStorageInventory(),
        comparisonRunner: ModelComparisonRunner = ModelComparisonRunner()
    ) {
        self.downloadManager = downloadManager
        self.storageInventory = storageInventory
        self.comparisonRunner = comparisonRunner
    }

    public func refresh() async {
        var updated: [String: ModelInstallState] = [:]
        for model in ModelCatalog.allModels {
            updated[model.id] = await downloadManager.state(for: model)
        }
        installStates = updated
        storageSummary = await storageInventory.scan()
        latestComparison = await comparisonRunner.lastSessionResult
    }

    public func downloadModel(_ model: ModelDescriptor) async {
        guard model.requiresDownload else { return }
        installStates[model.id] = .downloading(progress: 0.05)
        statusMessage = "Downloading \(model.displayName)..."
        do {
            let finalState = try await downloadManager.downloadAndInstall(model) { [weak self] progress in
                Task { @MainActor in
                    self?.installStates[model.id] = .downloading(progress: progress)
                }
            }
            installStates[model.id] = finalState
            await refresh()
            statusMessage = "Installed and verified \(model.displayName)."
        } catch {
            await refresh()
            statusMessage = error.localizedDescription
        }
    }

    public func removeModel(_ model: ModelDescriptor) async {
        do {
            try await downloadManager.deleteModel(model)
            await refresh()
            statusMessage = "Removed \(model.displayName) from local storage."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func pruneOrphanedStagingFiles() async {
        let reclaimed = await storageInventory.pruneOrphanedStagingFiles()
        await refresh()
        if reclaimed > 0 {
            let kb = Double(reclaimed) / 1024.0
            statusMessage = String(format: "Cleaned %.1f KB of interrupted staging files.", kb)
        } else {
            statusMessage = "No orphaned staging files found."
        }
    }

    public func purgeAllOptionalModels() async {
        do {
            let reclaimed = try await storageInventory.purgeAllOptionalModels()
            await refresh()
            let mb = Double(reclaimed) / (1024.0 * 1024.0)
            statusMessage = String(format: "Purged optional models (reclaimed %.2f MB).", mb)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    public func runDiagnosticComparison(
        sourceRGBAFloat: [Float],
        width: Int,
        height: Int,
        candidates: [ModelComparisonCandidate]
    ) async {
        guard !isComparing, !candidates.isEmpty else { return }
        isComparing = true
        defer { isComparing = false }

        let result = await comparisonRunner.compareSequentially(
            sourceRGBAFloat: sourceRGBAFloat,
            width: width,
            height: height,
            candidates: candidates
        )
        latestComparison = result
        statusMessage = "Completed sequential comparison across \(result.entries.count) models."
    }
}
