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
            recentEvents: [.userDragStarted, .contentDroppedToClipboard, .batteryReachedFull]
        )

        XCTAssertEqual(brain.tick(world: world, now: t(0)), .stealthHide)
        XCTAssertNil(brain.notifyUserInteraction(.userDoubleClicked, world: world, now: t(0.5)))
        XCTAssertNil(brain.notifyUserInteraction(.contentDroppedToClipboard, world: world, now: t(0.6)))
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

        // Ending drag restores lower-tier reactions
        XCTAssertNil(brain.notifyUserInteraction(.userDragEnded(position: CGPoint(x: 300, y: 100)), world: urgent, now: t(1.5)))
        // After drop, lower tiers resume cleanly
        let afterDrop = WorldState(
            power: PowerState(percentage: 7, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            thermal: .critical
        )
        XCTAssertEqual(brain.tick(world: afterDrop, now: t(1.6)), .warnCriticalBattery(anchor: .batteryIcon))
    }

    func testPriorityTierOrderingExhaustive() {
        let brain = makeBrain()
        let searchRect = CGRect(x: 400, y: 500, width: 600, height: 50)

        // Tier 1 clipboardCaught beats Tier 2 appCrashed and Tier 3 critical battery
        let tier1World = WorldState(
            power: PowerState(percentage: 5, isPluggedIn: false, hasBattery: true),
            sustainedHighCPUSeconds: 20,
            searchBarFrame: searchRect,
            recentEvents: [.appCrashed(appName: "Finder"), .contentDroppedToClipboard]
        )
        XCTAssertEqual(brain.tick(world: tier1World, now: t(0)), .clipboardCaught)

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
            brain.notifyUserInteraction(.contentDroppedToClipboard, world: baseWorld, now: t(0)),
            .clipboardCaught
        )
        XCTAssertEqual(brain.tick(world: baseWorld, now: t(1.5)), .clipboardCaught)
        XCTAssertNotEqual(brain.tick(world: baseWorld, now: t(2.1)), .clipboardCaught)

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

    func testLateNightBoostsSleepinessTriggersMoodAndFasterAutonomousNap() {
        let brain = makeBrain()
        let nightWorld = WorldState(idleSeconds: 60, currentHour: 2)

        // Initial night mood trigger (~3.5s)
        XCTAssertEqual(brain.tick(world: nightWorld, now: t(0)), .sleepyNightMood)

        // Cooldown suppresses immediate repeat of sleepyNightMood
        _ = brain.tick(world: nightWorld, now: t(10))
        XCTAssertNotEqual(brain.tick(world: nightWorld, now: t(20)), .sleepyNightMood)

        // Over time during late night, sleepiness rises and triggers autonomous nap even with idleSeconds < 300
        var sawAutonomousNap = false
        for step in stride(from: 30.0, through: 360.0, by: 15.0) {
            if brain.tick(world: nightWorld, now: t(step)) == .nap {
                sawAutonomousNap = true
                break
            }
        }
        XCTAssertGreaterThan(brain.drives.sleepiness, 0.55)
        XCTAssertTrue(sawAutonomousNap)

        // After 15 min (900s), sleepyNightMood can appear again
        XCTAssertEqual(brain.tick(world: nightWorld, now: t(910)), .sleepyNightMood)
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
        for sec in stride(from: 0.0, through: 90.0, by: 4.0) {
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

        // S29: Caps Lock yelling (>= 3s) with 60s cooldown
        let capsBrain = makeBrain()
        XCTAssertNotEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 2.9), now: t(0)),
            .reactCapsLockYelling
        )
        XCTAssertEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 3.0), now: t(1)),
            .reactCapsLockYelling
        )
        XCTAssertNotEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 10.0), now: t(6)),
            .reactCapsLockYelling
        )
        XCTAssertEqual(
            capsBrain.tick(world: WorldState(isCapsLockOn: true, capsLockTypingSeconds: 65.0), now: t(62)),
            .reactCapsLockYelling
        )
    }

    // MARK: - Anti-Spam Cooldowns & Autonomous Variety

    func testAntiSpamCooldownsForHoverAndDownloads() {
        let brain = makeBrain()
        let world = WorldState(mouseLocation: CGPoint(x: 250, y: 150))

        // Hover tease has 10s cooldown
        XCTAssertNotNil(brain.notifyUserInteraction(.userHoverLingered, world: world, now: t(0)))
        XCTAssertNil(brain.notifyUserInteraction(.userHoverLingered, world: world, now: t(5)))
        XCTAssertNotNil(brain.notifyUserInteraction(.userHoverLingered, world: world, now: t(10.1)))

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

    func testAutonomousWalkClampingAndWindowPerchVariety() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 100, y: 60, width: 1000, height: 700)
        )
        let window1 = WindowInfo(
            windowID: 101,
            ownerName: "Editor",
            appKitFrame: CGRect(x: 150, y: 120, width: 420, height: 380),
            isFrontmost: true
        )
        let window2 = WindowInfo(
            windowID: 102,
            ownerName: "Browser",
            appKitFrame: CGRect(x: 620, y: 150, width: 420, height: 380),
            isFrontmost: false
        )

        let brain = makeBrain(
            weights: PersonalityWeights(energyDecayRate: 0.8, curiosityBias: 1.6, playfulnessBias: 1.4, napBias: 0.5),
            seed: 99
        )

        let world = WorldState(screen: screen, windows: [window1, window2])
        var perchedIDs: Set<UInt32> = []
        var walkCount = 0

        for sec in stride(from: 0.0, through: 120.0, by: 2.0) {
            let intent = brain.tick(world: world, now: t(sec))
            switch intent {
            case .walkTo(let x):
                walkCount += 1
                XCTAssertGreaterThanOrEqual(x, screen.visibleFrame.minX)
                XCTAssertLessThanOrEqual(x, screen.visibleFrame.maxX)
            case .perchOnWindow(let win):
                perchedIDs.insert(win.windowID)
            default:
                break
            }
        }

        XCTAssertGreaterThan(walkCount, 0)
        XCTAssertEqual(perchedIDs, Set([101, 102]), "Should rotate across multiple available windows instead of sticking to one")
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
            case .perchOnWindow, .peekFromNotch, .walkTo:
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
}
