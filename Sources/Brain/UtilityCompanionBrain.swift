import Foundation
import CoreGraphics
import MacAndChibiCore

/// Organic shifting mood that subtly biases autonomous Tier 5 weights over 30-75s cycles.
public enum CompanionMood: String, CaseIterable, Sendable, Equatable {
    case energetic
    case curious
    case playful
    case adventurous
    case chill
}

/// Character-agnostic autonomous brain combining a 6-tier priority interrupt stack,
/// motivational drives, cooldown/recency memory, shifting mood, and softmax utility sampling.
public final class UtilityCompanionBrain: CompanionBrain {
    public var characterWeights: PersonalityWeights
    public private(set) var drives: BrainDrives
    public private(set) var memory: CooldownMemory
    public private(set) var isDragging: Bool = false
    public private(set) var isThrown: Bool = false
    public private(set) var currentMood: CompanionMood = .playful
    public var isUserHoveringNearby: Bool = false

    private var previousWorld: WorldState?
    private var lastTickTime: Date?
    private var thrownStartedAt: Date?
    private var moodExpiresAt: Date?
    private var activeAutonomousDwell: AutonomousDwell?
    private var pendingChain: [CompanionIntent] = []
    private var consecutiveFloorActions: Int = 0
    private var lastWallSide: ScreenSide?
    private var lastPeekSide: ScreenSide?
    private var rng: SeededPRNG

    private static let verticalCategories: Set<BehaviorCategory> = [
        .wallClimb, .wallJumpBounce, .wallCling,
        .menuBarHangPlay, .perchOnWindow, .peekFromNotch,
        .peekFromWindowEdge
    ]

    private static let floorCategories: Set<BehaviorCategory> = [
        .idleSit, .strollTo, .sprintTo, .walkTo,
        .playfulEmote, .playfulStretch, .rubberBounceHop
    ]

    private static let hoverSafeGroundedCategories: Set<BehaviorCategory> = [
        .idleSit, .strollTo, .sprintTo, .rubberBounceHop,
        .playfulEmote, .playfulStretch
    ]

    public init(
        characterWeights: PersonalityWeights = PersonalityWeights(),
        initialDrives: BrainDrives = BrainDrives(),
        seed: UInt64? = nil
    ) {
        self.characterWeights = characterWeights
        self.drives = initialDrives
        self.memory = CooldownMemory()
        self.rng = SeededPRNG(seed: seed ?? UInt64.random(in: 1...UInt64.max))
        let moods = CompanionMood.allCases
        let idx = Int(self.rng.next() % UInt64(moods.count))
        self.currentMood = moods[idx]
    }

    /// Evaluates the current `WorldState` at `now` and returns the highest-priority `CompanionIntent`.
    public func tick(world: WorldState, now: Date) -> CompanionIntent {
        let dt: TimeInterval
        if let lastTickTime {
            dt = max(0.0, now.timeIntervalSince(lastTickTime))
        } else {
            dt = 0.0
        }
        lastTickTime = now

        memory.pruneExpired(at: now)
        refreshMoodIfNeeded(at: now)
        refreshThrownTimeout(at: now)
        reconcileStateTransitions(from: previousWorld, to: world, now: now)
        drives.update(from: world, deltaTime: dt, weights: characterWeights)

        if !world.recentEvents.isEmpty {
            processEvents(world.recentEvents, world: world, now: now)
        }

        let intent = resolveIntent(world: world, now: now)
        previousWorld = world
        return intent
    }

    /// Handles an immediate direct user interaction outside the periodic sensor tick.
    /// Returns an overriding `CompanionIntent` if applicable, or `nil` if suppressed/ended.
    public func notifyUserInteraction(
        _ event: MacEvent,
        world: WorldState,
        now: Date
    ) -> CompanionIntent? {
        if let lastTickTime, now > lastTickTime {
            let dt = now.timeIntervalSince(lastTickTime)
            drives.update(from: world, deltaTime: dt, weights: characterWeights)
            self.lastTickTime = now
        } else if lastTickTime == nil {
            self.lastTickTime = now
        }

        memory.pruneExpired(at: now)
        refreshMoodIfNeeded(at: now)
        refreshThrownTimeout(at: now)

        // Tier 0 privacy & immersion blocks interactive overrides cleanly.
        if world.isScreenSharingActive || world.isFullScreenActive {
            if case .userDragEnded = event {
                isDragging = false
            }
            if case .throwSettled = event {
                isThrown = false
                thrownStartedAt = nil
            }
            return nil
        }

        switch event {
        case .userDragStarted:
            isDragging = true
            isThrown = false
            thrownStartedAt = nil
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            drives.applyEvents([event], weights: characterWeights)
            memory.recordFired(.dangling, at: now)
            return .dangling

        case .userDragEnded:
            isDragging = false
            isThrown = true
            thrownStartedAt = now
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            drives.applyEvents([event], weights: characterWeights)
            memory.recordFired(.thrown, at: now)
            return .thrown

        case .throwSettled:
            isThrown = false
            thrownStartedAt = nil
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            drives.applyEvents([event], weights: characterWeights)
            return resolveIntent(world: world, now: now)

        case .contentDroppedToClipboard:
            drives.applyEvents([event], weights: characterWeights)
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            memory.tier1Override = TimedIntentOverride(
                intent: .clipboardCaught,
                startedAt: now,
                duration: Constants.clipboardCaughtDuration
            )
            memory.recordFired(.clipboardCaught, at: now)
            if isDragging { return .dangling }
            if isThrown { return .thrown }
            return .clipboardCaught

        case .userDoubleClicked:
            drives.applyEvents([event], weights: characterWeights)
            pendingChain.removeAll()
            if isDragging || isThrown { return nil }
            activeAutonomousDwell = nil
            memory.tier1Override = TimedIntentOverride(
                intent: .doubleClickReact,
                startedAt: now,
                duration: Constants.doubleClickDuration
            )
            memory.recordFired(.doubleClickReact, at: now)
            return .doubleClickReact

        case .userHoverLingered:
            pendingChain.removeAll()
            if isDragging || isThrown { return nil }
            if let currentTier1 = memory.tier1Override,
               currentTier1.isActive(at: now),
               currentTier1.intent.behaviorCategory != .teaseCursor {
                return nil
            }
            if memory.isOnCooldown(.teaseCursor, at: now) {
                return nil
            }
            drives.applyEvents([event], weights: characterWeights)
            activeAutonomousDwell = nil
            let intent = CompanionIntent.teaseCursor(target: world.mouseLocation)
            memory.tier1Override = TimedIntentOverride(
                intent: intent,
                startedAt: now,
                duration: Constants.teaseCursorDuration
            )
            memory.recordFired(.teaseCursor, cooldown: Constants.teaseCursorCooldown, at: now)
            return intent

        case .userCursorApproachedFast:
            guard let intent = tryTriggerDodgeCursor(world: world, now: now) else {
                return nil
            }
            drives.applyEvents([event], weights: characterWeights)
            return intent

        default:
            drives.applyEvents([event], weights: characterWeights)
            processEvents([event], world: world, now: now)
            if isDragging { return .dangling }
            if isThrown { return .thrown }
            if let activeTier1 = memory.tier1Override, activeTier1.isActive(at: now) {
                return nil
            }
            if let tier2 = memory.tier2EventOverride, tier2.isActive(at: now) {
                return tier2.intent
            }
            if let full = memory.fullEnergyOverride, full.isActive(at: now) {
                return full.intent
            }
            return nil
        }
    }

    // MARK: - Transition & Event Processing

    private func reconcileStateTransitions(
        from previous: WorldState?,
        to current: WorldState,
        now: Date
    ) {
        // S9: Full-screen exit transition triggers brief peekBackIn (~1.5s)
        if previous?.isFullScreenActive == true && !current.isFullScreenActive {
            memory.peekBackInOverride = TimedIntentOverride(
                intent: .peekBackIn,
                startedAt: now,
                duration: Constants.peekBackInDuration
            )
            memory.recordFired(.peekBackIn, at: now)
            activeAutonomousDwell = nil
            pendingChain.removeAll()
        }
        if current.isFullScreenActive || current.isScreenSharingActive {
            memory.peekBackInOverride = nil
            isDragging = false
            isThrown = false
            thrownStartedAt = nil
            activeAutonomousDwell = nil
            pendingChain.removeAll()
        }

        // S24: Mute transition false -> true
        if previous?.isMuted == false && current.isMuted {
            memory.volumeMutedOverride = TimedIntentOverride(
                intent: .reactVolumeMuted,
                startedAt: now,
                duration: Constants.volumeMutedDuration
            )
            memory.recordFired(.reactVolumeMuted, at: now)
            memory.volumeLoudOverride = nil
            activeAutonomousDwell = nil
        }
        if !current.isMuted {
            memory.volumeMutedOverride = nil
        }

        // S24: Cancel loud-volume hold if volume dropped or muted
        if current.outputVolume < 0.85 || current.isMuted {
            memory.volumeLoudOverride = nil
        }

        // S4: Full-charge cycle reset when battery meaningfully discharges
        if current.power.hasBattery {
            let dischargedSignificantly = current.power.percentage <= 94
                || (!current.power.isPluggedIn && current.power.percentage < 98)
            if dischargedSignificantly {
                memory.resetFullChargeCycle()
            }
            if !current.power.isPluggedIn && current.power.percentage < 20 {
                memory.fullEnergyOverride = nil
            }
        }

        // S12: Reconnecting Wi-Fi clears offline state & allows fresh detection next disconnect
        if current.isWiFiConnected {
            if previous?.isWiFiConnected == false {
                memory.clearCooldown(for: .networkLost)
            }
            memory.networkLostOverride = nil
        }

        // S23: Leaving search bar cleanly resets autonomous dwell for immediate transition
        if previous?.searchBarFrame != nil && current.searchBarFrame == nil {
            activeAutonomousDwell = nil
            pendingChain.removeAll()
        }

        // S29: Toggling Caps Lock off clears override and cooldown immediately so re-enabling reacts at once
        if !current.isCapsLockOn {
            if previous?.isCapsLockOn == true {
                memory.clearCooldown(for: .reactCapsLockYelling)
            }
            memory.capsLockOverride = nil
        }
    }

    private func processEvents(_ events: [MacEvent], world: WorldState, now: Date) {
        for event in events {
            switch event {
            // Tier 1 User Interactions
            case .userDragStarted:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else { continue }
                isDragging = true
                isThrown = false
                thrownStartedAt = nil
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                memory.recordFired(.dangling, at: now)

            case .userDragEnded:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else {
                    isDragging = false
                    continue
                }
                isDragging = false
                isThrown = true
                thrownStartedAt = now
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                memory.recordFired(.thrown, at: now)

            case .throwSettled:
                isThrown = false
                thrownStartedAt = nil
                activeAutonomousDwell = nil
                pendingChain.removeAll()

            case .contentDroppedToClipboard:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else { continue }
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                memory.tier1Override = TimedIntentOverride(
                    intent: .clipboardCaught,
                    startedAt: now,
                    duration: Constants.clipboardCaughtDuration
                )
                memory.recordFired(.clipboardCaught, at: now)

            case .userDoubleClicked:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else { continue }
                if !isDragging {
                    activeAutonomousDwell = nil
                    pendingChain.removeAll()
                    memory.tier1Override = TimedIntentOverride(
                        intent: .doubleClickReact,
                        startedAt: now,
                        duration: Constants.doubleClickDuration
                    )
                    memory.recordFired(.doubleClickReact, at: now)
                }

            case .userHoverLingered:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else { continue }
                if !isDragging && !memory.isOnCooldown(.teaseCursor, at: now) {
                    let hasHigherTier1 = memory.tier1Override?.isActive(at: now) == true
                        && memory.tier1Override?.intent.behaviorCategory != .teaseCursor
                    if !hasHigherTier1 {
                        activeAutonomousDwell = nil
                        pendingChain.removeAll()
                        let intent = CompanionIntent.teaseCursor(target: world.mouseLocation)
                        memory.tier1Override = TimedIntentOverride(
                            intent: intent,
                            startedAt: now,
                            duration: Constants.teaseCursorDuration
                        )
                        memory.recordFired(.teaseCursor, cooldown: Constants.teaseCursorCooldown, at: now)
                    }
                }

            case .userCursorApproachedFast:
                _ = tryTriggerDodgeCursor(world: world, now: now)

            // Tier 2 Discrete Mac Events & Celebrations
            case .remoteClipboardSynced:
                triggerTier2Event(
                    .remoteClipboardCaught,
                    duration: Constants.remoteClipboardDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .screenshotTaken:
                triggerTier2Event(
                    .photobombPose,
                    duration: Constants.photobombDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .appCrashed:
                triggerTier2Event(
                    .reactAppCrashed,
                    duration: Constants.appCrashedDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .systemWokeUp(let hour):
                triggerTier2Event(
                    .greetWakeUp(isEarlyMorning: hour < 7),
                    duration: Constants.wakeGreetingDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .themeChanged(let isLight):
                triggerTier2Event(
                    .reactThemeFlash(isLight: isLight),
                    duration: Constants.themeFlashDuration,
                    cooldown: 0.5,
                    at: now
                )

            case .trashEmptied:
                triggerTier2Event(
                    .celebrateCleanup,
                    duration: Constants.cleanupDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .newDownloadArrived:
                triggerTier2Event(
                    .newDownloadArrived,
                    duration: Constants.downloadDuration,
                    cooldown: Constants.downloadCooldown,
                    at: now
                )

            case .bluetoothAudioConnected:
                triggerTier2Event(
                    .audioDeviceConnected,
                    duration: Constants.audioDeviceDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .externalVolumeMounted:
                triggerTier2Event(
                    .externalDeviceMounted,
                    duration: Constants.externalDeviceDuration,
                    cooldown: Constants.shortEventDebounce,
                    at: now
                )

            case .chargerConnected:
                triggerTier2Event(
                    .relievedPowerConnected,
                    duration: Constants.chargerConnectedDuration,
                    cooldown: 3.0,
                    at: now
                )

            case .batteryReachedFull:
                if !memory.hasCelebratedFullChargeCycle {
                    activeAutonomousDwell = nil
                    pendingChain.removeAll()
                    memory.tier2EventOverride = nil
                    memory.fullEnergyOverride = TimedIntentOverride(
                        intent: .celebrateFullEnergy,
                        startedAt: now,
                        duration: Constants.fullEnergyDuration
                    )
                    memory.markFullChargeCelebrated()
                    memory.recordFired(.celebrateFullEnergy, at: now)
                }

            case .heavyTaskFinished(let duration):
                triggerTier2Event(
                    .celebrateMilestone(rareHype: duration >= 25.0),
                    duration: Constants.milestoneDuration,
                    cooldown: 8.0,
                    at: now
                )

            case .userReturnedFromAFK:
                triggerTier2Event(
                    .wakeStartled,
                    duration: Constants.wakeStartledDuration,
                    cooldown: 4.0,
                    at: now
                )
            }
        }
    }

    private func tryTriggerDodgeCursor(world: WorldState, now: Date) -> CompanionIntent? {
        guard !world.isScreenSharingActive && !world.isFullScreenActive && !world.isDeepWorkTyping else {
            return nil
        }
        guard !isDragging && !isThrown else { return nil }
        guard !memory.isOnCooldown(.dodgeCursor, at: now) else { return nil }
        if let currentTier1 = memory.tier1Override, currentTier1.isActive(at: now) {
            return nil
        }
        let isPlayfulMood = currentMood == .playful
            || currentMood == .energetic
            || currentMood == .adventurous
        guard isPlayfulMood || drives.playfulness >= 0.45 else {
            return nil
        }
        activeAutonomousDwell = nil
        pendingChain.removeAll()
        let intent = CompanionIntent.dodgeCursor(awayFrom: world.mouseLocation)
        memory.tier1Override = TimedIntentOverride(
            intent: intent,
            startedAt: now,
            duration: Constants.dodgeCursorDuration
        )
        memory.recordFired(.dodgeCursor, cooldown: Constants.dodgeCursorCooldown, at: now)
        return intent
    }

    private func triggerTier2Event(
        _ intent: CompanionIntent,
        duration: TimeInterval,
        cooldown: TimeInterval,
        at now: Date
    ) {
        let category = intent.behaviorCategory
        guard !memory.isOnCooldown(category, at: now) else { return }
        activeAutonomousDwell = nil
        pendingChain.removeAll()
        memory.tier2EventOverride = TimedIntentOverride(
            intent: intent,
            startedAt: now,
            duration: duration
        )
        memory.recordFired(category, cooldown: cooldown, at: now)
    }

    // MARK: - Priority Interrupt Stack (Tiers 0 -> 5)

    private func resolveIntent(world: WorldState, now: Date) -> CompanionIntent {
        if let override = resolvePreemptionIntent(world: world, now: now) {
            pendingChain.removeAll()
            return override
        }
        // Tier 5: Organic Autonomous Life (Utility Scoring + Dwell Timers)
        return resolveAutonomousIntent(world: world, now: now)
    }

    private func resolvePreemptionIntent(world: WorldState, now: Date) -> CompanionIntent? {
        // Tier 0: Privacy & Immersion
        if world.isScreenSharingActive {
            return .stealthHide
        }
        if world.isFullScreenActive {
            return .fleeOffscreen
        }
        if let peek = memory.peekBackInOverride, peek.isActive(at: now) {
            return peek.intent
        }

        // Tier 1: Direct User Interactions
        if isDragging {
            return .dangling
        }
        if isThrown {
            refreshThrownTimeout(at: now)
            if isThrown {
                return .thrown
            }
        }
        if let tier1 = memory.tier1Override, tier1.isActive(at: now) {
            return tier1.intent
        }

        // Tier 2: Discrete Mac Events & Timed Celebrations
        if let tier2 = memory.tier2EventOverride, tier2.isActive(at: now) {
            return tier2.intent
        }
        if let fullEnergy = memory.fullEnergyOverride, fullEnergy.isActive(at: now) {
            let lowBattery = world.power.hasBattery && !world.power.isPluggedIn && world.power.percentage < 20
            if lowBattery {
                memory.fullEnergyOverride = nil
            } else {
                return fullEnergy.intent
            }
        }

        // Tier 3: Ongoing Urgent Mac States
        if world.power.hasBattery && !world.power.isPluggedIn {
            if world.power.percentage < 10 {
                activeAutonomousDwell = nil
                return .warnCriticalBattery(anchor: .batteryIcon)
            }
            if world.power.percentage < 20 {
                activeAutonomousDwell = nil
                return .warnLowBattery(anchor: .batteryIcon)
            }
        }

        if let searchFrame = world.searchBarFrame, searchFrame.width > 0, searchFrame.height > 0 {
            activeAutonomousDwell = nil
            return .perchOnSearchBar(searchFrame)
        }

        if world.outputVolume >= 0.90 && !world.isMuted {
            if let loud = memory.volumeLoudOverride, loud.isActive(at: now) {
                return loud.intent
            }
            if !memory.isOnCooldown(.reactVolumeLoud, at: now) {
                activeAutonomousDwell = nil
                let override = TimedIntentOverride(
                    intent: .reactVolumeLoud,
                    startedAt: now,
                    duration: Constants.volumeLoudDuration
                )
                memory.volumeLoudOverride = override
                memory.recordFired(.reactVolumeLoud, cooldown: Constants.volumeLoudCooldown, at: now)
                return override.intent
            }
        }

        if world.isMuted, let muted = memory.volumeMutedOverride, muted.isActive(at: now) {
            activeAutonomousDwell = nil
            return muted.intent
        }

        if world.isCapsLockOn, let caps = memory.capsLockOverride, caps.isActive(at: now) {
            return caps.intent
        }
        if world.isCapsLockOn && world.capsLockTypingSeconds >= 0.8
            && !memory.isOnCooldown(.reactCapsLockYelling, at: now) {
            activeAutonomousDwell = nil
            let override = TimedIntentOverride(
                intent: .reactCapsLockYelling,
                startedAt: now,
                duration: Constants.capsLockDuration
            )
            memory.capsLockOverride = override
            memory.recordFired(.reactCapsLockYelling, cooldown: Constants.capsLockCooldown, at: now)
            return override.intent
        }

        if world.sustainedHighCPUSeconds >= 8.0 {
            activeAutonomousDwell = nil
            return .highLoadExertion
        }

        if world.thermal == .serious || world.thermal == .critical {
            activeAutonomousDwell = nil
            return .overheated
        }

        if !world.isWiFiConnected {
            if let net = memory.networkLostOverride, net.isActive(at: now) {
                return net.intent
            }
            if !memory.isOnCooldown(.networkLost, at: now) {
                activeAutonomousDwell = nil
                let override = TimedIntentOverride(
                    intent: .networkLost(anchor: .wifiIcon),
                    startedAt: now,
                    duration: Constants.networkLostDuration
                )
                memory.networkLostOverride = override
                memory.recordFired(.networkLost, cooldown: Constants.networkLostCooldown, at: now)
                return override.intent
            }
        }

        // Tier 4: Human Rhythm & Ambient
        if world.idleSeconds >= 300.0 {
            activeAutonomousDwell = nil
            return .nap
        }

        if world.isDeepWorkTyping {
            activeAutonomousDwell = nil
            return .quietRespect
        }

        if world.isMusicPlaying {
            activeAutonomousDwell = nil
            return .vibeToMusic
        }

        if let breakOverride = memory.suggestBreakOverride, breakOverride.isActive(at: now) {
            return breakOverride.intent
        }
        if world.continuousActiveSeconds >= 5400.0
            && !memory.isOnCooldown(.suggestBreak, at: now) {
            activeAutonomousDwell = nil
            let override = TimedIntentOverride(
                intent: .suggestBreak,
                startedAt: now,
                duration: Constants.suggestBreakDuration
            )
            memory.suggestBreakOverride = override
            memory.recordFired(.suggestBreak, cooldown: Constants.suggestBreakCooldown, at: now)
            return override.intent
        }

        if let sleepyOverride = memory.sleepyNightOverride, sleepyOverride.isActive(at: now) {
            return sleepyOverride.intent
        }
        if world.currentHour >= 1 && world.currentHour < 5
            && world.idleSeconds < 120.0
            && !memory.isOnCooldown(.sleepyNightMood, at: now) {
            activeAutonomousDwell = nil
            let override = TimedIntentOverride(
                intent: .sleepyNightMood,
                startedAt: now,
                duration: Constants.sleepyNightDuration
            )
            memory.sleepyNightOverride = override
            memory.recordFired(.sleepyNightMood, cooldown: Constants.sleepyNightCooldown, at: now)
            return override.intent
        }

        // No Tiers 0-4 override active
        return nil
    }

    // MARK: - Tier 5 Utility Scorer

    private struct AutonomousDwell {
        var intent: CompanionIntent
        let startedAt: Date
        let expiresAt: Date
    }

    private func resolveAutonomousIntent(world: WorldState, now: Date) -> CompanionIntent {
        if isUserHoveringNearby {
            pendingChain.removeAll()
            if let current = activeAutonomousDwell,
               now >= current.startedAt,
               now < current.expiresAt,
               Self.hoverSafeGroundedCategories.contains(current.intent.behaviorCategory),
               let validated = validateActiveDwell(current.intent, world: world) {
                let extendedExpiry = max(current.expiresAt, now.addingTimeInterval(2.5))
                activeAutonomousDwell = AutonomousDwell(
                    intent: validated,
                    startedAt: current.startedAt,
                    expiresAt: extendedExpiry
                )
                return validated
            }
            activeAutonomousDwell = AutonomousDwell(
                intent: .idleSit,
                startedAt: now,
                expiresAt: now.addingTimeInterval(2.5)
            )
            return .idleSit
        }

        if let current = activeAutonomousDwell, now >= current.startedAt, now < current.expiresAt {
            if let validated = validateActiveDwell(current.intent, world: world) {
                activeAutonomousDwell = AutonomousDwell(
                    intent: validated,
                    startedAt: current.startedAt,
                    expiresAt: current.expiresAt
                )
                return validated
            }
        }

        let chosen: CompanionIntent
        let cameFromChain: Bool
        if let queued = popNextValidChainIntent(world: world, now: now) {
            chosen = queued
            cameFromChain = true
        } else {
            chosen = selectNextAutonomousIntent(world: world, now: now)
            cameFromChain = false
        }

        let dwellSeconds = nextDwellDuration(for: chosen)
        activeAutonomousDwell = AutonomousDwell(
            intent: chosen,
            startedAt: now,
            expiresAt: now.addingTimeInterval(dwellSeconds)
        )

        let category = chosen.behaviorCategory
        if Self.verticalCategories.contains(category) {
            consecutiveFloorActions = 0
        } else if Self.floorCategories.contains(category) {
            consecutiveFloorActions += 1
        }

        switch chosen {
        case .perchOnWindow(let window):
            memory.recordWindowPerch(windowID: window.windowID, at: now)
            memory.recordAutonomousChoice(.perchOnWindow)
        case .walkTo(let targetX):
            memory.recordAutonomousChoice(.walkTo, walkX: targetX)
        case .strollTo(let targetX):
            memory.recordAutonomousChoice(.strollTo, walkX: targetX)
        case .sprintTo(let targetX):
            memory.recordAutonomousChoice(.sprintTo, walkX: targetX)
        case .rubberBounceHop(let targetX):
            memory.recordAutonomousChoice(.rubberBounceHop, walkX: targetX)
        case .wallJumpBounce(let side):
            lastWallSide = side
            memory.recordFired(.wallJumpBounce, cooldown: Constants.wallJumpBounceCooldown, at: now)
            memory.recordAutonomousChoice(.wallJumpBounce)
        case .wallClimb(let side):
            lastWallSide = side
            memory.recordFired(.wallClimb, cooldown: Constants.wallClimbCooldown, at: now)
            memory.recordAutonomousChoice(.wallClimb)
        case .wallCling(let side):
            lastWallSide = side
            memory.recordFired(.wallCling, cooldown: Constants.wallClingCooldown, at: now)
            memory.recordAutonomousChoice(.wallCling)
        case .menuBarHangPlay:
            memory.recordFired(.menuBarHangPlay, cooldown: Constants.menuBarHangPlayCooldown, at: now)
            memory.recordAutonomousChoice(.menuBarHangPlay)
        case .playfulStretch:
            memory.recordFired(.playfulStretch, cooldown: Constants.playfulStretchCooldown, at: now)
            memory.recordAutonomousChoice(.playfulStretch)
        case .peekFromNotch:
            memory.recordFired(.peekFromNotch, cooldown: Constants.notchPeekCooldown, at: now)
            memory.recordAutonomousChoice(.peekFromNotch)
        case .peekFromWindowEdge(let window, let side):
            lastPeekSide = side
            memory.recordWindowPerch(windowID: window.windowID, at: now)
            memory.recordFired(.peekFromWindowEdge, cooldown: Constants.peekFromWindowEdgeCooldown, at: now)
            memory.recordAutonomousChoice(.peekFromWindowEdge)
        default:
            memory.recordAutonomousChoice(category)
        }

        if !cameFromChain {
            maybeEnqueueAdventureChain(after: chosen, world: world, now: now)
        }

        return chosen
    }

    private func popNextValidChainIntent(world: WorldState, now: Date) -> CompanionIntent? {
        while !pendingChain.isEmpty {
            let queued = pendingChain.removeFirst()
            guard let validated = validateActiveDwell(queued, world: world) else {
                continue
            }
            let category = validated.behaviorCategory
            let allowDespiteCooldown: Bool
            switch validated {
            case .wallJumpBounce(let nextSide):
                allowDespiteCooldown = (lastWallSide != nil && nextSide != lastWallSide)
            case .perchOnWindow(let nextWindow):
                if case .perchOnWindow(let prevWindow) = activeAutonomousDwell?.intent {
                    allowDespiteCooldown = (nextWindow.windowID != prevWindow.windowID)
                } else {
                    allowDespiteCooldown = true
                }
            default:
                allowDespiteCooldown = false
            }
            if allowDespiteCooldown || !memory.isOnCooldown(category, at: now) {
                return validated
            }
        }
        return nil
    }

    private func maybeEnqueueAdventureChain(
        after chosen: CompanionIntent,
        world: WorldState,
        now: Date
    ) {
        guard currentMood != .chill, !isUserHoveringNearby, world.idleSeconds < 60.0 else {
            return
        }
        let impulsiveness = min(max(sanitizedBias(characterWeights.impulsivenessBias), 0.7), 1.6)
        let acrobatics = min(max(sanitizedBias(characterWeights.acrobaticsBias), 0.7), 1.6)
        let chainChance = min(max(0.38 * impulsiveness * acrobatics, 0.25), 0.70)
        guard randomDouble(in: 0.0...1.0) <= chainChance else {
            return
        }

        let playable = world.screen.playableFrame
        switch chosen {
        case .wallClimb(let side):
            if !memory.isOnCooldown(.peekFromWindowEdge, at: now),
               let peekCandidate = pickPeekEdgeCandidate(in: world, at: now),
               randomDouble(in: 0.0...1.0) < 0.25 {
                pendingChain.append(.peekFromWindowEdge(peekCandidate.window, side: peekCandidate.side))
            } else if world.screen.isMenuBarVisible,
               playable.width >= 260.0,
               !memory.isOnCooldown(.menuBarHangPlay, at: now),
               let sideHangX = pickClearMenuBarHangX(in: world.screen, near: side) {
                pendingChain.append(.menuBarHangPlay(x: sideHangX))
            } else if world.screen.notchRect != nil, !memory.isOnCooldown(.peekFromNotch, at: now) {
                pendingChain.append(.peekFromNotch)
            } else if let win = suitablePerchWindows(in: world).first {
                pendingChain.append(.perchOnWindow(win))
            } else if !memory.isOnCooldown(.peekFromWindowEdge, at: now),
                      let peekCandidate = pickPeekEdgeCandidate(in: world, at: now) {
                pendingChain.append(.peekFromWindowEdge(peekCandidate.window, side: peekCandidate.side))
            }

        case .wallJumpBounce(let side):
            guard playable.width >= 220.0 else { return }
            let oppositeSide: ScreenSide = (side == .left) ? .right : .left
            if randomDouble(in: 0.0...1.0) < 0.5 {
                pendingChain.append(.wallJumpBounce(side: oppositeSide))
            } else {
                let centerX = clampWalkX(playable.midX, inside: playable)
                pendingChain.append(.rubberBounceHop(targetX: centerX))
            }

        case .sprintTo(let x):
            guard playable.width >= 220.0 else { return }
            let side: ScreenSide = (x <= playable.midX) ? .left : .right
            let canJump = !memory.isOnCooldown(.wallJumpBounce, at: now)
            let canClimb = playable.height >= 240.0 && !memory.isOnCooldown(.wallClimb, at: now)
            if canJump && canClimb {
                if randomDouble(in: 0.0...1.0) < 0.5 {
                    pendingChain.append(.wallJumpBounce(side: side))
                } else {
                    pendingChain.append(.wallClimb(side: side))
                }
            } else if canJump {
                pendingChain.append(.wallJumpBounce(side: side))
            } else if canClimb {
                pendingChain.append(.wallClimb(side: side))
            }

        case .perchOnWindow(let winA):
            let others = suitablePerchWindows(in: world).filter { $0.windowID != winA.windowID }
            let peekCandidate = !memory.isOnCooldown(.peekFromWindowEdge, at: now)
                ? pickPeekEdgeCandidate(in: world, at: now)
                : nil
            if let winB = others.min(by: {
                memory.windowRecencyPenalty(for: $0.windowID, at: now)
                    < memory.windowRecencyPenalty(for: $1.windowID, at: now)
            }) {
                if let peek = peekCandidate, randomDouble(in: 0.0...1.0) < 0.35 {
                    pendingChain.append(.peekFromWindowEdge(peek.window, side: peek.side))
                } else {
                    pendingChain.append(.perchOnWindow(winB))
                }
            } else if let peek = peekCandidate {
                pendingChain.append(.peekFromWindowEdge(peek.window, side: peek.side))
            }

        default:
            break
        }
    }

    private func validateActiveDwell(_ intent: CompanionIntent, world: WorldState) -> CompanionIntent? {
        switch intent {
        case .perchOnWindow(let trackedWindow):
            let eligible = suitablePerchWindows(in: world)
            return eligible.first { $0.windowID == trackedWindow.windowID }.map { .perchOnWindow($0) }

        case .peekFromWindowEdge(let trackedWindow, let side):
            guard let live = suitablePeekEdgeWindows(in: world).first(where: { $0.windowID == trackedWindow.windowID }) else {
                return nil
            }
            let edgeVisible = (side == .left) ? live.isLeftEdgeVisible : live.isRightEdgeVisible
            guard edgeVisible else { return nil }
            return .peekFromWindowEdge(live, side: side)

        case .peekFromNotch:
            return world.screen.notchRect != nil ? .peekFromNotch : nil

        case .walkTo(let x):
            return .walkTo(x: clampWalkX(x, in: world))

        case .strollTo(let x):
            return .strollTo(x: clampWalkX(x, in: world))

        case .sprintTo(let x):
            return .sprintTo(x: clampWalkX(x, in: world))

        case .rubberBounceHop(let targetX):
            return .rubberBounceHop(targetX: clampWalkX(targetX, in: world))

        case .menuBarHangPlay(let x):
            guard world.screen.isMenuBarVisible else { return nil }
            return .menuBarHangPlay(x: clampWalkX(x, inside: world.screen.playableFrame))

        case .wallJumpBounce, .wallClimb, .wallCling, .playfulStretch:
            return intent

        case .nap:
            guard world.idleSeconds >= 120.0 else { return nil }
            let threshold = (world.currentHour >= 1 && world.currentHour < 5) ? 0.50 : 0.60
            return drives.sleepiness >= threshold ? .nap : nil

        default:
            return intent
        }
    }

    private func selectNextAutonomousIntent(world: WorldState, now: Date) -> CompanionIntent {
        let curiosityBias = sanitizedBias(characterWeights.curiosityBias)
        let playfulnessBias = sanitizedBias(characterWeights.playfulnessBias)
        let acrobaticsBias = sanitizedBias(characterWeights.acrobaticsBias)
        let impulsivenessBias = sanitizedBias(characterWeights.impulsivenessBias)
        let napBias = sanitizedBias(characterWeights.napBias)
        let verticalBoost = min(0.24, Double(consecutiveFloorActions) * 0.07)

        var candidates: [(intent: CompanionIntent, score: Double)] = []

        // 1. Lively standing/blinking idle (reduced by impulsiveness + heavy consecutive penalty)
        let idleRepetition = memory.repetitionPenalty(for: .idleSit) * 1.8
            + (memory.recentAutonomousChoices.last == .idleSit ? 0.30 : 0.0)
        let idleBase = 0.13 / min(max(impulsivenessBias, 0.75), 1.6)
        let idleScore = idleBase
            + (1.0 - drives.energy) * 0.18
            + drives.focusRespect * 0.16
            + drives.sleepiness * 0.14
            - drives.playfulness * 0.14
            + moodBias(for: .idleSit)
            - idleRepetition
        candidates.append((.idleSit, idleScore))

        // 2 & 3. Stroll and sprint across playableFrame (or secondary monitors)
        let playable = world.screen.playableFrame
        if playable.width >= 80.0 {
            let strollX = pickTargetX(in: world)
            let strollScore = 0.28
                + drives.energy * 0.20
                + drives.curiosity * 0.18 * curiosityBias
                + drives.playfulness * 0.14 * playfulnessBias
                - drives.sleepiness * 0.22
                - drives.focusRespect * 0.18
                + moodBias(for: .strollTo)
                - memory.repetitionPenalty(for: .strollTo)
            candidates.append((.strollTo(x: strollX), strollScore))

            let sprintX = pickTargetX(in: world)
            let sprintScore = 0.24
                + drives.energy * 0.32
                + drives.playfulness * 0.26 * playfulnessBias
                + 0.06 * min(max(impulsivenessBias - 1.0, 0.0), 1.5)
                - drives.sleepiness * 0.34
                - drives.focusRespect * 0.25
                + moodBias(for: .sprintTo)
                - memory.repetitionPenalty(for: .sprintTo)
            candidates.append((.sprintTo(x: sprintX), sprintScore))
        }

        // 4. Energetic bouncing hops across playableFrame (or secondary monitors)
        if playable.width >= 140.0 {
            let hopX = pickTargetX(in: world)
            let hopScore = 0.24
                + drives.energy * 0.28
                + drives.playfulness * 0.24 * playfulnessBias
                + 0.16 * min(acrobaticsBias, 2.0)
                + 0.06 * min(max(impulsivenessBias - 1.0, 0.0), 1.5)
                - drives.sleepiness * 0.32
                - drives.focusRespect * 0.24
                + moodBias(for: .rubberBounceHop)
                - memory.repetitionPenalty(for: .rubberBounceHop)
            candidates.append((.rubberBounceHop(targetX: hopX), hopScore))
        }

        // 5. Wall-jump bounce off screen edges
        if playable.width >= 220.0 && !memory.isOnCooldown(.wallJumpBounce, at: now) {
            let side = pickScreenSide()
            let wallJumpScore = 0.22
                + drives.energy * 0.26
                + drives.playfulness * 0.20 * playfulnessBias
                + 0.20 * min(acrobaticsBias, 2.0)
                + 0.06 * min(max(impulsivenessBias - 1.0, 0.0), 1.5)
                - drives.sleepiness * 0.32
                - drives.focusRespect * 0.24
                + moodBias(for: .wallJumpBounce)
                + verticalBoost
                - memory.repetitionPenalty(for: .wallJumpBounce)
            candidates.append((.wallJumpBounce(side: side), wallJumpScore))
        }

        // 5b. Wall climb up screen edges
        if playable.width >= 220.0 && playable.height >= 240.0
            && !memory.isOnCooldown(.wallClimb, at: now) {
            let side = pickScreenSide()
            let wallClimbScore = 0.24
                + drives.curiosity * 0.24 * curiosityBias
                + 0.24 * min(acrobaticsBias, 2.0)
                + drives.playfulness * 0.14 * playfulnessBias
                + drives.energy * 0.14
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.22
                + moodBias(for: .wallClimb)
                + verticalBoost
                - memory.repetitionPenalty(for: .wallClimb)
            candidates.append((.wallClimb(side: side), wallClimbScore))
        }

        // 6. Wall cling & edge lookout
        if playable.width >= 220.0 && playable.height >= 220.0
            && !memory.isOnCooldown(.wallCling, at: now) {
            let side = pickScreenSide()
            let wallClingScore = 0.21
                + drives.curiosity * 0.26 * curiosityBias
                + 0.20 * min(acrobaticsBias, 2.0)
                + drives.energy * 0.14
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.20
                + moodBias(for: .wallCling)
                + verticalBoost
                - memory.repetitionPenalty(for: .wallCling)
            candidates.append((.wallCling(side: side), wallClingScore))
        }

        // 7. Menu bar hang play clear of notch & right-side status icons
        if world.screen.isMenuBarVisible && playable.width >= 260.0
            && !memory.isOnCooldown(.menuBarHangPlay, at: now),
           let hangX = pickClearMenuBarHangX(in: world.screen) {
            let hangScore = 0.21
                + 0.22 * min(acrobaticsBias, 2.0)
                + drives.playfulness * 0.20 * playfulnessBias
                + drives.curiosity * 0.18 * curiosityBias
                + drives.energy * 0.12
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.22
                + moodBias(for: .menuBarHangPlay)
                + verticalBoost
                - memory.repetitionPenalty(for: .menuBarHangPlay)
            candidates.append((.menuBarHangPlay(x: hangX), hangScore))
        }

        // 8. In-place stunts: playfulStretch & playfulEmote
        if !memory.isOnCooldown(.playfulStretch, at: now) {
            let stretchScore = 0.22
                + drives.playfulness * 0.22 * playfulnessBias
                + 0.12 * min(acrobaticsBias, 2.0)
                + drives.energy * 0.14
                - drives.sleepiness * 0.22
                - drives.focusRespect * 0.18
                + moodBias(for: .playfulStretch)
                - memory.repetitionPenalty(for: .playfulStretch)
            candidates.append((.playfulStretch, stretchScore))
        }

        let emoteScore = 0.26
            + drives.playfulness * 0.30 * playfulnessBias
            + drives.energy * 0.16
            + drives.curiosity * 0.10 * curiosityBias
            - drives.sleepiness * 0.25
            - drives.focusRespect * 0.22
            + moodBias(for: .playfulEmote)
            - memory.repetitionPenalty(for: .playfulEmote)
        candidates.append((.playfulEmote, emoteScore))

        // 9. Perch on best non-recently-visited eligible visible window rooftop
        let eligibleWindows = suitablePerchWindows(in: world)
        if let targetWindow = eligibleWindows.max(by: { lhs, rhs in
            let lhsScore = (lhs.isFrontmost ? 0.04 : 0.0) - memory.windowRecencyPenalty(for: lhs.windowID, at: now)
            let rhsScore = (rhs.isFrontmost ? 0.04 : 0.0) - memory.windowRecencyPenalty(for: rhs.windowID, at: now)
            return lhsScore < rhsScore
        }) {
            let recencyPenalty = memory.windowRecencyPenalty(for: targetWindow.windowID, at: now)
            let explorationBonus = recencyPenalty == 0.0 ? 0.06 : 0.0
            let perchScore = 0.28
                + (targetWindow.isFrontmost ? 0.04 : 0.0)
                + explorationBonus
                + drives.curiosity * 0.40 * curiosityBias
                + drives.playfulness * 0.16 * playfulnessBias
                + 0.08 * min(acrobaticsBias, 2.0)
                + drives.energy * 0.12
                - drives.sleepiness * 0.25
                - drives.focusRespect * 0.18
                + moodBias(for: .perchOnWindow)
                + verticalBoost
                - recencyPenalty
                - memory.repetitionPenalty(for: .perchOnWindow)
            candidates.append((.perchOnWindow(targetWindow), perchScore))
        }

        // 9b. Peek from a visible left/right edge of an eligible window
        if !memory.isOnCooldown(.peekFromWindowEdge, at: now),
           let peek = pickPeekEdgeCandidate(in: world, at: now) {
            let peekScore = 0.22
                + drives.curiosity * 0.30 * curiosityBias
                + drives.playfulness * 0.16 * playfulnessBias
                + 0.10 * min(acrobaticsBias, 2.0)
                + verticalBoost
                + moodBias(for: .peekFromWindowEdge)
                - memory.repetitionPenalty(for: .peekFromWindowEdge)
            candidates.append((.peekFromWindowEdge(peek.window, side: peek.side), peekScore))
        }

        // 10. Peek from display notch if present & off cooldown
        if world.screen.notchRect != nil && !memory.isOnCooldown(.peekFromNotch, at: now) {
            let notchScore = 0.26
                + drives.curiosity * 0.38 * curiosityBias
                + drives.playfulness * 0.28 * playfulnessBias
                - drives.sleepiness * 0.28
                + moodBias(for: .peekFromNotch)
                + verticalBoost
                - memory.repetitionPenalty(for: .peekFromNotch)
            candidates.append((.peekFromNotch, notchScore))
        }

        // 11. Autonomous nap (HARD GUARD: only when user has been idle >= 120s; never while active even at 3 AM)
        let isLateNight = world.currentHour >= 1 && world.currentHour < 5
        let sleepThreshold = isLateNight ? 0.55 : 0.70
        if world.idleSeconds >= 120.0 && drives.sleepiness >= sleepThreshold {
            let nightBonus = isLateNight ? 0.16 : 0.0
            let napScore = 0.35
                + nightBonus
                + max(0.0, drives.sleepiness - 0.50) * 0.90 * napBias
                + (1.0 - drives.energy) * 0.25
                - memory.repetitionPenalty(for: .nap) * 0.5
            candidates.append((.nap, napScore))
        }

        return sampleSoftmax(from: candidates, temperature: Constants.softmaxTemperature)
    }

    private func sampleSoftmax(
        from candidates: [(intent: CompanionIntent, score: Double)],
        temperature: Double
    ) -> CompanionIntent {
        guard !candidates.isEmpty else { return .idleSit }
        guard candidates.count > 1 else { return candidates[0].intent }

        let safeTemp = max(0.01, temperature)
        let maxScore = candidates.map(\.score).max() ?? 0.0
        var weights: [Double] = []
        weights.reserveCapacity(candidates.count)
        var totalWeight = 0.0

        for candidate in candidates {
            let scaled = (candidate.score - maxScore) / safeTemp
            let weight = exp(max(-40.0, min(40.0, scaled)))
            weights.append(weight)
            totalWeight += weight
        }

        guard totalWeight > 0.0, totalWeight.isFinite else {
            return candidates[0].intent
        }

        let threshold = randomDouble(in: 0.0...totalWeight)
        var cumulative = 0.0
        for (index, weight) in weights.enumerated() {
            cumulative += weight
            if threshold <= cumulative {
                return candidates[index].intent
            }
        }
        return candidates[candidates.count - 1].intent
    }

    private func playableFrame(forWindow window: WindowInfo, in world: WorldState) -> CGRect {
        let mid = CGPoint(x: window.appKitFrame.midX, y: window.appKitFrame.midY)
        return world.allScreens.first { $0.frame.contains(mid) }?.playableFrame ?? world.screen.playableFrame
    }

    private func suitablePerchWindows(in world: WorldState) -> [WindowInfo] {
        let eligible = world.windows.filter { window in
            guard window.isTopEdgeVisible else { return false }
            let frame = window.appKitFrame
            guard frame.width >= 260.0, frame.height >= 140.0 else {
                return false
            }
            let pf = playableFrame(forWindow: window, in: world)
            guard frame.maxY <= pf.maxY - 44.0, frame.maxY >= pf.minY + 60.0 else {
                return false
            }
            if let spanMin = window.visibleTopSpanMinX,
               let spanMax = window.visibleTopSpanMaxX {
                return (spanMax - spanMin) >= 100.0
            } else {
                let overlapWidth = min(frame.maxX, pf.maxX) - max(frame.minX, pf.minX)
                return overlapWidth >= 140.0
            }
        }
        let frontmost = eligible.filter { $0.isFrontmost }
        let others = eligible.filter { !$0.isFrontmost }
        return frontmost + others
    }

    private func suitablePeekEdgeWindows(in world: WorldState) -> [WindowInfo] {
        let eligible = world.windows.filter { window in
            guard window.isLeftEdgeVisible || window.isRightEdgeVisible else {
                return false
            }
            let frame = window.appKitFrame
            guard frame.width >= 260.0, frame.height >= 180.0 else {
                return false
            }
            let pf = playableFrame(forWindow: window, in: world)
            return frame.maxY >= pf.minY + 120.0
        }
        let frontmost = eligible.filter { $0.isFrontmost }
        let others = eligible.filter { !$0.isFrontmost }
        return frontmost + others
    }

    private func pickPeekEdgeCandidate(
        in world: WorldState,
        at now: Date
    ) -> (window: WindowInfo, side: ScreenSide)? {
        let eligible = suitablePeekEdgeWindows(in: world)
        guard let targetWindow = eligible.min(by: { lhs, rhs in
            memory.windowRecencyPenalty(for: lhs.windowID, at: now)
                < memory.windowRecencyPenalty(for: rhs.windowID, at: now)
        }) else {
            return nil
        }
        guard let side = pickVisibleSide(for: targetWindow) else {
            return nil
        }
        return (targetWindow, side)
    }

    private func pickVisibleSide(for window: WindowInfo) -> ScreenSide? {
        switch (window.isLeftEdgeVisible, window.isRightEdgeVisible) {
        case (true, true):
            if let lastPeekSide {
                return lastPeekSide == .left ? .right : .left
            }
            return (rng.next() & 1) == 0 ? .left : .right
        case (true, false):
            return .left
        case (false, true):
            return .right
        case (false, false):
            return nil
        }
    }

    private func refreshThrownTimeout(at now: Date) {
        guard isThrown else { return }
        if let startedAt = thrownStartedAt {
            let elapsed = now.timeIntervalSince(startedAt)
            if elapsed < 0 || elapsed >= Constants.thrownSafetyTimeout {
                isThrown = false
                thrownStartedAt = nil
            }
        } else {
            isThrown = false
        }
    }

    private func refreshMoodIfNeeded(at now: Date) {
        if let expiresAt = moodExpiresAt, now < expiresAt {
            return
        }
        let otherMoods = CompanionMood.allCases.filter { $0 != currentMood }
        if !otherMoods.isEmpty {
            let idx = Int(rng.next() % UInt64(otherMoods.count))
            currentMood = otherMoods[idx]
        }
        moodExpiresAt = now.addingTimeInterval(randomDouble(in: Constants.moodCycleMin...Constants.moodCycleMax))
    }

    private func moodBias(for category: BehaviorCategory) -> Double {
        switch (currentMood, category) {
        case (.energetic, .sprintTo): return 0.14
        case (.energetic, .rubberBounceHop): return 0.14
        case (.energetic, .wallJumpBounce): return 0.12
        case (.energetic, .wallClimb): return 0.10
        case (.energetic, .strollTo): return 0.06
        case (.energetic, .perchOnWindow): return 0.04
        case (.energetic, .peekFromWindowEdge): return 0.04
        case (.energetic, .idleSit): return -0.06

        case (.curious, .perchOnWindow): return 0.14
        case (.curious, .peekFromWindowEdge): return 0.14
        case (.curious, .peekFromNotch): return 0.14
        case (.curious, .wallClimb): return 0.14
        case (.curious, .wallCling): return 0.12
        case (.curious, .menuBarHangPlay): return 0.06
        case (.curious, .strollTo): return 0.05
        case (.curious, .idleSit): return -0.04

        case (.playful, .playfulEmote): return 0.14
        case (.playful, .rubberBounceHop): return 0.12
        case (.playful, .menuBarHangPlay): return 0.10
        case (.playful, .playfulStretch): return 0.10
        case (.playful, .peekFromWindowEdge): return 0.10
        case (.playful, .sprintTo): return 0.08
        case (.playful, .wallJumpBounce): return 0.08
        case (.playful, .wallClimb): return 0.08
        case (.playful, .peekFromNotch): return 0.06
        case (.playful, .idleSit): return -0.05

        case (.adventurous, .wallClimb): return 0.16
        case (.adventurous, .wallJumpBounce): return 0.15
        case (.adventurous, .menuBarHangPlay): return 0.15
        case (.adventurous, .wallCling): return 0.14
        case (.adventurous, .rubberBounceHop): return 0.12
        case (.adventurous, .perchOnWindow): return 0.10
        case (.adventurous, .peekFromWindowEdge): return 0.10
        case (.adventurous, .peekFromNotch): return 0.08
        case (.adventurous, .playfulStretch): return 0.05
        case (.adventurous, .idleSit): return -0.08

        case (.chill, .strollTo): return 0.12
        case (.chill, .playfulStretch): return 0.08
        case (.chill, .idleSit): return 0.08
        case (.chill, .playfulEmote): return 0.04
        case (.chill, .peekFromWindowEdge): return -0.04
        case (.chill, .sprintTo): return -0.08
        case (.chill, .wallJumpBounce): return -0.06
        case (.chill, .wallClimb): return -0.06

        default: return 0.0
        }
    }

    private func pickScreenSide() -> ScreenSide {
        if let lastWallSide {
            return lastWallSide == .left ? .right : .left
        }
        return (rng.next() & 1) == 0 ? .left : .right
    }

    private func pickClearMenuBarHangX(
        in screen: ScreenGeometry,
        near preferredSide: ScreenSide? = nil
    ) -> CGFloat? {
        let playable = screen.playableFrame
        let outerMinX = playable.minX + 56.0
        let outerMaxX = playable.maxX - 56.0
        guard outerMaxX >= outerMinX else { return nil }

        let iconCeilingX = min(screen.batteryAnchorX, screen.wifiAnchorX) - 64.0
        let clampedMaxX = min(outerMaxX, iconCeilingX)

        var spans: [ClosedRange<CGFloat>] = []
        if let notch = screen.notchRect {
            let leftLimit = min(clampedMaxX, notch.minX - 56.0)
            if leftLimit >= outerMinX {
                spans.append(outerMinX...leftLimit)
            }
            let rightStart = max(outerMinX, notch.maxX + 56.0)
            if clampedMaxX >= rightStart {
                spans.append(rightStart...clampedMaxX)
            }
            if spans.isEmpty {
                let fallbackLeftLimit = min(outerMaxX, notch.minX - 56.0)
                if fallbackLeftLimit >= outerMinX {
                    spans.append(outerMinX...fallbackLeftLimit)
                }
            }
        } else if clampedMaxX >= outerMinX {
            spans.append(outerMinX...clampedMaxX)
        }

        guard !spans.isEmpty else { return nil }
        let chosenSpan: ClosedRange<CGFloat>
        let samplingRange: ClosedRange<CGFloat>
        switch preferredSide {
        case .left:
            chosenSpan = spans[0]
            let upper = min(chosenSpan.upperBound, chosenSpan.lowerBound + 160.0)
            samplingRange = chosenSpan.lowerBound...max(chosenSpan.lowerBound, upper)
        case .right:
            chosenSpan = spans[spans.count - 1]
            let lower = max(chosenSpan.lowerBound, chosenSpan.upperBound - 160.0)
            samplingRange = min(lower, chosenSpan.upperBound)...chosenSpan.upperBound
        case nil:
            if spans.count == 1 {
                chosenSpan = spans[0]
            } else {
                let idx = Int(rng.next() % UInt64(spans.count))
                chosenSpan = spans[idx]
            }
            samplingRange = chosenSpan
        }
        return CGFloat(randomDouble(in: Double(samplingRange.lowerBound)...Double(samplingRange.upperBound)))
    }

    private func pickTargetX(in world: WorldState) -> CGFloat {
        if world.allScreens.count > 1 {
            let usableScreens = world.allScreens.filter { $0.playableFrame.width >= 120.0 }
            let secondaryScreens = usableScreens.filter { $0.frame != world.screen.frame }
            if !secondaryScreens.isEmpty, randomDouble(in: 0.0...1.0) < 0.35 {
                let idx = Int(rng.next() % UInt64(secondaryScreens.count))
                return pickWalkTargetX(in: secondaryScreens[idx].playableFrame)
            }
        }
        return pickWalkTargetX(in: world.screen.playableFrame)
    }

    private func clampWalkX(_ x: CGFloat, in world: WorldState) -> CGFloat {
        let screens = world.allScreens.isEmpty ? [world.screen] : world.allScreens
        let targetScreen: ScreenGeometry
        if let containing = screens.first(where: { x >= $0.playableFrame.minX && x <= $0.playableFrame.maxX }) {
            targetScreen = containing
        } else {
            targetScreen = screens.min(by: { lhs, rhs in
                horizontalDistance(from: x, to: lhs.playableFrame)
                    < horizontalDistance(from: x, to: rhs.playableFrame)
            }) ?? world.screen
        }
        return clampWalkX(x, inside: targetScreen.playableFrame)
    }

    private func horizontalDistance(from x: CGFloat, to rect: CGRect) -> CGFloat {
        if x < rect.minX { return rect.minX - x }
        if x > rect.maxX { return x - rect.maxX }
        return 0.0
    }

    private func pickWalkTargetX(in playableFrame: CGRect) -> CGFloat {
        let padding = min(40.0, max(0.0, playableFrame.width * 0.1))
        let minX = playableFrame.minX + padding
        let maxX = playableFrame.maxX - padding
        guard maxX > minX else {
            return playableFrame.midX
        }

        var chosen = randomDouble(in: Double(minX)...Double(maxX))
        if let lastX = memory.lastWalkTargetX {
            var bestDistance = abs(CGFloat(chosen) - lastX)
            for _ in 0..<3 {
                let candidate = randomDouble(in: Double(minX)...Double(maxX))
                let dist = abs(CGFloat(candidate) - lastX)
                if dist > bestDistance {
                    chosen = candidate
                    bestDistance = dist
                }
            }
        }
        return clampWalkX(CGFloat(chosen), inside: playableFrame)
    }

    private func clampWalkX(_ x: CGFloat, inside playableFrame: CGRect) -> CGFloat {
        let padding = min(40.0, max(0.0, playableFrame.width * 0.1))
        let minX = playableFrame.minX + padding
        let maxX = playableFrame.maxX - padding
        guard maxX >= minX else {
            return min(max(playableFrame.midX, playableFrame.minX), playableFrame.maxX)
        }
        return min(max(x, minX), maxX)
    }

    private func nextDwellDuration(for intent: CompanionIntent) -> TimeInterval {
        let raw: Double
        switch intent {
        case .idleSit:
            let impulsiveness = min(max(sanitizedBias(characterWeights.impulsivenessBias), 0.75), 1.6)
            let scaled = randomDouble(in: 2.2...3.6) / impulsiveness
            return min(max(scaled, 1.6), 3.6)
        case .playfulEmote:
            raw = randomDouble(in: 2.5...4.5)
        case .playfulStretch:
            return randomDouble(in: 2.2...3.6)
        case .wallJumpBounce:
            return randomDouble(in: 2.6...3.8)
        case .wallClimb:
            raw = randomDouble(in: 3.2...5.6)
        case .wallCling:
            return randomDouble(in: 3.2...5.2)
        case .menuBarHangPlay:
            return randomDouble(in: 3.6...5.8)
        case .rubberBounceHop:
            return randomDouble(in: 2.6...4.0)
        case .strollTo:
            raw = randomDouble(in: 3.5...6.5)
        case .sprintTo:
            raw = randomDouble(in: 2.5...4.5)
        case .walkTo:
            raw = randomDouble(in: 3.5...6.5)
        case .perchOnWindow:
            raw = randomDouble(in: 5.0...9.5)
        case .peekFromWindowEdge:
            return randomDouble(in: 3.2...5.2)
        case .peekFromNotch:
            raw = randomDouble(in: 3.5...6.5)
        case .nap:
            raw = randomDouble(in: 6.5...11.0)
        default:
            raw = randomDouble(in: 3.5...7.5)
        }
        return min(max(raw, 1.6), 11.0)
    }

    private func randomDouble(in range: ClosedRange<Double>) -> Double {
        let unit = Double(rng.next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    private func sanitizedBias(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.0), 4.0)
    }

    // MARK: - Constants

    private enum Constants {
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
        static let wakeStartledDuration: TimeInterval = 1.8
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

        static let notchPeekCooldown: TimeInterval = 14.0
        static let peekFromWindowEdgeCooldown: TimeInterval = 14.0
        static let wallJumpBounceCooldown: TimeInterval = 6.0
        static let wallClimbCooldown: TimeInterval = 7.0
        static let wallClingCooldown: TimeInterval = 9.0
        static let menuBarHangPlayCooldown: TimeInterval = 10.0
        static let playfulStretchCooldown: TimeInterval = 8.0
        static let thrownSafetyTimeout: TimeInterval = 4.0
        static let softmaxTemperature: Double = 0.32
        static let moodCycleMin: TimeInterval = 30.0
        static let moodCycleMax: TimeInterval = 75.0
    }
}

/// Deterministic splitmix64 PRNG for reproducible jitter and autonomous variety.
private struct SeededPRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
