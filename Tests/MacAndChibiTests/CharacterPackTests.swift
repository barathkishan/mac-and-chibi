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
        XCTAssertEqual(pack.traversalStyle, .rubberSlingshot)
        XCTAssertEqual(
            pack.personalityWeights,
            PersonalityWeights(
                energyDecayRate: 0.90,
                curiosityBias: 1.05,
                playfulnessBias: 1.05,
                napBias: 1.00,
                acrobaticsBias: 0.92,
                impulsivenessBias: 0.85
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

    func testLuffyCharacterPackResolvesAll60SpritePaths() throws {
        let pack = LuffyCharacterPack()
        XCTAssertEqual(CharacterSpriteID.allCases.count, 60)

        for sprite in CharacterSpriteID.allCases {
            let url = try XCTUnwrap(pack.spriteURL(for: sprite), "Missing URL for sprite \(sprite.rawValue)")
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "sprites")
            XCTAssertEqual(url.lastPathComponent, "\(sprite.rawValue).png")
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
          "id": "luffy",
          "displayName": "Bundled Luffy",
          "traversalStyle": "rubberSlingshot",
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
          "id": "luffy",
          "displayName": "Dev Checkout Luffy",
          "traversalStyle": "rubberSlingshot",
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
            .menuBarHangPlay(x: 420),
            .rubberBounceHop(targetX: 600),
            .playfulStretch,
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
            .clipboardCaught,
            .doubleClickReact,
            .dangling
        ]

        for intent in allIntents {
            let presentation = pack.presentation(for: intent)
            XCTAssertNotNil(pack.spriteURL(for: presentation.primarySprite))
            XCTAssertFalse(presentation.frames.isEmpty)
            for frame in presentation.frames {
                XCTAssertNotNil(pack.spriteURL(for: frame))
            }
            if let alt = presentation.alternateSprite {
                XCTAssertNotNil(pack.spriteURL(for: alt))
            }
            if let bubbleKey = presentation.bubbleKey {
                let resolvedPhrase = store.phrase(for: bubbleKey)
                XCTAssertNotNil(resolvedPhrase, "Missing default bubble phrase for key '\(bubbleKey)'")
                XCTAssertFalse(resolvedPhrase?.isEmpty ?? true)
            }
        }

        // Verify v3 multi-frame presentations, flags, and particles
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
        XCTAssertEqual(emote.frames, [.idle_hat_adjust, .idle_shadow_punch, .idle_stand])
        XCTAssertEqual(emote.frameInterval, 0.42)
        XCTAssertNil(emote.bubbleKey)

        let thrown = pack.presentation(for: .thrown)
        XCTAssertEqual(thrown.frames, [.air_tumble])
        XCTAssertEqual(thrown.particle, .none)

        // Verify v4 parkour, wall cling, menu bar hang, rubber hop & stretch are silent (bubbleKey == nil)
        let wallBounce = pack.presentation(for: .wallJumpBounce(side: .left))
        XCTAssertEqual(wallBounce.frames, [.jump_crouch, .jump_up, .air_tumble])
        XCTAssertTrue(wallBounce.usesRubberArm)
        XCTAssertEqual(wallBounce.particle, .none)
        XCTAssertNil(wallBounce.bubbleKey)

        let wallClimb = pack.presentation(for: .wallClimb(side: .left))
        XCTAssertEqual(wallClimb.frames, [.wall_climb_0, .wall_climb_1])
        XCTAssertTrue(wallClimb.usesRubberArm)
        XCTAssertTrue(wallClimb.speedCoupledFrames)
        XCTAssertEqual(wallClimb.particle, .none)
        XCTAssertNil(wallClimb.bubbleKey)

        let wallCling = pack.presentation(for: .wallCling(side: .right))
        XCTAssertEqual(wallCling.frames, [.wall_cling])
        XCTAssertTrue(wallCling.usesRubberArm)
        XCTAssertEqual(wallCling.particle, .none)
        XCTAssertNil(wallCling.bubbleKey)

        let menuHang = pack.presentation(for: .menuBarHangPlay(x: 420))
        XCTAssertEqual(menuHang.frames, [.monkey_hang_0, .monkey_hang_1])
        XCTAssertTrue(menuHang.usesRubberArm)
        XCTAssertEqual(menuHang.particle, .none)
        XCTAssertNil(menuHang.bubbleKey)

        let rubberHop = pack.presentation(for: .rubberBounceHop(targetX: 600))
        XCTAssertEqual(rubberHop.frames, [.jump_crouch, .jump_up])
        XCTAssertEqual(rubberHop.particle, .none)
        XCTAssertNil(rubberHop.bubbleKey)

        let playfulStretch = pack.presentation(for: .playfulStretch)
        XCTAssertEqual(playfulStretch.frames, [.rubber_punch_air, .idle_shadow_punch, .somersault_joy, .idle_hat_adjust])
        XCTAssertEqual(playfulStretch.particle, .none)
        XCTAssertNil(playfulStretch.bubbleKey)

        let notch = pack.presentation(for: .peekFromNotch)
        XCTAssertEqual(notch.frames, [.notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3])
        XCTAssertEqual(notch.frameInterval, 0.65)
        XCTAssertTrue(notch.isUpsideDownNotch)
        XCTAssertNil(notch.bubbleKey)

        let peekBack = pack.presentation(for: .peekBackIn)
        XCTAssertEqual(peekBack.frames, [.notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3])
        XCTAssertEqual(peekBack.frameInterval, 0.65)
        XCTAssertTrue(peekBack.isUpsideDownNotch)
        XCTAssertNil(peekBack.bubbleKey)

        let searchPerch = pack.presentation(for: .perchOnSearchBar(dummySearchBar))
        XCTAssertEqual(searchPerch.frames, [.search_hang_0, .search_hang_1])
        XCTAssertEqual(searchPerch.frameInterval, 0.85)
        XCTAssertTrue(searchPerch.usesRubberArm)

        let clipboardCaught = pack.presentation(for: .clipboardCaught)
        XCTAssertEqual(clipboardCaught.frames, [.drop_ready, .phone_leap_catch, .phone_victory])
        XCTAssertEqual(clipboardCaught.frameInterval, 0.30)
        XCTAssertFalse(clipboardCaught.loopAnimation)
        XCTAssertEqual(clipboardCaught.particle, .sparkles)
        XCTAssertEqual(clipboardCaught.bubbleKey, "clipboardCaught")

        let remoteClipboard = pack.presentation(for: .remoteClipboardCaught)
        XCTAssertEqual(remoteClipboard.frames, [.phone_look_up, .phone_leap_catch, .phone_victory])
        XCTAssertEqual(remoteClipboard.frameInterval, 0.42)
        XCTAssertFalse(remoteClipboard.loopAnimation)
        XCTAssertEqual(remoteClipboard.particle, .sparkles)
        XCTAssertEqual(remoteClipboard.bubbleKey, "remoteClipboardCaught")
        XCTAssertTrue(remoteClipboard.triggersIncomingParcelArc)

        let tease = pack.presentation(for: .teaseCursor(target: CGPoint(x: 120, y: 200)))
        XCTAssertEqual(tease.frames, [.tease_windup, .gomu_grab])
        XCTAssertEqual(tease.frameInterval, 0.18)
        XCTAssertFalse(tease.loopAnimation)
        XCTAssertTrue(tease.usesRubberArm)
        XCTAssertEqual(tease.particle, .boopPop)
        XCTAssertEqual(tease.bubbleKey, "teaseCursor")

        let edgePeek = pack.presentation(for: .peekFromWindowEdge(dummyWindow, side: .right))
        XCTAssertEqual(edgePeek.frames, [.search_hang_0, .search_hang_1])
        XCTAssertTrue(edgePeek.usesRubberArm)
        XCTAssertEqual(edgePeek.particle, .none)
        XCTAssertNil(edgePeek.bubbleKey)

        let dodge = pack.presentation(for: .dodgeCursor(awayFrom: CGPoint(x: 300, y: 120)))
        XCTAssertEqual(dodge.frames, [.somersault_joy, .catch_happy])
        XCTAssertFalse(dodge.loopAnimation)
        XCTAssertEqual(dodge.particle, .none)
        XCTAssertNil(dodge.bubbleKey)

        // Verify Gear 2 + rare Gear 5 easter egg + key spatial/timing behaviors
        XCTAssertEqual(
            pack.presentation(for: .highLoadExertion),
            IntentPresentation(
                primarySprite: .gear2,
                frames: [.gear2],
                particle: .steam,
                bubbleKey: "highLoadExertion"
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .celebrateMilestone(rareHype: false)),
            IntentPresentation(
                primarySprite: .catch_happy,
                frames: [.jump_crouch, .jump_up, .catch_happy],
                frameInterval: 0.22,
                particle: .sparkles,
                bubbleKey: "celebrateMilestone",
                loopAnimation: false
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .celebrateMilestone(rareHype: true)),
            IntentPresentation(
                primarySprite: .gear5_hype,
                frames: [.gear5_hype, .jump_up],
                frameInterval: 0.35,
                particle: .clouds,
                bubbleKey: "celebrateMilestoneRare"
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .fleeOffscreen),
            IntentPresentation(
                primarySprite: .run_0,
                frames: [.run_0, .run_1, .run_2, .run_3, .run_4, .run_5],
                frameInterval: 0.09,
                particle: .none,
                speedCoupledFrames: true
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .vibeToMusic),
            IntentPresentation(
                primarySprite: .idle_stand,
                frames: [.idle_stand, .idle_hat_adjust, .walk_1, .idle_shadow_punch],
                frameInterval: 0.35,
                particle: .musicNotes
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .warnCriticalBattery(anchor: .batteryIcon)),
            IntentPresentation(
                primarySprite: .hang_tired,
                frames: [.hang_tired, .shocked_loud],
                frameInterval: 0.32,
                bubbleKey: "warnCriticalBattery",
                usesRubberArm: true
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .sleepyNightMood),
            IntentPresentation(
                primarySprite: .stretch_yawn,
                frames: [.stretch_yawn],
                bubbleKey: "sleepyNightMood"
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .nap),
            IntentPresentation(
                primarySprite: .nap,
                frames: [.nap],
                particle: .zzz
            )
        )
        XCTAssertEqual(
            pack.presentation(for: .reactThemeFlash(isLight: true)).bubbleKey,
            "reactThemeFlashLight"
        )
        XCTAssertEqual(
            pack.presentation(for: .reactThemeFlash(isLight: false)).bubbleKey,
            "reactThemeFlashDark"
        )
        XCTAssertEqual(
            pack.presentation(for: .greetWakeUp(isEarlyMorning: false)).bubbleKey,
            "greetWakeUpDay"
        )
        XCTAssertEqual(
            pack.presentation(for: .greetWakeUp(isEarlyMorning: true)).bubbleKey,
            "greetWakeUpEarly"
        )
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
        let zoro = MockCharacterPack(id: "zoro", displayName: "Roronoa Zoro", traversalStyle: .dashJump)

        let registry = CharacterRegistry(packs: [luffy], userDefaults: defaults)
        XCTAssertEqual(registry.activePack.id, "luffy")
        XCTAssertEqual(registry.availablePacks.map(\.id), ["luffy"])

        registry.register(zoro)
        XCTAssertEqual(registry.availablePacks.map(\.id), ["luffy", "zoro"])

        XCTAssertFalse(registry.selectPack(id: "nonexistent"))
        XCTAssertEqual(registry.activePack.id, "luffy")

        XCTAssertTrue(registry.selectPack(id: "zoro"))
        XCTAssertEqual(registry.activePack.id, "zoro")

        // Persisted choice survives creating a fresh CharacterRegistry instance
        let restored = CharacterRegistry(packs: [luffy, zoro], userDefaults: defaults)
        XCTAssertEqual(restored.activePack.id, "zoro")
    }

    func testBubbleConfigStoreResetErrorTrackingAndPerCharacterDefaultURLs() throws {
        XCTAssertTrue(
            BubbleConfigStore.defaultUserConfigURL(characterID: "luffy").path
                .hasSuffix("/Library/Application Support/MacAndChibi/bubbles.json")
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
        XCTAssertEqual(dict["CFBundleShortVersionString"] as? String, "1.0.0")
        XCTAssertEqual(dict["CFBundleIdentifier"] as? String, "com.macandchibi.app")
        XCTAssertEqual(dict["LSUIElement"] as? Bool, true)
        XCTAssertEqual(dict["NSSupportsAutomaticTermination"] as? Bool, false)
    }
}

private struct MockCharacterPack: CharacterPack {
    let id: String
    let displayName: String
    let traversalStyle: TraversalStyle
    var personalityWeights: PersonalityWeights { PersonalityWeights() }
    var menuBarIconName: String { "katana" }

    func presentation(for intent: CompanionIntent) -> IntentPresentation {
        IntentPresentation(primarySprite: .idle_sit)
    }

    func spriteURL(for sprite: CharacterSpriteID) -> URL? { nil }
    func defaultBubblesURL() -> URL? { nil }
    func menuBarIconURL() -> URL? { nil }
}
