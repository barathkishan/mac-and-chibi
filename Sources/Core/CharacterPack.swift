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
    case run_0
    case run_1
    case run_2
    case run_3
    case run_4
    case run_5
    case walk_a
    case walk_b
    case idle_stand
    case idle_blink
    case idle_hat_adjust
    case idle_shadow_punch
    case notch_down_0
    case notch_down_1
    case notch_down_2
    case notch_down_3
    case jump_crouch
    case jump_up
    case air_tumble
    case wall_bonk
    case phone_look_up
    case phone_leap_catch
    case phone_victory
    case tease_windup
    case stroll_0
    case stroll_1
    case stroll_2
    case stroll_3
    case notch_head_0
    case notch_head_1
    case notch_head_2
    case notch_head_3
    case search_hang_0
    case search_hang_1
    case fall_straight
    case drop_ready
    case monkey_hang_0
    case monkey_hang_1
    case wall_cling
    case rubber_stretch
    case wall_climb_0
    case wall_climb_1
    case rubber_punch_air
    case somersault_joy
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
    case dustPuff
    case impactBurst
    case boopPop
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
    public var acrobaticsBias: Double
    public var impulsivenessBias: Double

    private enum CodingKeys: String, CodingKey {
        case energyDecayRate
        case curiosityBias
        case playfulnessBias
        case napBias
        case acrobaticsBias
        case impulsivenessBias
    }

    public init(
        energyDecayRate: Double = 1.0,
        curiosityBias: Double = 1.0,
        playfulnessBias: Double = 1.0,
        napBias: Double = 1.0,
        acrobaticsBias: Double = 1.0,
        impulsivenessBias: Double = 1.0
    ) {
        self.energyDecayRate = energyDecayRate
        self.curiosityBias = curiosityBias
        self.playfulnessBias = playfulnessBias
        self.napBias = napBias
        self.acrobaticsBias = acrobaticsBias
        self.impulsivenessBias = impulsivenessBias
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.energyDecayRate = try container.decodeIfPresent(Double.self, forKey: .energyDecayRate) ?? 1.0
        self.curiosityBias = try container.decodeIfPresent(Double.self, forKey: .curiosityBias) ?? 1.0
        self.playfulnessBias = try container.decodeIfPresent(Double.self, forKey: .playfulnessBias) ?? 1.0
        self.napBias = try container.decodeIfPresent(Double.self, forKey: .napBias) ?? 1.0
        self.acrobaticsBias = try container.decodeIfPresent(Double.self, forKey: .acrobaticsBias) ?? 1.0
        self.impulsivenessBias = try container.decodeIfPresent(Double.self, forKey: .impulsivenessBias) ?? 1.0
    }
}

/// Character-specific visual representation for a universal CompanionIntent.
public struct IntentPresentation: Sendable, Equatable {
    public var primarySprite: CharacterSpriteID
    public var alternateSprite: CharacterSpriteID?
    public var frames: [CharacterSpriteID]
    public var frameInterval: TimeInterval
    public var particle: ParticleKind
    public var bubbleKey: String?
    public var usesRubberArm: Bool
    public var duration: TimeInterval?
    public var loopAnimation: Bool
    public var speedCoupledFrames: Bool
    public var isUpsideDownNotch: Bool
    public var triggersIncomingParcelArc: Bool

    public init(
        primarySprite: CharacterSpriteID,
        alternateSprite: CharacterSpriteID? = nil,
        frames: [CharacterSpriteID]? = nil,
        frameInterval: TimeInterval = 0.25,
        particle: ParticleKind = .none,
        bubbleKey: String? = nil,
        usesRubberArm: Bool = false,
        duration: TimeInterval? = nil,
        loopAnimation: Bool = true,
        speedCoupledFrames: Bool = false,
        isUpsideDownNotch: Bool = false,
        triggersIncomingParcelArc: Bool = false
    ) {
        self.primarySprite = primarySprite
        self.alternateSprite = alternateSprite
        if let frames, !frames.isEmpty {
            self.frames = frames
        } else if let alternateSprite {
            self.frames = [primarySprite, alternateSprite]
        } else {
            self.frames = [primarySprite]
        }
        self.frameInterval = frameInterval
        self.particle = particle
        self.bubbleKey = bubbleKey
        self.usesRubberArm = usesRubberArm
        self.duration = duration
        self.loopAnimation = loopAnimation
        self.speedCoupledFrames = speedCoupledFrames
        self.isUpsideDownNotch = isUpsideDownNotch
        self.triggersIncomingParcelArc = triggersIncomingParcelArc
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
