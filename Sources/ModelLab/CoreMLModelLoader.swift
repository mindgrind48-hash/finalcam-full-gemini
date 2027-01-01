@preconcurrency import CoreML
import Foundation

/// Tensor shape and feature contract verified before invoking Core ML inference.
public struct CoreMLTensorSpec: Sendable, Equatable, Codable {
    public let featureName: String
    /// Expected tensor dimensions; negative values (`-1`) represent flexible/dynamic axes.
    public let expectedShape: [Int]

    public init(featureName: String, expectedShape: [Int]) {
        self.featureName = featureName
        self.expectedShape = expectedShape
    }

    public func matches(actualShape: [Int]) -> Bool {
        guard actualShape.count == expectedShape.count else { return false }
        for (expected, actual) in zip(expectedShape, actualShape) {
            if expected >= 0 && expected != actual {
                return false
            }
        }
        return true
    }
}

/// Sendable snapshot of a compiled Core ML model's input and output feature shapes.
public struct CoreMLModelSchemaSnapshot: Sendable, Equatable {
    public let inputShapes: [String: [Int]]
    public let outputShapes: [String: [Int]]

    public init(inputShapes: [String: [Int]], outputShapes: [String: [Int]]) {
        self.inputShapes = inputShapes
        self.outputShapes = outputShapes
    }
}

/// Validation and lifecycle errors raised by `CoreMLModelLoader`.
public enum CoreMLModelLoadError: Error, Sendable, Equatable, LocalizedError {
    case modelFileMissing(path: String)
    case missingInputFeature(name: String)
    case missingOutputFeature(name: String)
    case tensorShapeMismatch(featureName: String, expected: [Int], actual: [Int])
    case compileOrLoadFailed(reason: String)

    public var errorDescription: String? {
        switch self {
        case .modelFileMissing(let path):
            return "Core ML model package not found at '\(path)'."
        case .missingInputFeature(let name):
            return "Core ML model is missing required input feature '\(name)'."
        case .missingOutputFeature(let name):
            return "Core ML model is missing required output feature '\(name)'."
        case .tensorShapeMismatch(let feature, let expected, let actual):
            return "Tensor shape mismatch for '\(feature)': expected \(expected), got \(actual)."
        case .compileOrLoadFailed(let reason):
            return "Failed to compile or load Core ML model: \(reason)"
        }
    }
}

/// Actor managing compiled `.mlmodelc` caching, strict input/output tensor schema validation,
/// and scoped load-then-immediate-unload execution to respect iOS Jetsam memory ceilings.
public actor CoreMLModelLoader {
    private let compiledCacheDirectory: URL
    private var compiledURLCache: [String: URL] = [:]

    public init(compiledCacheDirectory: URL? = nil) {
        if let compiledCacheDirectory {
            self.compiledCacheDirectory = compiledCacheDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.compiledCacheDirectory = caches.appendingPathComponent("FinalCamCompiledModels", isDirectory: true)
        }
    }

    /// Maps `CoreMLComputePreference` to Apple's public `MLComputeUnits`.
    public static func mlComputeUnits(for preference: CoreMLComputePreference) -> MLComputeUnits {
        switch preference {
        case .cpuAndNeuralEngine:
            return .cpuAndNeuralEngine
        case .cpuAndGPU:
            return .cpuAndGPU
        case .all:
            return .all
        case .cpuOnly:
            return .cpuOnly
        }
    }

    /// Validates a model's input and output tensor schema against expected specs before running inference.
    public static func validateSchema(
        _ schema: CoreMLModelSchemaSnapshot,
        expectedInputs: [CoreMLTensorSpec],
        expectedOutputs: [CoreMLTensorSpec]
    ) throws {
        for inputSpec in expectedInputs {
            guard let actual = schema.inputShapes[inputSpec.featureName] else {
                throw CoreMLModelLoadError.missingInputFeature(name: inputSpec.featureName)
            }
            guard inputSpec.matches(actualShape: actual) else {
                throw CoreMLModelLoadError.tensorShapeMismatch(
                    featureName: inputSpec.featureName,
                    expected: inputSpec.expectedShape,
                    actual: actual
                )
            }
        }

        for outputSpec in expectedOutputs {
            guard let actual = schema.outputShapes[outputSpec.featureName] else {
                throw CoreMLModelLoadError.missingOutputFeature(name: outputSpec.featureName)
            }
            guard outputSpec.matches(actualShape: actual) else {
                throw CoreMLModelLoadError.tensorShapeMismatch(
                    featureName: outputSpec.featureName,
                    expected: outputSpec.expectedShape,
                    actual: actual
                )
            }
        }
    }

    /// Compiles an `.mlpackage` or `.mlmodel` once and caches the resulting `.mlmodelc` directory on disk.
    public func compiledModelURL(for modelID: String, sourceURL: URL) throws -> URL {
        if let cached = compiledURLCache[modelID], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw CoreMLModelLoadError.modelFileMissing(path: sourceURL.path)
        }

        if sourceURL.pathExtension.lowercased() == "mlmodelc" {
            compiledURLCache[modelID] = sourceURL
            return sourceURL
        }

        try FileManager.default.createDirectory(at: compiledCacheDirectory, withIntermediateDirectories: true)
        let safeName = modelID.replacingOccurrences(of: "/", with: "_")
        let destination = compiledCacheDirectory.appendingPathComponent("\(safeName).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            compiledURLCache[modelID] = destination
            return destination
        }

        do {
            let tempCompiled = try MLModel.compileModel(at: sourceURL)
            try FileManager.default.moveItem(at: tempCompiled, to: destination)
            compiledURLCache[modelID] = destination
            return destination
        } catch {
            throw CoreMLModelLoadError.compileOrLoadFailed(reason: error.localizedDescription)
        }
    }

    /// Loads the compiled Core ML model, validates its schema, executes `body` inside the actor,
    /// and drops the `MLModel` reference immediately on exit so memory returns to baseline.
    public func withLoadedModel<T: Sendable>(
        modelID: String,
        sourceURL: URL,
        computePreference: CoreMLComputePreference = .cpuAndNeuralEngine,
        expectedInputs: [CoreMLTensorSpec] = [],
        expectedOutputs: [CoreMLTensorSpec] = [],
        body: (MLModel) throws -> T
    ) throws -> T {
        let compiledURL = try compiledModelURL(for: modelID, sourceURL: sourceURL)
        let config = MLModelConfiguration()
        config.computeUnits = Self.mlComputeUnits(for: computePreference)
        config.allowLowPrecisionAccumulationOnGPU = true

        let loadedModel: MLModel
        do {
            loadedModel = try MLModel(contentsOf: compiledURL, configuration: config)
        } catch {
            throw CoreMLModelLoadError.compileOrLoadFailed(reason: error.localizedDescription)
        }

        if !expectedInputs.isEmpty || !expectedOutputs.isEmpty {
            let schema = Self.extractSchema(from: loadedModel.modelDescription)
            try Self.validateSchema(schema, expectedInputs: expectedInputs, expectedOutputs: expectedOutputs)
        }

        return try body(loadedModel)
    }

    /// Evicts cached compiled `.mlmodelc` bundles from disk to reclaim storage.
    public func clearCompiledCache() {
        compiledURLCache.removeAll()
        if let urls = try? FileManager.default.contentsOfDirectory(at: compiledCacheDirectory, includingPropertiesForKeys: nil) {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func extractSchema(from description: MLModelDescription) -> CoreMLModelSchemaSnapshot {
        func shapes(from features: [String: MLFeatureDescription]) -> [String: [Int]] {
            var result: [String: [Int]] = [:]
            for (name, desc) in features {
                if let arrayConstraint = desc.multiArrayConstraint {
                    result[name] = arrayConstraint.shape.map { $0.intValue }
                } else if let imgConstraint = desc.imageConstraint {
                    result[name] = [1, 3, imgConstraint.pixelsHigh, imgConstraint.pixelsWide]
                }
            }
            return result
        }
        return CoreMLModelSchemaSnapshot(
            inputShapes: shapes(from: description.inputDescriptionsByName),
            outputShapes: shapes(from: description.outputDescriptionsByName)
        )
    }
}
