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
/// motivational drives, hidden vitality metabolism, cooldown/recency memory,
/// local state persistence, shifting mood, and softmax utility sampling.
public final class UtilityCompanionBrain: CompanionBrain {
    public var characterWeights: PersonalityWeights
    public var preferences: CompanionPreferences
    public private(set) var drives: BrainDrives
    public private(set) var memory: CooldownMemory
    public private(set) var vitality: VitalitySystem
    public private(set) var persistedState: PersistedBrainState
    public private(set) var isDragging: Bool = false
    public private(set) var isThrown: Bool = false
    public private(set) var currentMood: CompanionMood = .playful
    public private(set) var latestCustomBubbleText: String?
    public var isUserHoveringNearby: Bool = false

    public var vitalitySnapshot: VitalitySnapshot {
        vitality.snapshot
    }

    private let memoryStore: BrainMemoryStore
    private var previousWorld: WorldState?
    private var lastTickTime: Date?
    private var lastHourlyBucketRecordedAt: Date?
    private var thrownStartedAt: Date?
    private var moodExpiresAt: Date?
    private var activeAutonomousDwell: AutonomousDwell?
    private var pendingChain: [CompanionIntent] = []
    private var consecutiveFloorActions: Int = 0
    private var lastWallSide: ScreenSide?
    private var lastPeekSide: ScreenSide?
    private var lastWalkDirection: CGFloat?
    private var hasCelebratedMarathonForSession: Bool = false
    private var lastResolvedIntent: CompanionIntent = .idleSit
    private var rng: SeededPRNG

    private static let verticalCategories: Set<BehaviorCategory> = [
        .wallClimb, .wallJumpBounce, .wallCling, .wallSlideDown,
        .climbWindowToRooftop, .menuBarHangPlay, .perchOnWindow,
        .peekFromNotch, .peekFromWindowEdge
    ]

    private static let floorCategories: Set<BehaviorCategory> = [
        .idleSit, .strollTo, .sprintTo, .walkTo,
        .playfulEmote, .signatureFlourish, .acrobaticHop, .selfRecharge
    ]

    private static let hoverSafeGroundedCategories: Set<BehaviorCategory> = [
        .idleSit, .strollTo, .sprintTo, .acrobaticHop,
        .playfulEmote, .signatureFlourish, .selfRecharge
    ]

    private static let athleticCategories: Set<BehaviorCategory> = [
        .sprintTo, .acrobaticHop, .wallJumpBounce, .wallClimb,
        .wallCling, .climbWindowToRooftop, .menuBarHangPlay
    ]

    public init(
        characterWeights: PersonalityWeights = PersonalityWeights(),
        initialDrives: BrainDrives = BrainDrives(),
        preferences: CompanionPreferences = CompanionPreferences(),
        memoryStore: BrainMemoryStore? = nil,
        seed: UInt64? = nil
    ) {
        self.characterWeights = characterWeights
        self.drives = initialDrives
        self.preferences = preferences
        self.memory = CooldownMemory()

        if let memoryStore {
            self.memoryStore = memoryStore
        } else {
            let isTestEnvironment = seed != nil
                || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            self.memoryStore = BrainMemoryStore(fileURL: nil, isEnabled: !isTestEnvironment)
        }

        if let loaded = self.memoryStore.load(now: Date()) {
            self.persistedState = loaded
            self.vitality = VitalitySystem(
                stamina: loaded.stamina,
                vitality: loaded.vitality,
                isAutoRecharging: loaded.stamina < 0.28
            )
        } else {
            self.persistedState = PersistedBrainState()
            self.vitality = VitalitySystem()
        }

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
        if memory.tier2EventOverride == nil {
            latestCustomBubbleText = nil
        }
        refreshMoodIfNeeded(at: now)
        refreshThrownTimeout(at: now)
        reconcileStateTransitions(from: previousWorld, to: world, now: now)

        let clampedDT = min(max(dt, 0.0), 60.0)
        let isDeepFocus = world.isDeepWorkTyping || (preferences.enableFocusQuiet && world.isFocusModeActive)
        let isActive = world.idleSeconds < 120.0
        persistedState.recordRhythmSample(
            hour: world.currentHour,
            dateKey: Self.localDateKey(for: now),
            dt: clampedDT,
            isDeepFocus: isDeepFocus,
            isActive: isActive,
            continuousActiveSeconds: world.continuousActiveSeconds
        )
        if world.continuousActiveSeconds < 300.0 {
            hasCelebratedMarathonForSession = false
        }
        let isLearnedFocus = persistedState.isLearnedDeepFocusHour(world.currentHour)

        drives.update(
            from: world,
            deltaTime: dt,
            weights: characterWeights,
            isLearnedDeepFocusHour: isLearnedFocus
        )
        vitality.update(
            activeIntent: lastResolvedIntent,
            world: world,
            dt: clampedDT,
            weights: characterWeights
        )

        if !world.recentEvents.isEmpty {
            processEvents(world.recentEvents, world: world, now: now)
        }

        let intent = resolveIntent(world: world, now: now, isLearnedDeepFocusHour: isLearnedFocus)
        lastResolvedIntent = intent

        recordHourlyActivityIfNeeded(world: world, now: now)
        syncPersistedState(now: now)
        _ = memoryStore.saveIfNeeded(persistedState, now: now)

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
        let isLearnedFocus = persistedState.isLearnedDeepFocusHour(world.currentHour)
        if let lastTickTime, now > lastTickTime {
            let dt = now.timeIntervalSince(lastTickTime)
            drives.update(
                from: world,
                deltaTime: dt,
                weights: characterWeights,
                isLearnedDeepFocusHour: isLearnedFocus
            )
            vitality.update(
                activeIntent: lastResolvedIntent,
                world: world,
                dt: dt,
                weights: characterWeights
            )
            self.lastTickTime = now
        } else if lastTickTime == nil {
            vitality.update(
                activeIntent: lastResolvedIntent,
                world: world,
                dt: 0.0,
                weights: characterWeights
            )
            self.lastTickTime = now
        }

        memory.pruneExpired(at: now)
        if memory.tier2EventOverride == nil {
            latestCustomBubbleText = nil
        }
        refreshMoodIfNeeded(at: now)
        refreshThrownTimeout(at: now)

        // Tier 0 privacy & immersion blocks interactive overrides cleanly.
        if PriorityInterruptStack.isTier0Blocked(world: world, preferences: preferences) {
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
            lastResolvedIntent = .dangling
            return .dangling

        case .userDragEnded:
            isDragging = false
            isThrown = true
            thrownStartedAt = now
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            drives.applyEvents([event], weights: characterWeights)
            vitality.recordExertionImpulse(amount: 0.06, isThrow: true)
            persistedState.recordThrow()
            memory.recordFired(.thrown, at: now)
            lastResolvedIntent = .thrown
            return .thrown

        case .throwSettled:
            isThrown = false
            thrownStartedAt = nil
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            drives.applyEvents([event], weights: characterWeights)
            let continuation = resolveIntent(world: world, now: now, isLearnedDeepFocusHour: isLearnedFocus)
            lastResolvedIntent = continuation
            return continuation

        case .dropProcessingStarted(let kind):
            drives.applyEvents([event], weights: characterWeights)
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            let intent = CompanionIntent.processingDrop(kind: kind)
            memory.tier1Override = TimedIntentOverride(
                intent: intent,
                startedAt: now,
                duration: 30.0
            )
            memory.recordFired(.processingDrop, at: now)
            if isDragging {
                lastResolvedIntent = .dangling
                return .dangling
            }
            if isThrown {
                lastResolvedIntent = .thrown
                return .thrown
            }
            lastResolvedIntent = intent
            return intent

        case .contentDroppedToClipboard(let kind):
            drives.applyEvents([event], weights: characterWeights)
            activeAutonomousDwell = nil
            pendingChain.removeAll()
            let intent = CompanionIntent.clipboardCaught(kind: kind)
            memory.tier1Override = TimedIntentOverride(
                intent: intent,
                startedAt: now,
                duration: BrainTimingConstants.clipboardCaughtDuration
            )
            memory.recordFired(.clipboardCaught, at: now)
            if isDragging {
                lastResolvedIntent = .dangling
                return .dangling
            }
            if isThrown {
                lastResolvedIntent = .thrown
                return .thrown
            }
            lastResolvedIntent = intent
            return intent

        case .userDoubleClicked:
            drives.applyEvents([event], weights: characterWeights)
            pendingChain.removeAll()
            if isDragging || isThrown { return nil }
            activeAutonomousDwell = nil
            persistedState.recordPet()
            memory.tier1Override = TimedIntentOverride(
                intent: .doubleClickReact,
                startedAt: now,
                duration: BrainTimingConstants.doubleClickDuration
            )
            memory.recordFired(.doubleClickReact, at: now)
            lastResolvedIntent = .doubleClickReact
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
                duration: BrainTimingConstants.teaseCursorDuration
            )
            memory.recordFired(.teaseCursor, cooldown: BrainTimingConstants.teaseCursorCooldown, at: now)
            lastResolvedIntent = intent
            return intent

        case .userCursorApproachedFast:
            guard let intent = tryTriggerDodgeCursor(world: world, now: now) else {
                return nil
            }
            drives.applyEvents([event], weights: characterWeights)
            lastResolvedIntent = intent
            return intent

        default:
            drives.applyEvents([event], weights: characterWeights)
            processEvents([event], world: world, now: now)
            if isDragging {
                lastResolvedIntent = .dangling
                return .dangling
            }
            if isThrown {
                lastResolvedIntent = .thrown
                return .thrown
            }
            if let activeTier1 = memory.tier1Override, activeTier1.isActive(at: now) {
                return nil
            }
            if let tier2 = memory.tier2EventOverride, tier2.isActive(at: now) {
                lastResolvedIntent = tier2.intent
                return tier2.intent
            }
            if let full = memory.fullEnergyOverride, full.isActive(at: now) {
                lastResolvedIntent = full.intent
                return full.intent
            }
            return nil
        }
    }

    /// Immediately flushes hidden vitality and interaction memory to atomic local storage (quit/sleep).
    public func saveState() {
        let timestamp = lastTickTime ?? Date()
        syncPersistedState(now: timestamp)
        _ = memoryStore.save(persistedState, now: timestamp)
    }

    // MARK: - Transition & Event Processing

    private func reconcileStateTransitions(
        from previous: WorldState?,
        to current: WorldState,
        now: Date
    ) {
        // Full-screen exit transition triggers brief peekBackIn (~1.5s)
        if previous?.isFullScreenActive == true && !current.isFullScreenActive {
            memory.peekBackInOverride = TimedIntentOverride(
                intent: .peekBackIn,
                startedAt: now,
                duration: BrainTimingConstants.peekBackInDuration
            )
            memory.recordFired(.peekBackIn, at: now)
            activeAutonomousDwell = nil
            pendingChain.removeAll()
        }
        if PriorityInterruptStack.isTier0Blocked(world: current, preferences: preferences) {
            memory.peekBackInOverride = nil
            isDragging = false
            isThrown = false
            thrownStartedAt = nil
            activeAutonomousDwell = nil
            pendingChain.removeAll()
        }

        // Mute transition false -> true
        if previous?.isMuted == false && current.isMuted {
            memory.volumeMutedOverride = TimedIntentOverride(
                intent: .reactVolumeMuted,
                startedAt: now,
                duration: BrainTimingConstants.volumeMutedDuration
            )
            memory.recordFired(.reactVolumeMuted, at: now)
            memory.volumeLoudOverride = nil
            activeAutonomousDwell = nil
        }
        if !current.isMuted {
            memory.volumeMutedOverride = nil
        }

        // Cancel loud-volume hold if volume dropped or muted
        if current.outputVolume < 0.85 || current.isMuted {
            memory.volumeLoudOverride = nil
        }

        // Full-charge cycle reset when battery meaningfully discharges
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

        // Reconnecting Wi-Fi clears offline state & allows fresh detection next disconnect
        if current.isWiFiConnected {
            if previous?.isWiFiConnected == false {
                memory.clearCooldown(for: .networkLost)
            }
            memory.networkLostOverride = nil
        }

        // Leaving search bar cleanly resets autonomous dwell for immediate transition
        if previous?.searchBarFrame != nil && current.searchBarFrame == nil {
            activeAutonomousDwell = nil
            pendingChain.removeAll()
        }

        // Toggling Caps Lock off clears override and cooldown immediately so re-enabling reacts at once
        if !current.isCapsLockOn {
            if previous?.isCapsLockOn == true {
                memory.clearCooldown(for: .reactCapsLockYelling)
            }
            memory.capsLockOverride = nil
        }
    }

    private func processEvents(_ events: [MacEvent], world: WorldState, now: Date) {
        let tier0Blocked = PriorityInterruptStack.isTier0Blocked(world: world, preferences: preferences)

        for event in events {
            switch event {
            // Tier 1 User Interactions
            case .userDragStarted:
                guard !tier0Blocked else { continue }
                isDragging = true
                isThrown = false
                thrownStartedAt = nil
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                memory.recordFired(.dangling, at: now)

            case .userDragEnded:
                guard !tier0Blocked else {
                    isDragging = false
                    continue
                }
                isDragging = false
                isThrown = true
                thrownStartedAt = now
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                vitality.recordExertionImpulse(amount: 0.06, isThrow: true)
                persistedState.recordThrow()
                memory.recordFired(.thrown, at: now)

            case .throwSettled:
                isThrown = false
                thrownStartedAt = nil
                activeAutonomousDwell = nil
                pendingChain.removeAll()

            case .dropProcessingStarted(let kind):
                guard !tier0Blocked else { continue }
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                memory.tier1Override = TimedIntentOverride(
                    intent: .processingDrop(kind: kind),
                    startedAt: now,
                    duration: 30.0
                )
                memory.recordFired(.processingDrop, at: now)

            case .contentDroppedToClipboard(let kind):
                guard !tier0Blocked else { continue }
                activeAutonomousDwell = nil
                pendingChain.removeAll()
                memory.tier1Override = TimedIntentOverride(
                    intent: .clipboardCaught(kind: kind),
                    startedAt: now,
                    duration: BrainTimingConstants.clipboardCaughtDuration
                )
                memory.recordFired(.clipboardCaught, at: now)

            case .userDoubleClicked:
                guard !tier0Blocked else { continue }
                if !isDragging {
                    activeAutonomousDwell = nil
                    pendingChain.removeAll()
                    persistedState.recordPet()
                    memory.tier1Override = TimedIntentOverride(
                        intent: .doubleClickReact,
                        startedAt: now,
                        duration: BrainTimingConstants.doubleClickDuration
                    )
                    memory.recordFired(.doubleClickReact, at: now)
                }

            case .userHoverLingered:
                guard !tier0Blocked else { continue }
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
                            duration: BrainTimingConstants.teaseCursorDuration
                        )
                        memory.recordFired(.teaseCursor, cooldown: BrainTimingConstants.teaseCursorCooldown, at: now)
                    }
                }

            case .userCursorApproachedFast:
                _ = tryTriggerDodgeCursor(world: world, now: now)

            // Tier 2 Discrete Mac Events & Celebrations
            case .remoteClipboardSynced:
                triggerTier2Event(
                    .remoteClipboardCaught,
                    duration: BrainTimingConstants.remoteClipboardDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .screenshotTaken:
                triggerTier2Event(
                    .photobombPose,
                    duration: BrainTimingConstants.photobombDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .appCrashed:
                triggerTier2Event(
                    .reactAppCrashed,
                    duration: BrainTimingConstants.appCrashedDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .systemWokeUp(let hour):
                triggerTier2Event(
                    .greetWakeUp(isEarlyMorning: hour < 7),
                    duration: BrainTimingConstants.wakeGreetingDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .themeChanged(let isLight):
                triggerTier2Event(
                    .reactThemeFlash(isLight: isLight),
                    duration: BrainTimingConstants.themeFlashDuration,
                    cooldown: 0.5,
                    at: now
                )

            case .trashEmptied:
                triggerTier2Event(
                    .celebrateCleanup,
                    duration: BrainTimingConstants.cleanupDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .newDownloadArrived:
                triggerTier2Event(
                    .newDownloadArrived,
                    duration: BrainTimingConstants.downloadDuration,
                    cooldown: BrainTimingConstants.downloadCooldown,
                    at: now
                )

            case .bluetoothAudioConnected:
                triggerTier2Event(
                    .audioDeviceConnected,
                    duration: BrainTimingConstants.audioDeviceDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .externalVolumeMounted:
                triggerTier2Event(
                    .externalDeviceMounted,
                    duration: BrainTimingConstants.externalDeviceDuration,
                    cooldown: BrainTimingConstants.shortEventDebounce,
                    at: now
                )

            case .chargerConnected:
                triggerTier2Event(
                    .relievedPowerConnected,
                    duration: BrainTimingConstants.chargerConnectedDuration,
                    cooldown: 3.0,
                    at: now
                )

            case .batteryReachedFull:
                if !memory.hasCelebratedFullChargeCycle {
                    activeAutonomousDwell = nil
                    pendingChain.removeAll()
                    memory.tier2EventOverride = nil
                    latestCustomBubbleText = nil
                    memory.fullEnergyOverride = TimedIntentOverride(
                        intent: .celebrateFullEnergy,
                        startedAt: now,
                        duration: BrainTimingConstants.fullEnergyDuration
                    )
                    memory.markFullChargeCelebrated()
                    memory.recordFired(.celebrateFullEnergy, at: now)
                }

            case .heavyTaskFinished(let duration):
                triggerTier2Event(
                    .celebrateMilestone(rareHype: duration >= 25.0),
                    duration: BrainTimingConstants.milestoneDuration,
                    cooldown: BrainTimingConstants.milestoneCooldown,
                    at: now
                )
                maybeRecordMarathonSurvivor(world: world, now: now)

            case .devBuildFinished(_, let duration):
                triggerTier2Event(
                    .celebrateMilestone(rareHype: duration >= 25.0),
                    duration: BrainTimingConstants.milestoneDuration,
                    cooldown: BrainTimingConstants.milestoneCooldown,
                    at: now
                )
                maybeRecordMarathonSurvivor(world: world, now: now)

            case .webhookEvent(let kind, let title, let message):
                let bubbleText = Self.sanitizeCustomBubbleText(title: title, message: message)
                switch kind {
                case .buildSuccess:
                    triggerTier2Event(
                        .celebrateMilestone(rareHype: true),
                        duration: BrainTimingConstants.webhookBuildSuccessDuration,
                        cooldown: BrainTimingConstants.milestoneCooldown,
                        customBubbleText: bubbleText,
                        at: now
                    )
                    maybeRecordMarathonSurvivor(world: world, now: now)
                case .buildFailed:
                    triggerTier2Event(
                        .reactAppCrashed,
                        duration: BrainTimingConstants.webhookBuildFailedDuration,
                        cooldown: BrainTimingConstants.shortEventDebounce,
                        customBubbleText: bubbleText,
                        at: now
                    )
                case .agentDone:
                    triggerTier2Event(
                        .agentNotification(needsInput: false),
                        duration: BrainTimingConstants.webhookAgentDoneDuration,
                        cooldown: BrainTimingConstants.shortEventDebounce,
                        customBubbleText: bubbleText,
                        at: now
                    )
                case .agentWaiting:
                    let alreadyWaiting = memory.tier2EventOverride?.isActive(at: now) == true
                        && memory.tier2EventOverride?.intent == .agentNotification(needsInput: true)
                    triggerTier2Event(
                        .agentNotification(needsInput: true),
                        duration: BrainTimingConstants.webhookAgentWaitingDuration,
                        cooldown: BrainTimingConstants.shortEventDebounce,
                        customBubbleText: bubbleText,
                        bypassCooldown: !alreadyWaiting,
                        at: now
                    )
                }

            case .remoteServerGamingModeChanged(let isGaming):
                if isGaming {
                    triggerTier2Event(
                        .remoteServerPaused,
                        duration: BrainTimingConstants.remoteServerPausedDuration,
                        cooldown: BrainTimingConstants.shortEventDebounce,
                        customBubbleText: nil,
                        at: now
                    )
                }

            case .remoteServerJobFinished(_, let duration):
                triggerTier2Event(
                    .celebrateMilestone(rareHype: duration >= 25.0),
                    duration: BrainTimingConstants.remoteServerJobDuration,
                    cooldown: BrainTimingConstants.milestoneCooldown,
                    customBubbleText: nil,
                    at: now
                )
                maybeRecordMarathonSurvivor(world: world, now: now)

            case .userReturnedFromAFK:
                triggerTier2Event(
                    .wakeStartled,
                    duration: BrainTimingConstants.wakeStartledDuration,
                    cooldown: 4.0,
                    at: now
                )

            case .spaceChanged:
                guard !tier0Blocked else { continue }
                triggerTier2Event(
                    .braceWind,
                    duration: BrainTimingConstants.braceWindDuration,
                    cooldown: BrainTimingConstants.braceWindCooldown,
                    at: now
                )
            }
        }
    }

    private func tryTriggerDodgeCursor(world: WorldState, now: Date) -> CompanionIntent? {
        guard !PriorityInterruptStack.isTier0Blocked(world: world, preferences: preferences),
              !world.isDeepWorkTyping,
              !(preferences.enableFocusQuiet && world.isFocusModeActive),
              !(preferences.enableCallQuiet && world.isCameraOrMicActive) else {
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
            duration: BrainTimingConstants.dodgeCursorDuration
        )
        memory.recordFired(.dodgeCursor, cooldown: BrainTimingConstants.dodgeCursorCooldown, at: now)
        return intent
    }

    private func triggerTier2Event(
        _ intent: CompanionIntent,
        duration: TimeInterval,
        cooldown: TimeInterval,
        customBubbleText: String? = nil,
        bypassCooldown: Bool = false,
        at now: Date
    ) {
        let category = intent.behaviorCategory
        guard bypassCooldown || !memory.isOnCooldown(category, at: now) else { return }
        activeAutonomousDwell = nil
        pendingChain.removeAll()
        memory.tier2EventOverride = TimedIntentOverride(
            intent: intent,
            startedAt: now,
            duration: duration
        )
        latestCustomBubbleText = customBubbleText
        memory.recordFired(category, cooldown: cooldown, at: now)
    }

    private func maybeRecordMarathonSurvivor(world: WorldState, now: Date) {
        guard world.continuousActiveSeconds >= 10_800.0,
              !hasCelebratedMarathonForSession else {
            return
        }
        hasCelebratedMarathonForSession = true
        persistedState.marathonSessionsCompleted += 1
        let activeTier2Remaining = max(0.0, memory.tier2EventOverride?.expiresAt.timeIntervalSince(now) ?? 0.0)
        memory.celebrateMarathonOverride = TimedIntentOverride(
            intent: .celebrateMarathonSurvived,
            startedAt: now,
            duration: activeTier2Remaining + BrainTimingConstants.celebrateMarathonDuration
        )
        memory.recordFired(.celebrateMarathonSurvived, at: now)
    }

    // MARK: - Priority Stack Dispatch (Tiers 0 -> 5)

    private func resolveIntent(
        world: WorldState,
        now: Date,
        isLearnedDeepFocusHour: Bool
    ) -> CompanionIntent {
        if isThrown {
            refreshThrownTimeout(at: now)
        }
        var didTriggerMarathon = false
        if let resolution = PriorityInterruptStack.resolve(
            world: world,
            now: now,
            preferences: preferences,
            isDragging: isDragging,
            isThrown: isThrown,
            vitalitySnapshot: vitality.snapshot,
            isOnLateNightStreak: persistedState.isOnLateNightStreak,
            hasCelebratedMarathonForSession: &hasCelebratedMarathonForSession,
            didTriggerMarathonCelebration: &didTriggerMarathon,
            memory: &memory
        ) {
            if didTriggerMarathon {
                persistedState.marathonSessionsCompleted += 1
            }
            if resolution.clearsAutonomousDwell {
                activeAutonomousDwell = nil
            }
            pendingChain.removeAll()
            return resolution.intent
        }
        if didTriggerMarathon {
            persistedState.marathonSessionsCompleted += 1
        }
        // Tier 5: Organic Autonomous Life (Utility Scoring + Dwell Timers)
        return resolveAutonomousIntent(
            world: world,
            now: now,
            isLearnedDeepFocusHour: isLearnedDeepFocusHour
        )
    }

    // MARK: - Tier 5 Autonomous Dwell & Chains

    private struct AutonomousDwell {
        var intent: CompanionIntent
        let startedAt: Date
        let expiresAt: Date
    }

    private func resolveAutonomousIntent(
        world: WorldState,
        now: Date,
        isLearnedDeepFocusHour: Bool
    ) -> CompanionIntent {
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
        let isConfusedReverseStroll: Bool
        let cameFromChain: Bool
        if let queued = popNextValidChainIntent(world: world, now: now) {
            chosen = queued
            isConfusedReverseStroll = false
            cameFromChain = true
        } else {
            let context = UtilityScoringContext(
                world: world,
                now: now,
                drives: drives,
                weights: characterWeights,
                preferences: preferences,
                vitality: vitality,
                mood: currentMood,
                warmthBias: persistedState.warmthBias,
                consecutiveFloorActions: consecutiveFloorActions,
                lastWallSide: lastWallSide,
                lastPeekSide: lastPeekSide,
                lastWalkDirection: lastWalkDirection,
                isLearnedDeepFocusHour: isLearnedDeepFocusHour,
                memory: memory
            )
            let selection = UtilityScorer.selectNextIntent(context: context, rng: &rng)
            chosen = selection.intent
            isConfusedReverseStroll = selection.isConfusedReverseStroll
            cameFromChain = false
        }

        let dwellSeconds = UtilityScorer.nextDwellDuration(
            for: chosen,
            isConfusedReverseStroll: isConfusedReverseStroll,
            weights: characterWeights,
            rng: &rng
        )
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

        recordAutonomousSelection(chosen, world: world, now: now)

        if !cameFromChain {
            maybeEnqueueAdventureChain(
                after: chosen,
                wasConfusedStroll: isConfusedReverseStroll,
                world: world,
                now: now
            )
        }

        return chosen
    }

    private func recordAutonomousSelection(_ chosen: CompanionIntent, world: WorldState, now: Date) {
        switch chosen {
        case .perchOnWindow(let window):
            memory.recordWindowPerch(windowID: window.windowID, at: now)
            memory.recordAutonomousChoice(.perchOnWindow)

        case .climbWindowToRooftop(let window, let side):
            lastPeekSide = side
            memory.recordWindowPerch(windowID: window.windowID, at: now)
            memory.recordFired(.climbWindowToRooftop, cooldown: BrainTimingConstants.climbWindowToRooftopCooldown, at: now)
            memory.recordAutonomousChoice(.climbWindowToRooftop)

        case .walkTo(let targetX):
            updateWalkDirection(targetX: targetX, world: world)
            memory.recordAutonomousChoice(.walkTo, walkX: targetX)

        case .strollTo(let targetX):
            updateWalkDirection(targetX: targetX, world: world)
            memory.recordAutonomousChoice(.strollTo, walkX: targetX)

        case .sprintTo(let targetX):
            updateWalkDirection(targetX: targetX, world: world)
            memory.recordAutonomousChoice(.sprintTo, walkX: targetX)

        case .acrobaticHop(let targetX):
            updateWalkDirection(targetX: targetX, world: world)
            memory.recordAutonomousChoice(.acrobaticHop, walkX: targetX)

        case .wallJumpBounce(let side):
            lastWallSide = side
            memory.recordFired(.wallJumpBounce, cooldown: BrainTimingConstants.wallJumpBounceCooldown, at: now)
            memory.recordAutonomousChoice(.wallJumpBounce)

        case .wallClimb(let side):
            lastWallSide = side
            memory.recordFired(.wallClimb, cooldown: BrainTimingConstants.wallClimbCooldown, at: now)
            memory.recordAutonomousChoice(.wallClimb)

        case .wallCling(let side):
            lastWallSide = side
            memory.recordFired(.wallCling, cooldown: BrainTimingConstants.wallClingCooldown, at: now)
            memory.recordAutonomousChoice(.wallCling)

        case .menuBarHangPlay:
            memory.recordFired(.menuBarHangPlay, cooldown: BrainTimingConstants.menuBarHangPlayCooldown, at: now)
            memory.recordAutonomousChoice(.menuBarHangPlay)

        case .signatureFlourish:
            memory.recordFired(.signatureFlourish, cooldown: BrainTimingConstants.signatureFlourishCooldown, at: now)
            memory.recordAutonomousChoice(.signatureFlourish)

        case .peekFromNotch:
            memory.recordFired(.peekFromNotch, cooldown: BrainTimingConstants.notchPeekCooldown, at: now)
            memory.recordAutonomousChoice(.peekFromNotch)

        case .peekFromWindowEdge(let window, let side):
            lastPeekSide = side
            memory.recordWindowPerch(windowID: window.windowID, at: now)
            memory.recordFired(.peekFromWindowEdge, cooldown: BrainTimingConstants.peekFromWindowEdgeCooldown, at: now)
            memory.recordAutonomousChoice(.peekFromWindowEdge)

        default:
            memory.recordAutonomousChoice(chosen.behaviorCategory)
        }
    }

    private func updateWalkDirection(targetX: CGFloat, world: WorldState) {
        if let previousX = memory.lastWalkTargetX, targetX != previousX {
            lastWalkDirection = targetX > previousX ? 1.0 : -1.0
        } else {
            lastWalkDirection = targetX >= world.screen.playableFrame.midX ? 1.0 : -1.0
        }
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
        wasConfusedStroll: Bool,
        world: WorldState,
        now: Date
    ) {
        let isLowPowerChill = preferences.enableLowPowerChill && world.isLowPowerModeEnabled
        guard !vitality.isAutoRecharging,
              !isLowPowerChill,
              !isUserHoveringNearby,
              world.idleSeconds < 60.0 else {
            return
        }

        // Character-agnostic comical wrong-way reverse stroll chain
        let confusionBias = min(max(UtilityScorer.sanitizedBias(characterWeights.directionConfusionBias), 0.0), 1.0)
        if !wasConfusedStroll && confusionBias > 0.0 {
            switch chosen {
            case .strollTo(let targetX), .sprintTo(let targetX), .walkTo(let targetX):
                if UtilityScorer.randomDouble(in: 0.0...1.0, rng: &rng) < min(0.30, confusionBias * 0.25) {
                    let dir = lastWalkDirection ?? (targetX >= world.screen.playableFrame.midX ? 1.0 : -1.0)
                    let reverseX = UtilityScorer.pickConfusedReverseStrollX(
                        in: world,
                        lastWalkTargetX: targetX,
                        lastDirection: dir,
                        rng: &rng
                    )
                    pendingChain.append(.strollTo(x: reverseX))
                    return
                }
            default:
                break
            }
        }

        guard currentMood != .chill,
              currentMood != .curious,
              drives.focusRespect < 0.45 else {
            return
        }

        let impulsiveness = min(max(UtilityScorer.sanitizedBias(characterWeights.impulsivenessBias), 0.7), 1.6)
        let acrobatics = min(max(UtilityScorer.sanitizedBias(characterWeights.acrobaticsBias), 0.7), 1.6)
        let chainChance = min(max(0.10 * impulsiveness * acrobatics, 0.05), 0.20)
        guard UtilityScorer.randomDouble(in: 0.0...1.0, rng: &rng) <= chainChance else {
            return
        }

        let playable = world.screen.playableFrame
        switch chosen {
        case .wallClimb(let side):
            if !memory.isOnCooldown(.peekFromWindowEdge, at: now),
               let peekCandidate = UtilityScorer.pickPeekEdgeCandidate(
                   in: world,
                   memory: memory,
                   lastPeekSide: lastPeekSide,
                   at: now,
                   rng: &rng
               ),
               UtilityScorer.randomDouble(in: 0.0...1.0, rng: &rng) < 0.25 {
                pendingChain.append(.peekFromWindowEdge(peekCandidate.window, side: peekCandidate.side))
            } else if world.screen.isMenuBarVisible,
                      playable.width >= 260.0,
                      !memory.isOnCooldown(.menuBarHangPlay, at: now),
                      let sideHangX = UtilityScorer.pickClearMenuBarHangX(in: world.screen, near: side, rng: &rng) {
                pendingChain.append(.menuBarHangPlay(x: sideHangX))
            } else if world.screen.notchRect != nil, !memory.isOnCooldown(.peekFromNotch, at: now) {
                pendingChain.append(.peekFromNotch)
            } else if let win = UtilityScorer.suitablePerchWindows(in: world).first {
                pendingChain.append(.perchOnWindow(win))
            } else if !memory.isOnCooldown(.peekFromWindowEdge, at: now),
                      let peekCandidate = UtilityScorer.pickPeekEdgeCandidate(
                          in: world,
                          memory: memory,
                          lastPeekSide: lastPeekSide,
                          at: now,
                          rng: &rng
                      ) {
                pendingChain.append(.peekFromWindowEdge(peekCandidate.window, side: peekCandidate.side))
            }

        case .sprintTo(let x):
            guard playable.width >= 220.0 else { return }
            let side: ScreenSide = (x <= playable.midX) ? .left : .right
            if playable.height >= 240.0 && !memory.isOnCooldown(.wallClimb, at: now) {
                pendingChain.append(.wallClimb(side: side))
            }

        case .perchOnWindow(let winA), .climbWindowToRooftop(let winA, _):
            let others = UtilityScorer.suitablePerchWindows(in: world).filter { $0.windowID != winA.windowID }
            let peekCandidate = !memory.isOnCooldown(.peekFromWindowEdge, at: now)
                ? UtilityScorer.pickPeekEdgeCandidate(
                    in: world,
                    memory: memory,
                    lastPeekSide: lastPeekSide,
                    at: now,
                    rng: &rng
                )
                : nil
            if let winB = others.min(by: {
                memory.windowRecencyPenalty(for: $0.windowID, at: now)
                    < memory.windowRecencyPenalty(for: $1.windowID, at: now)
            }) {
                if let peek = peekCandidate, UtilityScorer.randomDouble(in: 0.0...1.0, rng: &rng) < 0.35 {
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
        let isLowPowerChill = preferences.enableLowPowerChill && world.isLowPowerModeEnabled
        if (isLowPowerChill || vitality.isAutoRecharging)
            && Self.athleticCategories.contains(intent.behaviorCategory) {
            return nil
        }

        switch intent {
        case .perchOnWindow(let trackedWindow):
            let eligible = UtilityScorer.suitablePerchWindows(in: world)
            return eligible.first { $0.windowID == trackedWindow.windowID }.map { .perchOnWindow($0) }

        case .climbWindowToRooftop(let trackedWindow, let side):
            guard let live = UtilityScorer.suitableClimbToRooftopWindows(in: world)
                .first(where: { $0.windowID == trackedWindow.windowID }) else {
                return nil
            }
            let edgeVisible = (side == .left) ? live.isLeftEdgeVisible : live.isRightEdgeVisible
            guard edgeVisible else { return nil }
            return .climbWindowToRooftop(live, side: side)

        case .peekFromWindowEdge(let trackedWindow, let side):
            guard let live = UtilityScorer.suitablePeekEdgeWindows(in: world)
                .first(where: { $0.windowID == trackedWindow.windowID }) else {
                return nil
            }
            let edgeVisible = (side == .left) ? live.isLeftEdgeVisible : live.isRightEdgeVisible
            guard edgeVisible else { return nil }
            return .peekFromWindowEdge(live, side: side)

        case .peekFromNotch:
            guard !isLowPowerChill && !vitality.isAutoRecharging else { return nil }
            return world.screen.notchRect != nil ? .peekFromNotch : nil

        case .walkTo(let x):
            return .walkTo(x: UtilityScorer.clampWalkX(x, in: world))

        case .strollTo(let x):
            return .strollTo(x: UtilityScorer.clampWalkX(x, in: world))

        case .sprintTo(let x):
            return .sprintTo(x: UtilityScorer.clampWalkX(x, in: world))

        case .acrobaticHop(let targetX):
            return .acrobaticHop(targetX: UtilityScorer.clampWalkX(targetX, in: world))

        case .menuBarHangPlay(let x):
            guard world.screen.isMenuBarVisible else { return nil }
            return .menuBarHangPlay(x: UtilityScorer.clampWalkX(x, inside: world.screen.playableFrame))

        case .selfRecharge:
            return vitality.isAutoRecharging ? .selfRecharge : nil

        case .wallJumpBounce, .wallClimb, .wallCling, .wallSlideDown, .signatureFlourish:
            return intent

        case .nap:
            guard world.idleSeconds >= 120.0 else { return nil }
            let threshold = (world.currentHour >= 1 && world.currentHour < 5) ? 0.50 : 0.60
            return drives.sleepiness >= threshold ? .nap : nil

        default:
            return intent
        }
    }

    // MARK: - Internal Helpers

    private func refreshThrownTimeout(at now: Date) {
        guard isThrown else { return }
        if let startedAt = thrownStartedAt {
            let elapsed = now.timeIntervalSince(startedAt)
            if elapsed < 0 || elapsed >= BrainTimingConstants.thrownSafetyTimeout {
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
        moodExpiresAt = now.addingTimeInterval(
            UtilityScorer.randomDouble(
                in: BrainTimingConstants.moodCycleMin...BrainTimingConstants.moodCycleMax,
                rng: &rng
            )
        )
    }

    private func recordHourlyActivityIfNeeded(world: WorldState, now: Date) {
        guard world.idleSeconds < 60.0 else { return }
        if let lastRecorded = lastHourlyBucketRecordedAt,
           now >= lastRecorded,
           now.timeIntervalSince(lastRecorded) < 60.0 {
            return
        }
        persistedState.recordActivity(hour: world.currentHour)
        lastHourlyBucketRecordedAt = now
    }

    private func syncPersistedState(now: Date) {
        persistedState.stamina = vitality.stamina
        persistedState.vitality = vitality.vitality
        persistedState.lastSavedAt = now
    }

    /// Formats a local calendar day key (`YYYY-MM-DD`) without relying on mutable date formatters.
    public static func localDateKey(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func sanitizeCustomBubbleText(title: String?, message: String?) -> String? {
        let selected = [message, title].lazy.compactMap { candidate -> String? in
            guard let candidate else { return nil }
            let singleLine = candidate
                .components(separatedBy: .newlines)
                .joined(separator: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return singleLine.isEmpty ? nil : singleLine
        }.first
        guard let text = selected else { return nil }
        if text.count <= 44 {
            return text
        }
        return String(text.prefix(44)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
