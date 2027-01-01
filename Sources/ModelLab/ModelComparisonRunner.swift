import CryptoKit
import Foundation
import os

/// Measured execution record for one model inside an A/B side-by-side comparison session.
/// Reports only actual measured wall-clock latency, Jetsam headroom delta, and thermal state.
public struct ModelComparisonEntry: Identifiable, Sendable, Equatable, Codable {
    public var id: String { modelID }
    public let modelID: String
    public let modelDisplayName: String
    public let tier: ModelExecutionTier
    public let succeeded: Bool
    public let measuredLatencyMilliseconds: Double
    public let measuredMemoryHeadroomDeltaBytes: Int64
    public let thermalStateLabel: String
    public let outputPixelDigest: String?
    public let notes: String

    public init(
        modelID: String,
        modelDisplayName: String,
        tier: ModelExecutionTier,
        succeeded: Bool,
        measuredLatencyMilliseconds: Double,
        measuredMemoryHeadroomDeltaBytes: Int64,
        thermalStateLabel: String,
        outputPixelDigest: String?,
        notes: String
    ) {
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.tier = tier
        self.succeeded = succeeded
        self.measuredLatencyMilliseconds = Swift.max(0.0, measuredLatencyMilliseconds)
        self.measuredMemoryHeadroomDeltaBytes = Swift.max(0, measuredMemoryHeadroomDeltaBytes)
        self.thermalStateLabel = thermalStateLabel
        self.outputPixelDigest = outputPixelDigest
        self.notes = notes
    }
}

/// Complete A/B comparison result produced by running multiple models sequentially
/// on the exact same unmodified source photo buffer.
public struct ModelComparisonSessionResult: Sendable, Equatable, Codable {
    public let inputWidth: Int
    public let inputHeight: Int
    public let inputPixelDigest: String
    public let entries: [ModelComparisonEntry]
    public let createdAtISO8601: String

    public init(
        inputWidth: Int,
        inputHeight: Int,
        inputPixelDigest: String,
        entries: [ModelComparisonEntry],
        createdAtISO8601: String
    ) {
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.inputPixelDigest = inputPixelDigest
        self.entries = entries
        self.createdAtISO8601 = createdAtISO8601
    }
}

/// Descriptor + inference closure pair passed into `ModelComparisonRunner`.
public struct ModelComparisonCandidate: Sendable {
    public let model: ModelDescriptor
    public let runInference: @Sendable ([Float], Int, Int) async throws -> [Float]

    public init(
        model: ModelDescriptor,
        runInference: @escaping @Sendable ([Float], Int, Int) async throws -> [Float]
    ) {
        self.model = model
        self.runInference = runInference
    }
}

/// Actor running A/B side-by-side comparisons strictly sequentially through `SequentialModelRunner`
/// so only one model occupies memory at a time on the exact same original photo.
public actor ModelComparisonRunner {
    private let sequentialRunner: SequentialModelRunner
    public private(set) var lastSessionResult: ModelComparisonSessionResult?

    public init(sequentialRunner: SequentialModelRunner = SequentialModelRunner()) {
        self.sequentialRunner = sequentialRunner
    }

    /// Executes each candidate strictly one at a time on `sourceRGBAFloat`, recording real
    /// latency, Jetsam headroom delta (`os_proc_available_memory`), thermal state, and output digest.
    public func compareSequentially(
        sourceRGBAFloat: [Float],
        width: Int,
        height: Int,
        candidates: [ModelComparisonCandidate],
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) async -> ModelComparisonSessionResult {
        let inputDigest = Self.floatBufferDigest(sourceRGBAFloat)
        var entries: [ModelComparisonEntry] = []
        entries.reserveCapacity(candidates.count)

        for candidate in candidates {
            let headroomBefore = Int64(os_proc_available_memory())
            do {
                let (outputPixels, telemetry) = try await sequentialRunner.runSequentially(
                    model: candidate.model,
                    thermalState: thermalState
                ) {
                    try await candidate.runInference(sourceRGBAFloat, width, height)
                }
                let headroomAfter = Int64(os_proc_available_memory())
                let deltaBytes = Swift.max(0, headroomBefore - headroomAfter)
                let outputDigest = Self.floatBufferDigest(outputPixels)

                entries.append(
                    ModelComparisonEntry(
                        modelID: candidate.model.id,
                        modelDisplayName: candidate.model.displayName,
                        tier: candidate.model.tier,
                        succeeded: true,
                        measuredLatencyMilliseconds: telemetry.measuredLatencyMilliseconds,
                        measuredMemoryHeadroomDeltaBytes: deltaBytes,
                        thermalStateLabel: telemetry.thermalStateLabel,
                        outputPixelDigest: outputDigest,
                        notes: telemetry.notes
                    )
                )
            } catch {
                entries.append(
                    ModelComparisonEntry(
                        modelID: candidate.model.id,
                        modelDisplayName: candidate.model.displayName,
                        tier: candidate.model.tier,
                        succeeded: false,
                        measuredLatencyMilliseconds: 0.0,
                        measuredMemoryHeadroomDeltaBytes: 0,
                        thermalStateLabel: Self.thermalLabel(for: thermalState),
                        outputPixelDigest: nil,
                        notes: error.localizedDescription
                    )
                )
            }
        }

        let formatter = ISO8601DateFormatter()
        let result = ModelComparisonSessionResult(
            inputWidth: width,
            inputHeight: height,
            inputPixelDigest: inputDigest,
            entries: entries,
            createdAtISO8601: formatter.string(from: Date())
        )
        lastSessionResult = result
        return result
    }

    /// Computes a deterministic SHA-256 hex digest of a Float32 pixel buffer.
    public static func floatBufferDigest(_ buffer: [Float]) -> String {
        var hasher = SHA256()
        buffer.withUnsafeBytes { rawBytes in
            if let base = rawBytes.baseAddress, rawBytes.count > 0 {
                hasher.update(data: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: rawBytes.count, deallocator: .none))
            }
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func thermalLabel(for state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}
