import Foundation
import CoreGraphics
import MacAndChibiCore

/// Per-frame immutable context shared across physics solvers.
internal struct PhysicsStepContext {
    let dt: TimeInterval
    let intent: CompanionIntent
    let presentation: IntentPresentation
    let world: WorldState
    let motionProfile: MotionProfile
    let abilityProfile: AbilityProfile
    let vitality: VitalitySnapshot
    let poseMetrics: SpriteMetrics
    let layout: LayoutMetrics
    let liveMouseLocation: CGPoint?
    let livePerchedWindowFrame: CGRect?

    var effectiveSpeedMultiplier: CGFloat {
        let motion = min(max(motionProfile.speedMultiplier, 0.50), 1.65)
        let vit = min(max(vitality.speedMultiplier, 0.65), 1.15)
        return motion * vit
    }

    var effectiveGravity: CGFloat {
        PhysicsEngine.baseGravity * min(max(motionProfile.gravityScale, 0.45), 1.80)
    }

    var effectiveThrowGravity: CGFloat {
        PhysicsEngine.baseThrowGravity * min(max(motionProfile.gravityScale, 0.45), 1.80)
    }

    var effectiveBounceRestitution: CGFloat {
        min(max(motionProfile.bounceRestitution, 0.15), 0.85)
    }

    var usesElasticTether: Bool {
        abilityProfile.traversalStyle == .elasticTether || abilityProfile.usesTetherForHighAnchors
    }

    var usesTrailTraversal: Bool {
        abilityProfile.traversalStyle == .dashJump || abilityProfile.traversalStyle == .floatGlide
    }
}

/// Pure 2D platformer, climbing, perching, and character-ability physics coordinator.
/// All coordinates use AppKit screen coordinates (bottom-left origin), where
/// `position` represents the bottom-center of the character sprite.
@MainActor
public final class PhysicsEngine {
    // MARK: - Public Callbacks & Core State

    public var onThrowSettled: ((CGPoint) -> Void)?

    public internal(set) var position: CGPoint
    public internal(set) var velocity: CGVector = .zero
    public internal(set) var facingRight: Bool = true
    public internal(set) var isDragging: Bool = false
    public internal(set) var isThrown: Bool = false
    public internal(set) var isFalling: Bool = false
    public internal(set) var isStraightFall: Bool = false
    public internal(set) var isMoving: Bool = false
    public internal(set) var isFollowingCursor: Bool = false
    public internal(set) var isHiddenOffscreen: Bool = false
    public internal(set) var opacity: CGFloat = 1.0

    /// World-space state for character-specific effects (tether, flourish, cleanup burst, cursor interact)
    /// or built-in declarative traversal trails. Nil when idle or hanging.
    public internal(set) var activeEffectState: CharacterEffectState?
    public internal(set) var isUsingTraversalAbility: Bool = false
    public internal(set) var activePerchWindowID: UInt32?
    public internal(set) var anchorCatchPhase: AnchorCatchPhase = .none

    public var isNotchPeekActive: Bool {
        anchorCatchPhase == .settledPeek
    }

    public var isLandingDustBurst: Bool {
        landingDustRemaining > 0
    }

    // Impact-only sparks state
    public internal(set) var impactBurstPoint: CGPoint?
    public internal(set) var impactBurstNonce: UInt64 = 0
    public internal(set) var impactBurstRemaining: TimeInterval = 0

    // Cursor attention braking
    public var isCursorAttentionBraking: Bool = false
    public var cursorAttentionTargetX: CGFloat? = nil

    // Pose & activity flags
    public internal(set) var isWallClinging: Bool = false
    public internal(set) var wallClingSide: ScreenSide? = nil
    public internal(set) var isWallClimbing: Bool = false
    public internal(set) var wallClimbSide: ScreenSide? = nil
    public internal(set) var climbDistance: CGFloat = 0
    public internal(set) var climbStep: ClimbAnimationStep = .none
    public internal(set) var isMenuBarPlayHanging: Bool = false
    public internal(set) var isHopCrouching: Bool = false
    public internal(set) var isHopAirborne: Bool = false
    public internal(set) var isFlourishing: Bool = false
    public internal(set) var isBracingWind: Bool = false
    public internal(set) var isRecoveringBreath: Bool = false

    // Multi-monitor, ground shadow & surface state
    public internal(set) var activeScreenGeometry: ScreenGeometry = ScreenGeometry()
    public internal(set) var shadowSurfaceY: CGFloat? = nil
    public internal(set) var isRooftopPatrolling: Bool = false
    public internal(set) var isWindowEdgePeeking: Bool = false
    public internal(set) var windowEdgePeekSide: ScreenSide? = nil
    public internal(set) var isDodgingCursor: Bool = false
    public internal(set) var isWindowDragRiding: Bool = false

    // Procedural animation transforms
    public internal(set) var scaleX: CGFloat = 1.0
    public internal(set) var scaleY: CGFloat = 1.0
    public internal(set) var rotationRadians: CGFloat = 0.0
    public internal(set) var verticalBounceOffset: CGFloat = 0.0
    public internal(set) var strideDistance: CGFloat = 0.0
    public internal(set) var wallBonkRemaining: TimeInterval = 0.0
    public internal(set) var isLandingSquash: Bool = false
    public internal(set) var isJumpingArc: Bool = false
    public internal(set) var isCrouchingBeforeJump: Bool = false
    public internal(set) var intentElapsed: TimeInterval = 0.0
    public internal(set) var totalAnimationTime: TimeInterval = 0.0

    public var characterSize: CGFloat {
        didSet {
            let clamped = Self.clampSize(characterSize)
            if characterSize != clamped {
                characterSize = clamped
            }
        }
    }

    /// True when all physical motion, spring oscillation, and visual effects have settled
    /// so the controller can safely pause the display link and enable GPU idle breathing.
    public var isCalmForIdleSleep: Bool {
        !isDragging
            && !isThrown
            && !isFalling
            && !isMoving
            && !isUsingTraversalAbility
            && !isWallClimbing
            && !isMenuBarPlayHanging
            && !isWindowDragRiding
            && !isRooftopPatrolling
            && !isDodgingCursor
            && !isWindowEdgePeeking
            && !isBracingWind
            && activeEffectState == nil
            && impactBurstRemaining <= 0
            && abs(rotationRadians) <= 0.015
            && abs(scaleX - 1.0) <= 0.008
            && abs(scaleY - 1.0) <= 0.008
    }

    // MARK: - Internal Sub-Solvers & Private State

    internal var groundSolver = GroundLocomotionSolver()
    internal var throwSolver = ThrowAndBounceSolver()
    internal var wallClimbSolver = WallClimbingSolver()
    internal var surfacePerchSolver = SurfacePerchSolver()
    internal var anchorSolver = AnchorTraversalSolver()

    internal var hasInitializedPosition: Bool
    internal var lastIntent: CompanionIntent?
    internal var lastDragTime: TimeInterval = 0
    internal var landingSquashRemaining: TimeInterval = 0
    internal var landingDustRemaining: TimeInterval = 0

    // 2nd-order damped elastic scale spring velocities
    internal var scaleVelX: CGFloat = 0
    internal var scaleVelY: CGFloat = 0

    // Shared tuning constants
    internal static let minSize: CGFloat = 48
    internal static let maxSize: CGFloat = 128
    internal static let defaultSize: CGFloat = 68
    internal static let strollSpeed: CGFloat = 78
    internal static let followCursorSpeed: CGFloat = 95
    internal static let walkSpeed: CGFloat = 118
    internal static let sprintSpeed: CGFloat = 215
    internal static let traversalSpeed: CGFloat = 1050
    nonisolated internal static let baseGravity: CGFloat = 1750
    nonisolated internal static let baseThrowGravity: CGFloat = 1850
    internal static let maxThrowVelocity: CGFloat = 2400
    internal static let minScaleClamp: CGFloat = 0.85
    internal static let maxScaleClamp: CGFloat = 1.18

    // MARK: - Init

    public init(initialPosition: CGPoint? = nil, characterSize: CGFloat = 68) {
        self.characterSize = Self.clampSize(characterSize)
        if let initialPosition {
            self.position = initialPosition
            self.hasInitializedPosition = true
        } else {
            self.position = .zero
            self.hasInitializedPosition = false
        }
    }

    public static func clampSize(_ size: CGFloat) -> CGFloat {
        min(max(size, minSize), maxSize)
    }

    /// World-space shoulder anchor used as the origin for character-specific directional effects.
    public func shoulderPoint() -> CGPoint {
        let offsetX = facingRight ? characterSize * 0.22 : -characterSize * 0.22
        return CGPoint(
            x: position.x + offsetX,
            y: position.y + characterSize * 0.44
        )
    }

    /// World-space torso midpoint used as anchor for built-in traversal trails.
    internal func centerPoint() -> CGPoint {
        CGPoint(x: position.x, y: position.y + characterSize * 0.48)
    }

    /// Builds an immutable `CharacterPoseContext` for `CharacterPack.resolvePose(context:)`.
    public func makePoseContext(
        intent: CompanionIntent,
        presentation: IntentPresentation,
        animationElapsed: TimeInterval,
        isDragHoveringContent: Bool = false
    ) -> CharacterPoseContext {
        CharacterPoseContext(
            intent: intent,
            presentation: presentation,
            intentElapsed: intentElapsed,
            animationElapsed: animationElapsed,
            strideDistance: strideDistance,
            climbDistance: climbDistance,
            isDragging: isDragging,
            isDragHoveringContent: isDragHoveringContent,
            isWallBonking: wallBonkRemaining > 0,
            isThrown: isThrown,
            isDodgingCursor: isDodgingCursor,
            isFalling: isFalling,
            isStraightFall: isStraightFall,
            isMoving: isMoving,
            isWallClinging: isWallClinging,
            isWallClimbing: isWallClimbing,
            climbStep: climbStep,
            isMenuBarPlayHanging: isMenuBarPlayHanging,
            anchorCatchPhase: anchorCatchPhase,
            isHopCrouching: isHopCrouching,
            isHopAirborne: isHopAirborne,
            isCrouchingBeforeJump: isCrouchingBeforeJump,
            isJumpingArc: isJumpingArc,
            isUsingTraversalAbility: isUsingTraversalAbility,
            isWindowEdgePeeking: isWindowEdgePeeking,
            isCursorAttentionBraking: isCursorAttentionBraking,
            isRooftopPatrolling: isRooftopPatrolling,
            isFollowingCursor: isFollowingCursor,
            isBracingWind: isBracingWind,
            isRecoveringBreath: isRecoveringBreath
        )
    }

    // MARK: - Drag Lifecycle

    public func beginDrag(at point: CGPoint) {
        let safePoint = CGPoint(
            x: point.x.isFinite ? point.x : position.x,
            y: point.y.isFinite ? point.y : position.y
        )
        isDragging = true
        isThrown = false
        isFalling = false
        isStraightFall = false
        isMoving = false
        isFollowingCursor = false
        isHiddenOffscreen = false
        isUsingTraversalAbility = false
        isCrouchingBeforeJump = false
        isJumpingArc = false
        isLandingSquash = false
        landingSquashRemaining = 0
        landingDustRemaining = 0
        wallBonkRemaining = 0
        impactBurstRemaining = 0
        impactBurstPoint = nil
        anchorCatchPhase = .none
        opacity = 1.0
        activePerchWindowID = nil
        activeEffectState = nil
        resetPoseFlags()
        groundSolver.resetForDrag()
        wallClimbSolver.resetForDrag()
        surfacePerchSolver.resetForDrag()
        anchorSolver.resetForDrag()
        scaleX = 1.0
        scaleY = 1.0
        scaleVelX = 0
        scaleVelY = 0
        rotationRadians = 0.0
        verticalBounceOffset = 0.0
        velocity = .zero
        position = safePoint
        hasInitializedPosition = true
        lastDragTime = CFAbsoluteTimeGetCurrent()
    }

    public func dragTo(_ point: CGPoint) {
        guard isDragging, point.x.isFinite, point.y.isFinite else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let dt = max(now - lastDragTime, 1.0 / 120.0)
        lastDragTime = now

        let dx = point.x - position.x
        let dy = point.y - position.y
        velocity = CGVector(
            dx: max(min(dx / dt, Self.maxThrowVelocity), -Self.maxThrowVelocity),
            dy: max(min(dy / dt, Self.maxThrowVelocity), -Self.maxThrowVelocity)
        )
        if abs(dx) > 1.5 {
            facingRight = dx >= 0
        }

        // Gentle drag pendulum tilt smoothly damped
        let targetTilt = max(-0.26, min(0.26, -velocity.dx * 0.00025))
        let blend = 1.0 - exp(-16.0 * CGFloat(dt))
        rotationRadians += (targetTilt - rotationRadians) * blend

        position = point
    }

    public func endDrag(at point: CGPoint, world: WorldState) {
        endDrag(at: point, releaseVelocity: velocity, world: world)
    }

    public func endDrag(at point: CGPoint, releaseVelocity: CGVector, world: WorldState) {
        let layout = LayoutMetrics(
            characterSize: characterSize,
            screen: world.screen,
            allScreens: world.allScreens
        )
        let targetScreen = layout.activeScreen(for: point, in: world)
        let span = layout.horizontalSpan(for: point, in: world)
        let playable = targetScreen.playableFrame
        let halfW = characterSize * 0.5
        let minX = span.minX + halfW
        let maxX = span.maxX - halfW
        let safeX = point.x.isFinite ? point.x : position.x
        let safeY = point.y.isFinite ? point.y : position.y
        let clampedX = minX <= maxX ? min(max(safeX, minX), maxX) : playable.midX
        let floorAtX = layout.floorY(for: CGPoint(x: clampedX, y: safeY), in: targetScreen)
        let maxY = max(floorAtX, playable.maxY - characterSize * 0.8)
        let clampedY = min(max(safeY, floorAtX), maxY)

        position = CGPoint(x: clampedX, y: clampedY)
        activeScreenGeometry = layout.activeScreen(for: position, in: world)
        let rawVX = releaseVelocity.dx.isFinite ? releaseVelocity.dx : 0
        let rawVY = releaseVelocity.dy.isFinite ? releaseVelocity.dy : 0
        let vx = min(max(rawVX, -Self.maxThrowVelocity), Self.maxThrowVelocity)
        var vy = min(max(rawVY, -Self.maxThrowVelocity), Self.maxThrowVelocity)
        if hypot(vx, vy) < 60 {
            // Immediate downward acceleration on gentle/stationary drop with zero pause
            vy = -160
        }
        velocity = CGVector(dx: vx, dy: vy)
        if abs(vx) > 20 {
            facingRight = vx >= 0
        }

        isDragging = false
        isThrown = true
        isFalling = true
        isStraightFall = false
        isMoving = false
        isFollowingCursor = false
        isCrouchingBeforeJump = false
        isJumpingArc = false
        isLandingSquash = false
        landingSquashRemaining = 0
        landingDustRemaining = 0
        wallBonkRemaining = 0
        impactBurstRemaining = 0
        impactBurstPoint = nil
        anchorCatchPhase = .none
        activePerchWindowID = nil
        activeEffectState = nil
        resetPoseFlags()
        groundSolver.resetForDrag()
        wallClimbSolver.resetForDrag()
        surfacePerchSolver.resetForDrag()
        anchorSolver.resetForDrag()
        updateShadowSurfaceY(intent: lastIntent ?? .idleSit, world: world, layout: layout)
    }

    // MARK: - Simulation Step

    public func step(
        dt rawDT: TimeInterval,
        intent: CompanionIntent,
        presentation: IntentPresentation,
        world: WorldState,
        motionProfile: MotionProfile = MotionProfile(),
        abilityProfile: AbilityProfile = AbilityProfile(),
        vitality: VitalitySnapshot = VitalitySnapshot(),
        poseMetrics: SpriteMetrics = SpriteMetrics(),
        liveMouseLocation: CGPoint? = nil,
        livePerchedWindowFrame: CGRect? = nil
    ) {
        let dt = rawDT.isFinite ? min(max(rawDT, 0), 0.05) : 0
        totalAnimationTime += dt

        let layout = LayoutMetrics(
            characterSize: characterSize,
            screen: world.screen,
            allScreens: world.allScreens,
            spriteMetrics: poseMetrics
        )

        if !hasInitializedPosition {
            let startX = world.screen.playableFrame.midX
            let startY = layout.floorY(for: CGPoint(x: startX, y: world.screen.playableFrame.minY), in: world.screen)
            position = CGPoint(x: startX, y: startY)
            hasInitializedPosition = true
        }

        let ctx = PhysicsStepContext(
            dt: dt,
            intent: intent,
            presentation: presentation,
            world: world,
            motionProfile: motionProfile,
            abilityProfile: abilityProfile,
            vitality: vitality,
            poseMetrics: poseMetrics,
            layout: layout,
            liveMouseLocation: liveMouseLocation,
            livePerchedWindowFrame: livePerchedWindowFrame
        )

        throwSolver.recoverFromUnpluggedScreenIfNeeded(engine: self, ctx: ctx)
        activeScreenGeometry = layout.activeScreen(for: position, in: world)

        defer {
            activeScreenGeometry = layout.activeScreen(for: position, in: world)
            updateShadowSurfaceY(
                intent: intent,
                world: world,
                layout: layout,
                livePerchedWindowFrame: livePerchedWindowFrame
            )
        }

        if wallBonkRemaining > 0 {
            wallBonkRemaining = max(0, wallBonkRemaining - dt)
        }
        if impactBurstRemaining > 0 {
            impactBurstRemaining = max(0, impactBurstRemaining - dt)
            if impactBurstRemaining <= 0 {
                impactBurstPoint = nil
            }
        }
        if landingSquashRemaining > 0 {
            landingSquashRemaining = max(0, landingSquashRemaining - dt)
            isLandingSquash = landingSquashRemaining > 0
        } else {
            isLandingSquash = false
        }
        if landingDustRemaining > 0 {
            landingDustRemaining = max(0, landingDustRemaining - dt)
        }

        if isDragging {
            clearEffect()
            isUsingTraversalAbility = false
            isFollowingCursor = false
            if CFAbsoluteTimeGetCurrent() - lastDragTime > 0.04 {
                let damp = exp(-14.0 * CGFloat(dt))
                velocity.dx *= damp
                velocity.dy *= damp
                rotationRadians *= exp(-12.0 * CGFloat(dt))
                if abs(rotationRadians) < 0.0005 { rotationRadians = 0 }
            }
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: motionProfile)
            return
        }

        handleIntentTransitionIfNeeded(ctx: ctx)
        intentElapsed += dt

        if !isThrown && !isHiddenOffscreen && intent != .stealthHide && intent != .fleeOffscreen {
            surfacePerchSolver.updateWindowDragRiding(engine: self, ctx: ctx)
        } else {
            isWindowDragRiding = false
        }

        // Active throw trajectory takes priority until the character settles on a surface.
        if isThrown && intent != .stealthHide && intent != .fleeOffscreen {
            opacity = 1.0
            isHiddenOffscreen = false
            isMoving = false
            isFollowingCursor = false
            isStraightFall = false
            isUsingTraversalAbility = false
            anchorCatchPhase = .none
            clearEffect()
            verticalBounceOffset = 0
            resetPoseFlags()
            throwSolver.stepThrown(engine: self, ctx: ctx)
            return
        }

        isMoving = false
        isUsingTraversalAbility = false
        if case .teaseCursor = intent {
            // Managed inside AnchorTraversalSolver.stepTeaseCursor
        } else if case .signatureFlourish = intent {
            // Managed inside AnchorTraversalSolver.stepSignatureFlourish
        } else {
            clearEffect()
        }

        switch intent {
        case .stealthHide:
            opacity = 0
            isHiddenOffscreen = true
            isFalling = false
            isStraightFall = false
            isThrown = false
            isFollowingCursor = false
            anchorCatchPhase = .none
            climbStep = .none
            velocity = .zero
            activePerchWindowID = nil
            clearEffect()
            resetProceduralTransforms(dt: dt, motionProfile: motionProfile)
            return

        case .fleeOffscreen:
            isThrown = false
            isStraightFall = false
            isFollowingCursor = false
            anchorCatchPhase = .none
            anchorSolver.stepFleeOffscreen(engine: self, ctx: ctx)
            return

        case .peekBackIn:
            isFollowingCursor = false
            isStraightFall = false
            anchorSolver.stepPeekBackIn(engine: self, ctx: ctx)
            return

        case .peekFromNotch:
            isFollowingCursor = false
            isStraightFall = false
            anchorSolver.stepPeekFromNotch(engine: self, ctx: ctx)
            return

        case .warnLowBattery(let anchor),
             .warnCriticalBattery(let anchor),
             .networkLost(let anchor):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            anchorSolver.stepMenuBarAlertHang(engine: self, anchor: anchor, ctx: ctx)
            return

        case .perchOnWindow(let targetWindow):
            isFollowingCursor = false
            anchorCatchPhase = .none
            if surfacePerchSolver.stepWindowPerch(engine: self, targetWindow: targetWindow, ctx: ctx) {
                return
            }
            // Target window vanished or became occluded — fall straight down below.

        case .peekFromWindowEdge(let window, let side):
            isFollowingCursor = false
            anchorCatchPhase = .none
            surfacePerchSolver.stepWindowEdgePeek(engine: self, window: window, side: side, ctx: ctx)
            return

        case .dodgeCursor(let awayFrom):
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepDodgeCursor(engine: self, awayFrom: awayFrom, ctx: ctx)
            return

        case .wallJumpBounce(let side):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            anchorSolver.stepWallJumpBounce(engine: self, side: side, ctx: ctx)
            return

        case .wallCling(let side):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            anchorSolver.stepWallCling(engine: self, side: side, ctx: ctx)
            return

        case .wallClimb(let side):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            wallClimbSolver.stepWallClimb(engine: self, side: side, ctx: ctx)
            return

        case .wallSlideDown(let side):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            wallClimbSolver.stepWallSlideDown(engine: self, side: side, ctx: ctx)
            return

        case .climbWindowToRooftop(let window, let side):
            isFollowingCursor = false
            anchorCatchPhase = .none
            wallClimbSolver.stepClimbWindowToRooftop(engine: self, window: window, side: side, ctx: ctx)
            return

        case .menuBarHangPlay(let x):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            anchorSolver.stepMenuBarHangPlay(engine: self, x: x, ctx: ctx)
            return

        case .acrobaticHop(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepAcrobaticHop(engine: self, targetX: targetX, ctx: ctx)
            return

        case .signatureFlourish:
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            anchorSolver.stepSignatureFlourish(engine: self, ctx: ctx)
            return

        case .braceWind:
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepBraceWind(engine: self, ctx: ctx)
            return

        case .recoverBreath:
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepRecoverBreath(engine: self, ctx: ctx)
            return

        case .selfRecharge:
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepSelfRecharge(engine: self, ctx: ctx)
            return

        case .quietCallMode:
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepQuietCallMode(engine: self, ctx: ctx)
            return

        case .agentNotification:
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepQuietCallMode(engine: self, ctx: ctx)
            return

        case .perchOnSearchBar(let rect):
            isFollowingCursor = false
            isStraightFall = false
            anchorCatchPhase = .none
            let activeRect = world.searchBarFrame ?? rect
            anchorSolver.stepSearchBarPerch(engine: self, rect: activeRect, ctx: ctx)
            resetProceduralTransforms(dt: dt, motionProfile: motionProfile)
            return

        case .strollTo(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            if isStraightFall && isFalling { break }
            groundSolver.stepWalk(engine: self, targetX: targetX, baseSpeed: Self.strollSpeed, leanAngle: 0.03, ctx: ctx)
            return

        case .walkTo(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            if isStraightFall && isFalling { break }
            groundSolver.stepWalk(engine: self, targetX: targetX, baseSpeed: Self.walkSpeed, leanAngle: 0.05, ctx: ctx)
            return

        case .sprintTo(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            anchorCatchPhase = .none
            if isStraightFall && isFalling { break }
            groundSolver.stepWalk(engine: self, targetX: targetX, baseSpeed: Self.sprintSpeed, leanAngle: 0.10, ctx: ctx)
            return

        case .teaseCursor(let target):
            opacity = 1.0
            isHiddenOffscreen = false
            isFollowingCursor = false
            anchorCatchPhase = .none
            anchorSolver.stepTeaseCursor(engine: self, target: target, ctx: ctx)
            return

        case .remoteClipboardCaught:
            opacity = 1.0
            isHiddenOffscreen = false
            isFollowingCursor = false
            anchorCatchPhase = .none
            groundSolver.stepRemoteClipboardCatch(engine: self, ctx: ctx)
            return

        case .dangling:
            opacity = 1.0
            isHiddenOffscreen = false
            isFollowingCursor = false
            anchorCatchPhase = .none
            isFalling = true
            groundSolver.stepGravityDrop(engine: self, allowWindowPerch: true, ctx: ctx)
            resetProceduralTransforms(dt: dt, motionProfile: motionProfile)
            return

        default:
            break
        }

        // Default grounded / perched / falling behavior for reactive & idle intents.
        opacity = 1.0
        isHiddenOffscreen = false

        let allowWindowPerch: Bool
        switch intent {
        case .nap, .sleepyNightMood, .selfRecharge, .quietCallMode, .agentNotification:
            allowWindowPerch = false
        default:
            allowWindowPerch = true
        }

        if isStraightFall && isFalling {
            groundSolver.stepStraightFall(engine: self, allowWindowPerch: allowWindowPerch, ctx: ctx)
        } else if isFalling {
            groundSolver.stepGravityDrop(engine: self, allowWindowPerch: allowWindowPerch, ctx: ctx)
        } else {
            groundSolver.keepGroundedOrOnPerch(engine: self, ctx: ctx)
        }

        // Cursor awareness & following during idle sit or playful emote
        groundSolver.stepCursorAwarenessAndFollow(engine: self, ctx: ctx)

        // Character-ability cleanup burst overlay (only for .tetherStrike packs)
        anchorSolver.stepCleanupBurstOverlay(engine: self, ctx: ctx)

        let isBrakingAttentionIdle = isCursorAttentionBraking
            && (intent == .idleSit || intent == .playfulEmote)
            && !isFalling
        if isWindowDragRiding {
            stepScaleSpring(dt: dt, targetX: 1.07, targetY: 0.93, motionProfile: motionProfile)
        } else if isBrakingAttentionIdle {
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: motionProfile)
        } else if !(isFollowingCursor && isMoving) && !(isStraightFall && isFalling) {
            resetProceduralTransforms(dt: dt, motionProfile: motionProfile)
        }
    }

    // MARK: - Intent Transition Orchestration

    private func handleIntentTransitionIfNeeded(ctx: PhysicsStepContext) {
        let intent = ctx.intent
        guard lastIntent != intent else { return }
        let previousIntent = lastIntent
        lastIntent = intent
        intentElapsed = 0

        let world = ctx.world
        let layout = ctx.layout
        let localScreen = layout.activeScreen(for: position, in: world)
        let localPlayable = localScreen.playableFrame
        let localFloorY = layout.floorY(for: position, in: localScreen)

        // Do not interrupt an active airborne throw unless hiding/fleeing.
        if isThrown && intent != .stealthHide && intent != .fleeOffscreen {
            return
        }

        let wasWindowEdgePeeking = isWindowEdgePeeking
        let wasElevatedClimbingWindow = wallClimbSolver.isElevatedWindowClimb(engine: self)
        isCrouchingBeforeJump = false
        isJumpingArc = false
        isFollowingCursor = false
        resetPoseFlags()

        // Handle playful launch exits from elevated anchors (notch, edge peek, wall cling/climb, menu bar)
        if anchorSolver.handleElevatedExitIfNeeded(
            engine: self,
            previousIntent: previousIntent,
            wasWindowEdgePeeking: wasWindowEdgePeeking,
            wasElevatedClimbingWindow: wasElevatedClimbingWindow,
            localFloorY: localFloorY,
            ctx: ctx
        ) {
            return
        }

        let isNotchIntent = (intent == .peekFromNotch || intent == .peekBackIn)
        if !isNotchIntent {
            anchorCatchPhase = .none
            anchorSolver.resetNotchPhase()
        }

        let wasSearchBarPerch: Bool
        if case .perchOnSearchBar = previousIntent { wasSearchBarPerch = true } else { wasSearchBarPerch = false }

        let wasWindowPerch: Bool
        if case .perchOnWindow = previousIntent { wasWindowPerch = true } else { wasWindowPerch = false }

        // Floating search bar disappeared -> straight vertical fall
        if wasSearchBarPerch {
            switch intent {
            case .perchOnSearchBar, .stealthHide, .fleeOffscreen, .peekFromNotch, .peekBackIn,
                 .perchOnWindow, .warnLowBattery, .warnCriticalBattery, .networkLost:
                break
            default:
                activePerchWindowID = nil
                anchorSolver.clearTraversal()
                clearEffect()
                isUsingTraversalAbility = false
                if position.y > localFloorY + 2 && !isHiddenOffscreen {
                    beginStraightFall()
                }
            }
        }

        switch intent {
        case .fleeOffscreen:
            anchorSolver.enterFleeOffscreen(engine: self, ctx: ctx)

        case .peekBackIn:
            anchorSolver.enterPeekBackIn(engine: self, previousIntent: previousIntent, ctx: ctx)

        case .peekFromNotch:
            anchorSolver.enterPeekFromNotch(engine: self, ctx: ctx)

        case .warnLowBattery(let anchor),
             .warnCriticalBattery(let anchor),
             .networkLost(let anchor):
            anchorSolver.enterMenuBarAlertHang(engine: self, anchor: anchor, ctx: ctx)

        case .perchOnWindow(let targetWindow):
            surfacePerchSolver.enterWindowPerch(engine: self, targetWindow: targetWindow, ctx: ctx)

        case .peekFromWindowEdge(let window, let side):
            surfacePerchSolver.enterWindowEdgePeek(engine: self, window: window, side: side, ctx: ctx)

        case .dodgeCursor(let cursor):
            groundSolver.enterDodgeCursor(engine: self, cursor: cursor, ctx: ctx)

        case .wallJumpBounce(let side):
            anchorSolver.enterWallJumpBounce(engine: self, side: side, ctx: ctx)

        case .wallCling(let side):
            anchorSolver.enterWallCling(engine: self, side: side, ctx: ctx)

        case .wallClimb(let side):
            wallClimbSolver.enterWallClimb(engine: self, side: side, ctx: ctx)

        case .wallSlideDown(let side):
            wallClimbSolver.enterWallSlideDown(engine: self, side: side, ctx: ctx)

        case .climbWindowToRooftop(let window, let side):
            wallClimbSolver.enterClimbWindowToRooftop(engine: self, window: window, side: side, ctx: ctx)

        case .menuBarHangPlay(let x):
            anchorSolver.enterMenuBarHangPlay(engine: self, x: x, ctx: ctx)

        case .acrobaticHop:
            groundSolver.enterAcrobaticHop(
                engine: self,
                wasOnPerch: activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch,
                localFloorY: localFloorY
            )

        case .signatureFlourish:
            anchorSolver.enterSignatureFlourish(
                engine: self,
                wasOnPerch: activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch,
                localFloorY: localFloorY
            )

        case .braceWind:
            isBracingWind = true
            if activePerchWindowID == nil && position.y > localFloorY + 2 && !isHiddenOffscreen {
                isFalling = true
                velocity.dy = min(velocity.dy, -40)
            }

        case .recoverBreath:
            isRecoveringBreath = true
            if activePerchWindowID == nil && position.y > localFloorY + 2 && !isHiddenOffscreen {
                isFalling = true
                velocity.dy = min(velocity.dy, -40)
            }

        case .selfRecharge, .quietCallMode:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            anchorSolver.clearTraversal()
            rotationRadians = 0
            if position.y > localFloorY + 2 && !isHiddenOffscreen {
                if wasOnPerch {
                    beginStraightFall()
                } else {
                    isFalling = true
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .perchOnSearchBar(let rect):
            anchorSolver.enterSearchBarPerch(
                engine: self,
                rect: rect,
                wasSearchBarPerch: wasSearchBarPerch,
                ctx: ctx
            )

        case .nap:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            anchorSolver.clearTraversal()
            rotationRadians = 0
            if position.y > localFloorY + 2 && !isHiddenOffscreen {
                if wasOnPerch {
                    beginStraightFall()
                } else {
                    isFalling = true
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .walkTo, .strollTo, .sprintTo:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            anchorSolver.clearTraversal()
            if position.y > localFloorY + 2 && !isHiddenOffscreen {
                if wasOnPerch {
                    beginStraightFall()
                } else {
                    isFalling = true
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .idleSit,
             .playfulEmote,
             .celebrateFullEnergy,
             .highLoadExertion,
             .overheated,
             .sleepyNightMood:
            if intent == .sleepyNightMood || wasWindowPerch {
                activePerchWindowID = nil
            }
            anchorSolver.clearTraversal()
            rotationRadians = 0
            if activePerchWindowID == nil && position.y > localFloorY + 2 && !isHiddenOffscreen {
                if wasWindowPerch || wasSearchBarPerch {
                    beginStraightFall()
                } else {
                    isFalling = true
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .relievedPowerConnected:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            if position.y > localFloorY + 2 && !isHiddenOffscreen {
                if wasOnPerch {
                    beginStraightFall()
                } else {
                    isFalling = true
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .teaseCursor(let target):
            anchorSolver.enterTeaseCursor(engine: self, target: target, ctx: ctx)

        case .remoteClipboardCaught:
            groundSolver.enterRemoteClipboardCatch(engine: self, localFloorY: localFloorY)

        case .celebrateCleanup:
            anchorSolver.enterCelebrateCleanup(engine: self, ctx: ctx)

        case .doubleClickReact,
             .clipboardCaught,
             .wakeStartled,
             .celebrateMilestone:
            if !isFalling && !isHiddenOffscreen && activePerchWindowID == nil {
                velocity.dy = max(velocity.dy, 220)
                isFalling = true
            }

        case .externalDeviceMounted:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            facingRight = position.x >= localPlayable.midX
            if position.y > localFloorY + 2 && !isHiddenOffscreen && wasOnPerch {
                beginStraightFall()
            }

        default:
            if (wasWindowPerch || wasSearchBarPerch) && position.y > localFloorY + 2 && !isHiddenOffscreen {
                activePerchWindowID = nil
                beginStraightFall()
            }
        }
    }

    // MARK: - Shared Internal Helpers for Solvers

    internal func beginStraightFall() {
        isStraightFall = true
        isFalling = true
        velocity = CGVector(dx: 0, dy: -160)
        rotationRadians = 0
    }

    internal func resetPoseFlags() {
        isWallClinging = false
        wallClingSide = nil
        isWallClimbing = false
        wallClimbSide = nil
        climbDistance = 0
        climbStep = .none
        isMenuBarPlayHanging = false
        isHopCrouching = false
        isHopAirborne = false
        isFlourishing = false
        isBracingWind = false
        isRecoveringBreath = false
        isRooftopPatrolling = false
        isWindowEdgePeeking = false
        windowEdgePeekSide = nil
        isDodgingCursor = false
        isWindowDragRiding = false
    }

    internal func clearEffect() {
        activeEffectState = nil
    }

    internal func setEffect(
        kind: CharacterEffectKind,
        start: CGPoint,
        end: CGPoint,
        progress: CGFloat = 1.0
    ) {
        activeEffectState = CharacterEffectState(
            kind: kind,
            startPoint: start,
            endPoint: end,
            characterBottomCenter: position,
            characterSize: characterSize,
            facingRight: facingRight,
            animationTime: totalAnimationTime,
            progress: progress
        )
    }

    internal func emitImpactBurst(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        impactBurstNonce &+= 1
        impactBurstPoint = point
        impactBurstRemaining = 0.14
    }

    internal func triggerElasticSquash(
        targetX: CGFloat,
        targetY: CGFloat,
        motionProfile: MotionProfile = MotionProfile(),
        impulseVelX: CGFloat = 0,
        impulseVelY: CGFloat = 0
    ) {
        let elasticity = min(max(motionProfile.squashElasticity, 0.35), 1.60)
        let adjustedX = 1.0 + (targetX - 1.0) * elasticity
        let adjustedY = 1.0 + (targetY - 1.0) * elasticity
        scaleX = min(max(adjustedX, Self.minScaleClamp), Self.maxScaleClamp)
        scaleY = min(max(adjustedY, Self.minScaleClamp), Self.maxScaleClamp)
        scaleVelX = impulseVelX.isFinite ? impulseVelX : 0
        scaleVelY = impulseVelY.isFinite ? impulseVelY : 0
    }

    internal func stepScaleSpring(
        dt: TimeInterval,
        targetX: CGFloat,
        targetY: CGFloat,
        motionProfile: MotionProfile = MotionProfile()
    ) {
        guard dt > 0, dt.isFinite else { return }
        let stiffness = max(80.0, motionProfile.springStiffness)
        let damping = max(4.0, motionProfile.springDamping)
        let steps = dt > 0.02 ? 2 : 1
        let subDT = CGFloat(dt) / CGFloat(steps)

        for _ in 0 ..< steps {
            let ax = (targetX - scaleX) * stiffness - scaleVelX * damping
            let ay = (targetY - scaleY) * stiffness - scaleVelY * damping
            scaleVelX += ax * subDT
            scaleVelY += ay * subDT
            scaleX += scaleVelX * subDT
            scaleY += scaleVelY * subDT
            scaleX = min(max(scaleX, Self.minScaleClamp), Self.maxScaleClamp)
            scaleY = min(max(scaleY, Self.minScaleClamp), Self.maxScaleClamp)
        }

        if !scaleX.isFinite || !scaleY.isFinite {
            scaleX = 1.0
            scaleY = 1.0
            scaleVelX = 0
            scaleVelY = 0
        } else if abs(scaleX - targetX) < 0.002 && abs(scaleVelX) < 0.02
            && abs(scaleY - targetY) < 0.002 && abs(scaleVelY) < 0.02 {
            scaleX = targetX
            scaleY = targetY
            scaleVelX = 0
            scaleVelY = 0
        }
    }

    internal func resetProceduralTransforms(
        dt: TimeInterval,
        motionProfile: MotionProfile = MotionProfile()
    ) {
        rotationRadians *= exp(-16.0 * CGFloat(dt))
        verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
        if abs(rotationRadians) < 0.0005 { rotationRadians = 0 }
        if abs(verticalBounceOffset) < 0.05 { verticalBounceOffset = 0 }
        stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: motionProfile)
    }

    internal func springMove(toward target: CGPoint, dt: TimeInterval) {
        guard dt > 0, dt.isFinite else { return }
        let stiffness: CGFloat = 220
        let damping: CGFloat = 24
        let dtCG = CGFloat(dt)
        let ax = (target.x - position.x) * stiffness - velocity.dx * damping
        let ay = (target.y - position.y) * stiffness - velocity.dy * damping
        velocity.dx += ax * dtCG
        velocity.dy += ay * dtCG
        position.x += velocity.dx * dtCG
        position.y += velocity.dy * dtCG

        if hypot(target.x - position.x, target.y - position.y) < 0.5
            && hypot(velocity.dx, velocity.dy) < 5 {
            position = target
            velocity = .zero
        }
    }

    @discardableResult
    internal func moveSmoothly(toward target: CGPoint, speed: CGFloat, dt: TimeInterval) -> Bool {
        let dx = target.x - position.x
        let dy = target.y - position.y
        let dist = hypot(dx, dy)

        if abs(dx) > 2 {
            facingRight = dx >= 0
        }

        if dist <= 1.5 {
            position = target
            velocity = .zero
            isMoving = false
            return true
        }

        let stepDist = min(dist, max(speed * CGFloat(dt), dist * min(1, CGFloat(dt * 12))))
        position.x += (dx / dist) * stepDist
        position.y += (dy / dist) * stepDist
        velocity = CGVector(dx: (dx / dist) * speed, dy: (dy / dist) * speed)
        isMoving = true
        return hypot(target.x - position.x, target.y - position.y) <= 2.0
    }

    internal func dynamicTetherEnd(from start: CGPoint, toward anchor: CGPoint, progress: CGFloat) -> CGPoint {
        let clamped = min(max(progress, 0), 1)
        let eased: CGFloat
        if clamped < 0.78 {
            let u = clamped / 0.78
            eased = 1.06 * (1.0 - pow(1.0 - u, 3))
        } else {
            let u = (clamped - 0.78) / 0.22
            eased = 1.06 - 0.06 * (1.0 - pow(1.0 - u, 2))
        }
        return CGPoint(
            x: start.x + (anchor.x - start.x) * eased,
            y: start.y + (anchor.y - start.y) * eased
        )
    }

    internal func elasticEase(_ t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        return 1.0 - pow(1.0 - clamped, 2.5)
    }

    // MARK: - Ground Contact Shadow Surface

    internal func updateShadowSurfaceY(
        intent: CompanionIntent,
        world: WorldState,
        layout: LayoutMetrics,
        livePerchedWindowFrame: CGRect? = nil
    ) {
        if isHiddenOffscreen
            || opacity <= 0.01
            || isNotchPeekActive
            || anchorCatchPhase != .none
            || isMenuBarPlayHanging
            || isWallClinging
            || isWallClimbing
            || climbStep != .none
            || isWindowEdgePeeking
            || isUsingTraversalAbility
            || isCrouchingBeforeJump
            || isJumpingArc
            || isDragging {
            shadowSurfaceY = nil
            return
        }

        switch intent {
        case .menuBarHangPlay,
             .warnLowBattery,
             .warnCriticalBattery,
             .networkLost,
             .peekFromNotch,
             .peekBackIn,
             .perchOnSearchBar,
             .wallClimb,
             .wallCling,
             .wallSlideDown,
             .wallJumpBounce,
             .peekFromWindowEdge,
             .stealthHide,
             .fleeOffscreen:
            shadowSurfaceY = nil
            return
        default:
            break
        }

        var bestY = layout.floorY(for: position, in: activeScreenGeometry)
        for window in world.windows {
            guard window.isTopEdgeVisible else { continue }
            let wf = (activePerchWindowID == window.windowID)
                ? (livePerchedWindowFrame ?? window.appKitFrame)
                : window.appKitFrame
            let minX = wf.minX + 12
            let maxX = wf.maxX - 12
            guard minX <= maxX, position.x >= minX && position.x <= maxX else { continue }
            if wf.maxY <= position.y + 6 && wf.maxY > bestY {
                bestY = wf.maxY
            }
        }
        shadowSurfaceY = bestY
    }
}
