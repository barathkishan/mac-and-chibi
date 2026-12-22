import Foundation
import CoreGraphics
import MacAndChibiCore

/// Deterministic splitmix64 PRNG for reproducible jitter and autonomous variety.
internal struct SeededPRNG: RandomNumberGenerator {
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

/// Snapshot of brain context consumed by `UtilityScorer` during Tier 5 autonomous selection.
internal struct UtilityScoringContext {
    let world: WorldState
    let now: Date
    let drives: BrainDrives
    let weights: PersonalityWeights
    let preferences: CompanionPreferences
    let vitality: VitalitySystem
    let mood: CompanionMood
    let warmthBias: Double
    let consecutiveFloorActions: Int
    let lastWallSide: ScreenSide?
    let lastPeekSide: ScreenSide?
    let lastWalkDirection: CGFloat?
    let isLearnedDeepFocusHour: Bool
    let memory: CooldownMemory
}

/// Tier 5 autonomous utility scoring, spatial eligibility, softmax sampling, and dwell timing.
internal enum UtilityScorer {
    struct Selection {
        let intent: CompanionIntent
        let isConfusedReverseStroll: Bool
    }

    static func selectNextIntent(
        context: UtilityScoringContext,
        rng: inout SeededPRNG
    ) -> Selection {
        let world = context.world
        let now = context.now
        let drives = context.drives
        let memory = context.memory

        let curiosityBias = sanitizedBias(context.weights.curiosityBias)
        let playfulnessBias = sanitizedBias(context.weights.playfulnessBias)
        let acrobaticsBias = sanitizedBias(context.weights.acrobaticsBias)
        let impulsivenessBias = sanitizedBias(context.weights.impulsivenessBias)
        let napBias = sanitizedBias(context.weights.napBias)
        let confusionBias = min(max(sanitizedBias(context.weights.directionConfusionBias), 0.0), 1.0)

        let verticalBoost = min(0.10, Double(context.consecutiveFloorActions) * 0.03)
        let isUserActivelyWorking = world.idleSeconds < 8.0
        let isAutoRecharging = context.vitality.isAutoRecharging
        let isLowPowerChill = context.preferences.enableLowPowerChill && world.isLowPowerModeEnabled
        let suppressAthletics = isAutoRecharging || isLowPowerChill
        let appCategory = world.frontmostAppCategory
        let focusDampening = context.isLearnedDeepFocusHour ? 0.30 : 1.0

        var candidates: [(intent: CompanionIntent, score: Double, isConfusedStroll: Bool, weightMultiplier: Double)] = []

        // 0. Calm hidden self-recharge when stamina dipped below the recharge threshold
        if isAutoRecharging {
            let deficit = max(0.0, 0.72 - context.vitality.stamina)
            let rechargeScore = 0.78
                + deficit * 0.45
                + (1.0 - drives.energy) * 0.14
                - memory.repetitionPenalty(for: .selfRecharge) * 0.35
            candidates.append((.selfRecharge, rechargeScore, false, 1.0))
        }

        // 1. Calm grounded/idle presence
        let idleRepetition = memory.repetitionPenalty(for: .idleSit) * 1.1
            + (memory.recentAutonomousChoices.last == .idleSit ? 0.16 : 0.0)
        let idleBase = 0.26 / min(max(impulsivenessBias, 0.75), 1.6)
        let idleScore = idleBase
            + (isUserActivelyWorking ? 0.06 : 0.0)
            + (isAutoRecharging ? 0.24 : 0.0)
            + (isLowPowerChill ? 0.18 : 0.0)
            + (context.isLearnedDeepFocusHour ? 0.14 : 0.0)
            + (1.0 - drives.energy) * 0.18
            + drives.focusRespect * 0.16
            + drives.sleepiness * 0.14
            - drives.playfulness * 0.10
            + appContextBias(for: .idleSit, appCategory: appCategory)
            + moodBias(for: .idleSit, mood: context.mood)
            + warmthAdjustment(for: .idleSit, warmthBias: context.warmthBias)
            - idleRepetition
        candidates.append((.idleSit, idleScore, false, 1.0))

        // 2 & 3. Calm stroll (with optional character-agnostic direction confusion) and sprint
        let playable = world.screen.playableFrame
        if playable.width >= 80.0 {
            let strollX: CGFloat
            let isConfusedStroll: Bool
            if confusionBias > 0.0,
               !isAutoRecharging,
               let lastX = memory.lastWalkTargetX,
               randomDouble(in: 0.0...1.0, rng: &rng) < min(0.45, confusionBias * 0.35) {
                let lastDir = context.lastWalkDirection ?? (lastX >= playable.midX ? 1.0 : -1.0)
                strollX = pickConfusedReverseStrollX(
                    in: world,
                    lastWalkTargetX: lastX,
                    lastDirection: lastDir,
                    rng: &rng
                )
                isConfusedStroll = true
            } else {
                strollX = pickTargetX(in: world, lastWalkTargetX: memory.lastWalkTargetX, rng: &rng)
                isConfusedStroll = false
            }

            let strollScore = 0.34
                + (isUserActivelyWorking ? 0.05 : 0.0)
                + (isLowPowerChill ? 0.08 : 0.0)
                + (context.isLearnedDeepFocusHour ? 0.08 : 0.0)
                - (isAutoRecharging ? 0.24 : 0.0)
                + (isConfusedStroll ? 0.08 * confusionBias : 0.0)
                + drives.energy * 0.20
                + drives.curiosity * 0.18 * curiosityBias
                + drives.playfulness * 0.14 * playfulnessBias
                - drives.sleepiness * 0.22
                - drives.focusRespect * 0.14
                + appContextBias(for: .strollTo, appCategory: appCategory)
                + moodBias(for: .strollTo, mood: context.mood)
                - memory.repetitionPenalty(for: .strollTo)
            candidates.append((.strollTo(x: strollX), strollScore, isConfusedStroll, 1.0))

            if !suppressAthletics {
                let sprintX = pickTargetX(in: world, lastWalkTargetX: memory.lastWalkTargetX, rng: &rng)
                let sprintScore = 0.16
                    - (isUserActivelyWorking ? 0.07 : 0.0)
                    + drives.energy * 0.30
                    + drives.playfulness * 0.24 * playfulnessBias
                    + 0.06 * min(max(impulsivenessBias - 1.0, 0.0), 1.5)
                    - drives.sleepiness * 0.34
                    - drives.focusRespect * 0.28
                    + appContextBias(for: .sprintTo, appCategory: appCategory)
                    + moodBias(for: .sprintTo, mood: context.mood)
                    - memory.repetitionPenalty(for: .sprintTo)
                candidates.append((.sprintTo(x: sprintX), sprintScore, false, 1.0))
            }
        }

        // 4. Acrobatic hops across playableFrame (or secondary monitors)
        if !suppressAthletics && playable.width >= 140.0 {
            let hopX = pickTargetX(in: world, lastWalkTargetX: memory.lastWalkTargetX, rng: &rng)
            let hopScore = 0.16
                - (isUserActivelyWorking ? 0.07 : 0.0)
                + drives.energy * 0.26
                + drives.playfulness * 0.22 * playfulnessBias
                + 0.16 * min(acrobaticsBias, 2.0)
                + 0.06 * min(max(impulsivenessBias - 1.0, 0.0), 1.5)
                - drives.sleepiness * 0.32
                - drives.focusRespect * 0.26
                + appContextBias(for: .acrobaticHop, appCategory: appCategory)
                + moodBias(for: .acrobaticHop, mood: context.mood)
                - memory.repetitionPenalty(for: .acrobaticHop)
            candidates.append((.acrobaticHop(targetX: hopX), hopScore, false, focusDampening))
        }

        // 5. Wall-jump bounce off screen edges
        if !suppressAthletics && playable.width >= 220.0 && !memory.isOnCooldown(.wallJumpBounce, at: now) {
            let side = pickScreenSide(lastWallSide: context.lastWallSide, rng: &rng)
            let wallJumpScore = 0.14
                - (isUserActivelyWorking ? 0.07 : 0.0)
                + drives.energy * 0.24
                + drives.playfulness * 0.18 * playfulnessBias
                + 0.20 * min(acrobaticsBias, 2.0)
                + 0.06 * min(max(impulsivenessBias - 1.0, 0.0), 1.5)
                - drives.sleepiness * 0.32
                - drives.focusRespect * 0.26
                + appContextBias(for: .wallJumpBounce, appCategory: appCategory)
                + moodBias(for: .wallJumpBounce, mood: context.mood)
                + verticalBoost
                - memory.repetitionPenalty(for: .wallJumpBounce)
            candidates.append((.wallJumpBounce(side: side), wallJumpScore, false, focusDampening))
        }

        // 5b. Wall climb up screen edges
        if !suppressAthletics && playable.width >= 220.0 && playable.height >= 240.0
            && !memory.isOnCooldown(.wallClimb, at: now) {
            let side = pickScreenSide(lastWallSide: context.lastWallSide, rng: &rng)
            let wallClimbScore = 0.17
                - (isUserActivelyWorking ? 0.07 : 0.0)
                + drives.curiosity * 0.22 * curiosityBias
                + 0.24 * min(acrobaticsBias, 2.0)
                + drives.playfulness * 0.14 * playfulnessBias
                + drives.energy * 0.14
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.24
                + appContextBias(for: .wallClimb, appCategory: appCategory)
                + moodBias(for: .wallClimb, mood: context.mood)
                + verticalBoost
                - memory.repetitionPenalty(for: .wallClimb)
            candidates.append((.wallClimb(side: side), wallClimbScore, false, focusDampening))
        }

        // 6. Wall cling & edge lookout
        if !suppressAthletics && playable.width >= 220.0 && playable.height >= 220.0
            && !memory.isOnCooldown(.wallCling, at: now) {
            let side = pickScreenSide(lastWallSide: context.lastWallSide, rng: &rng)
            let wallClingScore = 0.14
                - (isUserActivelyWorking ? 0.07 : 0.0)
                + drives.curiosity * 0.24 * curiosityBias
                + 0.20 * min(acrobaticsBias, 2.0)
                + drives.energy * 0.14
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.22
                + appContextBias(for: .wallCling, appCategory: appCategory)
                + moodBias(for: .wallCling, mood: context.mood)
                + warmthAdjustment(for: .wallCling, warmthBias: context.warmthBias)
                + verticalBoost
                - memory.repetitionPenalty(for: .wallCling)
            candidates.append((.wallCling(side: side), wallClingScore, false, focusDampening))
        }

        // 7. Menu bar hang play clear of notch & right-side status icons
        if !suppressAthletics && world.screen.isMenuBarVisible && playable.width >= 260.0
            && !memory.isOnCooldown(.menuBarHangPlay, at: now),
           let hangX = pickClearMenuBarHangX(in: world.screen, near: nil, rng: &rng) {
            let hangScore = 0.14
                - (isUserActivelyWorking ? 0.07 : 0.0)
                + 0.22 * min(acrobaticsBias, 2.0)
                + drives.playfulness * 0.18 * playfulnessBias
                + drives.curiosity * 0.16 * curiosityBias
                + drives.energy * 0.12
                - drives.sleepiness * 0.28
                - drives.focusRespect * 0.24
                + appContextBias(for: .menuBarHangPlay, appCategory: appCategory)
                + moodBias(for: .menuBarHangPlay, mood: context.mood)
                + verticalBoost
                - memory.repetitionPenalty(for: .menuBarHangPlay)
            candidates.append((.menuBarHangPlay(x: hangX), hangScore, false, focusDampening))
        }

        // 8. In-place expressiveness: signatureFlourish & playfulEmote
        if !isAutoRecharging && !memory.isOnCooldown(.signatureFlourish, at: now) {
            let flourishScore = 0.22
                - (isLowPowerChill ? 0.10 : 0.0)
                + drives.playfulness * 0.22 * playfulnessBias
                + 0.12 * min(acrobaticsBias, 2.0)
                + drives.energy * 0.14
                - drives.sleepiness * 0.22
                - drives.focusRespect * 0.18
                + appContextBias(for: .signatureFlourish, appCategory: appCategory)
                + moodBias(for: .signatureFlourish, mood: context.mood)
                + warmthAdjustment(for: .signatureFlourish, warmthBias: context.warmthBias)
                - memory.repetitionPenalty(for: .signatureFlourish)
            candidates.append((.signatureFlourish, flourishScore, false, focusDampening))
        }

        let emoteScore = 0.26
            - (isAutoRecharging ? 0.22 : 0.0)
            + drives.playfulness * 0.28 * playfulnessBias
            + drives.energy * 0.16
            + drives.curiosity * 0.10 * curiosityBias
            - drives.sleepiness * 0.25
            - drives.focusRespect * 0.20
            + appContextBias(for: .playfulEmote, appCategory: appCategory)
            + moodBias(for: .playfulEmote, mood: context.mood)
            + warmthAdjustment(for: .playfulEmote, warmthBias: context.warmthBias)
            - memory.repetitionPenalty(for: .playfulEmote)
        candidates.append((.playfulEmote, emoteScore, false, 1.0))

        // 9. Perch on best non-recently-visited eligible visible window rooftop
        let eligibleWindows = suitablePerchWindows(in: world)
        if let targetWindow = eligibleWindows.max(by: { lhs, rhs in
            let lhsScore = (lhs.isFrontmost ? 0.04 : 0.0) - memory.windowRecencyPenalty(for: lhs.windowID, at: now)
            let rhsScore = (rhs.isFrontmost ? 0.04 : 0.0) - memory.windowRecencyPenalty(for: rhs.windowID, at: now)
            return lhsScore < rhsScore
        }) {
            let recencyPenalty = memory.windowRecencyPenalty(for: targetWindow.windowID, at: now)
            let explorationBonus = recencyPenalty == 0.0 ? 0.06 : 0.0
            let perchScore = 0.32
                + (isUserActivelyWorking ? 0.04 : 0.0)
                + (isAutoRecharging ? 0.18 : 0.0)
                + (isLowPowerChill ? 0.10 : 0.0)
                + (targetWindow.isFrontmost ? 0.04 : 0.0)
                + explorationBonus
                + drives.curiosity * 0.40 * curiosityBias
                + drives.playfulness * 0.14 * playfulnessBias
                + 0.08 * min(acrobaticsBias, 2.0)
                + drives.energy * 0.12
                - drives.sleepiness * 0.25
                - drives.focusRespect * 0.16
                + appContextBias(for: .perchOnWindow, appCategory: appCategory)
                + moodBias(for: .perchOnWindow, mood: context.mood)
                + warmthAdjustment(for: .perchOnWindow, warmthBias: context.warmthBias)
                + verticalBoost
                - recencyPenalty
                - memory.repetitionPenalty(for: .perchOnWindow)
            candidates.append((.perchOnWindow(targetWindow), perchScore, false, 1.0))
        }

        // 9b. Climb side edge of a tall visible window onto its rooftop
        if !suppressAthletics
            && !memory.isOnCooldown(.climbWindowToRooftop, at: now),
           let climbCandidate = pickClimbToRooftopCandidate(
               in: world,
               memory: memory,
               lastPeekSide: context.lastPeekSide,
               at: now,
               rng: &rng
           ) {
            let recencyPenalty = memory.windowRecencyPenalty(for: climbCandidate.window.windowID, at: now)
            let climbWindowScore = 0.23
                - (isUserActivelyWorking ? 0.05 : 0.0)
                + (climbCandidate.window.isFrontmost ? 0.04 : 0.0)
                + drives.curiosity * 0.28 * curiosityBias
                + 0.20 * min(acrobaticsBias, 2.0)
                + drives.playfulness * 0.12 * playfulnessBias
                + drives.energy * 0.14
                - drives.sleepiness * 0.26
                - drives.focusRespect * 0.22
                + appContextBias(for: .climbWindowToRooftop, appCategory: appCategory)
                + moodBias(for: .climbWindowToRooftop, mood: context.mood)
                + verticalBoost
                - recencyPenalty
                - memory.repetitionPenalty(for: .climbWindowToRooftop)
            candidates.append((.climbWindowToRooftop(climbCandidate.window, side: climbCandidate.side), climbWindowScore, false, focusDampening))
        }

        // 9c. Peek from a visible left/right edge of an eligible window
        if !isAutoRecharging && !memory.isOnCooldown(.peekFromWindowEdge, at: now),
           let peek = pickPeekEdgeCandidate(
               in: world,
               memory: memory,
               lastPeekSide: context.lastPeekSide,
               at: now,
               rng: &rng
           ) {
            let peekScore = 0.22
                + drives.curiosity * 0.30 * curiosityBias
                + drives.playfulness * 0.16 * playfulnessBias
                + 0.10 * min(acrobaticsBias, 2.0)
                + verticalBoost
                + appContextBias(for: .peekFromWindowEdge, appCategory: appCategory)
                + moodBias(for: .peekFromWindowEdge, mood: context.mood)
                + warmthAdjustment(for: .peekFromWindowEdge, warmthBias: context.warmthBias)
                - memory.repetitionPenalty(for: .peekFromWindowEdge)
            candidates.append((.peekFromWindowEdge(peek.window, side: peek.side), peekScore, false, 1.0))
        }

        // 10. Peek from display notch if present & off cooldown
        if !suppressAthletics && world.screen.notchRect != nil && !memory.isOnCooldown(.peekFromNotch, at: now) {
            let notchScore = 0.26
                + drives.curiosity * 0.38 * curiosityBias
                + drives.playfulness * 0.28 * playfulnessBias
                - drives.sleepiness * 0.28
                + appContextBias(for: .peekFromNotch, appCategory: appCategory)
                + moodBias(for: .peekFromNotch, mood: context.mood)
                + verticalBoost
                - memory.repetitionPenalty(for: .peekFromNotch)
            candidates.append((.peekFromNotch, notchScore, false, focusDampening))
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
            candidates.append((.nap, napScore, false, 1.0))
        }

        return sampleSoftmax(
            from: candidates,
            temperature: BrainTimingConstants.softmaxTemperature,
            rng: &rng
        )
    }

    static func sampleSoftmax(
        from candidates: [(intent: CompanionIntent, score: Double, isConfusedStroll: Bool, weightMultiplier: Double)],
        temperature: Double,
        rng: inout SeededPRNG
    ) -> Selection {
        guard !candidates.isEmpty else {
            return Selection(intent: .idleSit, isConfusedReverseStroll: false)
        }
        guard candidates.count > 1 else {
            let only = candidates[0]
            return Selection(intent: only.intent, isConfusedReverseStroll: only.isConfusedStroll)
        }

        let safeTemp = max(0.01, temperature)
        let maxScore = candidates.map(\.score).max() ?? 0.0
        var weights: [Double] = []
        weights.reserveCapacity(candidates.count)
        var totalWeight = 0.0

        for candidate in candidates {
            let scaled = (candidate.score - maxScore) / safeTemp
            let weight = exp(max(-40.0, min(40.0, scaled))) * max(0.0, candidate.weightMultiplier)
            weights.append(weight)
            totalWeight += weight
        }

        guard totalWeight > 0.0, totalWeight.isFinite else {
            let first = candidates[0]
            return Selection(intent: first.intent, isConfusedReverseStroll: first.isConfusedStroll)
        }

        let threshold = randomDouble(in: 0.0...totalWeight, rng: &rng)
        var cumulative = 0.0
        for (index, weight) in weights.enumerated() {
            cumulative += weight
            if threshold <= cumulative {
                let picked = candidates[index]
                return Selection(intent: picked.intent, isConfusedReverseStroll: picked.isConfusedStroll)
            }
        }
        let fallback = candidates[candidates.count - 1]
        return Selection(intent: fallback.intent, isConfusedReverseStroll: fallback.isConfusedStroll)
    }

    // MARK: - Spatial & Window Eligibility

    static func playableFrame(forWindow window: WindowInfo, in world: WorldState) -> CGRect {
        let mid = CGPoint(x: window.appKitFrame.midX, y: window.appKitFrame.midY)
        return world.allScreens.first { $0.frame.contains(mid) }?.playableFrame ?? world.screen.playableFrame
    }

    static func suitablePerchWindows(in world: WorldState) -> [WindowInfo] {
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

    static func suitableClimbToRooftopWindows(in world: WorldState) -> [WindowInfo] {
        let eligible = suitablePerchWindows(in: world).filter { window in
            window.appKitFrame.height >= 260.0
                && (window.isLeftEdgeVisible || window.isRightEdgeVisible)
        }
        return eligible
    }

    static func suitablePeekEdgeWindows(in world: WorldState) -> [WindowInfo] {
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

    static func pickClimbToRooftopCandidate(
        in world: WorldState,
        memory: CooldownMemory,
        lastPeekSide: ScreenSide?,
        at now: Date,
        rng: inout SeededPRNG
    ) -> (window: WindowInfo, side: ScreenSide)? {
        let eligible = suitableClimbToRooftopWindows(in: world)
        guard let targetWindow = eligible.max(by: { lhs, rhs in
            let lhsScore = (lhs.isFrontmost ? 0.04 : 0.0) - memory.windowRecencyPenalty(for: lhs.windowID, at: now)
            let rhsScore = (rhs.isFrontmost ? 0.04 : 0.0) - memory.windowRecencyPenalty(for: rhs.windowID, at: now)
            return lhsScore < rhsScore
        }) else {
            return nil
        }
        guard let side = pickVisibleSide(for: targetWindow, lastPeekSide: lastPeekSide, rng: &rng) else {
            return nil
        }
        return (targetWindow, side)
    }

    static func pickPeekEdgeCandidate(
        in world: WorldState,
        memory: CooldownMemory,
        lastPeekSide: ScreenSide?,
        at now: Date,
        rng: inout SeededPRNG
    ) -> (window: WindowInfo, side: ScreenSide)? {
        let eligible = suitablePeekEdgeWindows(in: world)
        guard let targetWindow = eligible.min(by: { lhs, rhs in
            memory.windowRecencyPenalty(for: lhs.windowID, at: now)
                < memory.windowRecencyPenalty(for: rhs.windowID, at: now)
        }) else {
            return nil
        }
        guard let side = pickVisibleSide(for: targetWindow, lastPeekSide: lastPeekSide, rng: &rng) else {
            return nil
        }
        return (targetWindow, side)
    }

    static func pickVisibleSide(
        for window: WindowInfo,
        lastPeekSide: ScreenSide?,
        rng: inout SeededPRNG
    ) -> ScreenSide? {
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

    static func pickScreenSide(lastWallSide: ScreenSide?, rng: inout SeededPRNG) -> ScreenSide {
        if let lastWallSide {
            return lastWallSide == .left ? .right : .left
        }
        return (rng.next() & 1) == 0 ? .left : .right
    }

    static func pickClearMenuBarHangX(
        in screen: ScreenGeometry,
        near preferredSide: ScreenSide? = nil,
        rng: inout SeededPRNG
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
        return CGFloat(randomDouble(in: Double(samplingRange.lowerBound)...Double(samplingRange.upperBound), rng: &rng))
    }

    static func pickTargetX(
        in world: WorldState,
        lastWalkTargetX: CGFloat?,
        rng: inout SeededPRNG
    ) -> CGFloat {
        if world.allScreens.count > 1 {
            let usableScreens = world.allScreens.filter { $0.playableFrame.width >= 120.0 }
            let secondaryScreens = usableScreens.filter { $0.frame != world.screen.frame }
            if !secondaryScreens.isEmpty, randomDouble(in: 0.0...1.0, rng: &rng) < 0.35 {
                let idx = Int(rng.next() % UInt64(secondaryScreens.count))
                return pickWalkTargetX(
                    in: secondaryScreens[idx].playableFrame,
                    lastWalkTargetX: lastWalkTargetX,
                    rng: &rng
                )
            }
        }
        return pickWalkTargetX(in: world.screen.playableFrame, lastWalkTargetX: lastWalkTargetX, rng: &rng)
    }

    /// Picks a short comical stroll target in the opposite direction of the previous walk.
    static func pickConfusedReverseStrollX(
        in world: WorldState,
        lastWalkTargetX: CGFloat,
        lastDirection: CGFloat,
        rng: inout SeededPRNG
    ) -> CGFloat {
        let reverseSign: CGFloat = lastDirection >= 0 ? -1.0 : 1.0
        let shortDistance = CGFloat(randomDouble(in: 70.0...150.0, rng: &rng))
        let candidate = lastWalkTargetX + reverseSign * shortDistance
        return clampWalkX(candidate, in: world)
    }

    static func clampWalkX(_ x: CGFloat, in world: WorldState) -> CGFloat {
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

    static func clampWalkX(_ x: CGFloat, inside playableFrame: CGRect) -> CGFloat {
        let padding = min(40.0, max(0.0, playableFrame.width * 0.1))
        let minX = playableFrame.minX + padding
        let maxX = playableFrame.maxX - padding
        guard maxX >= minX else {
            return min(max(playableFrame.midX, playableFrame.minX), playableFrame.maxX)
        }
        return min(max(x, minX), maxX)
    }

    private static func pickWalkTargetX(
        in playableFrame: CGRect,
        lastWalkTargetX: CGFloat?,
        rng: inout SeededPRNG
    ) -> CGFloat {
        let padding = min(40.0, max(0.0, playableFrame.width * 0.1))
        let minX = playableFrame.minX + padding
        let maxX = playableFrame.maxX - padding
        guard maxX > minX else {
            return playableFrame.midX
        }

        var chosen = randomDouble(in: Double(minX)...Double(maxX), rng: &rng)
        if let lastX = lastWalkTargetX {
            var bestDistance = abs(CGFloat(chosen) - lastX)
            for _ in 0..<3 {
                let candidate = randomDouble(in: Double(minX)...Double(maxX), rng: &rng)
                let dist = abs(CGFloat(candidate) - lastX)
                if dist > bestDistance {
                    chosen = candidate
                    bestDistance = dist
                }
            }
        }
        return clampWalkX(CGFloat(chosen), inside: playableFrame)
    }

    private static func horizontalDistance(from x: CGFloat, to rect: CGRect) -> CGFloat {
        if x < rect.minX { return rect.minX - x }
        if x > rect.maxX { return x - rect.maxX }
        return 0.0
    }

    // MARK: - Context, Mood, Warmth & Dwell Curves

    static func appContextBias(for category: BehaviorCategory, appCategory: AppContextCategory) -> Double {
        switch (appCategory, category) {
        case (.coding, .idleSit), (.communication, .idleSit):
            return 0.08
        case (.coding, .strollTo), (.communication, .strollTo):
            return 0.05
        case (.coding, .perchOnWindow), (.communication, .perchOnWindow):
            return 0.05
        case (.coding, .sprintTo), (.communication, .sprintTo),
             (.coding, .acrobaticHop), (.communication, .acrobaticHop),
             (.coding, .wallJumpBounce), (.communication, .wallJumpBounce),
             (.coding, .wallClimb), (.communication, .wallClimb),
             (.coding, .menuBarHangPlay), (.communication, .menuBarHangPlay):
            return -0.06

        case (.design, .perchOnWindow), (.browser, .perchOnWindow):
            return 0.08
        case (.design, .peekFromWindowEdge), (.browser, .peekFromWindowEdge):
            return 0.07
        case (.design, .peekFromNotch), (.browser, .peekFromNotch):
            return 0.06
        case (.design, .climbWindowToRooftop), (.browser, .climbWindowToRooftop):
            return 0.06
        case (.design, .wallCling), (.browser, .wallCling):
            return 0.05

        case (.media, .idleSit), (.media, .playfulEmote):
            return 0.04

        default:
            return 0.0
        }
    }

    static func moodBias(for category: BehaviorCategory, mood: CompanionMood) -> Double {
        switch (mood, category) {
        case (.energetic, .sprintTo): return 0.08
        case (.energetic, .acrobaticHop): return 0.08
        case (.energetic, .wallJumpBounce): return 0.06
        case (.energetic, .wallClimb): return 0.06
        case (.energetic, .climbWindowToRooftop): return 0.06
        case (.energetic, .strollTo): return 0.06
        case (.energetic, .perchOnWindow): return 0.04
        case (.energetic, .peekFromWindowEdge): return 0.04
        case (.energetic, .idleSit): return -0.02

        case (.curious, .perchOnWindow): return 0.10
        case (.curious, .peekFromWindowEdge): return 0.08
        case (.curious, .peekFromNotch): return 0.08
        case (.curious, .climbWindowToRooftop): return 0.09
        case (.curious, .wallClimb): return 0.08
        case (.curious, .wallCling): return 0.07
        case (.curious, .menuBarHangPlay): return 0.04
        case (.curious, .strollTo): return 0.06
        case (.curious, .idleSit): return 0.04

        case (.playful, .playfulEmote): return 0.10
        case (.playful, .acrobaticHop): return 0.08
        case (.playful, .menuBarHangPlay): return 0.06
        case (.playful, .signatureFlourish): return 0.08
        case (.playful, .peekFromWindowEdge): return 0.06
        case (.playful, .sprintTo): return 0.04
        case (.playful, .wallJumpBounce): return 0.05
        case (.playful, .wallClimb): return 0.05
        case (.playful, .climbWindowToRooftop): return 0.05
        case (.playful, .peekFromNotch): return 0.04
        case (.playful, .idleSit): return 0.0

        case (.adventurous, .wallClimb): return 0.10
        case (.adventurous, .climbWindowToRooftop): return 0.10
        case (.adventurous, .wallJumpBounce): return 0.09
        case (.adventurous, .menuBarHangPlay): return 0.09
        case (.adventurous, .wallCling): return 0.08
        case (.adventurous, .acrobaticHop): return 0.08
        case (.adventurous, .perchOnWindow): return 0.08
        case (.adventurous, .peekFromWindowEdge): return 0.06
        case (.adventurous, .peekFromNotch): return 0.06
        case (.adventurous, .signatureFlourish): return 0.04
        case (.adventurous, .idleSit): return -0.02

        case (.chill, .strollTo): return 0.12
        case (.chill, .signatureFlourish): return 0.08
        case (.chill, .idleSit): return 0.10
        case (.chill, .playfulEmote): return 0.04
        case (.chill, .peekFromWindowEdge): return -0.04
        case (.chill, .sprintTo): return -0.08
        case (.chill, .wallJumpBounce): return -0.06
        case (.chill, .wallClimb): return -0.06
        case (.chill, .climbWindowToRooftop): return -0.06

        default: return 0.0
        }
    }

    static func warmthAdjustment(for category: BehaviorCategory, warmthBias: Double) -> Double {
        let clamped = min(max(warmthBias.isFinite ? warmthBias : 0.0, -0.15), 0.15)
        guard clamped != 0.0 else { return 0.0 }
        switch category {
        case .playfulEmote, .signatureFlourish, .perchOnWindow:
            return clamped * 0.40
        case .idleSit, .wallCling, .peekFromWindowEdge:
            return -clamped * 0.35
        default:
            return 0.0
        }
    }

    static func nextDwellDuration(
        for intent: CompanionIntent,
        isConfusedReverseStroll: Bool,
        weights: PersonalityWeights,
        rng: inout SeededPRNG
    ) -> TimeInterval {
        let raw: Double
        switch intent {
        case .idleSit:
            let impulsiveness = min(max(sanitizedBias(weights.impulsivenessBias), 0.75), 1.6)
            let scaled = randomDouble(in: 5.5...10.5, rng: &rng) / impulsiveness
            return min(max(scaled, 4.5), 12.5)
        case .selfRecharge:
            return randomDouble(in: 5.0...8.5, rng: &rng)
        case .playfulEmote:
            raw = randomDouble(in: 3.2...5.2, rng: &rng)
        case .signatureFlourish:
            return randomDouble(in: 2.8...4.2, rng: &rng)
        case .wallJumpBounce:
            return randomDouble(in: 2.6...3.6, rng: &rng)
        case .wallClimb:
            raw = randomDouble(in: 4.0...6.2, rng: &rng)
        case .wallCling:
            return randomDouble(in: 4.0...6.0, rng: &rng)
        case .climbWindowToRooftop:
            return randomDouble(in: 6.0...9.5, rng: &rng)
        case .menuBarHangPlay:
            return randomDouble(in: 4.2...6.2, rng: &rng)
        case .acrobaticHop:
            return randomDouble(in: 2.6...3.8, rng: &rng)
        case .strollTo:
            if isConfusedReverseStroll {
                return randomDouble(in: 2.2...3.6, rng: &rng)
            }
            raw = randomDouble(in: 5.0...9.0, rng: &rng)
        case .sprintTo:
            raw = randomDouble(in: 2.2...3.8, rng: &rng)
        case .walkTo:
            raw = randomDouble(in: 5.0...9.0, rng: &rng)
        case .perchOnWindow:
            raw = randomDouble(in: 9.0...15.0, rng: &rng)
        case .peekFromWindowEdge:
            return randomDouble(in: 3.8...5.8, rng: &rng)
        case .peekFromNotch:
            raw = randomDouble(in: 4.0...6.5, rng: &rng)
        case .nap:
            raw = randomDouble(in: 7.5...12.5, rng: &rng)
        default:
            raw = randomDouble(in: 4.0...8.0, rng: &rng)
        }
        return min(max(raw, 2.0), 16.0)
    }

    static func randomDouble(in range: ClosedRange<Double>, rng: inout SeededPRNG) -> Double {
        let unit = Double(rng.next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    static func sanitizedBias(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.0), 4.0)
    }
}
