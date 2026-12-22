import Foundation
import CoreGraphics
import MacAndChibiCore

/// Hidden physical stamina and long-term vitality metabolism.
/// Never surfaced as a UI meter; organically shapes locomotion pace, climbing cadence,
/// brief breath recovery, and calm self-recharging behavior.
public struct VitalitySystem: Sendable, Equatable {
    public var stamina: Double {
        didSet { stamina = Self.clamped(stamina) }
    }

    public var vitality: Double {
        didSet { vitality = Self.clamped(vitality) }
    }

    public var consecutiveThrows: Int {
        didSet { consecutiveThrows = max(0, consecutiveThrows) }
    }

    public var windedRemaining: TimeInterval {
        didSet { windedRemaining = max(0.0, windedRemaining.isFinite ? windedRemaining : 0.0) }
    }

    public var isAutoRecharging: Bool

    private var secondsSinceLastThrow: TimeInterval = 0.0
    private var isBatteryLow: Bool = false
    private var isBatteryConservingState: Bool = false
    private var isAutoChargingState: Bool = false
    private var lastObservedBatteryPercentage: Int?

    public static let windedDuration: TimeInterval = 2.6
    private static let throwStreakDecayInterval: TimeInterval = 8.0

    public init(
        stamina: Double = 0.90,
        vitality: Double = 0.92,
        consecutiveThrows: Int = 0,
        windedRemaining: TimeInterval = 0.0,
        isAutoRecharging: Bool = false
    ) {
        self.stamina = Self.clamped(stamina)
        self.vitality = Self.clamped(vitality)
        self.consecutiveThrows = max(0, consecutiveThrows)
        self.windedRemaining = max(0.0, windedRemaining.isFinite ? windedRemaining : 0.0)
        self.isAutoRecharging = isAutoRecharging
    }

    /// Read-only organic snapshot consumed by the brain and motion systems.
    public var snapshot: VitalitySnapshot {
        let speedMultiplier: CGFloat
        if isBatteryLow {
            speedMultiplier = 0.72
        } else if stamina < 0.30 {
            speedMultiplier = 0.86
        } else if stamina >= 0.92 {
            speedMultiplier = 1.05
        } else {
            speedMultiplier = 1.0
        }

        let climbCadenceMultiplier: Double
        if stamina < 0.35 {
            climbCadenceMultiplier = 1.30
        } else if stamina > 0.75 {
            climbCadenceMultiplier = 0.85
        } else {
            climbCadenceMultiplier = 1.0
        }

        return VitalitySnapshot(
            stamina: stamina,
            vitality: vitality,
            speedMultiplier: speedMultiplier,
            climbCadenceMultiplier: climbCadenceMultiplier,
            isWinded: windedRemaining > 0.0,
            isBatteryConserving: isBatteryConservingState,
            isAutoCharging: isAutoChargingState
        )
    }

    /// Advances stamina, vitality, battery symbiosis, thermal modulation, and recovery timers.
    public mutating func update(
        activeIntent: CompanionIntent,
        world: WorldState,
        dt: TimeInterval,
        weights: PersonalityWeights
    ) {
        let safeDT = dt.isFinite ? max(0.0, dt) : 0.0
        let power = world.power
        let pct = min(max(power.percentage, 0), 100)

        isBatteryLow = power.hasBattery && !power.isPluggedIn && pct < 20
        isBatteryConservingState = power.hasBattery && !power.isPluggedIn && pct < 50

        let sawFullChargeEvent = world.recentEvents.contains(.batteryReachedFull)
        let transitionedToFull = power.hasBattery
            && power.isPluggedIn
            && pct >= 100
            && (lastObservedBatteryPercentage.map { $0 < 100 } ?? false)
        lastObservedBatteryPercentage = power.hasBattery ? pct : nil

        let hitFullPluggedIn = (sawFullChargeEvent && power.isPluggedIn) || transitionedToFull
        if hitFullPluggedIn {
            stamina = 1.0
            vitality = 1.0
            isAutoRecharging = false
            windedRemaining = 0.0
        }

        let staminaCap: Double
        var recoveryMultiplier: Double
        if !power.hasBattery {
            // Desktop Mac: full cap with steady wall-power recovery bonus.
            staminaCap = 1.0
            recoveryMultiplier = 1.2
        } else if power.isPluggedIn {
            // Plugged-in laptop: accelerated recovery.
            staminaCap = 1.0
            recoveryMultiplier = 2.2
        } else if pct < 10 {
            staminaCap = 0.12
            recoveryMultiplier = 0.50
        } else if pct < 20 {
            staminaCap = 0.25
            recoveryMultiplier = 0.60
        } else if pct < 50 {
            staminaCap = 0.72
            recoveryMultiplier = 0.75
        } else {
            staminaCap = 1.0
            recoveryMultiplier = 1.0
        }

        let isThermallyStressed = world.thermal == .serious
            || world.thermal == .critical
            || world.sustainedHighCPUSeconds >= 8.0

        var drainMultiplier = Self.sanitizedDecayRate(weights.energyDecayRate)
        if isThermallyStressed {
            recoveryMultiplier *= 0.5
            drainMultiplier *= 1.5
        }

        if safeDT > 0.0 {
            if windedRemaining > 0.0 {
                windedRemaining = max(0.0, windedRemaining - safeDT)
            }

            if consecutiveThrows > 0 {
                secondsSinceLastThrow += safeDT
                let decaySteps = Int(secondsSinceLastThrow / Self.throwStreakDecayInterval)
                if decaySteps > 0 {
                    consecutiveThrows = max(0, consecutiveThrows - decaySteps)
                    if consecutiveThrows == 0 {
                        secondsSinceLastThrow = 0.0
                    } else {
                        secondsSinceLastThrow -= Double(decaySteps) * Self.throwStreakDecayInterval
                    }
                }
            } else {
                secondsSinceLastThrow = 0.0
            }

            if !hitFullPluggedIn {
                let baseRate = Self.staminaRate(for: activeIntent)
                let previousStamina = stamina
                if baseRate > 0.0 {
                    if stamina < staminaCap {
                        stamina = min(staminaCap, stamina + baseRate * recoveryMultiplier * safeDT)
                    }
                } else if baseRate < 0.0 {
                    stamina = Self.clamped(stamina + baseRate * drainMultiplier * safeDT)
                    if previousStamina >= 0.22 && stamina < 0.22 {
                        windedRemaining = max(windedRemaining, Self.windedDuration)
                    }
                }

                // Long-term vitality drifts smoothly with stamina, rest quality, power, and thermal health.
                var vitalityTarget = 0.52 + 0.48 * stamina
                if !power.hasBattery || power.isPluggedIn {
                    vitalityTarget += 0.08
                }
                if activeIntent == .nap || activeIntent == .selfRecharge {
                    vitalityTarget += 0.10
                }
                if isThermallyStressed {
                    vitalityTarget -= 0.16
                }
                if power.hasBattery && !power.isPluggedIn {
                    if pct < 10 {
                        vitalityTarget = min(vitalityTarget, 0.30)
                    } else if pct < 20 {
                        vitalityTarget = min(vitalityTarget, 0.48)
                    }
                }
                vitalityTarget = Self.clamped(vitalityTarget)

                let vitalityRate: Double = (activeIntent == .nap || activeIntent == .selfRecharge) ? 0.035 : 0.012
                let alpha = 1.0 - exp(-vitalityRate * safeDT)
                vitality = Self.clamped(vitality + (vitalityTarget - vitality) * alpha)
            }
        }

        if stamina > staminaCap {
            stamina = staminaCap
        }

        if stamina < 0.28 {
            isAutoRecharging = true
        } else if stamina >= 0.72 {
            isAutoRecharging = false
        }

        isAutoChargingState = power.hasBattery && power.isPluggedIn && (power.isCharging || stamina < 1.0)
    }

    /// Applies an acute exertion impulse (for example a toss/throw) and triggers brief breath recovery if taxed.
    public mutating func recordExertionImpulse(amount: Double, isThrow: Bool) {
        let safeAmount = amount.isFinite ? max(0.0, amount) : 0.0
        stamina = Self.clamped(stamina - safeAmount)

        if isThrow {
            consecutiveThrows += 1
            secondsSinceLastThrow = 0.0
        }

        if stamina < 0.28 {
            isAutoRecharging = true
        }

        if stamina < 0.22 || consecutiveThrows >= 4 {
            windedRemaining = max(windedRemaining, Self.windedDuration)
        }
    }

    /// Baseline per-second stamina delta (positive = recovery, negative = exertion drain) for an active intent.
    public static func staminaRate(for intent: CompanionIntent) -> Double {
        switch intent {
        case .selfRecharge:
            return 0.11
        case .nap:
            return 0.085
        case .recoverBreath:
            return 0.055
        case .idleSit, .quietRespect, .quietCallMode, .perchOnWindow, .perchOnSearchBar,
             .stealthHide, .fleeOffscreen, .peekBackIn, .peekFromNotch, .peekFromWindowEdge,
             .sleepyNightMood, .suggestBreak, .relievedPowerConnected, .celebrateFullEnergy,
             .warnLowBattery, .warnCriticalBattery, .networkLost, .overheated,
             .reactVolumeMuted, .reactAppCrashed, .greetWakeUp, .photobombPose,
             .audioDeviceConnected, .externalDeviceMounted, .newDownloadArrived,
             .lateNightStreakNoticed, .celebrateMarathonSurvived:
            return 0.035
        case .vibeToMusic:
            return 0.015
        case .processingDrop, .clipboardCaught, .doubleClickReact, .remoteClipboardCaught,
             .reactThemeFlash, .reactVolumeLoud, .reactCapsLockYelling,
             .wakeStartled, .celebrateCleanup, .celebrateMilestone, .braceWind,
             .agentNotification, .remoteServerPaused:
            return 0.0
        case .strollTo, .walkTo:
            return -0.008
        case .playfulEmote, .signatureFlourish, .teaseCursor, .wallSlideDown, .dangling, .thrown:
            return -0.008
        case .wallCling, .highLoadExertion, .remoteServerHighLoad:
            return -0.015
        case .sprintTo, .acrobaticHop, .dodgeCursor:
            return -0.030
        case .wallClimb, .climbWindowToRooftop, .wallJumpBounce, .menuBarHangPlay:
            return -0.048
        }
    }

    private static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, 0.0), 1.0)
    }

    private static func sanitizedDecayRate(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.25), 2.5)
    }
}
