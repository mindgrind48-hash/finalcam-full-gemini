import Foundation

/// Immutable, value-typed non-destructive undo/redo stack for `ImageEditRecipe` adjustments.
public struct EditHistoryStack: Sendable, Equatable, Codable {
    public private(set) var undoStack: [ImageEditRecipe]
    public private(set) var currentRecipe: ImageEditRecipe
    public private(set) var redoStack: [ImageEditRecipe]
    public let maxHistoryCount: Int

    public init(
        initialRecipe: ImageEditRecipe = .identity,
        maxHistoryCount: Int = 50
    ) {
        self.undoStack = []
        self.currentRecipe = initialRecipe.clamped()
        self.redoStack = []
        self.maxHistoryCount = Swift.max(1, maxHistoryCount)
    }

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public var canRedo: Bool {
        !redoStack.isEmpty
    }

    /// Commits a new recipe snapshot onto the history stack and clears redo history.
    public mutating func push(_ nextRecipe: ImageEditRecipe) {
        let clamped = nextRecipe.clamped()
        guard clamped != currentRecipe else { return }
        undoStack.append(currentRecipe)
        if undoStack.count > maxHistoryCount {
            undoStack.removeFirst(undoStack.count - maxHistoryCount)
        }
        currentRecipe = clamped
        redoStack.removeAll()
    }

    /// Steps backward one edit state if available.
    @discardableResult
    public mutating func undo() -> ImageEditRecipe {
        guard let previous = undoStack.popLast() else {
            return currentRecipe
        }
        redoStack.append(currentRecipe)
        currentRecipe = previous
        return currentRecipe
    }

    /// Steps forward one edit state if available.
    @discardableResult
    public mutating func redo() -> ImageEditRecipe {
        guard let next = redoStack.popLast() else {
            return currentRecipe
        }
        undoStack.append(currentRecipe)
        currentRecipe = next
        return currentRecipe
    }

    /// Resets to `.identity` while preserving the prior state on the undo stack.
    @discardableResult
    public mutating func resetToOriginal() -> ImageEditRecipe {
        push(.identity)
        return currentRecipe
    }
}

/// Actor persisting non-destructive JSON sidecar edit recipes keyed by `PHAsset.localIdentifier`
/// so original captured photo files in PhotoKit are never modified.
public actor EditRecipeStore {
    private let storageDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = base.appendingPathComponent("FinalCamRecipes", isDirectory: true)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    /// Loads a saved non-destructive recipe for `assetIdentifier`, returning `.identity` if none exists.
    public func loadRecipe(for assetIdentifier: String) -> ImageEditRecipe {
        let url = fileURL(for: assetIdentifier)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(ImageEditRecipe.self, from: data) else {
            return .identity
        }
        return decoded.clamped()
    }

    /// Persists a non-destructive recipe sidecar for `assetIdentifier`.
    /// If the recipe is `.identity`, removes any existing sidecar file to keep storage tidy.
    public func saveRecipe(_ recipe: ImageEditRecipe, for assetIdentifier: String) throws {
        let clamped = recipe.clamped()
        let url = fileURL(for: assetIdentifier)

        if clamped.isIdentity {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let data = try encoder.encode(clamped)
        try data.write(to: url, options: .atomic)
    }

    /// Deletes any stored sidecar recipe for `assetIdentifier`.
    public func deleteRecipe(for assetIdentifier: String) throws {
        let url = fileURL(for: assetIdentifier)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func fileURL(for assetIdentifier: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = assetIdentifier.unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "_"
        }.joined()
        let safeName = sanitized.isEmpty ? "unknown_asset" : sanitized
        return storageDirectory.appendingPathComponent("\(safeName).recipe.json")
    }
}
