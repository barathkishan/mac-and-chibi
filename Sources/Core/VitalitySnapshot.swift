import Foundation
import CoreGraphics

/// Read-only snapshot of the companion's hidden physical stamina & vitality metabolism.
/// Never rendered as a UI meter; organically shapes movement pace, climbing pauses, and rest choices.
public struct VitalitySnapshot: Sendable, Codable, Equatable {
    /// Short-term physical stamina (`0.0...1.0`) drained by motion and recovered by rest/charging.
    public var stamina: Double
    /// Long-term wellness (`0.0...1.0`) shaped by rest quality, battery state, and thermal load.
    public var vitality: Double
    /// Organic locomotion speed multiplier (`0.68...1.08`).
    public var speedMultiplier: CGFloat
    /// Climb pull cadence multiplier (`0.72...1.35`, higher means slower/tired pulls).
    public var climbCadenceMultiplier: Double
    /// True briefly when stamina dips after intense exertion or repeated throws.
    public var isWinded: Bool
    /// True when unplugged battery is below 50% and companion naturally conserves energy.
    public var isBatteryConserving: Bool
    /// True while plugged-in AC charging is passively accelerating recovery.
    public var isAutoCharging: Bool

    public init(
        stamina: Double = 0.90,
        vitality: Double = 0.92,
        speedMultiplier: CGFloat = 1.0,
        climbCadenceMultiplier: Double = 1.0,
        isWinded: Bool = false,
        isBatteryConserving: Bool = false,
        isAutoCharging: Bool = false
    ) {
        self.stamina = min(max(stamina, 0.0), 1.0)
        self.vitality = min(max(vitality, 0.0), 1.0)
        self.speedMultiplier = min(max(speedMultiplier, 0.65), 1.15)
        self.climbCadenceMultiplier = min(max(climbCadenceMultiplier, 0.70), 1.50)
        self.isWinded = isWinded
        self.isBatteryConserving = isBatteryConserving
        self.isAutoCharging = isAutoCharging
    }
}
