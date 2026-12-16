import Foundation
import MacAndChibiCore

/// First pluggable CharacterPack for Mac & Chibi: Monkey D. Luffy.
public struct LuffyCharacterPack: CharacterPack, Equatable {
    public static let characterID = "luffy"

    public static let defaultManifest = CharacterManifest(
        id: "luffy",
        displayName: "Monkey D. Luffy",
        traversalStyle: .rubberSlingshot,
        personalityWeights: PersonalityWeights(
            energyDecayRate: 0.90,
            curiosityBias: 1.05,
            playfulnessBias: 1.05,
            napBias: 1.00,
            acrobaticsBias: 0.92,
            impulsivenessBias: 0.85
        ),
        menuBarIconName: "straw_hat"
    )

    public let manifest: CharacterManifest
    public let resourceDirectoryURL: URL?

    public var id: String { manifest.id }
    public var displayName: String { manifest.displayName }
    public var traversalStyle: TraversalStyle { manifest.traversalStyle }
    public var personalityWeights: PersonalityWeights { manifest.personalityWeights }
    public var menuBarIconName: String { manifest.menuBarIconName ?? "straw_hat" }

    /// Initializes the Luffy CharacterPack, resolving assets from an `.app` bundle or SwiftPM checkout.
    public init(
        resourceDirectoryURL: URL? = nil,
        bundle: Bundle = .main,
        fallbackRootURL: URL? = nil
    ) {
        let resolvedDir: URL?
        if let explicitDir = resourceDirectoryURL {
            resolvedDir = explicitDir.standardizedFileURL
        } else {
            resolvedDir = CharacterResourceLocator.resolveCharacterDirectory(
                characterID: Self.characterID,
                bundle: bundle,
                fallbackRootURL: fallbackRootURL,
                sourceFilePath: #filePath
            )
        }

        self.resourceDirectoryURL = resolvedDir

        if let manifestURL = resolvedDir?.appendingPathComponent("manifest.json", isDirectory: false),
           let loaded = try? CharacterManifest.load(from: manifestURL) {
            self.manifest = loaded
        } else {
            self.manifest = Self.defaultManifest
        }
    }

    public func presentation(for intent: CompanionIntent) -> IntentPresentation {
        switch intent {
        case .idleSit:
            return IntentPresentation(
                primarySprite: .idle_stand,
                frames: [.idle_stand, .idle_stand, .idle_stand, .idle_stand, .idle_blink],
                frameInterval: 0.7
            )
        case .walkTo, .strollTo:
            return IntentPresentation(
                primarySprite: .stroll_0,
                frames: [.stroll_0, .stroll_1, .stroll_2, .stroll_3],
                frameInterval: 0.18,
                speedCoupledFrames: true
            )
        case .sprintTo, .fleeOffscreen:
            return IntentPresentation(
                primarySprite: .run_0,
                frames: [.run_0, .run_1, .run_2, .run_3, .run_4, .run_5],
                frameInterval: 0.09,
                particle: .none,
                speedCoupledFrames: true
            )
        case .playfulEmote:
            return IntentPresentation(
                primarySprite: .idle_hat_adjust,
                frames: [.idle_hat_adjust, .idle_shadow_punch, .idle_stand],
                frameInterval: 0.42
            )
        case .wallJumpBounce:
            return IntentPresentation(
                primarySprite: .jump_up,
                frames: [.jump_crouch, .jump_up, .air_tumble],
                frameInterval: 0.22,
                particle: .none,
                usesRubberArm: true
            )
        case .wallCling:
            return IntentPresentation(
                primarySprite: .wall_cling,
                frames: [.wall_cling],
                particle: .none,
                usesRubberArm: true
            )
        case .wallClimb:
            return IntentPresentation(
                primarySprite: .wall_climb_0,
                frames: [.wall_climb_0, .wall_climb_1],
                frameInterval: 0.20,
                particle: .none,
                usesRubberArm: true,
                speedCoupledFrames: true
            )
        case .menuBarHangPlay:
            return IntentPresentation(
                primarySprite: .monkey_hang_0,
                frames: [.monkey_hang_0, .monkey_hang_1],
                frameInterval: 0.36,
                particle: .none,
                usesRubberArm: true
            )
        case .rubberBounceHop:
            return IntentPresentation(
                primarySprite: .jump_up,
                frames: [.jump_crouch, .jump_up],
                frameInterval: 0.22,
                particle: .none
            )
        case .playfulStretch:
            return IntentPresentation(
                primarySprite: .rubber_punch_air,
                frames: [.rubber_punch_air, .idle_shadow_punch, .somersault_joy, .idle_hat_adjust],
                frameInterval: 0.36,
                particle: .none
            )
        case .thrown:
            return IntentPresentation(
                primarySprite: .air_tumble,
                frames: [.air_tumble],
                particle: .none
            )
        case .perchOnWindow:
            return IntentPresentation(
                primarySprite: .perch_sit,
                frames: [.perch_sit],
                usesRubberArm: true
            )
        case .nap:
            return IntentPresentation(
                primarySprite: .nap,
                frames: [.nap],
                particle: .zzz
            )
        case .wakeStartled:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                frames: [.shocked_loud, .jump_up],
                frameInterval: 0.24,
                loopAnimation: false
            )
        case .peekBackIn:
            return IntentPresentation(
                primarySprite: .notch_head_0,
                frames: [.notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3],
                frameInterval: 0.65,
                isUpsideDownNotch: true
            )
        case .stealthHide:
            return IntentPresentation(
                primarySprite: .idle_sit,
                frames: [.idle_sit]
            )
        case .quietRespect:
            return IntentPresentation(
                primarySprite: .idle_sit,
                frames: [.idle_sit]
            )
        case .warnLowBattery:
            return IntentPresentation(
                primarySprite: .hang_tired,
                frames: [.hang_tired],
                bubbleKey: "warnLowBattery",
                usesRubberArm: true
            )
        case .warnCriticalBattery:
            return IntentPresentation(
                primarySprite: .hang_tired,
                frames: [.hang_tired, .shocked_loud],
                frameInterval: 0.32,
                bubbleKey: "warnCriticalBattery",
                usesRubberArm: true
            )
        case .relievedPowerConnected:
            return IntentPresentation(
                primarySprite: .catch_happy,
                frames: [.jump_up, .catch_happy],
                frameInterval: 0.28,
                particle: .sparkles,
                bubbleKey: "relievedPowerConnected",
                loopAnimation: false
            )
        case .celebrateFullEnergy:
            return IntentPresentation(
                primarySprite: .full_belly,
                frames: [.full_belly, .catch_happy],
                frameInterval: 0.45,
                particle: .sparkles,
                bubbleKey: "celebrateFullEnergy"
            )
        case .highLoadExertion:
            return IntentPresentation(
                primarySprite: .gear2,
                frames: [.gear2],
                particle: .steam,
                bubbleKey: "highLoadExertion"
            )
        case .overheated:
            return IntentPresentation(
                primarySprite: .hot_fan,
                frames: [.hot_fan],
                particle: .sweat,
                bubbleKey: "overheated"
            )
        case .celebrateMilestone(let rareHype):
            if rareHype {
                return IntentPresentation(
                    primarySprite: .gear5_hype,
                    frames: [.gear5_hype, .jump_up],
                    frameInterval: 0.35,
                    particle: .clouds,
                    bubbleKey: "celebrateMilestoneRare"
                )
            } else {
                return IntentPresentation(
                    primarySprite: .catch_happy,
                    frames: [.jump_crouch, .jump_up, .catch_happy],
                    frameInterval: 0.22,
                    particle: .sparkles,
                    bubbleKey: "celebrateMilestone",
                    loopAnimation: false
                )
            }
        case .networkLost:
            return IntentPresentation(
                primarySprite: .hang_tired,
                frames: [.hang_tired],
                particle: .questionMark,
                bubbleKey: "networkLost",
                usesRubberArm: true
            )
        case .audioDeviceConnected:
            return IntentPresentation(
                primarySprite: .idle_stand,
                frames: [.idle_stand, .idle_hat_adjust],
                frameInterval: 0.40,
                particle: .musicNotes,
                bubbleKey: "audioDeviceConnected"
            )
        case .externalDeviceMounted:
            return IntentPresentation(
                primarySprite: .peek_notch,
                frames: [.peek_notch, .idle_stand],
                frameInterval: 0.38,
                particle: .sparkles,
                bubbleKey: "externalDeviceMounted"
            )
        case .vibeToMusic:
            return IntentPresentation(
                primarySprite: .idle_stand,
                frames: [.idle_stand, .idle_hat_adjust, .walk_1, .idle_shadow_punch],
                frameInterval: 0.35,
                particle: .musicNotes
            )
        case .newDownloadArrived:
            return IntentPresentation(
                primarySprite: .catch_happy,
                frames: [.jump_up, .catch_happy],
                frameInterval: 0.28,
                particle: .sparkles,
                bubbleKey: "newDownloadArrived",
                loopAnimation: false
            )
        case .celebrateCleanup:
            return IntentPresentation(
                primarySprite: .gomu_grab,
                frames: [.tease_windup, .gomu_grab, .catch_happy],
                frameInterval: 0.22,
                particle: .sparkles,
                bubbleKey: "celebrateCleanup",
                usesRubberArm: true,
                loopAnimation: false
            )
        case .suggestBreak:
            return IntentPresentation(
                primarySprite: .stretch_yawn,
                frames: [.stretch_yawn, .idle_stand],
                frameInterval: 0.55,
                bubbleKey: "suggestBreak"
            )
        case .sleepyNightMood:
            return IntentPresentation(
                primarySprite: .stretch_yawn,
                frames: [.stretch_yawn],
                bubbleKey: "sleepyNightMood"
            )
        case .peekFromNotch:
            return IntentPresentation(
                primarySprite: .notch_head_0,
                frames: [.notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3],
                frameInterval: 0.65,
                isUpsideDownNotch: true
            )
        case .peekFromWindowEdge:
            return IntentPresentation(
                primarySprite: .search_hang_0,
                frames: [.search_hang_0, .search_hang_1],
                frameInterval: 0.70,
                particle: .none,
                usesRubberArm: true
            )
        case .remoteClipboardCaught:
            return IntentPresentation(
                primarySprite: .phone_look_up,
                frames: [.phone_look_up, .phone_leap_catch, .phone_victory],
                frameInterval: 0.42,
                particle: .sparkles,
                bubbleKey: "remoteClipboardCaught",
                loopAnimation: false,
                triggersIncomingParcelArc: true
            )
        case .perchOnSearchBar:
            return IntentPresentation(
                primarySprite: .search_hang_0,
                frames: [.search_hang_0, .search_hang_1],
                frameInterval: 0.85,
                usesRubberArm: true
            )
        case .reactVolumeLoud:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                frames: [.shocked_loud],
                particle: .impactBurst,
                bubbleKey: "reactVolumeLoud"
            )
        case .reactVolumeMuted:
            return IntentPresentation(
                primarySprite: .idle_stand,
                frames: [.idle_stand, .idle_blink],
                frameInterval: 0.65,
                bubbleKey: "reactVolumeMuted"
            )
        case .reactThemeFlash(let isLight):
            return IntentPresentation(
                primarySprite: .shocked_loud,
                frames: [.shocked_loud, .idle_blink],
                frameInterval: 0.32,
                bubbleKey: isLight ? "reactThemeFlashLight" : "reactThemeFlashDark",
                loopAnimation: false
            )
        case .reactAppCrashed:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                frames: [.shocked_loud, .wall_bonk],
                frameInterval: 0.28,
                particle: .impactBurst,
                bubbleKey: "reactAppCrashed"
            )
        case .greetWakeUp(let isEarlyMorning):
            return IntentPresentation(
                primarySprite: .stretch_yawn,
                frames: [.stretch_yawn, .idle_hat_adjust],
                frameInterval: 0.50,
                bubbleKey: isEarlyMorning ? "greetWakeUpEarly" : "greetWakeUpDay",
                loopAnimation: false
            )
        case .photobombPose:
            return IntentPresentation(
                primarySprite: .idle_hat_adjust,
                frames: [.idle_hat_adjust, .catch_happy],
                frameInterval: 0.45,
                particle: .sparkles,
                bubbleKey: "photobombPose"
            )
        case .reactCapsLockYelling:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                frames: [.shocked_loud],
                particle: .impactBurst,
                bubbleKey: "reactCapsLockYelling"
            )
        case .teaseCursor:
            return IntentPresentation(
                primarySprite: .tease_windup,
                frames: [.tease_windup, .gomu_grab],
                frameInterval: 0.18,
                particle: .boopPop,
                bubbleKey: "teaseCursor",
                usesRubberArm: true,
                loopAnimation: false
            )
        case .dodgeCursor:
            return IntentPresentation(
                primarySprite: .somersault_joy,
                frames: [.somersault_joy, .catch_happy],
                frameInterval: 0.36,
                particle: .none,
                loopAnimation: false
            )
        case .clipboardCaught:
            return IntentPresentation(
                primarySprite: .drop_ready,
                frames: [.drop_ready, .phone_leap_catch, .phone_victory],
                frameInterval: 0.30,
                particle: .sparkles,
                bubbleKey: "clipboardCaught",
                loopAnimation: false
            )
        case .doubleClickReact:
            return IntentPresentation(
                primarySprite: .catch_happy,
                frames: [.jump_crouch, .jump_up, .catch_happy],
                frameInterval: 0.18,
                particle: .sparkles,
                bubbleKey: "doubleClick",
                loopAnimation: false
            )
        case .dangling:
            return IntentPresentation(
                primarySprite: .drag_dangle,
                frames: [.drag_dangle]
            )
        }
    }

    public func spriteURL(for sprite: CharacterSpriteID) -> URL? {
        CharacterResourceLocator.resolveSpriteURL(sprite: sprite, in: resourceDirectoryURL)
    }

    public func defaultBubblesURL() -> URL? {
        guard let resourceDirectoryURL else { return nil }
        let url = resourceDirectoryURL.appendingPathComponent("bubbles.json", isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func menuBarIconURL() -> URL? {
        CharacterResourceLocator.resolveMenuBarIconURL(iconName: menuBarIconName, in: resourceDirectoryURL)
    }
}
