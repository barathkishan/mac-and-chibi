import Foundation
import MacAndChibiCore

/// Internal motivational drives (all normalized to `0.0...1.0`) that shape autonomous companion behavior.
public struct BrainDrives: Sendable, Equatable {
    public var energy: Double {
        didSet { energy = Self.clamped(energy) }
    }

    public var curiosity: Double {
        didSet { curiosity = Self.clamped(curiosity) }
    }

    public var playfulness: Double {
        didSet { playfulness = Self.clamped(playfulness) }
    }

    public var focusRespect: Double {
        didSet { focusRespect = Self.clamped(focusRespect) }
    }

    public var sleepiness: Double {
        didSet { sleepiness = Self.clamped(sleepiness) }
    }

    public init(
        energy: Double = 0.85,
        curiosity: Double = 0.55,
        playfulness: Double = 0.50,
        focusRespect: Double = 0.30,
        sleepiness: Double = 0.15
    ) {
        self.energy = Self.clamped(energy)
        self.curiosity = Self.clamped(curiosity)
        self.playfulness = Self.clamped(playfulness)
        self.focusRespect = Self.clamped(focusRespect)
        self.sleepiness = Self.clamped(sleepiness)
    }

    /// Clamps any scalar drive value cleanly into `0.0...1.0`, guarding against non-finite inputs.
    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, 0.0), 1.0)
    }

    /// Smoothly advances internal drives using the latest `WorldState`, elapsed time, and `PersonalityWeights`.
    public mutating func update(
        from world: WorldState,
        deltaTime: TimeInterval,
        weights: PersonalityWeights,
        isLearnedDeepFocusHour: Bool = false
    ) {
        let dt = deltaTime.isFinite ? max(0.0, deltaTime) : 0.0
        let decayBias = Self.sanitizedBias(weights.energyDecayRate)
        let curiosityBias = Self.sanitizedBias(weights.curiosityBias)
        let playfulnessBias = Self.sanitizedBias(weights.playfulnessBias)
        let napBias = Self.sanitizedBias(weights.napBias)
        let acrobaticsBias = Self.sanitizedBias(weights.acrobaticsBias)
        let impulsivenessBias = Self.sanitizedBias(weights.impulsivenessBias)

        let isLateNight = world.currentHour >= 1 && world.currentHour < 5
        let isHot = world.thermal == .serious || world.thermal == .critical

        if dt > 0.0 {
            let energyTarget = computeEnergyTarget(
                world: world,
                decayBias: decayBias,
                isLateNight: isLateNight,
                isHot: isHot
            )
            let energyRate = computeEnergyAdaptationRate(
                world: world,
                decayBias: decayBias,
                target: energyTarget
            )
            energy = Self.approach(energy, toward: energyTarget, rate: energyRate, dt: dt)

            let sleepTarget = computeSleepinessTarget(
                world: world,
                napBias: napBias,
                isLateNight: isLateNight
            )
            let sleepRate = (sleepTarget > sleepiness)
                ? (0.012 + 0.015 * napBias)
                : 0.08
            sleepiness = Self.approach(sleepiness, toward: sleepTarget, rate: sleepRate, dt: dt)

            let focusTarget = computeFocusTarget(world: world, isLearnedDeepFocusHour: isLearnedDeepFocusHour)
            let focusRate = world.isDeepWorkTyping ? 0.85 : 0.14
            focusRespect = Self.approach(focusRespect, toward: focusTarget, rate: focusRate, dt: dt)

            let curiosityTarget = computeCuriosityTarget(
                world: world,
                curiosityBias: curiosityBias,
                acrobaticsBias: acrobaticsBias,
                impulsivenessBias: impulsivenessBias,
                isLateNight: isLateNight
            )
            let curiosityRate = 0.06 + 0.04 * min(curiosityBias, 2.0)
            curiosity = Self.approach(curiosity, toward: curiosityTarget, rate: curiosityRate, dt: dt)

            let playTarget = computePlayfulnessTarget(
                world: world,
                playfulnessBias: playfulnessBias,
                acrobaticsBias: acrobaticsBias,
                impulsivenessBias: impulsivenessBias,
                isHot: isHot,
                isLearnedDeepFocusHour: isLearnedDeepFocusHour
            )
            let playRate = world.isMusicPlaying ? 0.18 : (0.05 + 0.03 * min(playfulnessBias, 2.0))
            playfulness = Self.approach(playfulness, toward: playTarget, rate: playRate, dt: dt)
        }

        if !world.recentEvents.isEmpty {
            applyEvents(world.recentEvents, weights: weights)
        }
    }

    /// Applies discrete impulse adjustments for newly observed `MacEvent` items.
    public mutating func applyEvents(_ events: [MacEvent], weights: PersonalityWeights) {
        let curiosityBias = Self.sanitizedBias(weights.curiosityBias)
        let playfulnessBias = Self.sanitizedBias(weights.playfulnessBias)
        let napBias = Self.sanitizedBias(weights.napBias)

        for event in events {
            switch event {
            case .batteryReachedFull:
                energy = Self.clamped(max(energy, 0.95))
                sleepiness = Self.clamped(sleepiness - 0.18)
                playfulness = Self.clamped(playfulness + 0.10 * min(playfulnessBias, 1.5))

            case .chargerConnected:
                energy = Self.clamped(energy + 0.18)
                sleepiness = Self.clamped(sleepiness - 0.05)

            case .heavyTaskFinished(let duration):
                let bonus = duration >= 25.0 ? 0.22 : 0.12
                playfulness = Self.clamped(playfulness + bonus * min(playfulnessBias, 1.5))
                curiosity = Self.clamped(curiosity + 0.08 * min(curiosityBias, 1.5))

            case .devBuildFinished(_, let duration):
                let bonus = duration >= 25.0 ? 0.22 : 0.14
                playfulness = Self.clamped(playfulness + bonus * min(playfulnessBias, 1.5))
                curiosity = Self.clamped(curiosity + 0.08 * min(curiosityBias, 1.5))

            case .bluetoothAudioConnected, .externalVolumeMounted, .newDownloadArrived,
                 .remoteClipboardSynced, .appCrashed:
                curiosity = Self.clamped(curiosity + 0.15 * min(curiosityBias, 1.8))
                sleepiness = Self.clamped(sleepiness - 0.05)

            case .spaceChanged:
                curiosity = Self.clamped(curiosity + 0.06 * min(curiosityBias, 1.5))

            case .trashEmptied, .screenshotTaken, .themeChanged:
                playfulness = Self.clamped(playfulness + 0.10 * min(playfulnessBias, 1.5))
                curiosity = Self.clamped(curiosity + 0.08 * min(curiosityBias, 1.5))

            case .systemWokeUp(let hour):
                if hour < 7 && hour >= 1 {
                    sleepiness = Self.clamped(max(sleepiness, 0.45 * min(napBias, 1.5)))
                } else {
                    sleepiness = Self.clamped(sleepiness - 0.25)
                    energy = Self.clamped(max(energy, 0.65))
                }

            case .userReturnedFromAFK:
                sleepiness = Self.clamped(sleepiness - 0.35)
                curiosity = Self.clamped(curiosity + 0.12 * min(curiosityBias, 1.5))

            case .dropProcessingStarted, .contentDroppedToClipboard:
                playfulness = Self.clamped(playfulness + 0.16 * min(playfulnessBias, 1.6))
                sleepiness = Self.clamped(sleepiness - 0.20)
                focusRespect = Self.clamped(focusRespect - 0.10)

            case .userDoubleClicked, .userHoverLingered:
                playfulness = Self.clamped(playfulness + 0.16 * min(playfulnessBias, 1.6))
                sleepiness = Self.clamped(sleepiness - 0.20)
                focusRespect = Self.clamped(focusRespect - 0.10)

            case .userCursorApproachedFast:
                playfulness = Self.clamped(playfulness + 0.12 * min(playfulnessBias, 1.6))
                sleepiness = Self.clamped(sleepiness - 0.15)
                focusRespect = Self.clamped(focusRespect - 0.08)

            case .userDragStarted:
                playfulness = Self.clamped(playfulness + 0.08 * min(playfulnessBias, 1.5))
                sleepiness = Self.clamped(sleepiness - 0.15)

            case .userDragEnded:
                curiosity = Self.clamped(curiosity + 0.05 * min(curiosityBias, 1.5))

            case .throwSettled:
                playfulness = Self.clamped(playfulness + 0.10 * min(playfulnessBias, 1.5))
                curiosity = Self.clamped(curiosity + 0.05 * min(curiosityBias, 1.5))

            case .webhookEvent(let kind, _, _):
                switch kind {
                case .buildSuccess:
                    playfulness = Self.clamped(playfulness + 0.14 * min(playfulnessBias, 1.5))
                    curiosity = Self.clamped(curiosity + 0.08 * min(curiosityBias, 1.5))
                case .agentDone:
                    playfulness = Self.clamped(playfulness + 0.10 * min(playfulnessBias, 1.5))
                    curiosity = Self.clamped(curiosity + 0.10 * min(curiosityBias, 1.5))
                case .agentWaiting:
                    focusRespect = Self.clamped(focusRespect + 0.12)
                    curiosity = Self.clamped(curiosity + 0.06 * min(curiosityBias, 1.5))
                case .buildFailed:
                    curiosity = Self.clamped(curiosity + 0.12 * min(curiosityBias, 1.5))
                    sleepiness = Self.clamped(sleepiness - 0.06)
                    playfulness = Self.clamped(playfulness - 0.04)
                }

            case .remoteServerGamingModeChanged(let isGaming):
                if isGaming {
                    playfulness = Self.clamped(playfulness - 0.08)
                } else {
                    curiosity = Self.clamped(curiosity + 0.10 * min(curiosityBias, 1.5))
                }

            case .remoteServerJobFinished(_, let duration):
                let bonus = duration >= 25.0 ? 0.22 : 0.14
                playfulness = Self.clamped(playfulness + bonus * min(playfulnessBias, 1.5))
                curiosity = Self.clamped(curiosity + 0.08 * min(curiosityBias, 1.5))
            }
        }
    }

    // MARK: - Target Curves

    private func computeEnergyTarget(
        world: WorldState,
        decayBias: Double,
        isLateNight: Bool,
        isHot: Bool
    ) -> Double {
        var target: Double
        if !world.power.hasBattery {
            target = 0.86
        } else if world.power.isPluggedIn {
            let pct = Double(min(max(world.power.percentage, 0), 100)) / 100.0
            target = 0.65 + 0.35 * pct
        } else {
            let pct = Double(min(max(world.power.percentage, 0), 100)) / 100.0
            // Unplugged battery strongly shapes baseline stamina, modulated by character decay rate.
            let penalty = (1.0 - pct) * (0.55 + 0.35 * min(decayBias, 2.0))
            target = 0.90 - penalty
            if world.power.percentage < 20 {
                target = min(target, 0.22)
            }
            if world.power.percentage < 10 {
                target = min(target, 0.10)
            }
        }

        if world.sustainedHighCPUSeconds >= 8.0 {
            target -= 0.08 * min(decayBias, 2.0)
        }
        if isHot {
            target -= 0.14 * min(decayBias, 2.0)
        }
        if isLateNight {
            target -= 0.16 * min(decayBias, 2.0)
        }
        if world.isLowPowerModeEnabled {
            target -= 0.08
        }
        if world.idleSeconds >= 120.0 && world.power.isPluggedIn {
            target = min(target, 0.72)
        }
        return Self.clamped(target)
    }

    private func computeEnergyAdaptationRate(
        world: WorldState,
        decayBias: Double,
        target: Double
    ) -> Double {
        if target < energy {
            let urgentDrop = (!world.power.isPluggedIn && world.power.hasBattery && world.power.percentage < 20)
            let base = urgentDrop ? 0.14 : 0.018
            return base * max(0.25, decayBias)
        } else {
            return world.power.isPluggedIn ? 0.08 : 0.02
        }
    }

    private func computeSleepinessTarget(
        world: WorldState,
        napBias: Double,
        isLateNight: Bool
    ) -> Double {
        var target = 0.10 + 0.08 * min(napBias, 2.5)

        if isLateNight {
            target += 0.45 + 0.22 * min(napBias, 2.0)
        }

        if world.idleSeconds > 30.0 {
            let idleFraction = min((world.idleSeconds - 30.0) / 270.0, 1.0)
            target += 0.55 * idleFraction * min(max(napBias, 0.4), 2.0)
        }

        if energy < 0.35 {
            target += (0.35 - energy) * 0.65 * min(napBias, 1.8)
        }

        let isMediaVibing = world.isMusicPlaying
            || (world.isUniversalMediaPlaying && !world.isCameraOrMicActive && !world.isFullScreenActive)
        if isMediaVibing && !isLateNight && world.idleSeconds < 60.0 {
            target -= 0.15
        }

        return Self.clamped(target)
    }

    private func computeFocusTarget(world: WorldState, isLearnedDeepFocusHour: Bool) -> Double {
        if world.isDeepWorkTyping {
            return 0.95
        }
        let isMediaVibing = world.isMusicPlaying
            || (world.isUniversalMediaPlaying && !world.isCameraOrMicActive && !world.isFullScreenActive)
        var target = 0.22
        if world.isFullScreenActive || world.isScreenSharingActive || world.isFocusModeActive || world.isCameraOrMicActive {
            target = 0.85
        } else if world.sustainedHighCPUSeconds >= 8.0 {
            target = 0.55
        } else if isMediaVibing {
            target = 0.15
        }
        if isLearnedDeepFocusHour {
            target = max(target, 0.78)
        }
        return Self.clamped(target)
    }

    private func computeCuriosityTarget(
        world: WorldState,
        curiosityBias: Double,
        acrobaticsBias: Double,
        impulsivenessBias: Double,
        isLateNight: Bool
    ) -> Double {
        var target = 0.30 * min(curiosityBias, 2.5)
        if !world.windows.isEmpty {
            target += 0.18 * min(curiosityBias, 2.0)
        }
        if world.screen.notchRect != nil {
            target += 0.10 * min(curiosityBias, 2.0)
        }
        if world.searchBarFrame != nil {
            target += 0.15 * min(curiosityBias, 2.0)
        }
        target += 0.08 * min(max(acrobaticsBias - 1.0, 0.0), 1.5)
        target *= (0.85 + 0.15 * min(max(impulsivenessBias, 0.7), 1.6))
        if world.isDeepWorkTyping {
            target *= 0.45
        }
        if isLateNight {
            target *= 0.65
        }
        target *= (0.4 + 0.6 * energy)
        return Self.clamped(target)
    }

    private func computePlayfulnessTarget(
        world: WorldState,
        playfulnessBias: Double,
        acrobaticsBias: Double,
        impulsivenessBias: Double,
        isHot: Bool,
        isLearnedDeepFocusHour: Bool
    ) -> Double {
        let isMediaVibing = world.isMusicPlaying
            || (world.isUniversalMediaPlaying && !world.isCameraOrMicActive && !world.isFullScreenActive)
        var target = 0.32 * min(playfulnessBias, 2.5)
        if isMediaVibing {
            target += 0.28 * min(playfulnessBias, 2.0)
        }
        if world.continuousActiveSeconds > 1200 && !world.isDeepWorkTyping {
            target += 0.10 * min(playfulnessBias, 1.5)
        }
        target += 0.08 * min(max(acrobaticsBias - 1.0, 0.0), 1.5)
        target *= (0.82 + 0.18 * min(max(impulsivenessBias, 0.7), 1.6))
        if world.isDeepWorkTyping {
            target *= 0.30
        }
        if isHot || sleepiness > 0.72 {
            target *= 0.45
        }
        target *= (0.35 + 0.65 * energy)
        if isLearnedDeepFocusHour {
            target = min(target, 0.48)
        }
        return Self.clamped(target)
    }

    private static func sanitizedBias(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.0), 4.0)
    }

    private static func approach(_ current: Double, toward target: Double, rate: Double, dt: TimeInterval) -> Double {
        let clampedRate = max(0.0, rate)
        let alpha = 1.0 - exp(-clampedRate * dt)
        return clamped(current + (target - current) * alpha)
    }
}
