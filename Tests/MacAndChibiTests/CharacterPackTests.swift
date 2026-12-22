import Foundation
import XCTest
@testable import MacAndChibiCore
@testable import MacAndChibiEngine

final class CharacterPackTests: XCTestCase {
    private var tempDirectories: [URL] = []
    private var defaultsSuites: [String] = []

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for dir in tempDirectories {
            try? fm.removeItem(at: dir)
        }
        tempDirectories.removeAll()

        for suite in defaultsSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        defaultsSuites.removeAll()

        try super.tearDownWithError()
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacAndChibiTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "com.macandchibi.tests.\(UUID().uuidString)"
        defaultsSuites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    func testLuffyCharacterPackResolvesManifestAndBubbles() throws {
        let pack = LuffyCharacterPack()

        XCTAssertEqual(pack.id, "luffy")
        XCTAssertEqual(pack.displayName, "Monkey D. Luffy")
        XCTAssertEqual(pack.traversalStyle, .elasticTether)
        XCTAssertEqual(
            pack.personalityWeights,
            PersonalityWeights(
                energyDecayRate: 0.90,
                curiosityBias: 1.05,
                playfulnessBias: 1.05,
                napBias: 1.00,
                acrobaticsBias: 0.92,
                impulsivenessBias: 0.85,
                directionConfusionBias: 0.0
            )
        )
        XCTAssertEqual(pack.menuBarIconName, "straw_hat")
        XCTAssertNotNil(pack.menuBarIconURL())

        let bubblesURL = try XCTUnwrap(pack.defaultBubblesURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: bubblesURL.path))
        let data = try Data(contentsOf: bubblesURL)
        let decoded = try JSONDecoder().decode([String: [String]].self, from: data)
        XCTAssertEqual(decoded["warnLowBattery"], ["Hungry..."])
        XCTAssertEqual(decoded["celebrateMilestoneRare"], ["Shishishi!! Gear 5!"])
    }

    func testLuffyCharacterPackResolvesAll68SpritePaths() throws {
        let pack = LuffyCharacterPack()
        XCTAssertEqual(PoseID.allCases.count, 68)

        for pose in PoseID.allCases {
            let url = try XCTUnwrap(pack.spriteURL(for: pose), "Missing URL for pose \(pose.rawValue)")
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "sprites")
            XCTAssertTrue(url.lastPathComponent.hasSuffix(".png"))
        }
    }

    func testLuffyCharacterPackResolvesAppBundleLayout() throws {
        let tempDir = try makeTempDirectory()
        let appURL = tempDir.appendingPathComponent("Mac & Chibi.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let luffyDir = contentsURL.appendingPathComponent("Resources/Characters/luffy", isDirectory: true)
        let spritesDir = luffyDir.appendingPathComponent("sprites", isDirectory: true)
        try FileManager.default.createDirectory(at: spritesDir, withIntermediateDirectories: true)

        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>com.macandchibi.testapp</string>
            <key>CFBundleName</key>
            <string>Mac &amp; Chibi</string>
        </dict>
        </plist>
        """
        try infoPlist.write(to: contentsURL.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let manifestJSON = """
        {
          "formatVersion": 2,
          "id": "luffy",
          "displayName": "Bundled Luffy",
          "traversalStyle": "elasticTether",
          "personalityWeights": {
            "energyDecayRate": 0.9,
            "curiosityBias": 1.25,
            "playfulnessBias": 1.35,
            "napBias": 1.1
          }
        }
        """
        try manifestJSON.write(to: luffyDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "{\"warnLowBattery\": [\"Bundled Hungry...\"]}".write(
            to: luffyDir.appendingPathComponent("bubbles.json"),
            atomically: true,
            encoding: .utf8
        )
        let dummyPNG = Data([0x89, 0x50, 0x4E, 0x47])
        try dummyPNG.write(to: spritesDir.appendingPathComponent("idle_sit@2x.png"))

        let bundle = try XCTUnwrap(Bundle(url: appURL))
        let pack = LuffyCharacterPack(bundle: bundle)

        XCTAssertEqual(pack.displayName, "Bundled Luffy")
        XCTAssertEqual(pack.resourceDirectoryURL?.standardizedFileURL, luffyDir.standardizedFileURL)
        XCTAssertEqual(pack.defaultBubblesURL()?.standardizedFileURL, luffyDir.appendingPathComponent("bubbles.json").standardizedFileURL)
        XCTAssertEqual(pack.spriteURL(for: .idle_sit)?.lastPathComponent, "idle_sit@2x.png")
    }

    func testLuffyCharacterPackResolvesFallbackRootURL() throws {
        let tempDir = try makeTempDirectory()
        let customLuffyDir = tempDir.appendingPathComponent("Resources/Characters/luffy", isDirectory: true)
        try FileManager.default.createDirectory(at: customLuffyDir, withIntermediateDirectories: true)

        let manifestJSON = """
        {
          "formatVersion": 2,
          "id": "luffy",
          "displayName": "Dev Checkout Luffy",
          "traversalStyle": "elasticTether",
          "personalityWeights": {
            "energyDecayRate": 0.9,
            "curiosityBias": 1.25,
            "playfulnessBias": 1.35,
            "napBias": 1.1
          }
        }
        """
        try manifestJSON.write(to: customLuffyDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "{\"warnLowBattery\": [\"Checkout Hungry...\"]}".write(
            to: customLuffyDir.appendingPathComponent("bubbles.json"),
            atomically: true,
            encoding: .utf8
        )

        let pack = LuffyCharacterPack(fallbackRootURL: tempDir)
        XCTAssertEqual(pack.displayName, "Dev Checkout Luffy")
        XCTAssertEqual(pack.resourceDirectoryURL?.standardizedFileURL, customLuffyDir.standardizedFileURL)
    }

    func testLuffyCharacterPackMapsAllCompanionIntentsCleanly() throws {
        let pack = LuffyCharacterPack()
        let tempDir = try makeTempDirectory()
        let store = BubbleConfigStore(
            pack: pack,
            overrideURL: tempDir.appendingPathComponent("bubbles.json"),
            watchUserOverrides: false
        )

        let dummyWindow = WindowInfo(
            windowID: 1,
            ownerName: "Xcode",
            appKitFrame: CGRect(x: 100, y: 100, width: 800, height: 600),
            isFrontmost: true
        )
        let dummySearchBar = CGRect(x: 400, y: 500, width: 600, height: 60)

        let allIntents: [CompanionIntent] = [
            .idleSit,
            .walkTo(x: 240),
            .strollTo(x: 320),
            .sprintTo(x: 640),
            .playfulEmote,
            .wallJumpBounce(side: .left),
            .wallClimb(side: .left),
            .wallCling(side: .right),
            .wallSlideDown(side: .left),
            .climbWindowToRooftop(dummyWindow, side: .right),
            .menuBarHangPlay(x: 420),
            .acrobaticHop(targetX: 600),
            .signatureFlourish,
            .recoverBreath,
            .selfRecharge,
            .braceWind,
            .quietCallMode,
            .thrown,
            .perchOnWindow(dummyWindow),
            .nap,
            .wakeStartled,
            .fleeOffscreen,
            .peekBackIn,
            .stealthHide,
            .quietRespect,
            .warnLowBattery(anchor: .batteryIcon),
            .warnCriticalBattery(anchor: .batteryIcon),
            .relievedPowerConnected,
            .celebrateFullEnergy,
            .highLoadExertion,
            .overheated,
            .celebrateMilestone(rareHype: false),
            .celebrateMilestone(rareHype: true),
            .networkLost(anchor: .wifiIcon),
            .audioDeviceConnected,
            .externalDeviceMounted,
            .vibeToMusic,
            .newDownloadArrived,
            .celebrateCleanup,
            .suggestBreak,
            .sleepyNightMood,
            .peekFromNotch,
            .peekFromWindowEdge(dummyWindow, side: .right),
            .remoteClipboardCaught,
            .perchOnSearchBar(dummySearchBar),
            .reactVolumeLoud,
            .reactVolumeMuted,
            .reactThemeFlash(isLight: true),
            .reactThemeFlash(isLight: false),
            .reactAppCrashed,
            .greetWakeUp(isEarlyMorning: false),
            .greetWakeUp(isEarlyMorning: true),
            .photobombPose,
            .reactCapsLockYelling,
            .teaseCursor(target: CGPoint(x: 120, y: 200)),
            .dodgeCursor(awayFrom: CGPoint(x: 300, y: 120)),
            .processingDrop(kind: .pdf),
            .clipboardCaught(kind: .image),
            .clipboardCaught(kind: .pdf),
            .clipboardCaught(kind: .audio),
            .clipboardCaught(kind: .url),
            .clipboardCaught(kind: .text),
            .clipboardCaught(kind: .file),
            .clipboardCaught(kind: .generic),
            .agentNotification(needsInput: true),
            .agentNotification(needsInput: false),
            .remoteServerHighLoad,
            .remoteServerPaused,
            .lateNightStreakNoticed,
            .celebrateMarathonSurvived,
            .doubleClickReact,
            .dangling
        ]

        for intent in allIntents {
            let presentation = pack.presentation(for: intent)
            XCTAssertNotNil(pack.spriteURL(for: presentation.primaryPose))
            XCTAssertFalse(presentation.frames.isEmpty)
            for frame in presentation.frames {
                XCTAssertNotNil(pack.spriteURL(for: frame))
            }
            if let alt = presentation.alternatePose {
                XCTAssertNotNil(pack.spriteURL(for: alt))
            }
            if let bubbleKey = presentation.bubbleKey {
                let resolvedPhrase = store.phrase(for: bubbleKey)
                XCTAssertNotNil(resolvedPhrase, "Missing default bubble phrase for key '\(bubbleKey)'")
                XCTAssertFalse(resolvedPhrase?.isEmpty ?? true)
            }
        }

        // Verify v2 multi-frame presentations, flags, effect cues, and particles
        let idle = pack.presentation(for: .idleSit)
        XCTAssertEqual(idle.frames, [.idle_stand, .idle_stand, .idle_stand, .idle_stand, .idle_blink])
        XCTAssertEqual(idle.frameInterval, 0.7)

        let walk = pack.presentation(for: .walkTo(x: 240))
        XCTAssertEqual(walk.frames, [.stroll_0, .stroll_1, .stroll_2, .stroll_3])
        XCTAssertTrue(walk.speedCoupledFrames)

        let stroll = pack.presentation(for: .strollTo(x: 320))
        XCTAssertEqual(stroll.frames, [.stroll_0, .stroll_1, .stroll_2, .stroll_3])
        XCTAssertTrue(stroll.speedCoupledFrames)

        let sprint = pack.presentation(for: .sprintTo(x: 640))
        XCTAssertEqual(sprint.frames, [.run_0, .run_1, .run_2, .run_3, .run_4, .run_5])
        XCTAssertTrue(sprint.speedCoupledFrames)
        XCTAssertEqual(sprint.particle, .none)

        let emote = pack.presentation(for: .playfulEmote)
        XCTAssertEqual(emote.frames, [.idle_quirk_a, .idle_quirk_b, .idle_stand])
        XCTAssertEqual(emote.frameInterval, 0.42)
        XCTAssertNil(emote.bubbleKey)

        let thrown = pack.presentation(for: .thrown)
        XCTAssertEqual(thrown.frames, [.air_tumble])
        XCTAssertEqual(thrown.particle, .none)

        let wallBounce = pack.presentation(for: .wallJumpBounce(side: .left))
        XCTAssertEqual(wallBounce.frames, [.jump_crouch, .jump_up, .air_tumble])
        XCTAssertTrue(wallBounce.usesCharacterTraversal)
        XCTAssertEqual(wallBounce.effectCue, .tetherReach)
        XCTAssertNil(wallBounce.bubbleKey)

        let wallClimb = pack.presentation(for: .wallClimb(side: .left))
        XCTAssertEqual(wallClimb.frames, [.climb_reach_left, .climb_pull_left, .climb_reach_right, .climb_pull_right])
        XCTAssertTrue(wallClimb.usesCharacterTraversal)
        XCTAssertTrue(wallClimb.speedCoupledFrames)
        XCTAssertNil(wallClimb.bubbleKey)

        let wallCling = pack.presentation(for: .wallCling(side: .right))
        XCTAssertEqual(wallCling.frames, [.wall_cling])
        XCTAssertTrue(wallCling.usesCharacterTraversal)
        XCTAssertNil(wallCling.bubbleKey)

        let menuHang = pack.presentation(for: .menuBarHangPlay(x: 420))
        XCTAssertEqual(menuHang.frames, [.hang_play_0, .hang_play_1])
        XCTAssertTrue(menuHang.usesCharacterTraversal)
        XCTAssertNil(menuHang.bubbleKey)

        let hop = pack.presentation(for: .acrobaticHop(targetX: 600))
        XCTAssertEqual(hop.frames, [.jump_crouch, .jump_up])
        XCTAssertNil(hop.bubbleKey)

        let flourish = pack.presentation(for: .signatureFlourish)
        XCTAssertEqual(flourish.frames, [.ability_strike, .ability_flourish, .somersault_joy, .idle_quirk_a])
        XCTAssertNil(flourish.bubbleKey)

        let notch = pack.presentation(for: .peekFromNotch)
        XCTAssertEqual(notch.frames, [.notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3])
        XCTAssertTrue(notch.isUpsideDownNotch)
        XCTAssertNil(notch.bubbleKey)

        let peekBack = pack.presentation(for: .peekBackIn)
        XCTAssertEqual(peekBack.frames, [.notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3])
        XCTAssertTrue(peekBack.isUpsideDownNotch)
        XCTAssertNil(peekBack.bubbleKey)

        let clipboardCaught = pack.presentation(for: .clipboardCaught(kind: .image))
        XCTAssertEqual(clipboardCaught.effectCue, .clipboardShockwave)
        XCTAssertEqual(clipboardCaught.bubbleKey, "clipboardCaughtImage")

        let remoteClipboard = pack.presentation(for: .remoteClipboardCaught)
        XCTAssertEqual(remoteClipboard.effectCue, .incomingParcel)
        XCTAssertEqual(remoteClipboard.bubbleKey, "remoteClipboardCaught")

        let tease = pack.presentation(for: .teaseCursor(target: CGPoint(x: 120, y: 200)))
        XCTAssertEqual(tease.frames, [.ability_windup, .ability_active])
        XCTAssertEqual(tease.particle, .actionPop)
        XCTAssertEqual(tease.bubbleKey, "teaseCursor")

        let highLoad = pack.presentation(for: .highLoadExertion)
        XCTAssertEqual(highLoad.primaryPose, .high_load)
        XCTAssertEqual(highLoad.particle, .steam)
        XCTAssertEqual(highLoad.bubbleKey, "highLoadExertion")

        let milestoneRare = pack.presentation(for: .celebrateMilestone(rareHype: true))
        XCTAssertEqual(milestoneRare.primaryPose, .milestone_rare)
        XCTAssertEqual(milestoneRare.particle, .auraClouds)
        XCTAssertEqual(milestoneRare.bubbleKey, "celebrateMilestoneRare")

        XCTAssertEqual(pack.presentation(for: .remoteServerHighLoad).bubbleKey, "remoteServerHighLoad")
        XCTAssertEqual(pack.presentation(for: .remoteServerPaused).bubbleKey, "remoteServerPaused")
        XCTAssertEqual(pack.presentation(for: .agentNotification(needsInput: true)).bubbleKey, "agentWaiting")
        XCTAssertEqual(pack.presentation(for: .agentNotification(needsInput: false)).bubbleKey, "agentDone")
        XCTAssertEqual(pack.presentation(for: .lateNightStreakNoticed).bubbleKey, "lateNightStreak")
        XCTAssertEqual(pack.presentation(for: .celebrateMarathonSurvived).bubbleKey, "marathonSurvived")
    }

    func testBubbleConfigStorePartialUserOverrideMergesWithoutLosingDefaults() throws {
        let pack = LuffyCharacterPack()
        let tempDir = try makeTempDirectory()
        let overrideURL = tempDir.appendingPathComponent("bubbles.json")

        let partialOverride = """
        {
          "warnCriticalBattery": ["BURGER! NOW!!"],
          "doubleClick": ["GOMU GOMU!"],
          "sleepyNightMood": []
        }
        """
        try partialOverride.write(to: overrideURL, atomically: true, encoding: .utf8)

        let store = BubbleConfigStore(
            pack: pack,
            overrideURL: overrideURL,
            watchUserOverrides: false
        )

        // Overridden keys
        XCTAssertEqual(store.phrase(for: "warnCriticalBattery"), "BURGER! NOW!!")
        XCTAssertEqual(store.phrase(for: "doubleClick"), "GOMU GOMU!")
        // Empty override explicitly silences key
        XCTAssertNil(store.phrase(for: "sleepyNightMood"))

        // Untouched bundled defaults remain intact
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Hungry...")
        XCTAssertEqual(store.phrase(for: "celebrateFullEnergy"), "Fuwaaah! 100%!")
        XCTAssertEqual(store.phrase(for: "highLoadExertion"), "Gear... Second!")
        XCTAssertEqual(store.phrase(for: "celebrateMilestoneRare"), "Shishishi!! Gear 5!")
        XCTAssertEqual(store.phrase(for: "reactThemeFlashDark"), "Much better!")

        XCTAssertTrue(
            BubbleConfigStore.defaultUserConfigURL().path
                .hasSuffix("/Library/Application Support/MacAndChibi/bubbles.json")
        )

        // Edge cases
        XCTAssertNil(store.phrase(for: nil))
        XCTAssertNil(store.phrase(for: ""))
        XCTAssertNil(store.phrase(for: "nonexistent_key"))

        // Malformed JSON override preserves bundled defaults instead of crashing
        try "{ not valid json".write(to: overrideURL, atomically: true, encoding: .utf8)
        store.reload()
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Hungry...")
        XCTAssertEqual(store.phrase(for: "warnCriticalBattery"), "MEAT! NOW!!")
    }

    func testBubbleConfigStoreEnsureEditableAndLiveReload() throws {
        let pack = LuffyCharacterPack()
        let tempDir = try makeTempDirectory()
        let overrideURL = tempDir.appendingPathComponent("Nested/bubbles.json")

        let atomicReloadExpectation = expectation(description: "Live-reloaded atomic edit")
        let inPlaceReloadExpectation = expectation(description: "Live-reloaded in-place edit")
        let store = BubbleConfigStore(
            pack: pack,
            overrideURL: overrideURL,
            watchUserOverrides: true,
            onReload: { merged in
                if merged["warnLowBattery"] == ["Gimme snacks!"] {
                    atomicReloadExpectation.fulfill()
                } else if merged["warnLowBattery"] == ["Still hungry!"] {
                    inPlaceReloadExpectation.fulfill()
                }
            }
        )

        let createdURL = store.ensureEditableUserConfigExists()
        XCTAssertEqual(createdURL.standardizedFileURL, overrideURL.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: createdURL.path))
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Hungry...")

        // Atomic write mimics macOS text editors replacing the file inode.
        try "{\"warnLowBattery\": [\"Gimme snacks!\"]}".write(to: overrideURL, atomically: true, encoding: .utf8)
        wait(for: [atomicReloadExpectation], timeout: 3.0)
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Gimme snacks!")
        XCTAssertEqual(store.phrase(for: "celebrateFullEnergy"), "Fuwaaah! 100%!")

        // Non-atomic in-place write after inode re-attachment.
        try "{\"warnLowBattery\": [\"Still hungry!\"]}".write(to: overrideURL, atomically: false, encoding: .utf8)
        wait(for: [inPlaceReloadExpectation], timeout: 3.0)
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Still hungry!")
    }

    func testCharacterRegistryDefaultsSelectionAndPersistence() throws {
        let defaults = makeIsolatedDefaults()
        let luffy = LuffyCharacterPack()
        let alt = MockCharacterPack(id: "mock_alt", displayName: "Mock Companion", traversalStyle: .dashJump)

        let registry = CharacterRegistry(packs: [luffy], userDefaults: defaults)
        XCTAssertEqual(registry.activePack.id, "luffy")
        XCTAssertEqual(registry.availablePacks.map(\.id), ["luffy"])

        registry.register(alt)
        XCTAssertEqual(registry.availablePacks.map(\.id), ["luffy", "mock_alt"])

        XCTAssertFalse(registry.selectPack(id: "nonexistent"))
        XCTAssertEqual(registry.activePack.id, "luffy")

        XCTAssertTrue(registry.selectPack(id: "mock_alt"))
        XCTAssertEqual(registry.activePack.id, "mock_alt")

        // Persisted choice survives creating a fresh CharacterRegistry instance
        let restored = CharacterRegistry(packs: [luffy, alt], userDefaults: defaults)
        XCTAssertEqual(restored.activePack.id, "mock_alt")
    }

    func testBubbleConfigStoreResetErrorTrackingAndPerCharacterDefaultURLs() throws {
        XCTAssertTrue(
            BubbleConfigStore.defaultUserConfigURL(characterID: "luffy").path
                .hasSuffix("/Library/Application Support/MacAndChibi/bubbles_luffy.json")
        )
        XCTAssertTrue(
            BubbleConfigStore.defaultUserConfigURL(characterID: "other").path
                .hasSuffix("/Library/Application Support/MacAndChibi/bubbles_other.json")
        )

        let pack = LuffyCharacterPack()
        let tempDir = try makeTempDirectory()
        let overrideURL = tempDir.appendingPathComponent("bubbles.json")
        let store = BubbleConfigStore(pack: pack, overrideURL: overrideURL, watchUserOverrides: false)
        _ = store.ensureEditableUserConfigExists()

        // Invalid JSON sets lastLoadError while preserving defaults cleanly
        try "{ broken json".write(to: overrideURL, atomically: true, encoding: .utf8)
        _ = store.reload()
        XCTAssertNotNil(store.lastLoadError)
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Hungry...")

        // Reset restores clean valid defaults and clears lastLoadError
        let resetMap = store.resetUserOverridesToDefaults()
        XCTAssertNil(store.lastLoadError)
        XCTAssertEqual(resetMap["warnLowBattery"], ["Hungry..."])
        XCTAssertEqual(store.phrase(for: "warnLowBattery"), "Hungry...")
    }

    func testProductionResourcesAppIconAndInfoPlist() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let icnsURL = repoRoot.appendingPathComponent("Resources/AppIcon.icns")
        XCTAssertTrue(FileManager.default.fileExists(atPath: icnsURL.path), "Missing Resources/AppIcon.icns")
        let icnsData = try Data(contentsOf: icnsURL)
        XCTAssertGreaterThan(icnsData.count, 10_000, "Resources/AppIcon.icns appears unexpectedly small")
        XCTAssertEqual([UInt8](icnsData.prefix(4)), [0x69, 0x63, 0x6E, 0x73], "AppIcon.icns must start with 'icns' magic bytes")

        let plistURL = repoRoot.appendingPathComponent("Resources/Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let rawPlist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        let dict = try XCTUnwrap(rawPlist as? [String: Any])

        XCTAssertEqual(dict["CFBundleIconFile"] as? String, "AppIcon")
        XCTAssertEqual(dict["CFBundleShortVersionString"] as? String, "2.0.1")
        XCTAssertEqual(dict["CFBundleIdentifier"] as? String, "com.macandchibi.app")
        XCTAssertEqual(dict["LSUIElement"] as? Bool, true)
        XCTAssertEqual(dict["NSSupportsAutomaticTermination"] as? Bool, false)
    }
}

private struct MockCharacterPack: CharacterPack {
    let id: String
    let displayName: String
    let traversalStyle: TraversalStyle
    var motionProfile: MotionProfile { MotionProfile() }
    var abilityProfile: AbilityProfile { AbilityProfile(traversalStyle: traversalStyle) }
    var personalityWeights: PersonalityWeights { PersonalityWeights() }
    var menuBarIconName: String { "menubar" }

    func presentation(for intent: CompanionIntent) -> IntentPresentation {
        IntentPresentation(primaryPose: .idle_sit)
    }

    func spriteURL(for pose: PoseID) -> URL? { nil }
    func defaultBubblesURL() -> URL? { nil }
    func menuBarIconURL() -> URL? { nil }
}
