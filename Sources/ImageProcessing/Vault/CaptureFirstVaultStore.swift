import Foundation

/// Actor managing the Capture-First Merge-Later Vault on disk.
/// Immediately persists HEIC, DNG, burst frames, and auxiliary sidecars before background merging,
/// supports crash recovery of interrupted merges, and selects optimal burst reference frames.
public enum CaptureVaultError: Error, LocalizedError, Sendable, Equatable {
    case reservedFilename(String)

    public var errorDescription: String? {
        switch self {
        case .reservedFilename(let name):
            return "Filename '\(name)' is reserved by the Capture Vault."
        }
    }
}

public actor CaptureFirstVaultStore {
    private let rootDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(rootDirectory: URL? = nil) {
        if let dir = rootDirectory {
            self.rootDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("FinalCamCaptureVault", isDirectory: true)
        }
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    /// Creates a new capture bundle directory and writes its initial manifest atomically.
    public func createBundle(
        id: String = UUID().uuidString,
        route: SceneProcessingRoute
    ) throws -> CaptureVaultBundleManifest {
        let bundleDir = bundleDirectory(for: id)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        var rootURL = rootDirectory
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? rootURL.setResourceValues(resourceValues)
        let manifest = CaptureVaultBundleManifest(id: id, status: .capturedPendingMerge, route: route)
        try writeManifest(manifest)
        return manifest
    }

    /// Stores a raw payload (HEIC, DNG, burst frame, or auxiliary sidecar) inside a bundle and updates its manifest.
    @discardableResult
    public func storeAsset(
        bundleID: String,
        role: VaultAssetRole,
        filename: String,
        data: Data,
        exposureBiasEV: Float? = nil,
        iso: Double? = nil,
        sharpnessScore: Double? = nil,
        clippedHighlightFraction: Float? = nil
    ) throws -> CaptureVaultBundleManifest {
        let safeName = URL(fileURLWithPath: filename).lastPathComponent
        guard !safeName.isEmpty,
              safeName != ".",
              safeName != "..",
              safeName.lowercased() != "manifest.json" else {
            throw CaptureVaultError.reservedFilename(filename)
        }
        let fileURL = bundleDirectory(for: bundleID).appendingPathComponent(safeName, isDirectory: false)
        try data.write(to: fileURL, options: [.atomic])

        var manifest = try loadManifest(bundleID: bundleID)
        manifest.entries.removeAll { $0.relativeFilename == safeName }
        manifest.entries.append(
            VaultFileEntry(
                role: role,
                relativeFilename: safeName,
                byteSize: data.count,
                exposureBiasEV: exposureBiasEV,
                iso: iso,
                sharpnessScore: sharpnessScore,
                clippedHighlightFraction: clippedHighlightFraction
            )
        )
        try writeManifest(manifest)
        return manifest
    }

    /// Loads a bundle manifest from disk.
    public func loadManifest(bundleID: String) throws -> CaptureVaultBundleManifest {
        let url = manifestURL(for: bundleID)
        let data = try Data(contentsOf: url)
        return try decoder.decode(CaptureVaultBundleManifest.self, from: data)
    }

    /// Reads the raw bytes of a stored asset inside a bundle.
    public func loadAssetData(bundleID: String, relativeFilename: String) throws -> Data {
        let safeName = URL(fileURLWithPath: relativeFilename).lastPathComponent
        let fileURL = bundleDirectory(for: bundleID).appendingPathComponent(safeName, isDirectory: false)
        return try Data(contentsOf: fileURL)
    }

    /// Updates a bundle's merge lifecycle status and optional error message.
    @discardableResult
    public func updateStatus(
        bundleID: String,
        status: VaultMergeStatus,
        errorMessage: String? = nil
    ) throws -> CaptureVaultBundleManifest {
        var manifest = try loadManifest(bundleID: bundleID)
        manifest.status = status
        manifest.lastErrorMessage = errorMessage
        try writeManifest(manifest)
        return manifest
    }

    /// Selects the highest-quality burst reference frame (prioritizing sharpness, near-0 EV, low ISO, low highlight clipping)
    /// and records the choice in the bundle manifest.
    @discardableResult
    public func selectBestBurstReferenceFrame(bundleID: String) throws -> VaultFileEntry? {
        var manifest = try loadManifest(bundleID: bundleID)
        let burstEntries = manifest.entries.filter { $0.role == .burstFrame }
        guard !burstEntries.isEmpty else { return nil }

        let best = burstEntries.max { a, b in
            Self.referenceQualityScore(a) < Self.referenceQualityScore(b)
        }
        manifest.selectedReferenceFilename = best?.relativeFilename
        try writeManifest(manifest)
        return best
    }

    /// Scans all bundles on startup and resets any interrupted `.merging` jobs back to `.capturedPendingMerge`
    /// so background merging can resume safely without losing captures.
    public func recoverIncompleteMerges() throws -> [String] {
        guard FileManager.default.fileExists(atPath: rootDirectory.path) else { return [] }
        let contents = try FileManager.default.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var recoveredIDs: [String] = []
        for dirURL in contents {
            let id = dirURL.lastPathComponent
            guard FileManager.default.fileExists(atPath: manifestURL(for: id).path) else { continue }
            do {
                var manifest = try loadManifest(bundleID: id)
                if manifest.status == .merging {
                    manifest.status = .capturedPendingMerge
                    manifest.lastErrorMessage = "Recovered interrupted background merge."
                    try writeManifest(manifest)
                    recoveredIDs.append(id)
                }
            } catch {
                // Skip damaged/corrupted vault manifests so one bad record never blocks recovery of healthy bundles.
                continue
            }
        }
        return recoveredIDs.sorted()
    }

    /// Executes a caller-provided background merge closure on a pending bundle with full state transitions
    /// (`.merging` -> `.mergedReady` or `.failedRecoverable`).
    @discardableResult
    public func runBackgroundMerge(
        bundleID: String,
        outputFileExtension: String? = nil,
        mergeOperation: @Sendable (CaptureVaultBundleManifest) async throws -> Data
    ) async throws -> CaptureVaultBundleManifest {
        var manifest = try updateStatus(bundleID: bundleID, status: .merging, errorMessage: nil)
        do {
            let mergedData = try await mergeOperation(manifest)
            let ext = Self.resolveExtension(override: outputFileExtension, data: mergedData)
            manifest = try storeAsset(
                bundleID: bundleID,
                role: .mergedOutput,
                filename: "merged_output.\(ext)",
                data: mergedData
            )
            return try updateStatus(bundleID: bundleID, status: .mergedReady, errorMessage: nil)
        } catch {
            _ = try? updateStatus(bundleID: bundleID, status: .failedRecoverable, errorMessage: error.localizedDescription)
            throw error
        }
    }

    private static func resolveExtension(override: String?, data: Data) -> String {
        if let override {
            let cleaned = override.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            if !cleaned.isEmpty { return cleaned }
        }
        if data.count >= 2 && data[0] == 0xFF && data[1] == 0xD8 { return "jpg" }
        if data.count >= 4 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47 { return "png" }
        if data.count >= 4 && ((data[0] == 0x49 && data[1] == 0x49) || (data[0] == 0x4D && data[1] == 0x4D)) { return "dng" }
        return "heic"
    }

    /// Deletes a capture bundle cleanly from disk.
    public func deleteBundle(bundleID: String) throws {
        let dir = bundleDirectory(for: bundleID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Prunes completed/failed vault bundles, keeping only the `maxCount` most recent bundles on disk
    /// so local storage never grows unboundedly across capture sessions.
    @discardableResult
    public func pruneOldBundles(keepingMostRecent maxCount: Int = 8) -> Int {
        guard maxCount >= 0, FileManager.default.fileExists(atPath: rootDirectory.path) else { return 0 }
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var candidates: [(id: String, date: Date)] = []
        for dir in dirs {
            let id = dir.lastPathComponent
            guard let manifest = try? loadManifest(bundleID: id) else {
                // Remove unreadable orphaned directories older than retention limit
                candidates.append((id: id, date: .distantPast))
                continue
            }
            // Never prune an actively merging or pending bundle
            if manifest.status == .merging || manifest.status == .capturedPendingMerge {
                continue
            }
            let modDate = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            candidates.append((id: id, date: modDate))
        }

        candidates.sort { $0.date > $1.date }
        guard candidates.count > maxCount else { return 0 }
        var removed = 0
        for item in candidates.dropFirst(maxCount) {
            if (try? deleteBundle(bundleID: item.id)) != nil {
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Private Helpers

    private func bundleDirectory(for bundleID: String) -> URL {
        var safeID = bundleID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        if safeID.isEmpty || safeID == "." || safeID == ".." {
            safeID = "bundle_invalid"
        }
        return rootDirectory.appendingPathComponent(safeID, isDirectory: true)
    }

    private func manifestURL(for bundleID: String) -> URL {
        bundleDirectory(for: bundleID).appendingPathComponent("manifest.json", isDirectory: false)
    }

    private func writeManifest(_ manifest: CaptureVaultBundleManifest) throws {
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL(for: manifest.id), options: [.atomic])
    }

    private static func referenceQualityScore(_ entry: VaultFileEntry) -> Double {
        let sharpness = entry.sharpnessScore ?? 0.5
        let evPenalty = Double(abs(entry.exposureBiasEV ?? 0.0)) * 0.25
        let isoPenalty = log2(max(entry.iso ?? 100.0, 50.0) / 50.0) * 0.08
        let clipPenalty = Double(entry.clippedHighlightFraction ?? 0.0) * 1.5
        return sharpness - evPenalty - isoPenalty - clipPenalty
    }
}
