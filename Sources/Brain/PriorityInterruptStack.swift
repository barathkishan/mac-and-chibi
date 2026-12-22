import Foundation
import CoreGraphics
import MacAndChibiCore

/// Centralized timing, hold-duration, and anti-spam cooldown constants for the autonomous brain.
internal enum BrainTimingConstants {
    static let peekBackInDuration: TimeInterval = 1.5
    static let clipboardCaughtDuration: TimeInterval = 2.0
    static let doubleClickDuration: TimeInterval = 2.0
    static let teaseCursorDuration: TimeInterval = 1.8
    static let teaseCursorCooldown: TimeInterval = 4.5
    static let dodgeCursorDuration: TimeInterval = 0.95
    static let dodgeCursorCooldown: TimeInterval = 5.5

    static let remoteClipboardDuration: TimeInterval = 2.6
    static let photobombDuration: TimeInterval = 2.2
    static let appCrashedDuration: TimeInterval = 2.8
    static let wakeGreetingDuration: TimeInterval = 3.0
    static let themeFlashDuration: TimeInterval = 2.2
    static let cleanupDuration: TimeInterval = 2.5
    static let downloadDuration: TimeInterval = 2.5
    static let downloadCooldown: TimeInterval = 12.0
    static let audioDeviceDuration: TimeInterval = 2.5
    static let externalDeviceDuration: TimeInterval = 2.5
    static let chargerConnectedDuration: TimeInterval = 2.5
    static let fullEnergyDuration: TimeInterval = 45.0
    static let milestoneDuration: TimeInterval = 3.2
    static let milestoneCooldown: TimeInterval = 8.0
    static let wakeStartledDuration: TimeInterval = 1.8
    static let braceWindDuration: TimeInterval = 0.65
    static let braceWindCooldown: TimeInterval = 3.5
    static let shortEventDebounce: TimeInterval = 4.0

    static let volumeLoudDuration: TimeInterval = 4.0
    static let volumeLoudCooldown: TimeInterval = 45.0
    static let volumeMutedDuration: TimeInterval = 2.5
    static let capsLockDuration: TimeInterval = 3.2
    static let capsLockCooldown: TimeInterval = 25.0
    static let networkLostDuration: TimeInterval = 6.0
    static let networkLostCooldown: TimeInterval = 60.0

    static let suggestBreakDuration: TimeInterval = 4.0
    static let suggestBreakCooldown: TimeInterval = 2700.0
    static let sleepyNightDuration: TimeInterval = 3.2
    static let sleepyNightCooldown: TimeInterval = 1200.0

    static let webhookBuildSuccessDuration: TimeInterval = 4.0
    static let webhookBuildFailedDuration: TimeInterval = 3.5
    static let webhookAgentDoneDuration: TimeInterval = 5.5
    static let webhookAgentWaitingDuration: TimeInterval = 7.0
    static let remoteServerPausedDuration: TimeInterval = 3.2
    static let remoteServerJobDuration: TimeInterval = 3.6
    static let celebrateMarathonDuration: TimeInterval = 4.2
    static let lateNightStreakDuration: TimeInterval = 3.8
    static let lateNightStreakCooldown: TimeInterval = 14_400.0

    static let notchPeekCooldown: TimeInterval = 34.0
    static let peekFromWindowEdgeCooldown: TimeInterval = 32.0
    static let wallJumpBounceCooldown: TimeInterval = 38.0
    static let wallClimbCooldown: TimeInterval = 36.0
    static let wallClingCooldown: TimeInterval = 32.0
    static let climbWindowToRooftopCooldown: TimeInterval = 34.0
    static let menuBarHangPlayCooldown: TimeInterval = 42.0
    static let signatureFlourishCooldown: TimeInterval = 22.0
    static let thrownSafetyTimeout: TimeInterval = 4.0
    static let softmaxTemperature: Double = 0.32
    static let moodCycleMin: TimeInterval = 30.0
    static let moodCycleMax: TimeInterval = 75.0
}

/// Evaluates Tiers 0 through 4 of the autonomous companion priority interrupt stack.
internal enum PriorityInterruptStack {
    struct Resolution {
        let intent: CompanionIntent
        let clearsAutonomousDwell: Bool
    }

    /// Returns `true` when the frontmost application matches a user-configured quiet app bundle ID.
    static func isQuietAppActive(world: WorldState, preferences: CompanionPreferences) -> Bool {
        guard let frontmostBundleID = world.frontmostBundleID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !frontmostBundleID.isEmpty,
              !preferences.quietAppBundleIDs.isEmpty else {
            return false
        }
        return preferences.quietAppBundleIDs.contains { candidate in
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed.caseInsensitiveCompare(frontmostBundleID) == .orderedSame
        }
    }

    /// Returns `true` when any Tier 0 privacy or immersion shield blocks interactive overrides.
    static func isTier0Blocked(world: WorldState, preferences: CompanionPreferences) -> Bool {
        if world.isScreenSharingActive {
            return true
        }
        if isQuietAppActive(world: world, preferences: preferences) {
            return true
        }
        if preferences.enableCallQuiet
            && world.isCameraOrMicActive
            && preferences.callQuietBehavior == .stealthHide {
            return true
        }
        if world.isFullScreenActive {
            return true
        }
        return false
    }

    /// Resolves the highest-priority interrupting intent across Tiers 0 -> 4, or `nil` to fall through to Tier 5.
    static func resolve(
        world: WorldState,
        now: Date,
        preferences: CompanionPreferences,
        isDragging: Bool,
        isThrown: Bool,
        vitalitySnapshot: VitalitySnapshot,
        isOnLateNightStreak: Bool = false,
        hasCelebratedMarathonForSession: inout Bool,
        didTriggerMarathonCelebration: inout Bool,
        memory: inout CooldownMemory
    ) -> Resolution? {
        // Tier 0: Privacy & Immersion
        if world.isScreenSharingActive {
            return Resolution(intent: .stealthHide, clearsAutonomousDwell: true)
        }
        if isQuietAppActive(world: world, preferences: preferences) {
            return Resolution(intent: .stealthHide, clearsAutonomousDwell: true)
        }
        if preferences.enableCallQuiet
            && world.isCameraOrMicActive
            && preferences.callQuietBehavior == .stealthHide {
            return Resolution(intent: .stealthHide, clearsAutonomousDwell: true)
        }
        if world.isFullScreenActive {
            return Resolution(intent: .fleeOffscreen, clearsAutonomousDwell: true)
        }
        if let peek = memory.peekBackInOverride, peek.isActive(at: now) {
            return Resolution(intent: peek.intent, clearsAutonomousDwell: false)
        }

        // Tier 1: Direct User Interactions
        if isDragging {
            return Resolution(intent: .dangling, clearsAutonomousDwell: false)
        }
        if isThrown {
            return Resolution(intent: .thrown, clearsAutonomousDwell: false)
        }
        if let tier1 = memory.tier1Override, tier1.isActive(at: now) {
            return Resolution(intent: tier1.intent, clearsAutonomousDwell: false)
        }

        // Tier 2: Discrete Mac Events & Timed Celebrations
        if let tier2 = memory.tier2EventOverride, tier2.isActive(at: now) {
            return Resolution(intent: tier2.intent, clearsAutonomousDwell: false)
        }
        if let fullEnergy = memory.fullEnergyOverride, fullEnergy.isActive(at: now) {
            let lowBattery = world.power.hasBattery && !world.power.isPluggedIn && world.power.percentage < 20
            if lowBattery {
                memory.fullEnergyOverride = nil
            } else {
                return Resolution(intent: fullEnergy.intent, clearsAutonomousDwell: false)
            }
        }

        // Tier 3: Ongoing Urgent Mac States
        if world.power.hasBattery && !world.power.isPluggedIn {
            if world.power.percentage < 10 {
                return Resolution(intent: .warnCriticalBattery(anchor: .batteryIcon), clearsAutonomousDwell: true)
            }
            if world.power.percentage < 20 {
                return Resolution(intent: .warnLowBattery(anchor: .batteryIcon), clearsAutonomousDwell: true)
            }
        }

        if let searchFrame = world.searchBarFrame, searchFrame.width > 0, searchFrame.height > 0 {
            return Resolution(intent: .perchOnSearchBar(searchFrame), clearsAutonomousDwell: true)
        }

        if world.outputVolume >= 0.90 && !world.isMuted {
            if let loud = memory.volumeLoudOverride, loud.isActive(at: now) {
                return Resolution(intent: loud.intent, clearsAutonomousDwell: false)
            }
            if !memory.isOnCooldown(.reactVolumeLoud, at: now) {
                let override = TimedIntentOverride(
                    intent: .reactVolumeLoud,
                    startedAt: now,
                    duration: BrainTimingConstants.volumeLoudDuration
                )
                memory.volumeLoudOverride = override
                memory.recordFired(.reactVolumeLoud, cooldown: BrainTimingConstants.volumeLoudCooldown, at: now)
                return Resolution(intent: override.intent, clearsAutonomousDwell: true)
            }
        }

        if world.isMuted, let muted = memory.volumeMutedOverride, muted.isActive(at: now) {
            return Resolution(intent: muted.intent, clearsAutonomousDwell: true)
        }

        if world.isCapsLockOn, let caps = memory.capsLockOverride, caps.isActive(at: now) {
            return Resolution(intent: caps.intent, clearsAutonomousDwell: false)
        }
        if world.isCapsLockOn
            && world.capsLockTypingSeconds >= 0.8
            && !memory.isOnCooldown(.reactCapsLockYelling, at: now) {
            let override = TimedIntentOverride(
                intent: .reactCapsLockYelling,
                startedAt: now,
                duration: BrainTimingConstants.capsLockDuration
            )
            memory.capsLockOverride = override
            memory.recordFired(.reactCapsLockYelling, cooldown: BrainTimingConstants.capsLockCooldown, at: now)
            return Resolution(intent: override.intent, clearsAutonomousDwell: true)
        }

        if world.sustainedHighCPUSeconds >= 8.0 {
            return Resolution(intent: .highLoadExertion, clearsAutonomousDwell: true)
        }

        if world.thermal == .serious || world.thermal == .critical {
            return Resolution(intent: .overheated, clearsAutonomousDwell: true)
        }

        if !world.isWiFiConnected {
            if let net = memory.networkLostOverride, net.isActive(at: now) {
                return Resolution(intent: net.intent, clearsAutonomousDwell: false)
            }
            if !memory.isOnCooldown(.networkLost, at: now) {
                let override = TimedIntentOverride(
                    intent: .networkLost(anchor: .wifiIcon),
                    startedAt: now,
                    duration: BrainTimingConstants.networkLostDuration
                )
                memory.networkLostOverride = override
                memory.recordFired(.networkLost, cooldown: BrainTimingConstants.networkLostCooldown, at: now)
                return Resolution(intent: override.intent, clearsAutonomousDwell: true)
            }
        }

        if world.remoteServer.isReachable
            && !world.remoteServer.isGamingMode
            && world.remoteServer.sustainedHighGPUSeconds >= 8.0 {
            return Resolution(intent: .remoteServerHighLoad, clearsAutonomousDwell: true)
        }

        // Tier 4: Human Rhythm & Quiet Ambient
        if world.idleSeconds >= 300.0 {
            return Resolution(intent: .nap, clearsAutonomousDwell: true)
        }

        if preferences.enableCallQuiet
            && world.isCameraOrMicActive
            && preferences.callQuietBehavior == .silentCorner {
            return Resolution(intent: .quietCallMode, clearsAutonomousDwell: true)
        }

        if preferences.enableFocusQuiet && world.isFocusModeActive {
            return Resolution(intent: .quietRespect, clearsAutonomousDwell: true)
        }

        if world.isDeepWorkTyping {
            return Resolution(intent: .quietRespect, clearsAutonomousDwell: true)
        }

        if vitalitySnapshot.isWinded {
            return Resolution(intent: .recoverBreath, clearsAutonomousDwell: true)
        }

        let isMediaVibing = world.isMusicPlaying
            || (world.isUniversalMediaPlaying && !world.isCameraOrMicActive && !world.isFullScreenActive)
        if isMediaVibing {
            return Resolution(intent: .vibeToMusic, clearsAutonomousDwell: true)
        }

        if let marathonOverride = memory.celebrateMarathonOverride, marathonOverride.isActive(at: now) {
            return Resolution(intent: marathonOverride.intent, clearsAutonomousDwell: false)
        }
        if world.continuousActiveSeconds >= 10_800.0
            && world.idleSeconds >= 20.0
            && !hasCelebratedMarathonForSession {
            hasCelebratedMarathonForSession = true
            didTriggerMarathonCelebration = true
            let override = TimedIntentOverride(
                intent: .celebrateMarathonSurvived,
                startedAt: now,
                duration: BrainTimingConstants.celebrateMarathonDuration
            )
            memory.celebrateMarathonOverride = override
            memory.recordFired(.celebrateMarathonSurvived, at: now)
            return Resolution(intent: override.intent, clearsAutonomousDwell: true)
        }

        if let breakOverride = memory.suggestBreakOverride, breakOverride.isActive(at: now) {
            return Resolution(intent: breakOverride.intent, clearsAutonomousDwell: false)
        }
        if world.continuousActiveSeconds >= 5400.0
            && !memory.isOnCooldown(.suggestBreak, at: now) {
            let override = TimedIntentOverride(
                intent: .suggestBreak,
                startedAt: now,
                duration: BrainTimingConstants.suggestBreakDuration
            )
            memory.suggestBreakOverride = override
            memory.recordFired(.suggestBreak, cooldown: BrainTimingConstants.suggestBreakCooldown, at: now)
            return Resolution(intent: override.intent, clearsAutonomousDwell: true)
        }

        if let streakOverride = memory.lateNightStreakOverride, streakOverride.isActive(at: now) {
            return Resolution(intent: streakOverride.intent, clearsAutonomousDwell: false)
        }
        if (0...4).contains(world.currentHour)
            && isOnLateNightStreak
            && !memory.isOnCooldown(.lateNightStreakNoticed, at: now) {
            let override = TimedIntentOverride(
                intent: .lateNightStreakNoticed,
                startedAt: now,
                duration: BrainTimingConstants.lateNightStreakDuration
            )
            memory.lateNightStreakOverride = override
            memory.recordFired(.lateNightStreakNoticed, cooldown: BrainTimingConstants.lateNightStreakCooldown, at: now)
            return Resolution(intent: override.intent, clearsAutonomousDwell: true)
        }

        if let sleepyOverride = memory.sleepyNightOverride, sleepyOverride.isActive(at: now) {
            return Resolution(intent: sleepyOverride.intent, clearsAutonomousDwell: false)
        }
        if world.currentHour >= 1 && world.currentHour < 5
            && world.idleSeconds < 120.0
            && !memory.isOnCooldown(.sleepyNightMood, at: now) {
            let override = TimedIntentOverride(
                intent: .sleepyNightMood,
                startedAt: now,
                duration: BrainTimingConstants.sleepyNightDuration
            )
            memory.sleepyNightOverride = override
            memory.recordFired(.sleepyNightMood, cooldown: BrainTimingConstants.sleepyNightCooldown, at: now)
            return Resolution(intent: override.intent, clearsAutonomousDwell: true)
        }

        return nil
    }
}
