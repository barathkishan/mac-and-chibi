import XCTest
import CoreGraphics
import MacAndChibiCore
import MacAndChibiEngine

final class BrainTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeBrain(
        weights: PersonalityWeights = PersonalityWeights(),
        drives: BrainDrives = BrainDrives(),
        seed: UInt64 = 42
    ) -> UtilityCompanionBrain {
        UtilityCompanionBrain(characterWeights: weights, initialDrives: drives, seed: seed)
    }

    private func t(_ offset: TimeInterval) -> Date {
        baseTime.addingTimeInterval(offset)
    }

    // MARK: - Priority Tiers & Privacy / Immersion (S9, S10)

    func testScreenShareOverridesEverything() {
        let brain = makeBrain()
        let world = WorldState(
            power: PowerState(percentage: 5, isPluggedIn: false, isCharging: false, hasBattery: true),
            sustainedHighCPUSeconds: 30,
            thermal: .critical,
            isFullScreenActive: true,
            isScreenSharingActive: true,
            isDeepWorkTyping: true,
            isWiFiConnected: false,
            isMusicPlaying: true,
            idleSeconds: 600,
            searchBarFrame: CGRect(x: 400, y: 500, width: 600, height: 60),
            recentEvents: [.userDragStarted, .contentDroppedToClipboard(kind: .text), .batteryReachedFull]
        )

        XCTAssertEqual(brain.tick(world: world, now: t(0)), .stealthHide)
        XCTAssertNil(brain.notifyUserInteraction(.userDoubleClicked, world: world, now: t(0.5)))
        XCTAssertNil(brain.notifyUserInteraction(.contentDroppedToClipboard(kind: .text), world: world, now: t(0.6)))
    }

    func testFullScreenFleeAndPeekBackInTransition() {
        let brain = makeBrain()

        // Enter full screen -> fleeOffscreen
        let fullScreen = WorldState(
            power: PowerState(percentage: 15, isPluggedIn: false, hasBattery: true),
            isFullScreenActive: true,
            recentEvents: [.screenshotTaken]
        )
        XCTAssertEqual(brain.tick(world: fullScreen, now: t(0)), .fleeOffscreen)
        XCTAssertEqual(brain.tick(world: fullScreen, now: t(5)), .fleeOffscreen)

        // Exit full screen -> peekBackIn for ~1.5s
        let exited = WorldState(isFullScreenActive: false)
        XCTAssertEqual(brain.tick(world: exited, now: t(10)), .peekBackIn)
        XCTAssertEqual(brain.tick(world: exited, now: t(11.0)), .peekBackIn)

        // After 1.5s, peekBackIn finishes and returns to normal autonomous life
        let afterPeek = brain.tick(world: exited, now: t(11.6))
        XCTAssertNotEqual(afterPeek, .peekBackIn)
        XCTAssertNotEqual(afterPeek, .fleeOffscreen)
    }

    func testScreenShareStillWinsDuringFullScreenExit() {
        let brain = makeBrain()
        _ = brain.tick(world: WorldState(isFullScreenActive: true), now: t(0))

        let exitedWhileSharing = WorldState(
            isFullScreenActive: false,
            isScreenSharingActive: true
        )
        XCTAssertEqual(brain.tick(world: exitedWhileSharing, now: t(2)), .stealthHide)

        let sharingStoppedLater = WorldState(
            isFullScreenActive: false,
            isScreenSharingActive: false
        )
        XCTAssertNotEqual(brain.tick(world: sharingStoppedLater, now: t(5)), .peekBackIn)
    }

    func testDragBeatsSystemEventsAndUrgentStates() {
        let brain = makeBrain()
        let urgent = WorldState(
            power: PowerState(percentage: 7, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            thermal: .critical,
            recentEvents: [.appCrashed(appName: "Finder"), .batteryReachedFull]
        )

        let dragIntent = brain.notifyUserInteraction(.userDragStarted, world: urgent, now: t(0))
        XCTAssertEqual(dragIntent, .dangling)
        XCTAssertEqual(brain.tick(world: urgent, now: t(0.5)), .dangling)

        // While dragging, double-click or hover does not cancel dangling
        XCTAssertNil(brain.notifyUserInteraction(.userDoubleClicked, world: urgent, now: t(1.0)))
        XCTAssertEqual(brain.tick(world: urgent, now: t(1.2)), .dangling)

        // Ending drag triggers .thrown until throwSettled arrives
        XCTAssertEqual(
            brain.notifyUserInteraction(.userDragEnded(position: CGPoint(x: 300, y: 100)), world: urgent, now: t(1.5)),
            .thrown
        )
        XCTAssertTrue(brain.isThrown)
        XCTAssertEqual(brain.tick(world: urgent, now: t(1.55)), .thrown)

        // Settling throw immediately resumes lower-tier reactions with zero delay
        let afterDrop = WorldState(
            power: PowerState(percentage: 7, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            thermal: .critical
        )
        XCTAssertEqual(
            brain.notifyUserInteraction(.throwSettled(position: CGPoint(x: 320, y: 100)), world: afterDrop, now: t(1.6)),
            .warnCriticalBattery(anchor: .batteryIcon)
        )
        XCTAssertFalse(brain.isThrown)
    }

    func testPriorityTierOrderingExhaustive() {
        let brain = makeBrain()
        let searchRect = CGRect(x: 400, y: 500, width: 600, height: 50)

        // Tier 1 clipboardCaught beats Tier 2 appCrashed and Tier 3 critical battery
        let tier1World = WorldState(
            power: PowerState(percentage: 5, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            searchBarFrame: searchRect,
            recentEvents: [.appCrashed(appName: "Finder"), .contentDroppedToClipboard(kind: .image)]
        )
        XCTAssertEqual(brain.tick(world: tier1World, now: t(0)), .clipboardCaught(kind: .image))

        // After Tier 1 expires (~2.0s), Tier 2 event (still within 2.8s) surfaces over Tier 3
        let tier2Followup = WorldState(
            power: PowerState(percentage: 5, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            searchBarFrame: searchRect
        )
        XCTAssertEqual(brain.tick(world: tier2Followup, now: t(2.2)), .reactAppCrashed)

        // After Tier 2 expires (~2.8s), Tier 3 critical battery beats searchBar, CPU, and Tier 4
        let tier3Critical = WorldState(
            power: PowerState(percentage: 5, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            isDeepWorkTyping: true,
            isMusicPlaying: true,
            idleSeconds: 400,
            searchBarFrame: searchRect
        )
        XCTAssertEqual(brain.tick(world: tier3Critical, now: t(3.0)), .warnCriticalBattery(anchor: .batteryIcon))

        // Tier 4 ordering: nap (idle >= 300) > quietRespect > vibeToMusic > suggestBreak
        let napWorld = WorldState(
            isDeepWorkTyping: true,
            isMusicPlaying: true,
            idleSeconds: 300,
            continuousActiveSeconds: 6000
        )
        XCTAssertEqual(brain.tick(world: napWorld, now: t(5.0)), .nap)

        let deepWorkWorld = WorldState(
            isDeepWorkTyping: true,
            isMusicPlaying: true,
            idleSeconds: 10,
            continuousActiveSeconds: 6000
        )
        XCTAssertEqual(brain.tick(world: deepWorkWorld, now: t(6.0)), .quietRespect)

        let musicWorld = WorldState(
            isDeepWorkTyping: false,
            isMusicPlaying: true,
            idleSeconds: 10,
            continuousActiveSeconds: 6000
        )
        XCTAssertEqual(brain.tick(world: musicWorld, now: t(7.0)), .vibeToMusic)
    }

    func testTier1DirectUserInteractions() {
        let brain = makeBrain()
        let baseWorld = WorldState(mouseLocation: CGPoint(x: 420, y: 180))

        // Drop content onto companion -> clipboardCaught (~2.0s)
        XCTAssertEqual(
            brain.notifyUserInteraction(.contentDroppedToClipboard(kind: .file), world: baseWorld, now: t(0)),
            .clipboardCaught(kind: .file)
        )
        XCTAssertEqual(brain.tick(world: baseWorld, now: t(1.5)), .clipboardCaught(kind: .file))
        XCTAssertNotEqual(brain.tick(world: baseWorld, now: t(2.1)), .clipboardCaught(kind: .file))

        // Double click -> doubleClickReact (~2.0s)
        XCTAssertEqual(
            brain.notifyUserInteraction(.userDoubleClicked, world: baseWorld, now: t(3.0)),
            .doubleClickReact
        )
        XCTAssertEqual(brain.tick(world: baseWorld, now: t(4.5)), .doubleClickReact)
        XCTAssertNotEqual(brain.tick(world: baseWorld, now: t(5.1)), .doubleClickReact)

        // Hover linger -> teaseCursor(target:) (~1.8s)
        XCTAssertEqual(
            brain.notifyUserInteraction(.userHoverLingered, world: baseWorld, now: t(6.0)),
            .teaseCursor(target: CGPoint(x: 420, y: 180))
        )
        XCTAssertEqual(
            brain.tick(world: baseWorld, now: t(7.5)),
            .teaseCursor(target: CGPoint(x: 420, y: 180))
        )
        XCTAssertNotEqual(
            brain.tick(world: baseWorld, now: t(7.9)),
            .teaseCursor(target: CGPoint(x: 420, y: 180))
        )
    }

    // MARK: - Power & Battery (S1 - S4)

    func testBatteryLowAndCriticalAndDesktopMac() {
        let brain = makeBrain()

        // 20% unplugged is NOT low battery
        XCTAssertNotEqual(
            brain.tick(world: WorldState(power: PowerState(percentage: 20, isPluggedIn: false, hasBattery: true)), now: t(0)),
            .warnLowBattery(anchor: .batteryIcon)
        )

        // 19% unplugged -> warnLowBattery
        XCTAssertEqual(
            brain.tick(world: WorldState(power: PowerState(percentage: 19, isPluggedIn: false, hasBattery: true)), now: t(1)),
            .warnLowBattery(anchor: .batteryIcon)
        )

        // 9% unplugged -> warnCriticalBattery (beats low battery)
        XCTAssertEqual(
            brain.tick(world: WorldState(power: PowerState(percentage: 9, isPluggedIn: false, hasBattery: true)), now: t(2)),
            .warnCriticalBattery(anchor: .batteryIcon)
        )

        // 5% but plugged in -> no battery warning
        XCTAssertNotEqual(
            brain.tick(world: WorldState(power: PowerState(percentage: 5, isPluggedIn: true, hasBattery: true)), now: t(3)),
            .warnCriticalBattery(anchor: .batteryIcon)
        )

        // Desktop Mac without battery -> no battery warning
        XCTAssertNotEqual(
            brain.tick(world: WorldState(power: PowerState(percentage: 0, isPluggedIn: false, hasBattery: false)), now: t(4)),
            .warnCriticalBattery(anchor: .batteryIcon)
        )
    }

    func testChargerConnectedAndFullBattery45SecondCelebrationOncePerCycle() {
        let brain = makeBrain()

        // S3: Charger connected
        let pluggedIn = WorldState(
            power: PowerState(percentage: 15, isPluggedIn: true, isCharging: true, hasBattery: true),
            recentEvents: [.chargerConnected]
        )
        XCTAssertEqual(brain.tick(world: pluggedIn, now: t(0)), .relievedPowerConnected)

        // S4: Battery reaches 100% -> 45s celebration
        let fullWorld = WorldState(
            power: PowerState(percentage: 100, isPluggedIn: true, isCharging: false, hasBattery: true),
            recentEvents: [.batteryReachedFull]
        )
        XCTAssertEqual(brain.tick(world: fullWorld, now: t(5)), .celebrateFullEnergy)
        XCTAssertEqual(brain.tick(world: WorldState(power: PowerState(percentage: 100, isPluggedIn: true)), now: t(49.5)), .celebrateFullEnergy)

        // Expires after 45s
        XCTAssertNotEqual(brain.tick(world: WorldState(power: PowerState(percentage: 100, isPluggedIn: true)), now: t(50.1)), .celebrateFullEnergy)

        // Duplicate batteryReachedFull in the same full-charge cycle does NOT re-trigger
        XCTAssertNotEqual(brain.tick(world: fullWorld, now: t(60)), .celebrateFullEnergy)

        // After meaningful discharge (< 95%), recharging to 100% triggers a new cycle celebration
        _ = brain.tick(world: WorldState(power: PowerState(percentage: 88, isPluggedIn: false)), now: t(120))
        XCTAssertEqual(brain.tick(world: fullWorld, now: t(200)), .celebrateFullEnergy)
    }

    // MARK: - CPU, Thermals & Milestones (S5, S6, S8)

    func testHighCPUExertionThermalOverheatAndMilestoneRareHype() {
        let brain = makeBrain()

        // Below 8s sustained high CPU -> not highLoadExertion
        XCTAssertNotEqual(brain.tick(world: WorldState(sustainedHighCPUSeconds: 7.9), now: t(0)), .highLoadExertion)

        // >= 8s sustained high CPU -> highLoadExertion
        XCTAssertEqual(brain.tick(world: WorldState(sustainedHighCPUSeconds: 8.0), now: t(1)), .highLoadExertion)

        // Heavy task finished (< 25s) -> normal milestone
        let normalFinish = WorldState(
            sustainedHighCPUSeconds: 0,
            recentEvents: [.heavyTaskFinished(durationSeconds: 18)]
        )
        XCTAssertEqual(brain.tick(world: normalFinish, now: t(2)), .celebrateMilestone(rareHype: false))

        // Wait past debounce, then test huge session (>= 25s) -> rareHype = true
        let hugeFinish = WorldState(
            sustainedHighCPUSeconds: 0,
            recentEvents: [.heavyTaskFinished(durationSeconds: 25)]
        )
        XCTAssertEqual(brain.tick(world: hugeFinish, now: t(12)), .celebrateMilestone(rareHype: true))

        // S6: Thermal serious and critical -> overheated
        XCTAssertEqual(brain.tick(world: WorldState(thermal: .serious), now: t(20)), .overheated)
        XCTAssertEqual(brain.tick(world: WorldState(thermal: .critical), now: t(21)), .overheated)
        XCTAssertNotEqual(brain.tick(world: WorldState(thermal: .fair), now: t(22)), .overheated)
    }

    // MARK: - Connectivity, Activity & Rhythm (S11 - S20)

    func testConnectivityFilesMediaAndRhythmTriggers() {
        // S11: Deep work
        let focusBrain = makeBrain()
        XCTAssertEqual(focusBrain.tick(world: WorldState(isDeepWorkTyping: true), now: t(0)), .quietRespect)
        _ = focusBrain.tick(world: WorldState(isDeepWorkTyping: true), now: t(5))
        XCTAssertGreaterThan(focusBrain.drives.focusRespect, 0.85)

        // S12: Network lost periodic check + cooldown + reconnect reset
        let netBrain = makeBrain()
        XCTAssertEqual(netBrain.tick(world: WorldState(isWiFiConnected: false), now: t(0)), .networkLost(anchor: .wifiIcon))
        XCTAssertEqual(netBrain.tick(world: WorldState(isWiFiConnected: false), now: t(4)), .networkLost(anchor: .wifiIcon))
        // After 6s hold, cooldown lets companion do other things while still offline
        XCTAssertNotEqual(netBrain.tick(world: WorldState(isWiFiConnected: false), now: t(8)), .networkLost(anchor: .wifiIcon))
        // After 60s cooldown, checks Wi-Fi again cleanly
        XCTAssertEqual(netBrain.tick(world: WorldState(isWiFiConnected: false), now: t(61)), .networkLost(anchor: .wifiIcon))
        // Reconnecting clears offline state; disconnecting again notices immediately
        XCTAssertNotEqual(netBrain.tick(world: WorldState(isWiFiConnected: true), now: t(62)), .networkLost(anchor: .wifiIcon))
        XCTAssertEqual(netBrain.tick(world: WorldState(isWiFiConnected: false), now: t(63)), .networkLost(anchor: .wifiIcon))

        // S13, S14, S16, S17 discrete events
        let eventBrain = makeBrain()
        XCTAssertEqual(eventBrain.tick(world: WorldState(recentEvents: [.bluetoothAudioConnected(name: "Headphones")]), now: t(0)), .audioDeviceConnected)
        XCTAssertEqual(eventBrain.tick(world: WorldState(recentEvents: [.externalVolumeMounted(name: "SSD")]), now: t(5)), .externalDeviceMounted)
        XCTAssertEqual(eventBrain.tick(world: WorldState(recentEvents: [.newDownloadArrived(filename: "archive.zip")]), now: t(10)), .newDownloadArrived)
        XCTAssertEqual(eventBrain.tick(world: WorldState(recentEvents: [.trashEmptied]), now: t(15)), .celebrateCleanup)

        // S15: Music playing
        let musicBrain = makeBrain()
        XCTAssertEqual(musicBrain.tick(world: WorldState(isMusicPlaying: true), now: t(0)), .vibeToMusic)

        // S18: Idle >= 300s -> nap -> userReturnedFromAFK -> wakeStartled
        let afkBrain = makeBrain()
        XCTAssertEqual(afkBrain.tick(world: WorldState(idleSeconds: 300), now: t(0)), .nap)
        XCTAssertEqual(
            afkBrain.tick(world: WorldState(idleSeconds: 0, recentEvents: [.userReturnedFromAFK]), now: t(5)),
            .wakeStartled
        )

        // S19: Continuous active >= 5400s -> suggestBreak (~4s hold, 45m cooldown)
        let breakBrain = makeBrain()
        XCTAssertEqual(breakBrain.tick(world: WorldState(continuousActiveSeconds: 5400), now: t(0)), .suggestBreak)
        XCTAssertNotEqual(breakBrain.tick(world: WorldState(continuousActiveSeconds: 6000), now: t(10)), .suggestBreak)
        XCTAssertEqual(breakBrain.tick(world: WorldState(continuousActiveSeconds: 8200), now: t(2705)), .suggestBreak)
    }

    func testLateNightBoostsSleepinessTriggersMoodAndRespectsActiveGuard() {
        let brain = makeBrain()
        let activeNightWorld = WorldState(idleSeconds: 60, currentHour: 2)

        // Initial night mood trigger (3.2s hold)
        XCTAssertEqual(brain.tick(world: activeNightWorld, now: t(0)), .sleepyNightMood)
        XCTAssertEqual(brain.tick(world: activeNightWorld, now: t(3.1)), .sleepyNightMood)

        // Cooldown (1200s) suppresses immediate repeat of sleepyNightMood
        XCTAssertNotEqual(brain.tick(world: activeNightWorld, now: t(3.5)), .sleepyNightMood)

        // While user is active (idleSeconds < 120), NEVER naps even late at night
        for step in stride(from: 30.0, through: 300.0, by: 15.0) {
            XCTAssertNotEqual(brain.tick(world: activeNightWorld, now: t(step)), .nap)
        }

        // Once user is idle >= 120s at late night, elevated sleepiness allows autonomous nap
        let idleNightWorld = WorldState(idleSeconds: 150, currentHour: 2)
        var sawAutonomousNap = false
        for step in stride(from: 315.0, through: 540.0, by: 10.0) {
            if brain.tick(world: idleNightWorld, now: t(step)) == .nap {
                sawAutonomousNap = true
                break
            }
        }
        XCTAssertGreaterThan(brain.drives.sleepiness, 0.55)
        XCTAssertTrue(sawAutonomousNap)

        // Still on 1200s cooldown at t(910), then ready again after 20 min (1200s)
        XCTAssertNotEqual(brain.tick(world: activeNightWorld, now: t(910)), .sleepyNightMood)
        XCTAssertEqual(brain.tick(world: activeNightWorld, now: t(1205)), .sleepyNightMood)
    }

    // MARK: - Signature macOS Native Superpowers (S21 - S29)

    func testNotchPeekAndSearchBarPerchS21AndS23() {
        // S21: Notch present leads Tier 5 to emit .peekFromNotch
        let notchBrain = makeBrain()
        let notchScreen = ScreenGeometry(
            notchRect: CGRect(x: 615, y: 868, width: 210, height: 32)
        )
        let notchWorld = WorldState(screen: notchScreen)

        var sawNotchPeek = false
        for sec in stride(from: 0.0, through: 180.0, by: 4.0) {
            if notchBrain.tick(world: notchWorld, now: t(sec)) == .peekFromNotch {
                sawNotchPeek = true
                break
            }
        }
        XCTAssertTrue(sawNotchPeek)

        // S23: Search bar perch
        let searchFrame = CGRect(x: 370, y: 520, width: 700, height: 54)
        let searchBrain = makeBrain()
        XCTAssertEqual(
            searchBrain.tick(world: WorldState(searchBarFrame: searchFrame), now: t(0)),
            .perchOnSearchBar(searchFrame)
        )
    }

    func testVolumeLoudMuteThemeCrashWakePhotobombCapsLockAndRemoteClipboardS22ToS29() {
        // S22: Remote clipboard
        let remoteBrain = makeBrain()
        XCTAssertEqual(
            remoteBrain.tick(world: WorldState(recentEvents: [.remoteClipboardSynced]), now: t(0)),
            .remoteClipboardCaught
        )

        // S24: Loud volume (>= 0.90 & not muted) holds ~4s then respects 45s cooldown even if volume stays high
        let volBrain = makeBrain()
        XCTAssertEqual(volBrain.tick(world: WorldState(outputVolume: 0.92, isMuted: false), now: t(0)), .reactVolumeLoud)
        XCTAssertEqual(volBrain.tick(world: WorldState(outputVolume: 0.95, isMuted: false), now: t(3.0)), .reactVolumeLoud)
        XCTAssertNotEqual(volBrain.tick(world: WorldState(outputVolume: 0.95, isMuted: false), now: t(4.5)), .reactVolumeLoud)
        XCTAssertEqual(volBrain.tick(world: WorldState(outputVolume: 0.95, isMuted: false), now: t(46.0)), .reactVolumeLoud)

        // S24: Mute transition false -> true (only on transition, not when booted already muted)
        let muteBootBrain = makeBrain()
        XCTAssertNotEqual(muteBootBrain.tick(world: WorldState(outputVolume: 0.95, isMuted: true), now: t(0)), .reactVolumeMuted)

        let muteTransitionBrain = makeBrain()
        _ = muteTransitionBrain.tick(world: WorldState(outputVolume: 0.5, isMuted: false), now: t(0))
        XCTAssertEqual(muteTransitionBrain.tick(world: WorldState(outputVolume: 0.5, isMuted: true), now: t(1)), .reactVolumeMuted)
        XCTAssertEqual(muteTransitionBrain.tick(world: WorldState(outputVolume: 0.5, isMuted: true), now: t(2.5)), .reactVolumeMuted)
        XCTAssertNotEqual(muteTransitionBrain.tick(world: WorldState(outputVolume: 0.5, isMuted: true), now: t(4.0)), .reactVolumeMuted)

        // S25: Theme flash Light & Dark
        let themeBrain = makeBrain()
        XCTAssertEqual(
            themeBrain.tick(world: WorldState(recentEvents: [.themeChanged(isLight: true)]), now: t(0)),
            .reactThemeFlash(isLight: true)
        )
        XCTAssertEqual(
            themeBrain.tick(world: WorldState(recentEvents: [.themeChanged(isLight: false)]), now: t(1)),
            .reactThemeFlash(isLight: false)
        )

        // S26: App crash
        let crashBrain = makeBrain()
        XCTAssertEqual(
            crashBrain.tick(world: WorldState(recentEvents: [.appCrashed(appName: "Preview")]), now: t(0)),
            .reactAppCrashed
        )

        // S27: System wake greeting (early morning < 7 vs day >= 7)
        let wakeBrain = makeBrain()
        XCTAssertEqual(
            wakeBrain.tick(world: WorldState(recentEvents: [.systemWokeUp(hour: 5)]), now: t(0)),
            .greetWakeUp(isEarlyMorning: true)
        )
        XCTAssertEqual(
            wakeBrain.tick(world: WorldState(recentEvents: [.systemWokeUp(hour: 7)]), now: t(6)),
            .greetWakeUp(isEarlyMorning: false)
        )

        // S28: Screenshot photobomb
        let shotBrain = makeBrain()
        XCTAssertEqual(
            shotBrain.tick(world: WorldState(recentEvents: [.screenshotTaken]), now: t(0)),
            .photobombPose
        )

        // S29: Caps Lock yelling (>= 0.8s) with 25s cooldown
        let capsBrain = makeBrain()
        XCTAssertNotEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 0.79), now: t(0)),
            .reactCapsLockYelling
        )
        XCTAssertEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 0.8), now: t(1)),
            .reactCapsLockYelling
        )
        XCTAssertNotEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 10.0), now: t(6)),
            .reactCapsLockYelling
        )
        XCTAssertEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 30.0), now: t(26.5)),
            .reactCapsLockYelling
        )
    }

    // MARK: - Anti-Spam Cooldowns & Autonomous Variety

    func testAntiSpamCooldownsForHoverAndDownloads() {
        let brain = makeBrain()
        let world = WorldState(mouseLocation: CGPoint(x: 250, y: 150))

        // Hover tease has 4.5s cooldown so re-hovering feels snappy
        XCTAssertNotNil(brain.notifyUserInteraction(.userHoverLingered, world: world, now: t(0)))
        XCTAssertNil(brain.notifyUserInteraction(.userHoverLingered, world: world, now: t(3.5)))
        XCTAssertNotNil(brain.notifyUserInteraction(.userHoverLingered, world: world, now: t(4.6)))

        // Downloads burst anti-spam cooldown (12s)
        XCTAssertEqual(
            brain.tick(world: WorldState(recentEvents: [.newDownloadArrived(filename: "1.png")]), now: t(20)),
            .newDownloadArrived
        )
        // Burst download 4s later (after 2.5s hold) is suppressed by cooldown
        XCTAssertNotEqual(
            brain.tick(world: WorldState(recentEvents: [.newDownloadArrived(filename: "2.png")]), now: t(24)),
            .newDownloadArrived
        )
        // Download after cooldown fires normally
        XCTAssertEqual(
            brain.tick(world: WorldState(recentEvents: [.newDownloadArrived(filename: "3.png")]), now: t(33)),
            .newDownloadArrived
        )
    }

    func testAutonomousWalkPlayableFrameClampingAndFrontmostWindowPerchOnly() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 100, y: 60, width: 1000, height: 700),
            playableFrame: CGRect(x: 140, y: 80, width: 920, height: 660)
        )
        let frontmostWindow = WindowInfo(
            windowID: 101,
            ownerName: "Editor",
            appKitFrame: CGRect(x: 160, y: 120, width: 420, height: 380),
            isFrontmost: true
        )
        let backgroundWindow = WindowInfo(
            windowID: 102,
            ownerName: "Browser",
            appKitFrame: CGRect(x: 620, y: 150, width: 420, height: 380),
            isFrontmost: false
        )

        let brain = makeBrain(
            weights: PersonalityWeights(energyDecayRate: 0.8, curiosityBias: 1.6, playfulnessBias: 1.4, napBias: 0.5),
            seed: 99
        )

        let world = WorldState(screen: screen, windows: [frontmostWindow, backgroundWindow])
        var perchedIDs: Set<UInt32> = []
        var traversalCount = 0

        for sec in stride(from: 0.0, through: 160.0, by: 2.0) {
            let intent = brain.tick(world: world, now: t(sec))
            switch intent {
            case .walkTo(let x), .strollTo(let x), .sprintTo(let x):
                traversalCount += 1
                XCTAssertGreaterThanOrEqual(x, screen.playableFrame.minX)
                XCTAssertLessThanOrEqual(x, screen.playableFrame.maxX)
            case .perchOnWindow(let win):
                perchedIDs.insert(win.windowID)
            default:
                break
            }
        }

        XCTAssertGreaterThan(traversalCount, 0)
        XCTAssertEqual(perchedIDs, Set([101]), "Should ONLY perch on frontmost non-maximized window, never background windows")
    }

    func testVanishedWindowInvalidatesPerchImmediately() {
        let brain = makeBrain(
            weights: PersonalityWeights(curiosityBias: 2.5, playfulnessBias: 0.5, napBias: 0.1),
            drives: BrainDrives(energy: 0.9, curiosity: 0.95, playfulness: 0.4, focusRespect: 0.1, sleepiness: 0.05),
            seed: 7
        )
        let win = WindowInfo(
            windowID: 555,
            ownerName: "Notes",
            appKitFrame: CGRect(x: 200, y: 140, width: 500, height: 420),
            isFrontmost: true
        )

        var perched = false
        var perchTime: TimeInterval = 0
        for sec in stride(from: 0.0, through: 60.0, by: 2.0) {
            if case .perchOnWindow(let chosen) = brain.tick(world: WorldState(windows: [win]), now: t(sec)) {
                XCTAssertEqual(chosen.windowID, 555)
                perched = true
                perchTime = sec
                break
            }
        }
        XCTAssertTrue(perched)

        // Close window immediately -> brain must stop perching on vanished window
        let nextIntent = brain.tick(world: WorldState(windows: []), now: t(perchTime + 0.5))
        if case .perchOnWindow = nextIntent {
            XCTFail("Expected brain to abandon vanished window perch")
        }
    }

    // MARK: - PersonalityWeights Pluggability & Drive Clamping

    func testCustomPersonalityWeightsReshapeDrivesAndBehavior() {
        let explorerWeights = PersonalityWeights(
            energyDecayRate: 0.4,
            curiosityBias: 2.6,
            playfulnessBias: 2.2,
            napBias: 0.2
        )
        let sleepyWeights = PersonalityWeights(
            energyDecayRate: 2.4,
            curiosityBias: 0.2,
            playfulnessBias: 0.2,
            napBias: 2.8
        )

        let explorerBrain = makeBrain(weights: explorerWeights, seed: 123)
        let sleepyBrain = makeBrain(weights: sleepyWeights, seed: 123)

        let win = WindowInfo(
            windowID: 88,
            ownerName: "Terminal",
            appKitFrame: CGRect(x: 300, y: 160, width: 640, height: 420),
            isFrontmost: true
        )
        let environment = WorldState(
            screen: ScreenGeometry(notchRect: CGRect(x: 615, y: 868, width: 210, height: 32)),
            power: PowerState(percentage: 45, isPluggedIn: false, hasBattery: true),
            idleSeconds: 180,
            windows: [win]
        )

        var explorerActiveCount = 0
        var sleepyRestCount = 0

        for step in stride(from: 0.0, through: 180.0, by: 5.0) {
            let eIntent = explorerBrain.tick(world: environment, now: t(step))
            let sIntent = sleepyBrain.tick(world: environment, now: t(step))

            switch eIntent {
            case .perchOnWindow, .peekFromNotch, .walkTo, .strollTo, .sprintTo, .playfulEmote:
                explorerActiveCount += 1
            default:
                break
            }

            switch sIntent {
            case .nap, .idleSit:
                sleepyRestCount += 1
            default:
                break
            }
        }

        XCTAssertGreaterThan(explorerBrain.drives.curiosity, sleepyBrain.drives.curiosity)
        XCTAssertGreaterThan(explorerBrain.drives.energy, sleepyBrain.drives.energy)
        XCTAssertGreaterThan(sleepyBrain.drives.sleepiness, explorerBrain.drives.sleepiness)
        XCTAssertGreaterThan(explorerActiveCount, 0)
        XCTAssertGreaterThan(sleepyRestCount, explorerActiveCount == 0 ? 0 : 1)

        // Verify hot-swapping characterWeights dynamically updates subsequent drive adaptation
        explorerBrain.characterWeights = sleepyWeights
        let initialSleepiness = explorerBrain.drives.sleepiness
        _ = explorerBrain.tick(world: WorldState(idleSeconds: 200, currentHour: 3), now: t(220))
        XCTAssertGreaterThan(explorerBrain.drives.sleepiness, initialSleepiness)
    }

    func testBrainDrivesAlwaysClampedZeroToOne() {
        var drives = BrainDrives(
            energy: 2.5,
            curiosity: -1.0,
            playfulness: .nan,
            focusRespect: .infinity,
            sleepiness: -0.3
        )
        XCTAssertEqual(drives.energy, 1.0)
        XCTAssertEqual(drives.curiosity, 0.0)
        XCTAssertGreaterThanOrEqual(drives.playfulness, 0.0)
        XCTAssertLessThanOrEqual(drives.playfulness, 1.0)
        XCTAssertGreaterThanOrEqual(drives.focusRespect, 0.0)
        XCTAssertLessThanOrEqual(drives.focusRespect, 1.0)
        XCTAssertEqual(drives.sleepiness, 0.0)

        let extremeWeights = PersonalityWeights(
            energyDecayRate: 100.0,
            curiosityBias: 100.0,
            playfulnessBias: -5.0,
            napBias: 100.0
        )
        let extremeWorld = WorldState(
            power: PowerState(percentage: 1, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 60,
            thermal: .critical,
            isDeepWorkTyping: true,
            idleSeconds: 5000,
            currentHour: 3,
            recentEvents: [.batteryReachedFull, .heavyTaskFinished(durationSeconds: 100), .userReturnedFromAFK]
        )
        drives.update(from: extremeWorld, deltaTime: 10_000, weights: extremeWeights)

        for value in [drives.energy, drives.curiosity, drives.playfulness, drives.focusRespect, drives.sleepiness] {
            XCTAssertTrue(value.isFinite)
            XCTAssertGreaterThanOrEqual(value, 0.0)
            XCTAssertLessThanOrEqual(value, 1.0)
        }
    }

    // MARK: - v2 Regression & Behavioral Tests

    func testNeverNapsAt3AMWhileUserActiveStillNapsAt300s() {
        let brain = makeBrain(
            weights: PersonalityWeights(energyDecayRate: 1.5, curiosityBias: 0.5, playfulnessBias: 0.5, napBias: 2.5),
            drives: BrainDrives(energy: 0.25, curiosity: 0.3, playfulness: 0.2, focusRespect: 0.2, sleepiness: 0.95),
            seed: 17
        )

        // At 3 AM with active user (idleSeconds < 120), sleepyNightMood may fire once for 3.2s,
        // but .nap MUST NEVER be returned across any number of ticks.
        for step in stride(from: 0.0, through: 240.0, by: 4.0) {
            let active3AM = WorldState(idleSeconds: step.truncatingRemainder(dividingBy: 110.0), currentHour: 3)
            let intent = brain.tick(world: active3AM, now: t(step))
            XCTAssertNotEqual(intent, .nap, "Companion must NEVER nap while user is active (idleSeconds < 120) even at 3 AM")
        }

        // At idleSeconds >= 300 (even during afternoon), Tier 4 .nap triggers immediately.
        let afkDay = WorldState(idleSeconds: 300.0, currentHour: 14)
        XCTAssertEqual(brain.tick(world: afkDay, now: t(300)), .nap)
    }

    func testSuitablePerchRejectsBackgroundAndMaximizedWindowsAcceptsFrontmostNonMaximized() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805),
            playableFrame: CGRect(x: 0, y: 70, width: 1440, height: 805)
        )

        // Case 1: Only a background window exists (even if ideally sized) -> never perches
        let bgOnly = WindowInfo(
            windowID: 1,
            ownerName: "BackgroundApp",
            appKitFrame: CGRect(x: 200, y: 160, width: 500, height: 350),
            isFrontmost: false
        )
        let bgBrain = makeBrain(
            weights: PersonalityWeights(curiosityBias: 2.8, playfulnessBias: 0.5, napBias: 0.1),
            drives: BrainDrives(energy: 0.9, curiosity: 0.95, playfulness: 0.4, focusRespect: 0.1, sleepiness: 0.05),
            seed: 11
        )
        for sec in stride(from: 0.0, through: 80.0, by: 3.0) {
            if case .perchOnWindow = bgBrain.tick(world: WorldState(screen: screen, windows: [bgOnly]), now: t(sec)) {
                XCTFail("Must never perch on a background window")
            }
        }

        // Case 2: Maximized frontmost window (maxY > playableFrame.maxY - 56 = 819) -> rejected
        let maximizedFrontmost = WindowInfo(
            windowID: 2,
            ownerName: "Safari",
            appKitFrame: CGRect(x: 0, y: 70, width: 1440, height: 805), // maxY = 875 > 819
            isFrontmost: true
        )
        for sec in stride(from: 90.0, through: 170.0, by: 3.0) {
            if case .perchOnWindow = bgBrain.tick(
                world: WorldState(screen: screen, windows: [maximizedFrontmost, bgOnly]),
                now: t(sec)
            ) {
                XCTFail("Must never perch on maximized frontmost window or fall back to background window")
            }
        }

        // Case 3: Non-maximized frontmost window (maxY = 600 <= 819, width >= 260, height >= 140) -> accepted
        let validFrontmost = WindowInfo(
            windowID: 3,
            ownerName: "Notes",
            appKitFrame: CGRect(x: 250, y: 200, width: 500, height: 400), // maxY = 600
            isFrontmost: true
        )
        var perchedValid = false
        var perchAt: TimeInterval = 0
        for sec in stride(from: 180.0, through: 300.0, by: 3.0) {
            if case .perchOnWindow(let win) = bgBrain.tick(
                world: WorldState(screen: screen, windows: [validFrontmost, bgOnly]),
                now: t(sec)
            ) {
                XCTAssertEqual(win.windowID, 3)
                perchedValid = true
                perchAt = sec
                break
            }
        }
        XCTAssertTrue(perchedValid, "Should perch on frontmost non-maximized window")

        // Maximizing that window mid-dwell immediately invalidates the perch
        let nowMaximized = WindowInfo(
            windowID: 3,
            ownerName: "Notes",
            appKitFrame: CGRect(x: 0, y: 70, width: 1440, height: 780), // maxY = 850 > 819
            isFrontmost: true
        )
        let afterMaximize = bgBrain.tick(world: WorldState(screen: screen, windows: [nowMaximized]), now: t(perchAt + 0.5))
        if case .perchOnWindow = afterMaximize {
            XCTFail("Expected perch to be invalidated immediately when frontmost window becomes maximized")
        }
    }

    func testDragThrownAndThrowSettledZeroDelayContinuation() {
        let brain = makeBrain(seed: 55)
        let world = WorldState()

        // Drag start -> .dangling
        XCTAssertEqual(brain.notifyUserInteraction(.userDragStarted, world: world, now: t(0)), .dangling)
        XCTAssertTrue(brain.isDragging)
        XCTAssertFalse(brain.isThrown)

        // Drag end -> .thrown
        XCTAssertEqual(
            brain.notifyUserInteraction(.userDragEnded(position: CGPoint(x: 400, y: 300)), world: world, now: t(1)),
            .thrown
        )
        XCTAssertFalse(brain.isDragging)
        XCTAssertTrue(brain.isThrown)
        XCTAssertEqual(brain.tick(world: world, now: t(1.5)), .thrown)

        // throwSettled -> immediately yields non-.thrown, non-.dangling continuation intent with zero delay
        let continuation = brain.notifyUserInteraction(
            .throwSettled(position: CGPoint(x: 520, y: 70)),
            world: world,
            now: t(1.8)
        )
        XCTAssertNotNil(continuation)
        XCTAssertNotEqual(continuation, .thrown)
        XCTAssertNotEqual(continuation, .dangling)
        XCTAssertFalse(brain.isThrown)

        // Safety timeout: if throwSettled never arrives within 4.0s, isThrown clears automatically
        _ = brain.notifyUserInteraction(.userDragStarted, world: world, now: t(10))
        XCTAssertEqual(brain.notifyUserInteraction(.userDragEnded(position: CGPoint(x: 400, y: 300)), world: world, now: t(11)), .thrown)
        XCTAssertEqual(brain.tick(world: world, now: t(14.9)), .thrown)
        let afterTimeout = brain.tick(world: world, now: t(15.0))
        XCTAssertNotEqual(afterTimeout, .thrown)
        XCTAssertFalse(brain.isThrown)
    }

    func testCapsLockResponsiveAt0_8SecondsWith25sCooldown() {
        let brain = makeBrain()

        XCTAssertNotEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 0.79), now: t(0)),
            .reactCapsLockYelling
        )
        XCTAssertEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 0.8), now: t(1)),
            .reactCapsLockYelling
        )
        // Holds for 3.2s
        XCTAssertEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 4.0), now: t(4.1)),
            .reactCapsLockYelling
        )
        // Expires after 3.2s and stays suppressed during 25s cooldown
        XCTAssertNotEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 10.0), now: t(4.3)),
            .reactCapsLockYelling
        )
        XCTAssertNotEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 24.0), now: t(25.9)),
            .reactCapsLockYelling
        )
        // Ready again after 25s cooldown
        XCTAssertEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 26.0), now: t(26.1)),
            .reactCapsLockYelling
        )
    }

    func testCapsLockToggleOffClearsCooldownAndReactsImmediatelyOnNextEnable() {
        let brain = makeBrain()

        // Initial Caps Lock yelling trigger at t(0)
        XCTAssertEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 0.8), now: t(0)),
            .reactCapsLockYelling
        )
        XCTAssertEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 1.8), now: t(1)),
            .reactCapsLockYelling
        )

        // Toggling Caps Lock OFF immediately clears both active override and 25s cooldown
        let offIntent = brain.tick(world: WorldState(isCapsLockOn: false, capsLockTypingSeconds: 0.0), now: t(2))
        XCTAssertNotEqual(offIntent, .reactCapsLockYelling)

        // Turning Caps Lock back ON well inside the 25s cooldown triggers immediately at >= 0.8s
        XCTAssertEqual(
            brain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 0.8), now: t(3)),
            .reactCapsLockYelling
        )
    }

    func testCleanTransitionsOutOfSearchBarPerchAndNotchPeek() {
        let brain = makeBrain(
            weights: PersonalityWeights(curiosityBias: 2.2, playfulnessBias: 1.6, napBias: 0.2),
            drives: BrainDrives(energy: 0.85, curiosity: 0.90, playfulness: 0.80, focusRespect: 0.1, sleepiness: 0.1),
            seed: 42
        )
        let searchFrame = CGRect(x: 370, y: 520, width: 700, height: 54)
        let notchScreen = ScreenGeometry(
            notchRect: CGRect(x: 615, y: 868, width: 210, height: 32)
        )

        // Enter search bar perch -> exit cleanly as soon as searchBarFrame disappears
        XCTAssertEqual(
            brain.tick(world: WorldState(screen: notchScreen, searchBarFrame: searchFrame), now: t(0)),
            .perchOnSearchBar(searchFrame)
        )
        let afterSearchBar = brain.tick(world: WorldState(screen: notchScreen, searchBarFrame: nil), now: t(1))
        if case .perchOnSearchBar = afterSearchBar {
            XCTFail("Expected clean transition out of .perchOnSearchBar once searchBarFrame is nil")
        }

        // Enter .peekFromNotch -> verify it transitions cleanly out after dwell expires (max 6.5s)
        var notchStartTime: TimeInterval?
        for sec in stride(from: 2.0, through: 120.0, by: 2.0) {
            if brain.tick(world: WorldState(screen: notchScreen), now: t(sec)) == .peekFromNotch {
                notchStartTime = sec
                break
            }
        }
        guard let start = notchStartTime else {
            XCTFail("Expected .peekFromNotch to occur")
            return
        }
        let afterNotchDwell = brain.tick(world: WorldState(screen: notchScreen), now: t(start + 7.0))
        XCTAssertNotEqual(afterNotchDwell, .peekFromNotch, "Expected clean transition out of .peekFromNotch after dwell")
    }

    func testSoftmaxAutonomousVarietyProducesDiverseLivelyIntents() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805),
            playableFrame: CGRect(x: 40, y: 70, width: 1360, height: 780),
            notchRect: CGRect(x: 615, y: 868, width: 210, height: 32)
        )
        let frontmostWindow = WindowInfo(
            windowID: 77,
            ownerName: "Xcode",
            appKitFrame: CGRect(x: 200, y: 150, width: 700, height: 480),
            isFrontmost: true
        )
        let world = WorldState(screen: screen, windows: [frontmostWindow])

        let brain = makeBrain(
            weights: PersonalityWeights(energyDecayRate: 0.8, curiosityBias: 1.2, playfulnessBias: 1.2, napBias: 0.4),
            drives: BrainDrives(energy: 0.85, curiosity: 0.70, playfulness: 0.75, focusRespect: 0.2, sleepiness: 0.1),
            seed: 2026
        )

        var observedCategories: Set<BehaviorCategory> = []
        var idleCount = 0
        var totalTicks = 0

        for sec in stride(from: 0.0, through: 360.0, by: 5.0) {
            totalTicks += 1
            let intent = brain.tick(world: world, now: t(sec))
            observedCategories.insert(intent.behaviorCategory)
            if case .idleSit = intent {
                idleCount += 1
            }
            switch intent {
            case .strollTo(let x), .sprintTo(let x), .walkTo(let x):
                XCTAssertGreaterThanOrEqual(x, screen.playableFrame.minX)
                XCTAssertLessThanOrEqual(x, screen.playableFrame.maxX)
            default:
                break
            }
        }

        XCTAssertGreaterThanOrEqual(
            observedCategories.count,
            4,
            "Softmax sampling should produce at least 4 distinct lively intent categories; got \(observedCategories)"
        )
        XCTAssertLessThan(idleCount, totalTicks / 3, "Companion should not sit idle excessively")
    }

    func testWindowPerchAcceptsVisibleUnoccludedSideBySideWindowAndRejectsOccluded() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805),
            playableFrame: CGRect(x: 0, y: 70, width: 1440, height: 805)
        )
        // Frontmost window is maximized (unperchable itself), leaving a side-by-side non-frontmost
        // window whose top edge IS visible (isTopEdgeVisible: true) and a third hidden window
        // whose top edge is completely occluded (isTopEdgeVisible: false).
        let visibleSideWindow = WindowInfo(
            windowID: 101,
            ownerName: "Notes",
            appKitFrame: CGRect(x: 820, y: 180, width: 520, height: 420),
            isFrontmost: false,
            isTopEdgeVisible: true,
            visibleTopSpanMinX: 836,
            visibleTopSpanMaxX: 1324
        )
        let occludedBackgroundWindow = WindowInfo(
            windowID: 102,
            ownerName: "Terminal",
            appKitFrame: CGRect(x: 120, y: 160, width: 600, height: 460),
            isFrontmost: false,
            isTopEdgeVisible: false
        )

        let brain = makeBrain(
            weights: PersonalityWeights(
                curiosityBias: 3.0,
                playfulnessBias: 0.6,
                napBias: 0.1,
                acrobaticsBias: 1.2,
                impulsivenessBias: 1.0
            ),
            drives: BrainDrives(energy: 0.9, curiosity: 0.95, playfulness: 0.5, focusRespect: 0.05, sleepiness: 0.05),
            seed: 77
        )

        var perchedOnVisibleSide = false
        for sec in stride(from: 0.0, through: 240.0, by: 3.0) {
            let intent = brain.tick(
                world: WorldState(screen: screen, windows: [occludedBackgroundWindow, visibleSideWindow]),
                now: t(sec)
            )
            if case .perchOnWindow(let win) = intent {
                XCTAssertNotEqual(win.windowID, occludedBackgroundWindow.windowID, "Must never perch on occluded background window")
                if win.windowID == visibleSideWindow.windowID {
                    perchedOnVisibleSide = true
                }
            }
        }
        XCTAssertTrue(perchedOnVisibleSide, "Should perch on visible non-occluded side-by-side window")
    }

    func testAutonomousRepertoireIncludesWallParkourMenuBarHangAndRubberHops() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 40, width: 1512, height: 904),
            playableFrame: CGRect(x: 10, y: 40, width: 1492, height: 904),
            notchRect: CGRect(x: 652, y: 944, width: 208, height: 38),
            batteryAnchorX: 1400,
            wifiAnchorX: 1365,
            menuBarHeight: 38,
            isMenuBarVisible: true
        )
        let world = WorldState(screen: screen)
        let brain = makeBrain(
            weights: PersonalityWeights(
                energyDecayRate: 0.75,
                curiosityBias: 1.45,
                playfulnessBias: 1.65,
                napBias: 0.85,
                acrobaticsBias: 1.75,
                impulsivenessBias: 1.55
            ),
            drives: BrainDrives(energy: 0.92, curiosity: 0.82, playfulness: 0.90, focusRespect: 0.10, sleepiness: 0.05),
            seed: 909
        )

        var observed: Set<BehaviorCategory> = []
        for sec in stride(from: 0.0, through: 900.0, by: 2.5) {
            let intent = brain.tick(world: world, now: t(sec))
            observed.insert(intent.behaviorCategory)
        }

        let expectedV4: [BehaviorCategory] = [
            .wallJumpBounce,
            .wallClimb,
            .wallCling,
            .menuBarHangPlay,
            .acrobaticHop,
            .signatureFlourish
        ]
        for category in expectedV4 {
            XCTAssertTrue(observed.contains(category), "Expected autonomous v5 repertoire to include \(category); observed=\(observed)")
        }
    }

    func testUserHoveringNearbyHoldsAutonomousIntentSteady() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 822),
            playableFrame: CGRect(x: 0, y: 40, width: 1440, height: 822),
            notchRect: CGRect(x: 616, y: 862, width: 208, height: 38),
            isMenuBarVisible: true
        )
        let world = WorldState(screen: screen)
        let brain = makeBrain(
            weights: PersonalityWeights(acrobaticsBias: 2.0, impulsivenessBias: 2.0),
            drives: BrainDrives(energy: 0.95, curiosity: 0.9, playfulness: 0.9, focusRespect: 0.05, sleepiness: 0.05),
            seed: 314
        )

        // Start a hover hold before autonomous movement runs off to the menu bar or walls
        brain.isUserHoveringNearby = true
        for sec in stride(from: 0.0, through: 15.0, by: 1.0) {
            let intent = brain.tick(world: world, now: t(sec))
            switch intent {
            case .wallJumpBounce, .wallClimb, .wallCling, .menuBarHangPlay, .peekFromNotch, .perchOnWindow, .peekFromWindowEdge:
                XCTFail("While user is hovering nearby, companion must not leap away to \(intent)")
            default:
                break
            }
        }
    }

    func testFastCursorApproachTriggersDodgeCursorWithCooldown() {
        let brain = makeBrain(
            weights: PersonalityWeights(playfulnessBias: 1.65, impulsivenessBias: 1.5),
            drives: BrainDrives(energy: 0.9, curiosity: 0.7, playfulness: 0.8, focusRespect: 0.1, sleepiness: 0.1),
            seed: 42
        )
        let world = WorldState(mouseLocation: CGPoint(x: 420, y: 120))

        let dodge = brain.notifyUserInteraction(.userCursorApproachedFast, world: world, now: t(0))
        XCTAssertEqual(dodge, .dodgeCursor(awayFrom: CGPoint(x: 420, y: 120)))
        XCTAssertEqual(brain.tick(world: world, now: t(0.5)), .dodgeCursor(awayFrom: CGPoint(x: 420, y: 120)))

        // Expires after 0.95s and stays suppressed within 5.5s cooldown
        XCTAssertNotEqual(brain.tick(world: world, now: t(1.1)), .dodgeCursor(awayFrom: CGPoint(x: 420, y: 120)))
        XCTAssertNil(brain.notifyUserInteraction(.userCursorApproachedFast, world: world, now: t(3.0)))

        // Ready again after 5.5s cooldown
        XCTAssertEqual(
            brain.notifyUserInteraction(.userCursorApproachedFast, world: world, now: t(6.0)),
            .dodgeCursor(awayFrom: CGPoint(x: 420, y: 120))
        )
    }

    func testWindowEdgePeekAndMultiMonitorRoaming() {
        let primary = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 825),
            playableFrame: CGRect(x: 0, y: 40, width: 1440, height: 825)
        )
        let secondary = ScreenGeometry(
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1440, y: 40, width: 1920, height: 1015),
            playableFrame: CGRect(x: 1440, y: 40, width: 1920, height: 1015)
        )
        let edgeWindow = WindowInfo(
            windowID: 501,
            ownerName: "Notes",
            appKitFrame: CGRect(x: 240, y: 180, width: 520, height: 420),
            isFrontmost: true,
            isTopEdgeVisible: false,
            isLeftEdgeVisible: true,
            isRightEdgeVisible: true
        )
        let world = WorldState(
            screen: primary,
            allScreens: [primary, secondary],
            windows: [edgeWindow]
        )

        let brain = makeBrain(
            weights: PersonalityWeights(curiosityBias: 2.0, playfulnessBias: 1.5, acrobaticsBias: 1.5, impulsivenessBias: 1.5),
            drives: BrainDrives(energy: 0.9, curiosity: 0.9, playfulness: 0.85, focusRespect: 0.05, sleepiness: 0.05),
            seed: 515
        )

        var sawEdgePeek = false
        var sawSecondaryScreenTarget = false
        for sec in stride(from: 0.0, through: 700.0, by: 2.5) {
            let intent = brain.tick(world: world, now: t(sec))
            switch intent {
            case .peekFromWindowEdge(let win, _):
                XCTAssertEqual(win.windowID, edgeWindow.windowID)
                sawEdgePeek = true
            case .walkTo(let x), .strollTo(let x), .sprintTo(let x), .acrobaticHop(let x):
                if x > primary.frame.maxX {
                    sawSecondaryScreenTarget = true
                }
            default:
                break
            }
        }
        XCTAssertTrue(sawEdgePeek, "Brain should select .peekFromWindowEdge for windows with visible side edges")
        XCTAssertTrue(sawSecondaryScreenTarget, "Brain should roam onto connected secondary monitors")
    }
}
