import Foundation
import CoreGraphics

/// Universal sprite pose identifiers implemented by every CharacterPack.
public enum CharacterSpriteID: String, CaseIterable, Sendable, Codable {
    case idle_sit
    case walk_1
    case walk_2
    case nap
    case hang_tired
    case full_belly
    case gear2
    case hot_fan
    case perch_sit
    case catch_happy
    case gomu_grab
    case drag_dangle
    case peek_notch
    case shocked_loud
    case stretch_yawn
    case gear5_hype
}

/// Visual-only ambient particles rendered around the character.
public enum ParticleKind: String, Sendable, Codable {
    case none
    case steam
    case zzz
    case sparkles
    case musicNotes
    case sweat
    case questionMark
    case clouds
}

/// Traversal physics flavor defined by a CharacterPack.
public enum TraversalStyle: String, Sendable, Codable {
    case rubberSlingshot
    case dashJump
    case floatGlide
}

/// Personality multipliers tuning how the autonomous brain weights drives for a character.
public struct PersonalityWeights: Sendable, Codable, Equatable {
    public var energyDecayRate: Double
    public var curiosityBias: Double
    public var playfulnessBias: Double
    public var napBias: Double

    public init(
        energyDecayRate: Double = 1.0,
        curiosityBias: Double = 1.0,
        playfulnessBias: Double = 1.0,
        napBias: Double = 1.0
    ) {
        self.energyDecayRate = energyDecayRate
        self.curiosityBias = curiosityBias
        self.playfulnessBias = playfulnessBias
        self.napBias = napBias
    }
}

/// Character-specific visual representation for a universal CompanionIntent.
public struct IntentPresentation: Sendable, Equatable {
    public var primarySprite: CharacterSpriteID
    public var alternateSprite: CharacterSpriteID?
    public var frameInterval: TimeInterval
    public var particle: ParticleKind
    public var bubbleKey: String?
    public var usesRubberArm: Bool
    public var duration: TimeInterval?

    public init(
        primarySprite: CharacterSpriteID,
        alternateSprite: CharacterSpriteID? = nil,
        frameInterval: TimeInterval = 0.25,
        particle: ParticleKind = .none,
        bubbleKey: String? = nil,
        usesRubberArm: Bool = false,
        duration: TimeInterval? = nil
    ) {
        self.primarySprite = primarySprite
        self.alternateSprite = alternateSprite
        self.frameInterval = frameInterval
        self.particle = particle
        self.bubbleKey = bubbleKey
        self.usesRubberArm = usesRubberArm
        self.duration = duration
    }
}

/// Pluggable character definition mapping universal brain intentions to character assets and physics.
public protocol CharacterPack: Sendable {
    var id: String { get }
    var displayName: String { get }
    var traversalStyle: TraversalStyle { get }
    var personalityWeights: PersonalityWeights { get }
    var menuBarIconName: String { get }

    func presentation(for intent: CompanionIntent) -> IntentPresentation
    func spriteURL(for sprite: CharacterSpriteID) -> URL?
    func defaultBubblesURL() -> URL?
    func menuBarIconURL() -> URL?
}

/// Pluggable, character-agnostic autonomous decision brain.
public protocol CompanionBrain: AnyObject {
    var characterWeights: PersonalityWeights { get set }

    func tick(world: WorldState, now: Date) -> CompanionIntent
    func notifyUserInteraction(_ event: MacEvent, world: WorldState, now: Date) -> CompanionIntent?
}
