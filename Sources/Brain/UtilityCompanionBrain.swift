import Foundation
import CoreGraphics
import MacAndChibiCore

/// Character-agnostic autonomous brain combining a 6-tier priority interrupt stack,
/// motivational drives, cooldown/recency memory, and jittered utility scoring.
public final class UtilityCompanionBrain: CompanionBrain {
    public var characterWeights: PersonalityWeights
    public private(set) var drives: BrainDrives
    public private(set) var memory: CooldownMemory
    public private(set) var isDragging: Bool = false

    private var previousWorld: WorldState?
    private var lastTickTime: Date?
    private var activeAutonomousDwell: AutonomousDwell?
    private var rng: SeededPRNG

    public init(
        characterWeights: PersonalityWeights = PersonalityWeights(),
        initialDrives: BrainDrives = BrainDrives(),
        seed: UInt64? = nil
    ) {
        self.characterWeights = characterWeights
        self.drives = initialDrives
        self.memory = CooldownMemory()
        self.rng = SeededPRNG(seed: seed ?? UInt64.random(in: 1...UInt64.max))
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

        // Tier 0 privacy & immersion blocks interactive overrides cleanly.
        if world.isScreenSharingActive || world.isFullScreenActive {
            if case .userDragEnded = event {
                isDragging = false
            }
            return nil
        }

        switch event {
        case .userDragStarted:
            isDragging = true
            activeAutonomousDwell = nil
            drives.applyEvents([event], weights: characterWeights)
            memory.recordFired(.dangling, at: now)
            return .dangling

        case .userDragEnded:
            isDragging = false
            drives.applyEvents([event], weights: characterWeights)
            return nil

        case .contentDroppedToClipboard:
            drives.applyEvents([event], weights: characterWeights)
            activeAutonomousDwell = nil
            memory.tier1Override = TimedIntentOverride(
                intent: .clipboardCaught,
                startedAt: now,
                duration: Constants.clipboardCaughtDuration
            )
            memory.recordFired(.clipboardCaught, at: now)
            return isDragging ? .dangling : .clipboardCaught

        case .userDoubleClicked:
            drives.applyEvents([event], weights: characterWeights)
            if isDragging { return nil }
            activeAutonomousDwell = nil
            memory.tier1Override = TimedIntentOverride(
                intent: .doubleClickReact,
                startedAt: now,
                duration: Constants.doubleClickDuration
            )
            memory.recordFired(.doubleClickReact, at: now)
            return .doubleClickReact

        case .userHoverLingered:
            if isDragging { return nil }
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

        default:
            drives.applyEvents([event], weights: characterWeights)
            processEvents([event], world: world, now: now)
            if isDragging { return .dangling }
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
        }
        if current.isFullScreenActive || current.isScreenSharingActive {
            memory.peekBackInOverride = nil
            isDragging = false
            activeAutonomousDwell = nil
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
    }

    private func processEvents(_ events: [MacEvent], world: WorldState, now: Date) {
        for event in events {
            switch event {
            // Tier 1 User Interactions
            case .userDragStarted:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else { continue }
                isDragging = true
                activeAutonomousDwell = nil
                memory.recordFired(.dangling, at: now)

            case .userDragEnded:
                isDragging = false

            case .contentDroppedToClipboard:
                guard !world.isScreenSharingActive && !world.isFullScreenActive else { continue }
                activeAutonomousDwell = nil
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
                        let intent = CompanionIntent.teaseCursor(target: world.mouseLocation)
                        memory.tier1Override = TimedIntentOverride(
                            intent: intent,
                            startedAt: now,
                            duration: Constants.teaseCursorDuration
                        )
                        memory.recordFired(.teaseCursor, cooldown: Constants.teaseCursorCooldown, at: now)
                    }
                }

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

    private func triggerTier2Event(
        _ intent: CompanionIntent,
        duration: TimeInterval,
        cooldown: TimeInterval,
        at now: Date
    ) {
        let category = intent.behaviorCategory
        guard !memory.isOnCooldown(category, at: now) else { return }
        activeAutonomousDwell = nil
        memory.tier2EventOverride = TimedIntentOverride(
            intent: intent,
            startedAt: now,
            duration: duration
        )
        memory.recordFired(category, cooldown: cooldown, at: now)
    }

    // MARK: - Priority Interrupt Stack (Tiers 0 -> 5)

    private func resolveIntent(world: WorldState, now: Date) -> CompanionIntent {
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
        if let tier1 = memory.tier1Override, tier1.isActive(at: now) {
            return tier1.intent
        }

        // Tier 2: Discrete Mac Events & Timed Celebrations
        if let tier2 = memory.tier2EventOverride, tier2.isActive(at: now) {
            return tier2.intent
        }
        if let fullEnergy = memory.fullEnergyOverride, fullEnergy.isActive(at: now) {
            return fullEnergy.intent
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

        if let searchFrame = world.searchBarFrame {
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

        if let caps = memory.capsLockOverride, caps.isActive(at: now) {
            return caps.intent
        }
        if world.isCapsLockOn && world.capsLockTypingSeconds >= 3.0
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

        // Tier 5: Organic Autonomous Life (Utility Scoring + Dwell Timers)
        return resolveAutonomousIntent(world: world, now: now)
    }

    // MARK: - Tier 5 Utility Scorer

    private struct AutonomousDwell {
        var intent: CompanionIntent
        let expiresAt: Date
    }

    private func resolveAutonomousIntent(world: WorldState, now: Date) -> CompanionIntent {
        if let current = activeAutonomousDwell, now < current.expiresAt {
            if let validated = validateActiveDwell(current.intent, world: world) {
                activeAutonomousDwell = AutonomousDwell(intent: validated, expiresAt: current.expiresAt)
                return validated
            }
        }

        let chosen = selectNextAutonomousIntent(world: world, now: now)
        let dwellSeconds = nextDwellDuration(for: chosen)
        activeAutonomousDwell = AutonomousDwell(
            intent: chosen,
            expiresAt: now.addingTimeInterval(dwellSeconds)
        )

        switch chosen {
        case .perchOnWindow(let window):
            memory.recordWindowPerch(windowID: window.windowID, at: now)
            memory.recordAutonomousChoice(.perchOnWindow)
        case .walkTo(let targetX):
            memory.recordAutonomousChoice(.walkTo, walkX: targetX)
        case .peekFromNotch:
            memory.recordFired(.peekFromNotch, cooldown: Constants.notchPeekCooldown, at: now)
            memory.recordAutonomousChoice(.peekFromNotch)
        default:
            memory.recordAutonomousChoice(chosen.behaviorCategory)
        }

        return chosen
    }

    private func validateActiveDwell(_ intent: CompanionIntent, world: WorldState) -> CompanionIntent? {
        switch intent {
        case .perchOnWindow(let trackedWindow):
            let eligible = suitablePerchWindows(in: world)
            return eligible.first { $0.windowID == trackedWindow.windowID }.map { .perchOnWindow($0) }

        case .peekFromNotch:
            return world.screen.notchRect != nil ? .peekFromNotch : nil

        case .walkTo(let x):
            let clampedX = clampWalkX(x, inside: world.screen.visibleFrame)
            return .walkTo(x: clampedX)

        case .nap:
            let threshold = (world.currentHour >= 1 && world.currentHour < 5) ? 0.50 : 0.60
            return drives.sleepiness >= threshold ? .nap : nil

        default:
            return intent
        }
    }

    private func selectNextAutonomousIntent(world: WorldState, now: Date) -> CompanionIntent {
        let curiosityBias = sanitizedBias(characterWeights.curiosityBias)
        let playfulnessBias = sanitizedBias(characterWeights.playfulnessBias)
        let napBias = sanitizedBias(characterWeights.napBias)

        var candidates: [(intent: CompanionIntent, score: Double)] = []

        // 1. Idle sit
        let idleScore = 0.32
            + (1.0 - drives.energy) * 0.28
            + drives.focusRespect * 0.25
            + drives.sleepiness * 0.22
            - drives.playfulness * 0.12
            - memory.repetitionPenalty(for: .idleSit)
        candidates.append((.idleSit, idleScore + randomJitter()))

        // 2. Walk across visibleFrame
        if world.screen.visibleFrame.width >= 80.0 {
            let walkX = pickWalkTargetX(in: world.screen.visibleFrame)
            let walkScore = 0.24
                + drives.energy * 0.30
                + drives.playfulness * 0.32 * playfulnessBias
                + drives.curiosity * 0.15
                - drives.sleepiness * 0.30
                - drives.focusRespect * 0.25
                - memory.repetitionPenalty(for: .walkTo)
            candidates.append((.walkTo(x: walkX), walkScore + randomJitter()))
        }

        // 3. Perch on a suitable window rooftop
        let windows = suitablePerchWindows(in: world)
        if let bestWindow = selectBestWindow(from: windows, now: now) {
            let recencyPenalty = memory.windowRecencyPenalty(for: bestWindow.windowID, at: now)
            let frontmostBonus = bestWindow.isFrontmost ? 0.08 : 0.0
            let perchScore = 0.22
                + frontmostBonus
                + drives.curiosity * 0.45 * curiosityBias
                + drives.playfulness * 0.18 * playfulnessBias
                + drives.energy * 0.12
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.20
                - recencyPenalty
                - memory.repetitionPenalty(for: .perchOnWindow)
            candidates.append((.perchOnWindow(bestWindow), perchScore + randomJitter()))
        }

        // 4. Peek from MacBook notch if present & off cooldown
        if world.screen.notchRect != nil && !memory.isOnCooldown(.peekFromNotch, at: now) {
            let notchScore = 0.20
                + drives.curiosity * 0.40 * curiosityBias
                + drives.playfulness * 0.30 * playfulnessBias
                - drives.sleepiness * 0.30
                - memory.repetitionPenalty(for: .peekFromNotch)
            candidates.append((.peekFromNotch, notchScore + randomJitter()))
        }

        // 5. Autonomous nap (late night or accumulated sleepiness / high napBias)
        let isLateNight = world.currentHour >= 1 && world.currentHour < 5
        let sleepThreshold = isLateNight ? 0.55 : 0.70
        if drives.sleepiness >= sleepThreshold {
            let nightBonus = isLateNight ? 0.16 : 0.0
            let napScore = 0.35
                + nightBonus
                + max(0.0, drives.sleepiness - 0.50) * 0.90 * napBias
                + (1.0 - drives.energy) * 0.25
                - memory.repetitionPenalty(for: .nap) * 0.5
            candidates.append((.nap, napScore + randomJitter()))
        }

        let best = candidates.max { $0.score < $1.score }
        return best?.intent ?? .idleSit
    }

    private func suitablePerchWindows(in world: WorldState) -> [WindowInfo] {
        let vf = world.screen.visibleFrame
        let minTopY = vf.minY + 40.0
        let maxTopY = vf.maxY - 20.0

        return world.windows.filter { window in
            let frame = window.appKitFrame
            guard frame.width >= 140.0, frame.height >= 100.0 else { return false }
            guard frame.maxY >= minTopY, frame.maxY <= maxTopY else { return false }
            let overlapWidth = min(frame.maxX, vf.maxX) - max(frame.minX, vf.minX)
            return overlapWidth >= 100.0
        }
    }

    private func selectBestWindow(from windows: [WindowInfo], now: Date) -> WindowInfo? {
        windows.max { lhs, rhs in
            let lhsScore = (lhs.isFrontmost ? 0.25 : 0.0)
                - memory.windowRecencyPenalty(for: lhs.windowID, at: now)
            let rhsScore = (rhs.isFrontmost ? 0.25 : 0.0)
                - memory.windowRecencyPenalty(for: rhs.windowID, at: now)
            if lhsScore == rhsScore {
                return lhs.windowID > rhs.windowID
            }
            return lhsScore < rhsScore
        }
    }

    private func pickWalkTargetX(in visibleFrame: CGRect) -> CGFloat {
        let padding = min(40.0, max(0.0, visibleFrame.width * 0.1))
        let minX = visibleFrame.minX + padding
        let maxX = visibleFrame.maxX - padding
        guard maxX > minX else {
            return visibleFrame.midX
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
        return clampWalkX(CGFloat(chosen), inside: visibleFrame)
    }

    private func clampWalkX(_ x: CGFloat, inside visibleFrame: CGRect) -> CGFloat {
        let padding = min(40.0, max(0.0, visibleFrame.width * 0.1))
        let minX = visibleFrame.minX + padding
        let maxX = visibleFrame.maxX - padding
        guard maxX >= minX else {
            return min(max(visibleFrame.midX, visibleFrame.minX), visibleFrame.maxX)
        }
        return min(max(x, minX), maxX)
    }

    private func nextDwellDuration(for intent: CompanionIntent) -> TimeInterval {
        let raw: Double
        switch intent {
        case .idleSit:
            let calmStretch = (1.0 - drives.playfulness) * 2.5
            raw = randomDouble(in: 4.5...8.5) + calmStretch
        case .walkTo:
            raw = randomDouble(in: 4.0...7.5)
        case .perchOnWindow:
            raw = randomDouble(in: 5.5...11.0)
        case .peekFromNotch:
            raw = randomDouble(in: 4.0...7.5)
        case .nap:
            raw = randomDouble(in: 6.5...11.0)
        default:
            raw = randomDouble(in: 4.0...9.0)
        }
        return min(max(raw, 4.0), 11.0)
    }

    private func randomJitter() -> Double {
        randomDouble(in: -0.03...0.03)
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
        static let teaseCursorCooldown: TimeInterval = 10.0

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
        static let capsLockDuration: TimeInterval = 3.0
        static let capsLockCooldown: TimeInterval = 60.0
        static let networkLostDuration: TimeInterval = 6.0
        static let networkLostCooldown: TimeInterval = 60.0

        static let suggestBreakDuration: TimeInterval = 4.0
        static let suggestBreakCooldown: TimeInterval = 2700.0
        static let sleepyNightDuration: TimeInterval = 3.5
        static let sleepyNightCooldown: TimeInterval = 900.0

        static let notchPeekCooldown: TimeInterval = 25.0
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
