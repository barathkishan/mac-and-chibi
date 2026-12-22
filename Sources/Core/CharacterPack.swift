import Foundation
import CoreGraphics

/// Visual-only ambient particles rendered around the character.
public enum ParticleKind: String, Sendable, Codable, Equatable {
    case none
    case steam
    case zzz
    case sparkles
    case musicNotes
    case sweat
    case questionMark
    case auraClouds
    case dustPuff
    case impactBurst
    case actionPop
}

/// High-level traversal style declared by a CharacterPack.
public enum TraversalStyle: String, Sendable, Codable, Equatable {
    case elasticTether
    case dashJump
    case floatGlide
}

/// Character-defined hover-tease style when cursor lingers nearby.
public enum CursorTeaseStyle: String, Sendable, Codable, Equatable {
    case tetherBoop
    case quickStepPose
    case playfulWave
}

/// Character-defined in-place flourish style for `.signatureFlourish`.
public enum FlourishStyle: String, Sendable, Codable, Equatable {
    case tetherStretch
    case martialForm
    case cheerSpin
}

/// Character-defined celebration burst style for cleanup / milestones.
public enum CleanupBurstStyle: String, Sendable, Codable, Equatable {
    case tetherStrike
    case sparkleWave
}

/// Typed visual effect cue requested by a presentation (replaces string heuristics).
public enum EffectCue: String, Sendable, Codable, Equatable {
    case none
    case tetherReach
    case cleanupBurst
    case incomingParcel
    case clipboardShockwave
}

/// Character-owned physical feel and locomotion parameters.
public struct MotionProfile: Sendable, Codable, Equatable {
    public var squashElasticity: CGFloat
    public var springStiffness: CGFloat
    public var springDamping: CGFloat
    public var bounceRestitution: CGFloat
    public var speedMultiplier: CGFloat
    public var climbCadence: TimeInterval
    public var gravityScale: CGFloat
    public var canWallBounce: Bool
    public var canMenuBarHang: Bool

    public init(
        squashElasticity: CGFloat = 1.0,
        springStiffness: CGFloat = 290,
        springDamping: CGFloat = 16,
        bounceRestitution: CGFloat = 0.48,
        speedMultiplier: CGFloat = 1.0,
        climbCadence: TimeInterval = 0.42,
        gravityScale: CGFloat = 1.0,
        canWallBounce: Bool = true,
        canMenuBarHang: Bool = true
    ) {
        self.squashElasticity = squashElasticity
        self.springStiffness = springStiffness
        self.springDamping = springDamping
        self.bounceRestitution = bounceRestitution
        self.speedMultiplier = speedMultiplier
        self.climbCadence = climbCadence
        self.gravityScale = gravityScale
        self.canWallBounce = canWallBounce
        self.canMenuBarHang = canMenuBarHang
    }
}

/// Character-owned traversal, tease, flourish, and special ability mechanics.
public struct AbilityProfile: Sendable, Codable, Equatable {
    public var traversalStyle: TraversalStyle
    public var cursorTeaseStyle: CursorTeaseStyle
    public var flourishStyle: FlourishStyle
    public var cleanupBurstStyle: CleanupBurstStyle
    public var maxTetherReach: CGFloat
    public var usesTetherForHighAnchors: Bool

    public init(
        traversalStyle: TraversalStyle = .dashJump,
        cursorTeaseStyle: CursorTeaseStyle = .playfulWave,
        flourishStyle: FlourishStyle = .cheerSpin,
        cleanupBurstStyle: CleanupBurstStyle = .sparkleWave,
        maxTetherReach: CGFloat = 220,
        usesTetherForHighAnchors: Bool = false
    ) {
        self.traversalStyle = traversalStyle
        self.cursorTeaseStyle = cursorTeaseStyle
        self.flourishStyle = flourishStyle
        self.cleanupBurstStyle = cleanupBurstStyle
        self.maxTetherReach = maxTetherReach
        self.usesTetherForHighAnchors = usesTetherForHighAnchors
    }
}

/// Normalized visual content insets & anchoring metadata for a single sprite canvas (`0.0...1.0`).
/// Allows zero-gap alignment on walls, notches, and window edges for any character pack or scale.
public struct SpriteMetrics: Sendable, Codable, Equatable {
    public var leftInset: CGFloat
    public var rightInset: CGFloat
    public var topInset: CGFloat
    public var bottomInset: CGFloat
    public var isTopAnchored: Bool
    public var visualTopRatio: CGFloat
    public var visualBottomRatio: CGFloat

    public init(
        leftInset: CGFloat = 0.22,
        rightInset: CGFloat = 0.22,
        topInset: CGFloat = 0.14,
        bottomInset: CGFloat = 0.0,
        isTopAnchored: Bool = false,
        visualTopRatio: CGFloat = 0.86,
        visualBottomRatio: CGFloat = 0.0
    ) {
        self.leftInset = leftInset
        self.rightInset = rightInset
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.isTopAnchored = isTopAnchored
        self.visualTopRatio = visualTopRatio
        self.visualBottomRatio = visualBottomRatio
    }

    /// Distance from sprite horizontal center (`0.5`) to the visible outer contact edge on the given side.
    public func contactOffsetFromCenter(facingRight: Bool) -> CGFloat {
        let edgeInset = facingRight ? rightInset : leftInset
        return max(0.14, min(0.48, 0.5 - edgeInset))
    }
}

/// Personality multipliers tuning how the autonomous brain weights drives for a character.
public struct PersonalityWeights: Sendable, Codable, Equatable {
    public var energyDecayRate: Double
    public var curiosityBias: Double
    public var playfulnessBias: Double
    public var napBias: Double
    public var acrobaticsBias: Double
    public var impulsivenessBias: Double
    public var directionConfusionBias: Double

    private enum CodingKeys: String, CodingKey {
        case energyDecayRate
        case curiosityBias
        case playfulnessBias
        case napBias
        case acrobaticsBias
        case impulsivenessBias
        case directionConfusionBias
    }

    public init(
        energyDecayRate: Double = 1.0,
        curiosityBias: Double = 1.0,
        playfulnessBias: Double = 1.0,
        napBias: Double = 1.0,
        acrobaticsBias: Double = 1.0,
        impulsivenessBias: Double = 1.0,
        directionConfusionBias: Double = 0.0
    ) {
        self.energyDecayRate = energyDecayRate
        self.curiosityBias = curiosityBias
        self.playfulnessBias = playfulnessBias
        self.napBias = napBias
        self.acrobaticsBias = acrobaticsBias
        self.impulsivenessBias = impulsivenessBias
        self.directionConfusionBias = directionConfusionBias
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.energyDecayRate = try container.decodeIfPresent(Double.self, forKey: .energyDecayRate) ?? 1.0
        self.curiosityBias = try container.decodeIfPresent(Double.self, forKey: .curiosityBias) ?? 1.0
        self.playfulnessBias = try container.decodeIfPresent(Double.self, forKey: .playfulnessBias) ?? 1.0
        self.napBias = try container.decodeIfPresent(Double.self, forKey: .napBias) ?? 1.0
        self.acrobaticsBias = try container.decodeIfPresent(Double.self, forKey: .acrobaticsBias) ?? 1.0
        self.impulsivenessBias = try container.decodeIfPresent(Double.self, forKey: .impulsivenessBias) ?? 1.0
        self.directionConfusionBias = try container.decodeIfPresent(Double.self, forKey: .directionConfusionBias) ?? 0.0
    }
}

/// Character-specific visual representation for a universal CompanionIntent.
public struct IntentPresentation: Sendable, Equatable {
    public var primaryPose: PoseID
    public var alternatePose: PoseID?
    public var frames: [PoseID]
    public var frameInterval: TimeInterval
    public var particle: ParticleKind
    public var bubbleKey: String?
    public var usesCharacterTraversal: Bool
    public var effectCue: EffectCue
    public var duration: TimeInterval?
    public var loopAnimation: Bool
    public var speedCoupledFrames: Bool
    public var isUpsideDownNotch: Bool

    public init(
        primaryPose: PoseID,
        alternatePose: PoseID? = nil,
        frames: [PoseID]? = nil,
        frameInterval: TimeInterval = 0.25,
        particle: ParticleKind = .none,
        bubbleKey: String? = nil,
        usesCharacterTraversal: Bool = false,
        effectCue: EffectCue = .none,
        duration: TimeInterval? = nil,
        loopAnimation: Bool = true,
        speedCoupledFrames: Bool = false,
        isUpsideDownNotch: Bool = false
    ) {
        self.primaryPose = primaryPose
        self.alternatePose = alternatePose
        if let frames, !frames.isEmpty {
            self.frames = frames
        } else if let alternatePose {
            self.frames = [primaryPose, alternatePose]
        } else {
            self.frames = [primaryPose]
        }
        self.frameInterval = frameInterval
        self.particle = particle
        self.bubbleKey = bubbleKey
        self.usesCharacterTraversal = usesCharacterTraversal
        self.effectCue = effectCue
        self.duration = duration
        self.loopAnimation = loopAnimation
        self.speedCoupledFrames = speedCoupledFrames
        self.isUpsideDownNotch = isUpsideDownNotch
    }
}

/// Discrete phase of an anchor/notch catch animation.
public enum AnchorCatchPhase: Sendable, Equatable {
    case none
    case aimAndShoot
    case tensionPull
    case travelClimb
    case settledPeek
}

/// Discrete phase of the 4-beat biomechanical wall climbing animation.
public enum ClimbAnimationStep: Sendable, Equatable {
    case none
    case reachLeft
    case pullLeft
    case reachRight
    case pullRight
    case pauseBreath
    case slideDown
    case ledgeVault
}

/// Immutable frame context passed from Overlay to a CharacterPack to resolve the exact `PoseID`.
/// Keeps Overlay 100% decoupled from character-specific sprite logic.
public struct CharacterPoseContext: Sendable, Equatable {
    public var intent: CompanionIntent
    public var presentation: IntentPresentation
    public var intentElapsed: TimeInterval
    public var animationElapsed: TimeInterval
    public var strideDistance: CGFloat
    public var climbDistance: CGFloat
    public var isDragging: Bool
    public var isDragHoveringContent: Bool
    public var isWallBonking: Bool
    public var isThrown: Bool
    public var isDodgingCursor: Bool
    public var isFalling: Bool
    public var isStraightFall: Bool
    public var isMoving: Bool
    public var isWallClinging: Bool
    public var isWallClimbing: Bool
    public var climbStep: ClimbAnimationStep
    public var isMenuBarPlayHanging: Bool
    public var anchorCatchPhase: AnchorCatchPhase
    public var isHopCrouching: Bool
    public var isHopAirborne: Bool
    public var isCrouchingBeforeJump: Bool
    public var isJumpingArc: Bool
    public var isUsingTraversalAbility: Bool
    public var isWindowEdgePeeking: Bool
    public var isCursorAttentionBraking: Bool
    public var isRooftopPatrolling: Bool
    public var isFollowingCursor: Bool
    public var isBracingWind: Bool
    public var isRecoveringBreath: Bool

    public init(
        intent: CompanionIntent,
        presentation: IntentPresentation,
        intentElapsed: TimeInterval = 0,
        animationElapsed: TimeInterval = 0,
        strideDistance: CGFloat = 0,
        climbDistance: CGFloat = 0,
        isDragging: Bool = false,
        isDragHoveringContent: Bool = false,
        isWallBonking: Bool = false,
        isThrown: Bool = false,
        isDodgingCursor: Bool = false,
        isFalling: Bool = false,
        isStraightFall: Bool = false,
        isMoving: Bool = false,
        isWallClinging: Bool = false,
        isWallClimbing: Bool = false,
        climbStep: ClimbAnimationStep = .none,
        isMenuBarPlayHanging: Bool = false,
        anchorCatchPhase: AnchorCatchPhase = .none,
        isHopCrouching: Bool = false,
        isHopAirborne: Bool = false,
        isCrouchingBeforeJump: Bool = false,
        isJumpingArc: Bool = false,
        isUsingTraversalAbility: Bool = false,
        isWindowEdgePeeking: Bool = false,
        isCursorAttentionBraking: Bool = false,
        isRooftopPatrolling: Bool = false,
        isFollowingCursor: Bool = false,
        isBracingWind: Bool = false,
        isRecoveringBreath: Bool = false
    ) {
        self.intent = intent
        self.presentation = presentation
        self.intentElapsed = intentElapsed
        self.animationElapsed = animationElapsed
        self.strideDistance = strideDistance
        self.climbDistance = climbDistance
        self.isDragging = isDragging
        self.isDragHoveringContent = isDragHoveringContent
        self.isWallBonking = isWallBonking
        self.isThrown = isThrown
        self.isDodgingCursor = isDodgingCursor
        self.isFalling = isFalling
        self.isStraightFall = isStraightFall
        self.isMoving = isMoving
        self.isWallClinging = isWallClinging
        self.isWallClimbing = isWallClimbing
        self.climbStep = climbStep
        self.isMenuBarPlayHanging = isMenuBarPlayHanging
        self.anchorCatchPhase = anchorCatchPhase
        self.isHopCrouching = isHopCrouching
        self.isHopAirborne = isHopAirborne
        self.isCrouchingBeforeJump = isCrouchingBeforeJump
        self.isJumpingArc = isJumpingArc
        self.isUsingTraversalAbility = isUsingTraversalAbility
        self.isWindowEdgePeeking = isWindowEdgePeeking
        self.isCursorAttentionBraking = isCursorAttentionBraking
        self.isRooftopPatrolling = isRooftopPatrolling
        self.isFollowingCursor = isFollowingCursor
        self.isBracingWind = isBracingWind
        self.isRecoveringBreath = isRecoveringBreath
    }
}

/// Pluggable character definition owning its assets, physics feel, abilities, sprite bounds, and custom effects.
public protocol CharacterPack: Sendable {
    var id: String { get }
    var displayName: String { get }
    var author: String { get }
    var tagline: String { get }
    var motionProfile: MotionProfile { get }
    var abilityProfile: AbilityProfile { get }
    var personalityWeights: PersonalityWeights { get }
    var menuBarIconName: String { get }

    /// Optional bespoke effect renderer (owned by the character pack; nil uses built-in declarative traversal effects).
    @MainActor
    func makeEffectRenderer() -> (any CharacterEffectRenderer)?

    func presentation(for intent: CompanionIntent) -> IntentPresentation
    func resolvePose(context: CharacterPoseContext) -> PoseID
    func fallbackPose(for pose: PoseID) -> PoseID
    func metrics(for pose: PoseID) -> SpriteMetrics
    func spriteURL(for pose: PoseID) -> URL?
    func defaultBubblesURL() -> URL?
    func menuBarIconURL() -> URL?
}

public extension CharacterPack {
    var author: String { "Community" }
    var tagline: String { "Autonomous Desktop Companion" }
    var traversalStyle: TraversalStyle { abilityProfile.traversalStyle }

    @MainActor
    func makeEffectRenderer() -> (any CharacterEffectRenderer)? { nil }

    func resolvePose(context: CharacterPoseContext) -> PoseID {
        if context.isDragging { return .drag_dangle }
        if context.isDragHoveringContent { return .drop_ready }
        if context.isWallBonking { return .wall_bonk }
        if context.isThrown { return .air_tumble }
        if context.isBracingWind { return .wind_brace }
        if context.isRecoveringBreath { return .recover_breath }
        if context.isDodgingCursor && context.isFalling { return .somersault_joy }
        if context.isStraightFall && context.isFalling { return .fall_straight }

        switch context.climbStep {
        case .reachLeft: return .climb_reach_left
        case .pullLeft: return .climb_pull_left
        case .reachRight: return .climb_reach_right
        case .pullRight: return .climb_pull_right
        case .pauseBreath: return .wall_cling
        case .slideDown: return .wall_slide_down
        case .ledgeVault: return .wall_ledge_vault
        case .none: break
        }

        if context.isWallClinging { return .wall_cling }
        if context.isWallClimbing {
            return Int(context.climbDistance / 14) % 2 == 0 ? .wall_climb_0 : .wall_climb_1
        }
        if context.isMenuBarPlayHanging {
            let idx = Int(context.animationElapsed / 0.36) % 2
            return idx == 0 ? .hang_play_0 : .hang_play_1
        }

        switch context.anchorCatchPhase {
        case .aimAndShoot: return .jump_crouch
        case .tensionPull: return .ability_active
        case .travelClimb: return .jump_up
        case .settledPeek:
            let frames: [PoseID] = [.notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3]
            let interval = max(0.14, context.presentation.frameInterval)
            return frames[Int(context.animationElapsed / interval) % frames.count]
        case .none: break
        }

        if context.isHopCrouching || context.isCrouchingBeforeJump { return .jump_crouch }
        if context.isHopAirborne || context.isJumpingArc { return .jump_up }
        if context.isUsingTraversalAbility { return .ability_active }

        if context.isWindowEdgePeeking {
            let frames = context.presentation.frames
            if frames.count > 1 && context.presentation.frameInterval > 0 {
                let rawIndex = Int(context.animationElapsed / max(0.06, context.presentation.frameInterval))
                let idx = context.presentation.loopAnimation ? (rawIndex % frames.count) : min(rawIndex, frames.count - 1)
                return frames[idx]
            }
            return frames.first ?? context.presentation.primaryPose
        }

        if context.isFalling && context.intent != .remoteClipboardCaught {
            return .drag_dangle
        }
        if context.isCursorAttentionBraking && !context.isMoving && !context.isFalling {
            return .idle_stand
        }
        if (context.isRooftopPatrolling || context.isFollowingCursor) && context.isMoving {
            let stroll: [PoseID] = [.stroll_0, .stroll_1, .stroll_2, .stroll_3]
            return stroll[max(0, Int(context.strideDistance / 20)) % stroll.count]
        }

        switch context.intent {
        case .remoteClipboardCaught:
            if context.intentElapsed < 0.38 { return .phone_look_up }
            if context.intentElapsed < 0.78 { return .phone_leap_catch }
            return .phone_victory
        case .teaseCursor:
            return context.intentElapsed < 0.18 ? .ability_windup : .ability_active
        case .walkTo, .strollTo, .sprintTo:
            if !context.isMoving { return .idle_stand }
        default:
            break
        }

        let frames = context.presentation.frames
        guard !frames.isEmpty else { return context.presentation.primaryPose }
        if context.presentation.speedCoupledFrames {
            let strideStep: CGFloat = frames.count >= 5 ? 22 : 26
            return frames[max(0, Int(context.strideDistance / strideStep)) % frames.count]
        }
        if frames.count > 1 && context.presentation.frameInterval > 0 {
            let rawIndex = Int(context.animationElapsed / max(0.06, context.presentation.frameInterval))
            let idx = context.presentation.loopAnimation ? (rawIndex % frames.count) : min(rawIndex, frames.count - 1)
            return frames[idx]
        }
        return frames[0]
    }

    func fallbackPose(for pose: PoseID) -> PoseID {
        switch pose {
        case .climb_reach_left, .climb_pull_left: return .wall_climb_0
        case .climb_reach_right, .climb_pull_right: return .wall_climb_1
        case .wall_slide_down, .wall_climb_0, .wall_climb_1: return .wall_cling
        case .wall_ledge_vault, .somersault_joy: return .jump_up
        case .wall_bonk: return .shocked_loud
        case .wall_cling, .air_tumble, .fall_straight: return .drag_dangle
        case .drop_ready, .phone_leap_catch, .phone_victory: return .catch_happy
        case .jump_crouch, .recover_breath: return .idle_sit
        case .jump_up: return .catch_happy
        case .phone_look_up: return .peek_anchor
        case .ability_windup, .ability_flourish, .ability_strike: return .ability_active
        case .ability_active, .wind_brace, .idle_stand, .idle_blink, .idle_quirk_a, .idle_quirk_b: return .idle_sit
        case .notch_invert_0, .notch_invert_1, .notch_invert_2, .notch_invert_3,
             .notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3: return .peek_anchor
        case .search_hang_0, .search_hang_1, .hang_play_0, .hang_play_1: return .hang_tired
        case .run_0, .run_1, .run_2, .run_3, .run_4, .run_5,
             .walk_a, .walk_b, .stroll_0, .stroll_1, .stroll_2, .stroll_3: return .walk_1
        default: return .idle_sit
        }
    }

    func metrics(for pose: PoseID) -> SpriteMetrics {
        switch pose {
        case .idle_sit, .full_energy, .high_load, .jump_crouch, .recover_breath:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.31, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.69, visualBottomRatio: 0.0)
        case .perch_sit, .catch_happy, .drop_ready:
            return SpriteMetrics(leftInset: 0.20, rightInset: 0.20, topInset: 0.22, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.78, visualBottomRatio: 0.0)
        case .nap, .peek_anchor:
            return SpriteMetrics(leftInset: 0.18, rightInset: 0.18, topInset: 0.41, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.59, visualBottomRatio: 0.0)
        case .wall_cling, .search_hang_0, .search_hang_1:
            return SpriteMetrics(leftInset: 0.26, rightInset: 0.26, topInset: 0.11, bottomInset: 0.11, isTopAnchored: false, visualTopRatio: 0.89, visualBottomRatio: 0.11)
        case .wall_climb_0, .wall_climb_1, .climb_reach_left, .climb_pull_left, .climb_reach_right, .climb_pull_right, .wall_slide_down:
            return SpriteMetrics(leftInset: 0.25, rightInset: 0.25, topInset: 0.09, bottomInset: 0.09, isTopAnchored: false, visualTopRatio: 0.90, visualBottomRatio: 0.08)
        case .drag_dangle, .jump_up, .wall_bonk, .phone_leap_catch, .wall_ledge_vault, .somersault_joy:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.11, bottomInset: 0.10, isTopAnchored: false, visualTopRatio: 0.89, visualBottomRatio: 0.10)
        case .ability_flourish, .ability_strike:
            return SpriteMetrics(leftInset: 0.16, rightInset: 0.16, topInset: 0.08, bottomInset: 0.0, isTopAnchored: false, visualTopRatio: 0.92, visualBottomRatio: 0.0)
        case .fall_straight:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.07, bottomInset: 0.07, isTopAnchored: false, visualTopRatio: 0.93, visualBottomRatio: 0.07)
        case .air_tumble:
            return SpriteMetrics(leftInset: 0.22, rightInset: 0.22, topInset: 0.21, bottomInset: 0.21, isTopAnchored: false, visualTopRatio: 0.79, visualBottomRatio: 0.21)
        case .hang_tired, .hang_play_0, .hang_play_1:
            return SpriteMetrics(leftInset: 0.23, rightInset: 0.23, topInset: 0.0, bottomInset: 0.12, isTopAnchored: true, visualTopRatio: 1.0, visualBottomRatio: 0.11)
        case .notch_peek_0, .notch_peek_1, .notch_peek_2, .notch_peek_3:
            return SpriteMetrics(leftInset: 0.24, rightInset: 0.24, topInset: 0.0, bottomInset: 0.50, isTopAnchored: true, visualTopRatio: 1.0, visualBottomRatio: 0.50)
        case .notch_invert_0, .notch_invert_1, .notch_invert_2, .notch_invert_3:
            return SpriteMetrics(leftInset: 0.24, rightInset: 0.24, topInset: 0.0, bottomInset: 0.14, isTopAnchored: true, visualTopRatio: 1.0, visualBottomRatio: 0.14)
        default:
            return SpriteMetrics()
        }
    }
}

/// Pluggable, character-agnostic autonomous decision brain.
public protocol CompanionBrain: AnyObject {
    var characterWeights: PersonalityWeights { get set }
    var preferences: CompanionPreferences { get set }
    var vitalitySnapshot: VitalitySnapshot { get }

    func tick(world: WorldState, now: Date) -> CompanionIntent
    func notifyUserInteraction(_ event: MacEvent, world: WorldState, now: Date) -> CompanionIntent?
    func saveState()
}
