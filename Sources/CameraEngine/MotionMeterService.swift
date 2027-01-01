@preconcurrency import CoreMotion
import Foundation
import Observation

/// Classification of handheld device motion derived from gyroscope angular velocity.
public enum MotionStabilityCategory: String, Sendable, Equatable, Codable {
    case tripodSteady
    case handheldSteady
    case slightShake
    case highMotion

    public var displayBadge: String {
        switch self {
        case .tripodSteady: return "TRIPOD"
        case .handheldSteady: return "STEADY"
        case .slightShake: return "MOTION"
        case .highMotion: return "SHAKE"
        }
    }
}

/// Real-time motion, horizon, and gravity-rotated HUD orientation telemetry.
public struct MotionTelemetrySnapshot: Sendable, Equatable, Codable {
    public let horizonLevel: HorizonLevelState
    public let gyroMagnitudeRadPerSec: Double
    public let hudRotationDegrees: Double
    public let stability: MotionStabilityCategory
    public let isSteadyForCapture: Bool

    public init(
        horizonLevel: HorizonLevelState = .level,
        gyroMagnitudeRadPerSec: Double = 0.0,
        hudRotationDegrees: Double = 0.0,
        stability: MotionStabilityCategory = .handheldSteady
    ) {
        self.horizonLevel = horizonLevel
        self.gyroMagnitudeRadPerSec = max(0.0, gyroMagnitudeRadPerSec.isFinite ? gyroMagnitudeRadPerSec : 0.0)
        self.hudRotationDegrees = hudRotationDegrees.isFinite ? hudRotationDegrees : 0.0
        self.stability = stability
        self.isSteadyForCapture = (stability == .tripodSteady || stability == .handheldSteady)
    }

    public static let idle = MotionTelemetrySnapshot()
}

/// Pure, deterministic motion and gravity-HUD rotation math used by `MotionMeterService` and tests.
public enum MotionMeterMath {
    /// Classifies 3-axis gyroscope rotation rate magnitude (rad/s) into a stability tier.
    public static func classifyStability(gyroMagnitudeRadPerSec: Double) -> MotionStabilityCategory {
        let mag = max(0.0, gyroMagnitudeRadPerSec.isFinite ? gyroMagnitudeRadPerSec : 0.0)
        if mag < 0.025 {
            return .tripodSteady
        } else if mag < 0.14 {
            return .handheldSteady
        } else if mag < 0.45 {
            return .slightShake
        } else {
            return .highMotion
        }
    }

    /// Computes discrete gravity-aligned HUD icon rotation angle (`0`, `90`, `-90`, or `180` degrees)
    /// with deadband hysteresis so icons do not jitter when tilted near `±45°` or held flat.
    public static func hudRotationDegrees(
        gravityX: Double,
        gravityY: Double,
        gravityZ: Double,
        previousRotationDegrees: Double = 0.0
    ) -> Double {
        let mag = sqrt(gravityX * gravityX + gravityY * gravityY + gravityZ * gravityZ)
        guard mag > 1e-6 else { return previousRotationDegrees }

        let nx = gravityX / mag
        let ny = gravityY / mag
        let nz = gravityZ / mag

        // Ignore rotation changes when the phone is held nearly flat face-up or face-down.
        if abs(nz) > 0.82 {
            return previousRotationDegrees
        }

        let xyMag = sqrt(nx * nx + ny * ny)
        guard xyMag > 0.35 else { return previousRotationDegrees }

        // Require a clear dominant axis with hysteresis threshold (`0.68` vs `0.55`).
        if abs(nx) > abs(ny) {
            if abs(nx) > 0.68 {
                return nx < 0 ? 90.0 : -90.0
            }
        } else {
            if abs(ny) > 0.68 {
                return ny < 0 ? 0.0 : 180.0
            }
        }
        return previousRotationDegrees
    }

    /// Combines gravity and rotation rate vectors into a full `MotionTelemetrySnapshot`.
    public static func evaluate(
        gravityX: Double,
        gravityY: Double,
        gravityZ: Double,
        gyroX: Double,
        gyroY: Double,
        gyroZ: Double,
        previousHUDRotationDegrees: Double = 0.0,
        levelToleranceDegrees: Double = 1.0
    ) -> MotionTelemetrySnapshot {
        let horizon = HorizonLevelState.fromGravity(
            x: gravityX,
            y: gravityY,
            z: gravityZ,
            levelToleranceDegrees: levelToleranceDegrees
        )
        let gyroMag = sqrt(gyroX * gyroX + gyroY * gyroY + gyroZ * gyroZ)
        let stability = classifyStability(gyroMagnitudeRadPerSec: gyroMag)
        let hudAngle = hudRotationDegrees(
            gravityX: gravityX,
            gravityY: gravityY,
            gravityZ: gravityZ,
            previousRotationDegrees: previousHUDRotationDegrees
        )
        return MotionTelemetrySnapshot(
            horizonLevel: horizon,
            gyroMagnitudeRadPerSec: gyroMag,
            hudRotationDegrees: hudAngle,
            stability: stability
        )
    }
}

/// Main-actor `CMMotionManager` service streaming live horizon level, gyro stability,
/// and gravity-aligned HUD icon rotation at 20 Hz while the viewfinder is active.
@MainActor
@Observable
public final class MotionMeterService {
    public private(set) var telemetry: MotionTelemetrySnapshot = .idle
    public private(set) var isRunning: Bool = false

    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.mindgrind.freshcam.motionMeter"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()

    public init() {}

    public func start(updateIntervalSeconds: TimeInterval = 1.0 / 20.0) {
        guard !isRunning else { return }
        guard motionManager.isDeviceMotionAvailable else {
            telemetry = .idle
            return
        }
        motionManager.deviceMotionUpdateInterval = max(1.0 / 60.0, updateIntervalSeconds)
        isRunning = true

        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let motion else { return }
            let g = motion.gravity
            let r = motion.rotationRate
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.telemetry = MotionMeterMath.evaluate(
                    gravityX: g.x,
                    gravityY: g.y,
                    gravityZ: g.z,
                    gyroX: r.x,
                    gyroY: r.y,
                    gyroZ: r.z,
                    previousHUDRotationDegrees: self.telemetry.hudRotationDegrees
                )
            }
        }
    }

    public func stop() {
        guard isRunning else { return }
        motionManager.stopDeviceMotionUpdates()
        isRunning = false
    }
}
