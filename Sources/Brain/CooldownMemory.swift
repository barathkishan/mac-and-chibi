import Foundation
import CoreGraphics
import MacAndChibiCore

/// Canonical behavior categories used for anti-spam cooldowns and recency tracking,
/// decoupled from `CompanionIntent` associated values.
public enum BehaviorCategory: String, CaseIterable, Sendable, Hashable {
    case idleSit
    case walkTo
    case strollTo
    case sprintTo
    case playfulEmote
    case wallJumpBounce
    case wallClimb
    case wallCling
    case wallSlideDown
    case climbWindowToRooftop
    case menuBarHangPlay
    case acrobaticHop
    case signatureFlourish
    case recoverBreath
    case selfRecharge
    case braceWind
    case quietCallMode
    case thrown
    case perchOnWindow
    case nap
    case wakeStartled
    case fleeOffscreen
    case peekBackIn
    case stealthHide
    case quietRespect
    case warnLowBattery
    case warnCriticalBattery
    case relievedPowerConnected
    case celebrateFullEnergy
    case highLoadExertion
    case overheated
    case celebrateMilestone
    case networkLost
    case audioDeviceConnected
    case externalDeviceMounted
    case vibeToMusic
    case newDownloadArrived
    case celebrateCleanup
    case suggestBreak
    case sleepyNightMood
    case peekFromNotch
    case peekFromWindowEdge
    case remoteClipboardCaught
    case perchOnSearchBar
    case reactVolumeLoud
    case reactVolumeMuted
    case reactThemeFlash
    case reactAppCrashed
    case greetWakeUp
    case photobombPose
    case reactCapsLockYelling
    case teaseCursor
    case dodgeCursor
    case processingDrop
    case clipboardCaught
    case agentNotification
    case remoteServerHighLoad
    case remoteServerPaused
    case lateNightStreakNoticed
    case celebrateMarathonSurvived
    case doubleClickReact
    case dangling
}

public extension CompanionIntent {
    /// Returns the character-agnostic category for this intent, ignoring payload parameters.
    var behaviorCategory: BehaviorCategory {
        switch self {
        case .idleSit: return .idleSit
        case .walkTo: return .walkTo
        case .strollTo: return .strollTo
        case .sprintTo: return .sprintTo
        case .playfulEmote: return .playfulEmote
        case .wallJumpBounce: return .wallJumpBounce
        case .wallClimb: return .wallClimb
        case .wallCling: return .wallCling
        case .wallSlideDown: return .wallSlideDown
        case .climbWindowToRooftop: return .climbWindowToRooftop
        case .menuBarHangPlay: return .menuBarHangPlay
        case .acrobaticHop: return .acrobaticHop
        case .signatureFlourish: return .signatureFlourish
        case .recoverBreath: return .recoverBreath
        case .selfRecharge: return .selfRecharge
        case .braceWind: return .braceWind
        case .quietCallMode: return .quietCallMode
        case .thrown: return .thrown
        case .perchOnWindow: return .perchOnWindow
        case .nap: return .nap
        case .wakeStartled: return .wakeStartled
        case .fleeOffscreen: return .fleeOffscreen
        case .peekBackIn: return .peekBackIn
        case .stealthHide: return .stealthHide
        case .quietRespect: return .quietRespect
        case .warnLowBattery: return .warnLowBattery
        case .warnCriticalBattery: return .warnCriticalBattery
        case .relievedPowerConnected: return .relievedPowerConnected
        case .celebrateFullEnergy: return .celebrateFullEnergy
        case .highLoadExertion: return .highLoadExertion
        case .overheated: return .overheated
        case .celebrateMilestone: return .celebrateMilestone
        case .networkLost: return .networkLost
        case .audioDeviceConnected: return .audioDeviceConnected
        case .externalDeviceMounted: return .externalDeviceMounted
        case .vibeToMusic: return .vibeToMusic
        case .newDownloadArrived: return .newDownloadArrived
        case .celebrateCleanup: return .celebrateCleanup
        case .suggestBreak: return .suggestBreak
        case .sleepyNightMood: return .sleepyNightMood
        case .peekFromNotch: return .peekFromNotch
        case .peekFromWindowEdge: return .peekFromWindowEdge
        case .remoteClipboardCaught: return .remoteClipboardCaught
        case .perchOnSearchBar: return .perchOnSearchBar
        case .reactVolumeLoud: return .reactVolumeLoud
        case .reactVolumeMuted: return .reactVolumeMuted
        case .reactThemeFlash: return .reactThemeFlash
        case .reactAppCrashed: return .reactAppCrashed
        case .greetWakeUp: return .greetWakeUp
        case .photobombPose: return .photobombPose
        case .reactCapsLockYelling: return .reactCapsLockYelling
        case .teaseCursor: return .teaseCursor
        case .dodgeCursor: return .dodgeCursor
        case .processingDrop: return .processingDrop
        case .clipboardCaught: return .clipboardCaught
        case .agentNotification: return .agentNotification
        case .remoteServerHighLoad: return .remoteServerHighLoad
        case .remoteServerPaused: return .remoteServerPaused
        case .lateNightStreakNoticed: return .lateNightStreakNoticed
        case .celebrateMarathonSurvived: return .celebrateMarathonSurvived
        case .doubleClickReact: return .doubleClickReact
        case .dangling: return .dangling
        }
    }
}

/// Active transient override with bounded lifetime.
public struct TimedIntentOverride: Sendable, Equatable {
    public let intent: CompanionIntent
    public let startedAt: Date
    public let expiresAt: Date

    public init(intent: CompanionIntent, startedAt: Date, duration: TimeInterval) {
        self.intent = intent
        self.startedAt = startedAt
        self.expiresAt = startedAt.addingTimeInterval(max(0.0, duration))
    }

    public func isActive(at now: Date) -> Bool {
        now >= startedAt && now < expiresAt
    }
}

/// Recent window perch entry for avoiding robotic back-and-forth perching.
public struct WindowPerchRecord: Sendable, Equatable {
    public let windowID: UInt32
    public let timestamp: Date

    public init(windowID: UInt32, timestamp: Date) {
        self.windowID = windowID
        self.timestamp = timestamp
    }
}

/// Tracks per-behavior cooldowns, last-fired timestamps, timed active overrides,
/// full-charge cycle flags, and recent autonomous/window-perch history.
public struct CooldownMemory: Sendable, Equatable {
    public private(set) var lastFiredAt: [BehaviorCategory: Date] = [:]
    public private(set) var cooldownUntil: [BehaviorCategory: Date] = [:]
    public private(set) var recentPerchWindows: [WindowPerchRecord] = []
    public private(set) var recentAutonomousChoices: [BehaviorCategory] = []
    public private(set) var lastWalkTargetX: CGFloat?
    public private(set) var hasCelebratedFullChargeCycle: Bool = false

    // Timed active overrides grouped cleanly by priority tier
    public var peekBackInOverride: TimedIntentOverride?
    public var tier1Override: TimedIntentOverride?
    public var tier2EventOverride: TimedIntentOverride?
    public var fullEnergyOverride: TimedIntentOverride?
    public var volumeLoudOverride: TimedIntentOverride?
    public var volumeMutedOverride: TimedIntentOverride?
    public var capsLockOverride: TimedIntentOverride?
    public var networkLostOverride: TimedIntentOverride?
    public var suggestBreakOverride: TimedIntentOverride?
    public var sleepyNightOverride: TimedIntentOverride?
    public var celebrateMarathonOverride: TimedIntentOverride?
    public var lateNightStreakOverride: TimedIntentOverride?

    private let maxWindowHistoryCount = 6
    private let maxAutonomousHistoryCount = 8

    public init() {}

    /// Removes any timed overrides that have expired as of `now`.
    public mutating func pruneExpired(at now: Date) {
        if let o = peekBackInOverride, !o.isActive(at: now) { peekBackInOverride = nil }
        if let o = tier1Override, !o.isActive(at: now) { tier1Override = nil }
        if let o = tier2EventOverride, !o.isActive(at: now) { tier2EventOverride = nil }
        if let o = fullEnergyOverride, !o.isActive(at: now) { fullEnergyOverride = nil }
        if let o = volumeLoudOverride, !o.isActive(at: now) { volumeLoudOverride = nil }
        if let o = volumeMutedOverride, !o.isActive(at: now) { volumeMutedOverride = nil }
        if let o = capsLockOverride, !o.isActive(at: now) { capsLockOverride = nil }
        if let o = networkLostOverride, !o.isActive(at: now) { networkLostOverride = nil }
        if let o = suggestBreakOverride, !o.isActive(at: now) { suggestBreakOverride = nil }
        if let o = sleepyNightOverride, !o.isActive(at: now) { sleepyNightOverride = nil }
        if let o = celebrateMarathonOverride, !o.isActive(at: now) { celebrateMarathonOverride = nil }
        if let o = lateNightStreakOverride, !o.isActive(at: now) { lateNightStreakOverride = nil }
    }

    /// Records that a behavior fired at `now` with an optional anti-spam cooldown window.
    public mutating func recordFired(
        _ category: BehaviorCategory,
        cooldown: TimeInterval = 0.0,
        at now: Date
    ) {
        lastFiredAt[category] = now
        if cooldown > 0.0 {
            cooldownUntil[category] = now.addingTimeInterval(cooldown)
        } else {
            cooldownUntil[category] = nil
        }
    }

    /// Returns `true` if `category` is currently suppressed by its stored cooldown at `now`.
    public func isOnCooldown(_ category: BehaviorCategory, at now: Date) -> Bool {
        guard let fired = lastFiredAt[category], let until = cooldownUntil[category] else {
            return false
        }
        return now >= fired && now < until
    }

    /// Returns `true` if `category` was fired within `cooldown` seconds prior to `now`.
    public func isOnCooldown(
        _ category: BehaviorCategory,
        cooldown: TimeInterval,
        at now: Date
    ) -> Bool {
        guard cooldown > 0.0, let fired = lastFiredAt[category] else {
            return false
        }
        return now >= fired && now.timeIntervalSince(fired) < cooldown
    }

    /// Remaining cooldown seconds for `category` at `now` (0 if ready).
    public func cooldownRemaining(for category: BehaviorCategory, at now: Date) -> TimeInterval {
        guard let fired = lastFiredAt[category],
              let until = cooldownUntil[category],
              now >= fired,
              now < until else {
            return 0.0
        }
        return until.timeIntervalSince(now)
    }

    public func lastFired(for category: BehaviorCategory) -> Date? {
        lastFiredAt[category]
    }

    public mutating func clearCooldown(for category: BehaviorCategory) {
        cooldownUntil[category] = nil
    }

    /// Marks the full-charge celebration as consumed for the current charge cycle.
    public mutating func markFullChargeCelebrated() {
        hasCelebratedFullChargeCycle = true
    }

    /// Resets the full-charge celebration flag once battery has meaningfully discharged.
    public mutating func resetFullChargeCycle() {
        hasCelebratedFullChargeCycle = false
    }

    /// Records a perched window to reduce immediate re-selection of the same window.
    public mutating func recordWindowPerch(windowID: UInt32, at now: Date) {
        recentPerchWindows.removeAll { $0.windowID == windowID }
        recentPerchWindows.append(WindowPerchRecord(windowID: windowID, timestamp: now))
        if recentPerchWindows.count > maxWindowHistoryCount {
            recentPerchWindows.removeFirst(recentPerchWindows.count - maxWindowHistoryCount)
        }
    }

    /// Returns a utility penalty in `0.0...0.6` for recently perched windows.
    public func windowRecencyPenalty(for windowID: UInt32, at now: Date) -> Double {
        guard let match = recentPerchWindows.last(where: { $0.windowID == windowID }) else {
            return 0.0
        }
        let elapsed = max(0.0, now.timeIntervalSince(match.timestamp))
        if elapsed < 20.0 {
            return 0.55
        } else if elapsed < 60.0 {
            return 0.30
        } else if elapsed < 120.0 {
            return 0.12
        }
        return 0.0
    }

    /// Records an autonomous Tier 5 choice and optional walk destination for variety.
    public mutating func recordAutonomousChoice(_ category: BehaviorCategory, walkX: CGFloat? = nil) {
        recentAutonomousChoices.append(category)
        if recentAutonomousChoices.count > maxAutonomousHistoryCount {
            recentAutonomousChoices.removeFirst(recentAutonomousChoices.count - maxAutonomousHistoryCount)
        }
        if let walkX {
            lastWalkTargetX = walkX
        }
    }

    /// Returns a utility penalty in `0.0...0.45` to avoid repeating the exact same autonomous action.
    public func repetitionPenalty(for category: BehaviorCategory) -> Double {
        guard let last = recentAutonomousChoices.last else { return 0.0 }
        if last == category {
            // Even heavier penalty if chosen twice consecutively
            let consecutiveCount = recentAutonomousChoices.reversed().prefix { $0 == category }.count
            return min(0.48, 0.26 * Double(consecutiveCount))
        }
        if recentAutonomousChoices.dropLast().last == category {
            return 0.12
        }
        return 0.0
    }
}
