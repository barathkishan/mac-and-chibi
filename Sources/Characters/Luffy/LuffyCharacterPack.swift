import Foundation
import MacAndChibiCore

/// First pluggable v2 CharacterPack for Mac & Chibi: Monkey D. Luffy.
/// Owns all Luffy-specific traits, physics feel, elastic rubber abilities, sprite mappings,
/// and custom CoreGraphics rubber arm renderer exclusively inside `Sources/Characters/Luffy/`.
public struct LuffyCharacterPack: CharacterPack, Equatable {
    public static let characterID = "luffy"

    public static let defaultMotionProfile = MotionProfile(
        squashElasticity: 1.0,
        springStiffness: 290,
        springDamping: 16,
        bounceRestitution: 0.48,
        speedMultiplier: 1.0,
        climbCadence: 0.42,
        gravityScale: 1.0,
        canWallBounce: true,
        canMenuBarHang: true
    )

    public static let defaultAbilityProfile = AbilityProfile(
        traversalStyle: .elasticTether,
        cursorTeaseStyle: .tetherBoop,
        flourishStyle: .tetherStretch,
        cleanupBurstStyle: .tetherStrike,
        maxTetherReach: 220,
        usesTetherForHighAnchors: true
    )

    public static let defaultPersonalityWeights = PersonalityWeights(
        energyDecayRate: 0.90,
        curiosityBias: 1.05,
        playfulnessBias: 1.05,
        napBias: 1.00,
        acrobaticsBias: 0.92,
        impulsivenessBias: 0.85,
        directionConfusionBias: 0.0
    )

    /// Maps universal `PoseID` raw values to Luffy's custom-named PNG filenames (without `.png`).
    /// All remaining poses (including the 8 v2 biomechanical/reaction poses) match `PoseID.rawValue` directly.
    public static let defaultSpriteFileOverrides: [String: String] = [
        PoseID.idle_quirk_a.rawValue: "idle_hat_adjust",
        PoseID.idle_quirk_b.rawValue: "idle_shadow_punch",
        PoseID.hang_play_0.rawValue: "monkey_hang_0",
        PoseID.hang_play_1.rawValue: "monkey_hang_1",
        PoseID.peek_anchor.rawValue: "peek_notch",
        PoseID.notch_peek_0.rawValue: "notch_head_0",
        PoseID.notch_peek_1.rawValue: "notch_head_1",
        PoseID.notch_peek_2.rawValue: "notch_head_2",
        PoseID.notch_peek_3.rawValue: "notch_head_3",
        PoseID.notch_invert_0.rawValue: "notch_down_0",
        PoseID.notch_invert_1.rawValue: "notch_down_1",
        PoseID.notch_invert_2.rawValue: "notch_down_2",
        PoseID.notch_invert_3.rawValue: "notch_down_3",
        PoseID.full_energy.rawValue: "full_belly",
        PoseID.high_load.rawValue: "gear2",
        PoseID.overheated.rawValue: "hot_fan",
        PoseID.milestone_rare.rawValue: "gear5_hype",
        PoseID.ability_windup.rawValue: "tease_windup",
        PoseID.ability_active.rawValue: "gomu_grab",
        PoseID.ability_flourish.rawValue: "rubber_stretch",
        PoseID.ability_strike.rawValue: "rubber_punch_air"
    ]

    public static let defaultManifest = CharacterManifest(
        formatVersion: CharacterManifest.currentFormatVersion,
        id: "luffy",
        displayName: "Monkey D. Luffy",
        author: "Mac & Chibi",
        tagline: "Playful · Elastic Rubber",
        motionProfile: defaultMotionProfile,
        abilityProfile: defaultAbilityProfile,
        traversalStyle: .elasticTether,
        personalityWeights: defaultPersonalityWeights,
        menuBarIconName: "straw_hat",
        spriteFileOverrides: defaultSpriteFileOverrides
    )

    public let manifest: CharacterManifest
    public let resourceDirectoryURL: URL?

    public var id: String { manifest.id }
    public var displayName: String { manifest.displayName }

    public var author: String {
        if let author = manifest.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return author
        }
        return "Mac & Chibi"
    }

    public var tagline: String {
        if let tagline = manifest.tagline?.trimmingCharacters(in: .whitespacesAndNewlines), !tagline.isEmpty {
            return tagline
        }
        return "Playful · Elastic Rubber"
    }

    public var motionProfile: MotionProfile { manifest.motionProfile ?? Self.defaultMotionProfile }
    public var abilityProfile: AbilityProfile { manifest.abilityProfile ?? Self.defaultAbilityProfile }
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

    @MainActor
    public func makeEffectRenderer() -> (any CharacterEffectRenderer)? {
        LuffyRubberArmRenderer()
    }

    /// Returns the base PNG filename (without `.png`) mapped for `pose`.
    public func spriteFilename(for pose: PoseID) -> String {
        if let custom = manifest.spriteFileOverrides?[pose.rawValue], !custom.isEmpty {
            return custom
        }
        if let mapped = Self.defaultSpriteFileOverrides[pose.rawValue] {
            return mapped
        }
        return pose.rawValue
    }

    public func presentation(for intent: CompanionIntent) -> IntentPresentation {
        let climbInterval = max(0.14, motionProfile.climbCadence * 0.5)

        switch intent {
        case .idleSit:
            return IntentPresentation(
                primaryPose: .idle_stand,
                frames: [.idle_stand, .idle_stand, .idle_stand, .idle_stand, .idle_blink],
                frameInterval: 0.7
            )
        case .walkTo, .strollTo:
            return IntentPresentation(
                primaryPose: .stroll_0,
                frames: [.stroll_0, .stroll_1, .stroll_2, .stroll_3],
                frameInterval: 0.18,
                speedCoupledFrames: true
            )
        case .sprintTo, .fleeOffscreen:
            return IntentPresentation(
                primaryPose: .run_0,
                frames: [.run_0, .run_1, .run_2, .run_3, .run_4, .run_5],
                frameInterval: 0.09,
                particle: .none,
                speedCoupledFrames: true
            )
        case .playfulEmote:
            return IntentPresentation(
                primaryPose: .idle_quirk_a,
                frames: [.idle_quirk_a, .idle_quirk_b, .idle_stand],
                frameInterval: 0.42
            )
        case .wallJumpBounce:
            return IntentPresentation(
                primaryPose: .jump_up,
                frames: [.jump_crouch, .jump_up, .air_tumble],
                frameInterval: 0.22,
                particle: .none,
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .wallCling:
            return IntentPresentation(
                primaryPose: .wall_cling,
                frames: [.wall_cling],
                particle: .none,
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .wallClimb:
            return IntentPresentation(
                primaryPose: .climb_reach_left,
                frames: [.climb_reach_left, .climb_pull_left, .climb_reach_right, .climb_pull_right],
                frameInterval: climbInterval,
                particle: .none,
                usesCharacterTraversal: true,
                effectCue: .tetherReach,
                speedCoupledFrames: true
            )
        case .wallSlideDown:
            return IntentPresentation(
                primaryPose: .wall_slide_down,
                frames: [.wall_slide_down],
                frameInterval: 0.25,
                particle: .dustPuff
            )
        case .climbWindowToRooftop:
            return IntentPresentation(
                primaryPose: .climb_reach_left,
                frames: [.climb_reach_left, .climb_pull_left, .climb_reach_right, .climb_pull_right],
                frameInterval: climbInterval,
                particle: .none,
                usesCharacterTraversal: true,
                effectCue: .tetherReach,
                speedCoupledFrames: true
            )
        case .menuBarHangPlay:
            return IntentPresentation(
                primaryPose: .hang_play_0,
                frames: [.hang_play_0, .hang_play_1],
                frameInterval: 0.36,
                particle: .none,
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .acrobaticHop:
            return IntentPresentation(
                primaryPose: .jump_up,
                frames: [.jump_crouch, .jump_up],
                frameInterval: 0.22,
                particle: .none
            )
        case .signatureFlourish:
            return IntentPresentation(
                primaryPose: .ability_strike,
                frames: [.ability_strike, .ability_flourish, .somersault_joy, .idle_quirk_a],
                frameInterval: 0.36,
                particle: .none
            )
        case .recoverBreath:
            return IntentPresentation(
                primaryPose: .recover_breath,
                frames: [.recover_breath, .idle_sit],
                frameInterval: 0.55,
                particle: .sweat,
                bubbleKey: "recoverBreath"
            )
        case .selfRecharge:
            return IntentPresentation(
                primaryPose: .idle_sit,
                frames: [.idle_sit, .stretch_yawn, .idle_stand],
                frameInterval: 0.65,
                particle: .sparkles,
                bubbleKey: "selfRecharge"
            )
        case .braceWind:
            return IntentPresentation(
                primaryPose: .wind_brace,
                frames: [.wind_brace],
                frameInterval: 0.25,
                particle: .dustPuff,
                bubbleKey: "braceWind"
            )
        case .quietCallMode:
            return IntentPresentation(
                primaryPose: .idle_sit,
                frames: [.idle_sit, .idle_blink],
                frameInterval: 0.90,
                particle: .none
            )
        case .thrown:
            return IntentPresentation(
                primaryPose: .air_tumble,
                frames: [.air_tumble],
                particle: .none
            )
        case .perchOnWindow:
            return IntentPresentation(
                primaryPose: .perch_sit,
                frames: [.perch_sit],
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .nap:
            return IntentPresentation(
                primaryPose: .nap,
                frames: [.nap],
                particle: .zzz
            )
        case .wakeStartled:
            return IntentPresentation(
                primaryPose: .shocked_loud,
                frames: [.shocked_loud, .jump_up],
                frameInterval: 0.24,
                loopAnimation: false
            )
        case .peekBackIn:
            return IntentPresentation(
                primaryPose: .notch_peek_0,
                frames: [.notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3],
                frameInterval: 0.65,
                isUpsideDownNotch: true
            )
        case .stealthHide:
            return IntentPresentation(
                primaryPose: .idle_sit,
                frames: [.idle_sit]
            )
        case .quietRespect:
            return IntentPresentation(
                primaryPose: .idle_sit,
                frames: [.idle_sit]
            )
        case .warnLowBattery:
            return IntentPresentation(
                primaryPose: .hang_tired,
                frames: [.hang_tired],
                bubbleKey: "warnLowBattery",
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .warnCriticalBattery:
            return IntentPresentation(
                primaryPose: .hang_tired,
                frames: [.hang_tired, .shocked_loud],
                frameInterval: 0.32,
                bubbleKey: "warnCriticalBattery",
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .relievedPowerConnected:
            return IntentPresentation(
                primaryPose: .catch_happy,
                frames: [.jump_up, .catch_happy],
                frameInterval: 0.28,
                particle: .sparkles,
                bubbleKey: "relievedPowerConnected",
                loopAnimation: false
            )
        case .celebrateFullEnergy:
            return IntentPresentation(
                primaryPose: .full_energy,
                frames: [.full_energy, .catch_happy],
                frameInterval: 0.45,
                particle: .sparkles,
                bubbleKey: "celebrateFullEnergy"
            )
        case .highLoadExertion:
            return IntentPresentation(
                primaryPose: .high_load,
                frames: [.high_load],
                particle: .steam,
                bubbleKey: "highLoadExertion"
            )
        case .overheated:
            return IntentPresentation(
                primaryPose: .overheated,
                frames: [.overheated],
                particle: .sweat,
                bubbleKey: "overheated"
            )
        case .celebrateMilestone(let rareHype):
            if rareHype {
                return IntentPresentation(
                    primaryPose: .milestone_rare,
                    frames: [.milestone_rare, .jump_up],
                    frameInterval: 0.35,
                    particle: .auraClouds,
                    bubbleKey: "celebrateMilestoneRare"
                )
            } else {
                return IntentPresentation(
                    primaryPose: .catch_happy,
                    frames: [.jump_crouch, .jump_up, .catch_happy],
                    frameInterval: 0.22,
                    particle: .sparkles,
                    bubbleKey: "celebrateMilestone",
                    loopAnimation: false
                )
            }
        case .networkLost:
            return IntentPresentation(
                primaryPose: .hang_tired,
                frames: [.hang_tired],
                particle: .questionMark,
                bubbleKey: "networkLost",
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .audioDeviceConnected:
            return IntentPresentation(
                primaryPose: .idle_stand,
                frames: [.idle_stand, .idle_quirk_a],
                frameInterval: 0.40,
                particle: .musicNotes,
                bubbleKey: "audioDeviceConnected"
            )
        case .externalDeviceMounted:
            return IntentPresentation(
                primaryPose: .peek_anchor,
                frames: [.peek_anchor, .idle_stand],
                frameInterval: 0.38,
                particle: .sparkles,
                bubbleKey: "externalDeviceMounted"
            )
        case .vibeToMusic:
            return IntentPresentation(
                primaryPose: .idle_stand,
                frames: [.idle_stand, .idle_quirk_a, .walk_1, .idle_quirk_b],
                frameInterval: 0.35,
                particle: .musicNotes
            )
        case .newDownloadArrived:
            return IntentPresentation(
                primaryPose: .catch_happy,
                frames: [.jump_up, .catch_happy],
                frameInterval: 0.28,
                particle: .sparkles,
                bubbleKey: "newDownloadArrived",
                loopAnimation: false
            )
        case .celebrateCleanup:
            return IntentPresentation(
                primaryPose: .ability_active,
                frames: [.ability_windup, .ability_active, .catch_happy],
                frameInterval: 0.22,
                particle: .sparkles,
                bubbleKey: "celebrateCleanup",
                usesCharacterTraversal: true,
                effectCue: .cleanupBurst,
                loopAnimation: false
            )
        case .suggestBreak:
            return IntentPresentation(
                primaryPose: .stretch_yawn,
                frames: [.stretch_yawn, .idle_stand],
                frameInterval: 0.55,
                bubbleKey: "suggestBreak"
            )
        case .sleepyNightMood:
            return IntentPresentation(
                primaryPose: .stretch_yawn,
                frames: [.stretch_yawn],
                bubbleKey: "sleepyNightMood"
            )
        case .peekFromNotch:
            return IntentPresentation(
                primaryPose: .notch_peek_0,
                frames: [.notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3],
                frameInterval: 0.65,
                isUpsideDownNotch: true
            )
        case .peekFromWindowEdge:
            return IntentPresentation(
                primaryPose: .search_hang_0,
                frames: [.search_hang_0, .search_hang_1],
                frameInterval: 0.70,
                particle: .none,
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .remoteClipboardCaught:
            return IntentPresentation(
                primaryPose: .phone_look_up,
                frames: [.phone_look_up, .phone_leap_catch, .phone_victory],
                frameInterval: 0.42,
                particle: .sparkles,
                bubbleKey: "remoteClipboardCaught",
                effectCue: .incomingParcel,
                loopAnimation: false
            )
        case .perchOnSearchBar:
            return IntentPresentation(
                primaryPose: .search_hang_0,
                frames: [.search_hang_0, .search_hang_1],
                frameInterval: 0.85,
                usesCharacterTraversal: true,
                effectCue: .tetherReach
            )
        case .reactVolumeLoud:
            return IntentPresentation(
                primaryPose: .shocked_loud,
                frames: [.shocked_loud],
                particle: .impactBurst,
                bubbleKey: "reactVolumeLoud"
            )
        case .reactVolumeMuted:
            return IntentPresentation(
                primaryPose: .idle_stand,
                frames: [.idle_stand, .idle_blink],
                frameInterval: 0.65,
                bubbleKey: "reactVolumeMuted"
            )
        case .reactThemeFlash(let isLight):
            return IntentPresentation(
                primaryPose: .shocked_loud,
                frames: [.shocked_loud, .idle_blink],
                frameInterval: 0.32,
                bubbleKey: isLight ? "reactThemeFlashLight" : "reactThemeFlashDark",
                loopAnimation: false
            )
        case .reactAppCrashed:
            return IntentPresentation(
                primaryPose: .shocked_loud,
                frames: [.shocked_loud, .wall_bonk],
                frameInterval: 0.28,
                particle: .impactBurst,
                bubbleKey: "reactAppCrashed"
            )
        case .greetWakeUp(let isEarlyMorning):
            return IntentPresentation(
                primaryPose: .stretch_yawn,
                frames: [.stretch_yawn, .idle_quirk_a],
                frameInterval: 0.50,
                bubbleKey: isEarlyMorning ? "greetWakeUpEarly" : "greetWakeUpDay",
                loopAnimation: false
            )
        case .photobombPose:
            return IntentPresentation(
                primaryPose: .idle_quirk_a,
                frames: [.idle_quirk_a, .catch_happy],
                frameInterval: 0.45,
                particle: .sparkles,
                bubbleKey: "photobombPose"
            )
        case .reactCapsLockYelling:
            return IntentPresentation(
                primaryPose: .shocked_loud,
                frames: [.shocked_loud],
                particle: .impactBurst,
                bubbleKey: "reactCapsLockYelling"
            )
        case .teaseCursor:
            return IntentPresentation(
                primaryPose: .ability_windup,
                frames: [.ability_windup, .ability_active],
                frameInterval: 0.18,
                particle: .actionPop,
                bubbleKey: "teaseCursor",
                usesCharacterTraversal: true,
                effectCue: .tetherReach,
                loopAnimation: false
            )
        case .dodgeCursor:
            return IntentPresentation(
                primaryPose: .somersault_joy,
                frames: [.somersault_joy, .catch_happy],
                frameInterval: 0.36,
                particle: .none,
                loopAnimation: false
            )
        case .processingDrop:
            return IntentPresentation(
                primaryPose: .high_load,
                frames: [.drop_ready, .high_load],
                frameInterval: 0.35,
                particle: .sparkles,
                bubbleKey: "processingDrop"
            )
        case .clipboardCaught(let kind):
            let bubbleKey: String
            switch kind {
            case .image:
                bubbleKey = "clipboardCaughtImage"
            case .pdf:
                bubbleKey = "clipboardCaughtPdf"
            case .audio:
                bubbleKey = "clipboardCaughtAudio"
            case .url:
                bubbleKey = "clipboardCaughtLink"
            case .text:
                bubbleKey = "clipboardCaughtText"
            case .file:
                bubbleKey = "clipboardCaughtFile"
            case .generic:
                bubbleKey = "clipboardCaught"
            }
            return IntentPresentation(
                primaryPose: .drop_ready,
                frames: [.drop_ready, .phone_leap_catch, .phone_victory],
                frameInterval: 0.30,
                particle: .sparkles,
                bubbleKey: bubbleKey,
                effectCue: .clipboardShockwave,
                loopAnimation: false
            )
        case .agentNotification(let needsInput):
            return IntentPresentation(
                primaryPose: .idle_quirk_a,
                frames: [.idle_quirk_a, .catch_happy],
                frameInterval: 0.42,
                particle: needsInput ? .sparkles : .none,
                bubbleKey: needsInput ? "agentWaiting" : "agentDone"
            )
        case .remoteServerHighLoad:
            return IntentPresentation(
                primaryPose: .high_load,
                frames: [.high_load],
                particle: .steam,
                bubbleKey: "remoteServerHighLoad"
            )
        case .remoteServerPaused:
            return IntentPresentation(
                primaryPose: .catch_happy,
                frames: [.idle_quirk_a, .catch_happy],
                frameInterval: 0.34,
                particle: .none,
                bubbleKey: "remoteServerPaused",
                loopAnimation: false
            )
        case .lateNightStreakNoticed:
            return IntentPresentation(
                primaryPose: .stretch_yawn,
                frames: [.stretch_yawn, .idle_blink],
                frameInterval: 0.55,
                particle: .none,
                bubbleKey: "lateNightStreak"
            )
        case .celebrateMarathonSurvived:
            return IntentPresentation(
                primaryPose: .milestone_rare,
                frames: [.milestone_rare, .jump_up, .catch_happy],
                frameInterval: 0.35,
                particle: .auraClouds,
                bubbleKey: "marathonSurvived"
            )
        case .doubleClickReact:
            return IntentPresentation(
                primaryPose: .catch_happy,
                frames: [.jump_crouch, .jump_up, .catch_happy],
                frameInterval: 0.18,
                particle: .sparkles,
                bubbleKey: "doubleClick",
                loopAnimation: false
            )
        case .dangling:
            return IntentPresentation(
                primaryPose: .drag_dangle,
                frames: [.drag_dangle]
            )
        }
    }

    public func metrics(for pose: PoseID) -> SpriteMetrics {
        if let explicit = manifest.spriteMetrics?[pose.rawValue] {
            return explicit
        }
        return CharacterManifest.defaultMetrics(for: pose)
    }

    public func spriteURL(for pose: PoseID) -> URL? {
        var visited = Set<PoseID>()
        var current = pose

        while visited.insert(current).inserted {
            let overrideName = manifest.spriteFileOverrides?[current.rawValue]
                ?? Self.defaultSpriteFileOverrides[current.rawValue]
            if let resolved = CharacterResourceLocator.resolveSpriteURL(
                pose: current,
                filenameOverride: overrideName,
                in: resourceDirectoryURL
            ) {
                return resolved
            }
            let next = fallbackPose(for: current)
            if next == current {
                break
            }
            current = next
        }

        if !visited.contains(.idle_stand) {
            let overrideName = manifest.spriteFileOverrides?[PoseID.idle_stand.rawValue]
                ?? Self.defaultSpriteFileOverrides[PoseID.idle_stand.rawValue]
            if let resolved = CharacterResourceLocator.resolveSpriteURL(
                pose: .idle_stand,
                filenameOverride: overrideName,
                in: resourceDirectoryURL
            ) {
                return resolved
            }
        }

        return nil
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
