import Foundation
import MacAndChibiCore

/// Errors thrown when loading an external folder-based character pack (`.chibipack` or character directory).
public enum DynamicCharacterPackError: Error, LocalizedError, Equatable, Sendable {
    case directoryNotFound(String)
    case manifestMissing(String)
    case invalidManifestID
    case invalidDisplayName

    public var errorDescription: String? {
        switch self {
        case .directoryNotFound(let path):
            return "Character pack directory not found at '\(path)'."
        case .manifestMissing(let path):
            return "Character pack manifest.json missing at '\(path)'."
        case .invalidManifestID:
            return "Character pack manifest id must be non-empty and must not contain path separators."
        case .invalidDisplayName:
            return "Character pack manifest displayName must be non-empty."
        }
    }
}

/// Zero-code character pack loaded dynamically from any valid `.chibipack` bundle or character directory
/// containing `manifest.json`, optional `bubbles.json`, optional menu bar icon, and a `sprites/` folder.
public struct DynamicFolderCharacterPack: CharacterPack, Equatable {
    public let manifest: CharacterManifest
    public let directoryURL: URL

    public var id: String { manifest.id }
    public var displayName: String { manifest.displayName }

    public var author: String {
        if let author = manifest.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            return author
        }
        return "Community"
    }

    public var tagline: String {
        if let tagline = manifest.tagline?.trimmingCharacters(in: .whitespacesAndNewlines), !tagline.isEmpty {
            return tagline
        }
        return "Autonomous Desktop Companion"
    }

    public var motionProfile: MotionProfile { manifest.resolvedMotionProfile }
    public var abilityProfile: AbilityProfile { manifest.resolvedAbilityProfile }
    public var personalityWeights: PersonalityWeights { manifest.personalityWeights }

    public var menuBarIconName: String {
        if let icon = manifest.menuBarIconName?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty {
            return icon
        }
        return "menubar"
    }

    /// Loads and validates a dynamic character pack from `directoryURL` (plain folder or `*.chibipack`).
    public init(directoryURL: URL, fileManager: FileManager = .default) throws {
        let standardized = directoryURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw DynamicCharacterPackError.directoryNotFound(standardized.path)
        }

        let manifestURL = standardized.appendingPathComponent("manifest.json", isDirectory: false)
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            throw DynamicCharacterPackError.manifestMissing(manifestURL.path)
        }

        let loaded = try CharacterManifest.load(from: manifestURL)
        let trimmedID = loaded.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              !trimmedID.contains("/"),
              !trimmedID.contains("\\"),
              !trimmedID.contains("..") else {
            throw DynamicCharacterPackError.invalidManifestID
        }

        let trimmedName = loaded.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw DynamicCharacterPackError.invalidDisplayName
        }

        self.manifest = loaded
        self.directoryURL = standardized
    }

    /// Direct initializer for pre-decoded manifests and resolved directory URLs.
    public init(manifest: CharacterManifest, directoryURL: URL) {
        self.manifest = manifest
        self.directoryURL = directoryURL.standardizedFileURL
    }

    public func presentation(for intent: CompanionIntent) -> IntentPresentation {
        let motion = motionProfile
        let ability = abilityProfile
        let usesHighAnchorTether = ability.usesTetherForHighAnchors
        let usesTetherTraversal = usesHighAnchorTether || ability.traversalStyle == .elasticTether
        let climbInterval = max(0.14, motion.climbCadence * 0.5)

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
                effectCue: usesTetherTraversal ? .tetherReach : .none
            )
        case .wallCling:
            return IntentPresentation(
                primaryPose: .wall_cling,
                frames: [.wall_cling],
                particle: .none,
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
            )
        case .wallClimb:
            return IntentPresentation(
                primaryPose: .climb_reach_left,
                frames: [.climb_reach_left, .climb_pull_left, .climb_reach_right, .climb_pull_right],
                frameInterval: climbInterval,
                particle: .none,
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none,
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
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none,
                speedCoupledFrames: true
            )
        case .menuBarHangPlay:
            return IntentPresentation(
                primaryPose: .hang_play_0,
                frames: [.hang_play_0, .hang_play_1],
                frameInterval: 0.36,
                particle: .none,
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
            )
        case .acrobaticHop:
            return IntentPresentation(
                primaryPose: .jump_up,
                frames: [.jump_crouch, .jump_up],
                frameInterval: 0.22,
                particle: .none
            )
        case .signatureFlourish:
            switch ability.flourishStyle {
            case .tetherStretch:
                return IntentPresentation(
                    primaryPose: .ability_strike,
                    frames: [.ability_strike, .ability_flourish, .somersault_joy, .idle_quirk_a],
                    frameInterval: 0.36,
                    particle: .none
                )
            case .martialForm:
                return IntentPresentation(
                    primaryPose: .ability_strike,
                    frames: [.ability_windup, .ability_strike, .idle_quirk_b, .idle_quirk_a],
                    frameInterval: 0.32,
                    particle: .none
                )
            case .cheerSpin:
                return IntentPresentation(
                    primaryPose: .somersault_joy,
                    frames: [.somersault_joy, .catch_happy, .idle_quirk_a],
                    frameInterval: 0.34,
                    particle: .sparkles
                )
            }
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
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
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
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
            )
        case .warnCriticalBattery:
            return IntentPresentation(
                primaryPose: .hang_tired,
                frames: [.hang_tired, .shocked_loud],
                frameInterval: 0.32,
                bubbleKey: "warnCriticalBattery",
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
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
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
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
            switch ability.cleanupBurstStyle {
            case .tetherStrike:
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
            case .sparkleWave:
                return IntentPresentation(
                    primaryPose: .catch_happy,
                    frames: [.ability_flourish, .catch_happy],
                    frameInterval: 0.24,
                    particle: .sparkles,
                    bubbleKey: "celebrateCleanup",
                    usesCharacterTraversal: false,
                    effectCue: .cleanupBurst,
                    loopAnimation: false
                )
            }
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
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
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
                usesCharacterTraversal: usesHighAnchorTether,
                effectCue: usesHighAnchorTether ? .tetherReach : .none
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
            switch ability.cursorTeaseStyle {
            case .tetherBoop:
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
            case .quickStepPose:
                return IntentPresentation(
                    primaryPose: .ability_windup,
                    frames: [.ability_windup, .ability_strike],
                    frameInterval: 0.16,
                    particle: .actionPop,
                    bubbleKey: "teaseCursor",
                    usesCharacterTraversal: false,
                    effectCue: .none,
                    loopAnimation: false
                )
            case .playfulWave:
                return IntentPresentation(
                    primaryPose: .idle_quirk_a,
                    frames: [.idle_quirk_a, .catch_happy],
                    frameInterval: 0.24,
                    particle: .sparkles,
                    bubbleKey: "teaseCursor",
                    usesCharacterTraversal: false,
                    effectCue: .none,
                    loopAnimation: false
                )
            }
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

    /// Resolves a sprite PNG for `pose`, checking direct overrides first and walking `fallbackPose(for:)`
    /// cleanly so partial custom packs with minimal sprites still render without gaps.
    public func spriteURL(for pose: PoseID) -> URL? {
        var visited = Set<PoseID>()
        var current = pose

        while visited.insert(current).inserted {
            let overrideName = manifest.spriteFileOverrides?[current.rawValue]
            if let resolved = CharacterResourceLocator.resolveSpriteURL(
                pose: current,
                filenameOverride: overrideName,
                in: directoryURL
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
            if let resolved = CharacterResourceLocator.resolveSpriteURL(
                pose: .idle_stand,
                filenameOverride: overrideName,
                in: directoryURL
            ) {
                return resolved
            }
        }

        return nil
    }

    public func defaultBubblesURL() -> URL? {
        let url = directoryURL.appendingPathComponent("bubbles.json", isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func menuBarIconURL() -> URL? {
        CharacterResourceLocator.resolveMenuBarIconURL(iconName: menuBarIconName, in: directoryURL)
    }
}
