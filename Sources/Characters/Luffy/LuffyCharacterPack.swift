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
            energyDecayRate: 0.9,
            curiosityBias: 1.25,
            playfulnessBias: 1.35,
            napBias: 1.1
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
            return IntentPresentation(primarySprite: .idle_sit)
        case .walkTo:
            return IntentPresentation(
                primarySprite: .walk_1,
                alternateSprite: .walk_2,
                frameInterval: 0.18
            )
        case .perchOnWindow:
            return IntentPresentation(
                primarySprite: .perch_sit,
                usesRubberArm: true
            )
        case .nap:
            return IntentPresentation(
                primarySprite: .nap,
                particle: .zzz
            )
        case .wakeStartled:
            return IntentPresentation(primarySprite: .shocked_loud)
        case .fleeOffscreen:
            return IntentPresentation(
                primarySprite: .walk_2,
                alternateSprite: .walk_1,
                frameInterval: 0.10
            )
        case .peekBackIn:
            return IntentPresentation(primarySprite: .peek_notch)
        case .stealthHide:
            return IntentPresentation(primarySprite: .idle_sit)
        case .quietRespect:
            return IntentPresentation(primarySprite: .idle_sit)
        case .warnLowBattery:
            return IntentPresentation(
                primarySprite: .hang_tired,
                bubbleKey: "warnLowBattery",
                usesRubberArm: true
            )
        case .warnCriticalBattery:
            return IntentPresentation(
                primarySprite: .hang_tired,
                alternateSprite: .shocked_loud,
                bubbleKey: "warnCriticalBattery",
                usesRubberArm: true
            )
        case .relievedPowerConnected:
            return IntentPresentation(
                primarySprite: .catch_happy,
                particle: .sparkles,
                bubbleKey: "relievedPowerConnected"
            )
        case .celebrateFullEnergy:
            return IntentPresentation(
                primarySprite: .full_belly,
                bubbleKey: "celebrateFullEnergy"
            )
        case .highLoadExertion:
            return IntentPresentation(
                primarySprite: .gear2,
                particle: .steam,
                bubbleKey: "highLoadExertion"
            )
        case .overheated:
            return IntentPresentation(
                primarySprite: .hot_fan,
                particle: .sweat,
                bubbleKey: "overheated"
            )
        case .celebrateMilestone(let rareHype):
            if rareHype {
                return IntentPresentation(
                    primarySprite: .gear5_hype,
                    particle: .clouds,
                    bubbleKey: "celebrateMilestoneRare"
                )
            } else {
                return IntentPresentation(
                    primarySprite: .catch_happy,
                    particle: .sparkles,
                    bubbleKey: "celebrateMilestone"
                )
            }
        case .networkLost:
            return IntentPresentation(
                primarySprite: .hang_tired,
                particle: .questionMark,
                bubbleKey: "networkLost",
                usesRubberArm: true
            )
        case .audioDeviceConnected:
            return IntentPresentation(
                primarySprite: .idle_sit,
                particle: .musicNotes,
                bubbleKey: "audioDeviceConnected"
            )
        case .externalDeviceMounted:
            return IntentPresentation(
                primarySprite: .peek_notch,
                particle: .sparkles,
                bubbleKey: "externalDeviceMounted"
            )
        case .vibeToMusic:
            return IntentPresentation(
                primarySprite: .idle_sit,
                alternateSprite: .walk_1,
                frameInterval: 0.35,
                particle: .musicNotes
            )
        case .newDownloadArrived:
            return IntentPresentation(
                primarySprite: .catch_happy,
                particle: .sparkles,
                bubbleKey: "newDownloadArrived"
            )
        case .celebrateCleanup:
            return IntentPresentation(
                primarySprite: .gomu_grab,
                particle: .sparkles,
                bubbleKey: "celebrateCleanup",
                usesRubberArm: true
            )
        case .suggestBreak:
            return IntentPresentation(
                primarySprite: .stretch_yawn,
                bubbleKey: "suggestBreak"
            )
        case .sleepyNightMood:
            return IntentPresentation(
                primarySprite: .stretch_yawn,
                alternateSprite: .nap,
                particle: .zzz,
                bubbleKey: "sleepyNightMood"
            )
        case .peekFromNotch:
            return IntentPresentation(primarySprite: .peek_notch)
        case .remoteClipboardCaught:
            return IntentPresentation(
                primarySprite: .catch_happy,
                particle: .sparkles,
                bubbleKey: "remoteClipboardCaught"
            )
        case .perchOnSearchBar:
            return IntentPresentation(
                primarySprite: .perch_sit,
                usesRubberArm: true
            )
        case .reactVolumeLoud:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                bubbleKey: "reactVolumeLoud"
            )
        case .reactVolumeMuted:
            return IntentPresentation(
                primarySprite: .idle_sit,
                bubbleKey: "reactVolumeMuted"
            )
        case .reactThemeFlash(let isLight):
            return IntentPresentation(
                primarySprite: .shocked_loud,
                bubbleKey: isLight ? "reactThemeFlashLight" : "reactThemeFlashDark"
            )
        case .reactAppCrashed:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                bubbleKey: "reactAppCrashed"
            )
        case .greetWakeUp(let isEarlyMorning):
            return IntentPresentation(
                primarySprite: .stretch_yawn,
                bubbleKey: isEarlyMorning ? "greetWakeUpEarly" : "greetWakeUpDay"
            )
        case .photobombPose:
            return IntentPresentation(
                primarySprite: .idle_sit,
                particle: .sparkles,
                bubbleKey: "photobombPose"
            )
        case .reactCapsLockYelling:
            return IntentPresentation(
                primarySprite: .shocked_loud,
                bubbleKey: "reactCapsLockYelling"
            )
        case .teaseCursor:
            return IntentPresentation(
                primarySprite: .gomu_grab,
                usesRubberArm: true
            )
        case .clipboardCaught:
            return IntentPresentation(
                primarySprite: .catch_happy,
                particle: .sparkles,
                bubbleKey: "clipboardCaught"
            )
        case .doubleClickReact:
            return IntentPresentation(
                primarySprite: .catch_happy,
                particle: .sparkles,
                bubbleKey: "doubleClick"
            )
        case .dangling:
            return IntentPresentation(primarySprite: .drag_dangle)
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
