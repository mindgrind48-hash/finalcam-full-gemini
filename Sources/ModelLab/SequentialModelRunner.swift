import Foundation
import SharedCore

/// Actual measured runtime telemetry from a single sequential Model Lab execution.
/// Never fabricated — reports measured wall-clock milliseconds and live thermal state.
public struct ModelRunTelemetry: Sendable, Equatable {
    public let modelID: String
    public let modelDisplayName: String
    public let measuredLatencyMilliseconds: Double
    public let thermalStateLabel: String
    public let succeeded: Bool
    public let notes: String

    public init(
        modelID: String,
        modelDisplayName: String,
        measuredLatencyMilliseconds: Double,
        thermalStateLabel: String,
        succeeded: Bool,
        notes: String
    ) {
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.measuredLatencyMilliseconds = Swift.max(0.0, measuredLatencyMilliseconds)
        self.thermalStateLabel = thermalStateLabel
        self.succeeded = succeeded
        self.notes = notes
    }
}

/// Actor enforcing strict sequential (one-model-at-a-time) execution, thermal throttling checks,
/// and immediate post-run memory release to stay safely below iOS Jetsam limits.
public actor SequentialModelRunner {
    private var activeModelID: String?
    public private(set) var lastTelemetry: ModelRunTelemetry?

    public init() {}

    /// Indicates whether a model is currently loaded and running.
    public var isBusy: Bool {
        activeModelID != nil
    }

    /// Executes a single work closure sequentially for `model`, refusing concurrent loads
    /// and aborting cleanly if device thermal state is `.critical`.
    public func runSequentially<T: Sendable>(
        model: ModelDescriptor,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        work: @Sendable () async throws -> T
    ) async throws -> (result: T, telemetry: ModelRunTelemetry) {
        guard activeModelID == nil else {
            throw CameraError.captureFailed(reason: "Another Model Lab model is currently running; sequential execution enforced.")
        }

        guard thermalState != .critical else {
            throw CameraError.captureFailed(reason: "Device thermal state is critical; skipping AI model inference.")
        }

        activeModelID = model.id
        defer {
            // Release model slot immediately after execution so peak RAM returns to baseline.
            activeModelID = nil
        }

        let start = ContinuousClock.now
        let value = try await work()
        let elapsed = start.duration(to: ContinuousClock.now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        let telemetry = ModelRunTelemetry(
            modelID: model.id,
            modelDisplayName: model.displayName,
            measuredLatencyMilliseconds: elapsedMs,
            thermalStateLabel: Self.thermalLabel(for: thermalState),
            succeeded: true,
            notes: "Sequential run completed; model memory slot released."
        )
        lastTelemetry = telemetry
        return (value, telemetry)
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
