import Foundation

/// Real-time horizon roll and pitch telemetry derived from device gravity vectors.
public struct HorizonLevelState: Sendable, Equatable, Codable {
    /// Roll tilt relative to the nearest cardinal horizon in degrees (`-45...45`).
    public let rollDegrees: Double
    /// Pitch angle relative to vertical (`0°` upright, `±90°` flat overhead/underneath).
    public let pitchDegrees: Double
    /// Tolerance window in degrees within which the horizon snaps to level.
    public let levelToleranceDegrees: Double
    /// `true` when `abs(rollDegrees) <= levelToleranceDegrees` and device is not held flat.
    public let isLevel: Bool
    /// `true` when the camera is pointed nearly straight up or down (`abs(pitchDegrees) >= 75°`).
    public let isFacingFlat: Bool

    public init(
        rollDegrees: Double,
        pitchDegrees: Double,
        levelToleranceDegrees: Double = 1.0
    ) {
        let safeRoll = rollDegrees.isFinite ? rollDegrees : 0.0
        let safePitch = pitchDegrees.isFinite ? pitchDegrees : 0.0
        let safeTol = max(0.1, levelToleranceDegrees.isFinite ? levelToleranceDegrees : 1.0)
        self.rollDegrees = safeRoll
        self.pitchDegrees = safePitch
        self.levelToleranceDegrees = safeTol
        self.isFacingFlat = abs(safePitch) >= 75.0
        self.isLevel = !self.isFacingFlat && abs(safeRoll) <= safeTol
    }

    public static let level = HorizonLevelState(rollDegrees: 0.0, pitchDegrees: 0.0)

    /// Computes roll and pitch from a normalized CoreMotion gravity vector `(gx, gy, gz)`.
    /// In portrait upright orientation on iOS, gravity points along `(0, -1, 0)`.
    public static func fromGravity(
        x: Double,
        y: Double,
        z: Double,
        levelToleranceDegrees: Double = 1.0
    ) -> HorizonLevelState {
        let mag = sqrt(x * x + y * y + z * z)
        guard mag > 1e-6 else {
            return .level
        }
        let nx = x / mag
        let ny = y / mag
        let nz = min(max(z / mag, -1.0), 1.0)

        let pitchRad = asin(nz)
        let pitchDeg = pitchRad * 180.0 / .pi

        // Angle of gravity in the XY plane relative to upright portrait (-Y axis)
        let rawRollDeg = atan2(nx, -ny) * 180.0 / .pi
        // Fold to nearest 90-degree cardinal orientation so landscape and portrait both measure deviation from level
        let nearestCardinal = (rawRollDeg / 90.0).rounded() * 90.0
        let deltaRoll = rawRollDeg - nearestCardinal

        return HorizonLevelState(
            rollDegrees: deltaRoll,
            pitchDegrees: pitchDeg,
            levelToleranceDegrees: levelToleranceDegrees
        )
    }
}
