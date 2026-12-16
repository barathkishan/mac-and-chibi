import Foundation
import CoreGraphics
import MacAndChibiCore

/// Discrete 4-phase notch catch & head-peek state machine.
public enum NotchPhase: Sendable, Equatable {
    case none
    case aimAndShoot
    case tensionPull
    case slingshotClimb
    case peekOut
}

/// Pure 2D platformer & rubber-slingshot physics engine for the desktop companion.
/// All coordinates use AppKit screen coordinates (bottom-left origin), where
/// `position` represents the bottom-center of the character sprite.
@MainActor
public final class PhysicsEngine {
    // MARK: - Public State & Callbacks

    public var onThrowSettled: ((CGPoint) -> Void)?

    public private(set) var position: CGPoint
    public private(set) var velocity: CGVector = .zero
    public private(set) var facingRight: Bool = true
    public private(set) var isDragging: Bool = false
    public private(set) var isThrown: Bool = false
    public private(set) var isFalling: Bool = false
    public private(set) var isStraightFall: Bool = false
    public private(set) var isMoving: Bool = false
    public private(set) var isFollowingCursor: Bool = false
    public private(set) var isHiddenOffscreen: Bool = false
    public private(set) var opacity: CGFloat = 1.0
    public private(set) var rubberArmStart: CGPoint?
    public private(set) var rubberArmEnd: CGPoint?
    public private(set) var isSlingshotting: Bool = false
    public private(set) var activePerchWindowID: UInt32?
    public private(set) var notchPhase: NotchPhase = .none

    public var isNotchPeekActive: Bool {
        notchPhase == .peekOut
    }

    public var isLandingDustBurst: Bool {
        landingDustRemaining > 0
    }

    // Impact-only sparks state
    public private(set) var impactBurstPoint: CGPoint?
    public private(set) var impactBurstNonce: UInt64 = 0
    public private(set) var impactBurstRemaining: TimeInterval = 0

    // Cursor attention braking
    public var isCursorAttentionBraking: Bool = false
    public var cursorAttentionTargetX: CGFloat? = nil

    // New pose flags
    public private(set) var isWallClinging: Bool = false
    public private(set) var wallClingSide: ScreenSide? = nil
    public private(set) var isWallClimbing: Bool = false
    public private(set) var wallClimbSide: ScreenSide? = nil
    public private(set) var climbDistance: CGFloat = 0
    public private(set) var isMenuBarPlayHanging: Bool = false
    public private(set) var isRubberHopCrouching: Bool = false
    public private(set) var isRubberHopAirborne: Bool = false
    public private(set) var isPlayfulStretching: Bool = false

    // Multi-monitor, ground shadow & v6 interaction state
    public private(set) var activeScreenGeometry: ScreenGeometry = ScreenGeometry()
    public private(set) var shadowSurfaceY: CGFloat? = nil
    public private(set) var isRooftopPatrolling: Bool = false
    public private(set) var isWindowEdgePeeking: Bool = false
    public private(set) var windowEdgePeekSide: ScreenSide? = nil
    public private(set) var isDodgingCursor: Bool = false
    public private(set) var isWindowDragRiding: Bool = false

    // Procedural animation & v2 physics state
    public private(set) var scaleX: CGFloat = 1.0
    public private(set) var scaleY: CGFloat = 1.0
    public private(set) var rotationRadians: CGFloat = 0.0
    public private(set) var verticalBounceOffset: CGFloat = 0.0
    public private(set) var strideDistance: CGFloat = 0.0
    public private(set) var wallBonkRemaining: TimeInterval = 0.0
    public private(set) var isLandingSquash: Bool = false
    public private(set) var isJumpingArc: Bool = false
    public private(set) var isCrouchingBeforeJump: Bool = false
    public private(set) var intentElapsed: TimeInterval = 0.0

    public var characterSize: CGFloat {
        didSet {
            let clamped = Self.clampSize(characterSize)
            if characterSize != clamped {
                characterSize = clamped
            }
        }
    }

    // MARK: - Private Physics & Transition State

    private enum ParkourPhase {
        case aimCrouch
        case slingToWall
        case clinging
        case launched
    }

    private enum WallClimbPhase {
        case approachWall
        case climbing
        case topLookout
    }

    private enum MenuBarPlayPhase {
        case aimCrouch
        case slingUp
        case hanging
    }

    private enum RubberHopPhase {
        case crouching
        case airborne
        case settled
    }

    private var hasInitializedPosition: Bool
    private var lastIntent: CompanionIntent?
    private var slingshotArmRemaining: TimeInterval = 0
    private var slingshotAnchor: CGPoint?
    private var fleeElapsed: TimeInterval = 0
    private var fleeTargetX: CGFloat = 0
    private var bazookaArmRemaining: TimeInterval = 0
    private var lastDragTime: TimeInterval = 0
    private var landingSquashRemaining: TimeInterval = 0
    private var landingDustRemaining: TimeInterval = 0
    private var breathingPhase: CGFloat = 0

    // 2nd-order damped rubber scale spring velocities
    private var scaleVelX: CGFloat = 0
    private var scaleVelY: CGFloat = 0

    // 4-phase notch catch state
    private var notchPhaseElapsed: TimeInterval = 0
    private var notchClimbStart: CGPoint = .zero

    // Search bar side-hang facing
    private var searchBarHangFacingRight: Bool = false

    // Window perch jump arc state
    private var perchCrouchRemaining: TimeInterval = 0
    private var perchCrouchElapsed: TimeInterval = 0
    private var perchJumpStart: CGPoint = .zero
    private var perchJumpElapsed: TimeInterval = 0
    private var perchJumpDuration: TimeInterval = 0.36

    // Choreographed phone catch hop trigger
    private var phoneCatchHopTriggered: Bool = false

    // Wall parkour (.wallJumpBounce / .wallCling)
    private var parkourPhase: ParkourPhase = .aimCrouch
    private var parkourPhaseElapsed: TimeInterval = 0
    private var parkourSlingStart: CGPoint = .zero
    private var parkourWallTarget: CGPoint = .zero

    // Wall climbing (.wallClimb)
    private var wallClimbPhase: WallClimbPhase = .approachWall
    private var wallClimbElapsed: TimeInterval = 0
    private var wallClimbStartX: CGFloat = 0
    private var wallClimbStartY: CGFloat = 0
    private var wallClimbTargetY: CGFloat = 0
    private var wallClimbApproachDuration: TimeInterval = 0.28

    // Menu bar playful hang (.menuBarHangPlay)
    private var menuBarPlayPhase: MenuBarPlayPhase = .aimCrouch
    private var menuBarPlayElapsed: TimeInterval = 0
    private var menuBarPlayStart: CGPoint = .zero
    private var menuBarPlayTarget: CGPoint = .zero

    // Rubber bounce hop (.rubberBounceHop)
    private var rubberHopPhase: RubberHopPhase = .crouching
    private var rubberHopCrouchElapsed: TimeInterval = 0

    // Playful stretch (.playfulStretch)
    private var playfulStretchHopTriggered: Bool = false

    // Tease cursor back-hop (.teaseCursor)
    private var teaseBackHopActive: Bool = false
    private var teaseBackHopLanded: Bool = false
    private var teaseBackHopStart: CGPoint = .zero
    private var teaseBackHopTargetX: CGFloat = 0

    // Window-drag riding & shake-off state
    private var lastTrackedWindowID: UInt32?
    private var lastTrackedWindowFrame: CGRect?
    private var lastWindowDragDirX: CGFloat = 0
    private var windowShakeReversals: Int = 0
    private var windowShakeDecayTimer: TimeInterval = 0

    // Rooftop patrol state
    private var perchHasArrived: Bool = false
    private var perchPatrolWaitRemaining: TimeInterval = 2.6
    private var perchPatrolTargetX: CGFloat?

    // Cursor dodge state
    private var dodgeCursorTargetX: CGFloat?

    // Tuning constants
    private static let minSize: CGFloat = 48
    private static let maxSize: CGFloat = 128
    private static let defaultSize: CGFloat = 68
    private static let strollSpeed: CGFloat = 78
    private static let followCursorSpeed: CGFloat = 95
    private static let walkSpeed: CGFloat = 118
    private static let sprintSpeed: CGFloat = 215
    private static let slingshotSpeed: CGFloat = 1050
    private static let gravity: CGFloat = 1750
    private static let throwGravity: CGFloat = 1850
    private static let maxThrowVelocity: CGFloat = 2400
    private static let maxRubberArmLength: CGFloat = 220
    private static let minScaleClamp: CGFloat = 0.85
    private static let maxScaleClamp: CGFloat = 1.18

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

    /// World-space shoulder anchor used as the origin of the Gomu Gomu rubber arm.
    public func shoulderPoint() -> CGPoint {
        let offsetX = facingRight ? characterSize * 0.22 : -characterSize * 0.22
        return CGPoint(
            x: position.x + offsetX,
            y: position.y + characterSize * 0.44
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
        isSlingshotting = false
        isCrouchingBeforeJump = false
        isJumpingArc = false
        isLandingSquash = false
        landingSquashRemaining = 0
        landingDustRemaining = 0
        wallBonkRemaining = 0
        impactBurstRemaining = 0
        impactBurstPoint = nil
        notchPhase = .none
        notchPhaseElapsed = 0
        opacity = 1.0
        activePerchWindowID = nil
        lastTrackedWindowID = nil
        lastTrackedWindowFrame = nil
        lastWindowDragDirX = 0
        windowShakeReversals = 0
        windowShakeDecayTimer = 0
        perchHasArrived = false
        perchPatrolTargetX = nil
        dodgeCursorTargetX = nil
        rubberArmStart = nil
        rubberArmEnd = nil
        slingshotArmRemaining = 0
        bazookaArmRemaining = 0
        teaseBackHopActive = false
        teaseBackHopLanded = false
        resetPoseFlags()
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
        let targetScreen = activeScreen(for: point, in: world)
        let span = horizontalSpan(for: point, in: world)
        let playable = targetScreen.playableFrame
        let halfW = characterSize * 0.5
        let minX = span.minX + halfW
        let maxX = span.maxX - halfW
        let safeX = point.x.isFinite ? point.x : position.x
        let safeY = point.y.isFinite ? point.y : position.y
        let clampedX = minX <= maxX ? min(max(safeX, minX), maxX) : playable.midX
        let maxY = max(playable.minY, playable.maxY - characterSize * 0.8)
        let clampedY = min(max(safeY, playable.minY), maxY)

        position = CGPoint(x: clampedX, y: clampedY)
        activeScreenGeometry = activeScreen(for: position, in: world)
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
        notchPhase = .none
        notchPhaseElapsed = 0
        activePerchWindowID = nil
        lastTrackedWindowID = nil
        lastTrackedWindowFrame = nil
        lastWindowDragDirX = 0
        windowShakeReversals = 0
        windowShakeDecayTimer = 0
        perchHasArrived = false
        perchPatrolTargetX = nil
        dodgeCursorTargetX = nil
        teaseBackHopActive = false
        teaseBackHopLanded = false
        resetPoseFlags()
        updateShadowSurfaceY(intent: lastIntent ?? .idleSit, world: world)
    }

    // MARK: - Simulation Step

    public func step(
        dt rawDT: TimeInterval,
        intent: CompanionIntent,
        presentation: IntentPresentation,
        world: WorldState,
        traversalStyle: TraversalStyle = .rubberSlingshot,
        liveMouseLocation: CGPoint? = nil,
        livePerchedWindowFrame: CGRect? = nil
    ) {
        let dt = rawDT.isFinite ? min(max(rawDT, 0), 0.05) : 0
        let screen = world.screen
        let playable = screen.playableFrame

        if !hasInitializedPosition {
            position = CGPoint(x: playable.midX, y: playable.minY)
            hasInitializedPosition = true
        }

        recoverFromUnpluggedScreenIfNeeded(intent: intent, world: world)
        activeScreenGeometry = activeScreen(for: position, in: world)

        defer {
            activeScreenGeometry = activeScreen(for: position, in: world)
            updateShadowSurfaceY(
                intent: intent,
                world: world,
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
            rubberArmStart = nil
            rubberArmEnd = nil
            isSlingshotting = false
            isFollowingCursor = false
            if CFAbsoluteTimeGetCurrent() - lastDragTime > 0.04 {
                let damp = exp(-14.0 * CGFloat(dt))
                velocity.dx *= damp
                velocity.dy *= damp
                rotationRadians *= exp(-12.0 * CGFloat(dt))
                if abs(rotationRadians) < 0.0005 { rotationRadians = 0 }
            }
            resetScaleOnly(dt: dt, applyBreathing: false)
            return
        }

        handleIntentTransitionIfNeeded(
            intent: intent,
            presentation: presentation,
            world: world,
            traversalStyle: traversalStyle
        )
        intentElapsed += dt

        if !isThrown && !isHiddenOffscreen && intent != .stealthHide && intent != .fleeOffscreen {
            updateWindowDragRiding(
                dt: dt,
                world: world,
                livePerchedWindowFrame: livePerchedWindowFrame
            )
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
            isSlingshotting = false
            notchPhase = .none
            rubberArmStart = nil
            rubberArmEnd = nil
            verticalBounceOffset = 0
            resetPoseFlags()
            stepThrown(dt: dt, world: world)
            return
        }

        isMoving = false
        isSlingshotting = false
        if case .teaseCursor = intent {
            // Handled in teaseCursor branch
        } else {
            rubberArmStart = nil
            rubberArmEnd = nil
        }

        switch intent {
        case .stealthHide:
            opacity = 0
            isHiddenOffscreen = true
            isFalling = false
            isStraightFall = false
            isThrown = false
            isFollowingCursor = false
            notchPhase = .none
            velocity = .zero
            activePerchWindowID = nil
            rubberArmStart = nil
            rubberArmEnd = nil
            resetProceduralTransforms(dt: dt, applyBreathing: false)
            return

        case .fleeOffscreen:
            isThrown = false
            isStraightFall = false
            isFollowingCursor = false
            notchPhase = .none
            stepFleeOffscreen(dt: dt, world: world, traversalStyle: traversalStyle)
            return

        case .peekBackIn:
            isFollowingCursor = false
            isStraightFall = false
            stepPeekBackIn(dt: dt, world: world)
            return

        case .peekFromNotch:
            isFollowingCursor = false
            isStraightFall = false
            stepPeekFromNotch(dt: dt, world: world, traversalStyle: traversalStyle)
            return

        case .warnLowBattery(let anchor),
             .warnCriticalBattery(let anchor),
             .networkLost(let anchor):
            isFollowingCursor = false
            isStraightFall = false
            notchPhase = .none
            stepMenuBarHang(dt: dt, anchor: anchor, world: world, traversalStyle: traversalStyle)
            return

        case .perchOnWindow(let targetWindow):
            isFollowingCursor = false
            notchPhase = .none
            if stepWindowPerch(
                dt: dt,
                targetWindow: targetWindow,
                world: world,
                traversalStyle: traversalStyle,
                livePerchedWindowFrame: livePerchedWindowFrame
            ) {
                return
            }
            // Target window vanished or became occluded — fall straight down below.

        case .peekFromWindowEdge(let window, let side):
            isFollowingCursor = false
            notchPhase = .none
            stepWindowEdgePeek(
                dt: dt,
                window: window,
                side: side,
                world: world,
                traversalStyle: traversalStyle
            )
            return

        case .dodgeCursor(let awayFrom):
            isFollowingCursor = false
            notchPhase = .none
            stepDodgeCursor(dt: dt, awayFrom: awayFrom, world: world)
            return

        case .wallJumpBounce(let side):
            isFollowingCursor = false
            isStraightFall = false
            notchPhase = .none
            stepWallJumpBounce(dt: dt, side: side, world: world, traversalStyle: traversalStyle)
            return

        case .wallCling(let side):
            isFollowingCursor = false
            isStraightFall = false
            notchPhase = .none
            stepWallCling(dt: dt, side: side, world: world, traversalStyle: traversalStyle)
            return

        case .wallClimb(let side):
            isFollowingCursor = false
            isStraightFall = false
            notchPhase = .none
            stepWallClimb(dt: dt, side: side, world: world, traversalStyle: traversalStyle)
            return

        case .menuBarHangPlay(let x):
            isFollowingCursor = false
            isStraightFall = false
            notchPhase = .none
            stepMenuBarHangPlay(dt: dt, x: x, world: world, traversalStyle: traversalStyle)
            return

        case .rubberBounceHop(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            notchPhase = .none
            stepRubberBounceHop(dt: dt, targetX: targetX, world: world)
            return

        case .playfulStretch:
            activePerchWindowID = nil
            isFollowingCursor = false
            notchPhase = .none
            stepPlayfulStretch(dt: dt, world: world)
            return

        case .perchOnSearchBar(let rect):
            isFollowingCursor = false
            isStraightFall = false
            notchPhase = .none
            let activeRect = world.searchBarFrame ?? rect
            stepSearchBarPerch(dt: dt, rect: activeRect, world: world, traversalStyle: traversalStyle)
            resetProceduralTransforms(dt: dt, applyBreathing: true)
            return

        case .strollTo(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            notchPhase = .none
            if isStraightFall && isFalling {
                break
            }
            stepWalk(dt: dt, targetX: targetX, speed: Self.strollSpeed, leanAngle: 0.03, world: world)
            return

        case .walkTo(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            notchPhase = .none
            if isStraightFall && isFalling {
                break
            }
            stepWalk(dt: dt, targetX: targetX, speed: Self.walkSpeed, leanAngle: 0.05, world: world)
            return

        case .sprintTo(let targetX):
            activePerchWindowID = nil
            isFollowingCursor = false
            notchPhase = .none
            if isStraightFall && isFalling {
                break
            }
            stepWalk(dt: dt, targetX: targetX, speed: Self.sprintSpeed, leanAngle: 0.10, world: world)
            return

        case .teaseCursor(let target):
            opacity = 1.0
            isHiddenOffscreen = false
            isFollowingCursor = false
            notchPhase = .none
            if teaseBackHopActive && intentElapsed < 0.20 {
                // Back-hop arc interpolates position directly before landing
            } else {
                if teaseBackHopActive && !teaseBackHopLanded {
                    teaseBackHopLanded = true
                    position = CGPoint(x: teaseBackHopTargetX, y: teaseBackHopStart.y)
                    velocity = .zero
                    isMoving = false
                    triggerRubberSquash(targetX: 1.10, targetY: 0.90)
                }
                if isStraightFall && isFalling {
                    stepStraightFall(dt: dt, world: world, allowWindowPerch: true)
                } else if isFalling {
                    stepGravityDrop(dt: dt, world: world, allowWindowPerch: true)
                } else {
                    keepGroundedOrOnPerch(dt: dt, world: world, livePerchedWindowFrame: livePerchedWindowFrame)
                }
            }
            let effectiveMouse = liveMouseLocation ?? world.mouseLocation
            let liveTarget = (effectiveMouse == .zero) ? target : effectiveMouse
            stepTeaseCursorArm(dt: dt, target: liveTarget)
            return

        case .remoteClipboardCaught:
            opacity = 1.0
            isHiddenOffscreen = false
            isFollowingCursor = false
            notchPhase = .none
            stepRemoteClipboardCatch(dt: dt, world: world)
            return

        case .dangling:
            opacity = 1.0
            isHiddenOffscreen = false
            isFollowingCursor = false
            notchPhase = .none
            isFalling = true
            stepGravityDrop(dt: dt, world: world, allowWindowPerch: true)
            resetProceduralTransforms(dt: dt, applyBreathing: false)
            return

        default:
            break
        }

        // Default grounded / perched / falling behavior for reactive & idle intents.
        opacity = 1.0
        isHiddenOffscreen = false

        let allowWindowPerch: Bool
        switch intent {
        case .nap, .sleepyNightMood:
            allowWindowPerch = false
        default:
            allowWindowPerch = true
        }

        if isStraightFall && isFalling {
            stepStraightFall(dt: dt, world: world, allowWindowPerch: allowWindowPerch)
        } else if isFalling {
            stepGravityDrop(dt: dt, world: world, allowWindowPerch: allowWindowPerch)
        } else {
            keepGroundedOrOnPerch(dt: dt, world: world, livePerchedWindowFrame: livePerchedWindowFrame)
        }

        // True 60 FPS cursor awareness & following during idle sit or playful emote
        stepCursorAwarenessAndFollow(
            dt: dt,
            intent: intent,
            liveMouseLocation: liveMouseLocation,
            world: world
        )

        // Optional celebratory Gomu Bazooka arm flash (e.g. Trash emptied)
        if bazookaArmRemaining > 0 {
            bazookaArmRemaining = max(0, bazookaArmRemaining - dt)
            let shoulder = shoulderPoint()
            let dir: CGFloat = facingRight ? 1 : -1
            let reach = characterSize * 1.45
            rubberArmStart = shoulder
            rubberArmEnd = CGPoint(x: shoulder.x + dir * reach, y: shoulder.y - characterSize * 0.12)
        }

        let isBrakingAttentionIdle = isCursorAttentionBraking
            && (intent == .idleSit || intent == .playfulEmote)
            && !isFalling
        if isWindowDragRiding {
            stepScaleSpring(dt: dt, targetX: 1.07, targetY: 0.93)
        } else if isBrakingAttentionIdle {
            let shouldBreathe = !isMoving && !isLandingSquash && wallBonkRemaining <= 0
            resetScaleOnly(dt: dt, applyBreathing: shouldBreathe)
        } else if !(isFollowingCursor && isMoving) && !(isStraightFall && isFalling) {
            let shouldBreathe = !isFalling && !isMoving && !isLandingSquash && wallBonkRemaining <= 0
            resetProceduralTransforms(dt: dt, applyBreathing: shouldBreathe)
        }
    }

    // MARK: - Intent Entry Setup

    private func handleIntentTransitionIfNeeded(
        intent: CompanionIntent,
        presentation: IntentPresentation,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        guard lastIntent != intent else { return }
        let previousIntent = lastIntent
        lastIntent = intent
        intentElapsed = 0

        let localScreen = activeScreen(for: position, in: world)
        let localPlayable = localScreen.playableFrame
        let notchScreen = world.allScreens.first(where: { $0.notchRect != nil }) ?? localScreen
        let screen = localScreen
        let playable = localPlayable

        // Do not interrupt an active airborne throw unless hiding/fleeing.
        if isThrown && intent != .stealthHide && intent != .fleeOffscreen {
            return
        }

        let wasWindowEdgePeeking = isWindowEdgePeeking
        isCrouchingBeforeJump = false
        isJumpingArc = false
        isFollowingCursor = false
        teaseBackHopActive = false
        teaseBackHopLanded = false
        resetPoseFlags()

        // Exiting notch peek launches into a tumbling throw off the notch!
        let wasNotchIntent = (previousIntent == .peekFromNotch || previousIntent == .peekBackIn)
        let isNotchIntent = (intent == .peekFromNotch || intent == .peekBackIn)
        let wasElevatedOnNotch = (notchPhase == .slingshotClimb || notchPhase == .peekOut)
            || (wasNotchIntent && notchScreen.notchRect != nil && position.y > notchScreen.playableFrame.minY + 20)
        if wasNotchIntent && !isNotchIntent && intent != .stealthHide && intent != .fleeOffscreen && wasElevatedOnNotch {
            notchPhase = .none
            notchPhaseElapsed = 0
            slingshotArmRemaining = 0
            slingshotAnchor = nil
            rubberArmStart = nil
            rubberArmEnd = nil
            isSlingshotting = false
            activePerchWindowID = nil
            isStraightFall = false
            isThrown = true
            isFalling = true
            velocity = CGVector(dx: facingRight ? 160 : -160, dy: -170)
            triggerRubberSquash(targetX: 0.90, targetY: 1.12)
            return
        }

        // Exiting window edge peek hops playfully away from the edge
        if case .peekFromWindowEdge(_, let prevSide) = previousIntent {
            let isStillEdgePeek: Bool
            if case .peekFromWindowEdge = intent { isStillEdgePeek = true } else { isStillEdgePeek = false }
            if !isStillEdgePeek && intent != .stealthHide && intent != .fleeOffscreen && !isStraightFall
                && (wasWindowEdgePeeking || position.y > playable.minY + 12) {
                slingshotArmRemaining = 0
                slingshotAnchor = nil
                rubberArmStart = nil
                rubberArmEnd = nil
                isSlingshotting = false
                activePerchWindowID = nil
                isStraightFall = false
                isThrown = true
                isFalling = true
                let pushVX: CGFloat = (prevSide == .left) ? -220 : 220
                velocity = CGVector(dx: pushVX, dy: 180)
                facingRight = pushVX >= 0
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
                return
            }
        }

        // Exiting wallCling playfully pushes off the wall (except seamless wall exits)
        if case .wallCling(let clingSide) = previousIntent {
            let isStillCling: Bool
            if case .wallCling = intent { isStillCling = true } else { isStillCling = false }
            if !isStillCling && !isSeamlessWallExitTarget(intent) {
                slingshotArmRemaining = 0
                slingshotAnchor = nil
                rubberArmStart = nil
                rubberArmEnd = nil
                isSlingshotting = false
                activePerchWindowID = nil
                isStraightFall = false
                isThrown = true
                isFalling = true
                let pushVX: CGFloat = (clingSide == .left) ? 260 : -260
                velocity = CGVector(dx: pushVX, dy: 210)
                facingRight = pushVX >= 0
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
                return
            }
        }

        // Exiting wallClimb playfully pushes off the wall (except seamless slingshot transitions)
        if case .wallClimb(let prevSide) = previousIntent {
            if !isSeamlessWallExitTarget(intent) {
                slingshotArmRemaining = 0
                slingshotAnchor = nil
                rubberArmStart = nil
                rubberArmEnd = nil
                isSlingshotting = false
                activePerchWindowID = nil
                isStraightFall = false
                isThrown = true
                isFalling = true
                let pushVX: CGFloat = (prevSide == .left) ? 340 : -340
                velocity = CGVector(dx: pushVX, dy: 240)
                facingRight = pushVX >= 0
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
                return
            }
        }

        // Exiting menuBarHangPlay kicks off left/right/down based on horizontal position (except stealth/flee/notch)
        if case .menuBarHangPlay(let hangX) = previousIntent {
            let isStillHangPlay: Bool
            if case .menuBarHangPlay = intent { isStillHangPlay = true } else { isStillHangPlay = false }
            let wasElevatedHang = (menuBarPlayPhase == .slingUp || menuBarPlayPhase == .hanging)
                || (position.y > playable.minY + 20)
            if !isStillHangPlay && !isNotchIntent && intent != .stealthHide && intent != .fleeOffscreen && wasElevatedHang {
                slingshotArmRemaining = 0
                slingshotAnchor = nil
                rubberArmStart = nil
                rubberArmEnd = nil
                isSlingshotting = false
                activePerchWindowID = nil
                isStraightFall = false
                isThrown = true
                isFalling = true
                let hangScreen = activeScreen(for: CGPoint(x: hangX, y: position.y), in: world)
                let hangPlayable = hangScreen.playableFrame
                let clampedX = clampX(hangX, in: hangScreen)
                let kickVX: CGFloat
                let kickVY: CGFloat
                if clampedX < hangPlayable.minX + hangPlayable.width * 0.35 {
                    kickVX = -460
                    kickVY = -100
                } else if clampedX > hangPlayable.maxX - hangPlayable.width * 0.35 {
                    kickVX = 460
                    kickVY = -100
                } else {
                    kickVX = facingRight ? 150 : -150
                    kickVY = -140
                }
                velocity = CGVector(dx: kickVX, dy: kickVY)
                facingRight = kickVX >= 0
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
                return
            }
        }

        if !isNotchIntent {
            notchPhase = .none
            notchPhaseElapsed = 0
        }

        let wasSearchBarPerch: Bool
        if case .perchOnSearchBar = previousIntent {
            wasSearchBarPerch = true
        } else {
            wasSearchBarPerch = false
        }

        let wasWindowPerch: Bool
        if case .perchOnWindow = previousIntent {
            wasWindowPerch = true
        } else {
            wasWindowPerch = false
        }

        // Fix #11 & #8: Spotlight/Raycast disappeared -> straight vertical fall!
        if wasSearchBarPerch {
            switch intent {
            case .perchOnSearchBar, .stealthHide, .fleeOffscreen, .peekFromNotch, .peekBackIn,
                 .perchOnWindow, .warnLowBattery, .warnCriticalBattery, .networkLost:
                break
            default:
                activePerchWindowID = nil
                slingshotArmRemaining = 0
                slingshotAnchor = nil
                rubberArmStart = nil
                rubberArmEnd = nil
                isSlingshotting = false
                if position.y > playable.minY + 2 && !isHiddenOffscreen {
                    isStraightFall = true
                    isFalling = true
                    velocity = CGVector(dx: 0, dy: -160)
                    rotationRadians = 0
                }
            }
        }

        switch intent {
        case .fleeOffscreen:
            fleeElapsed = 0
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            let span = horizontalSpan(for: position, in: world)
            let goLeft = position.x < (span.minX + span.maxX) * 0.5
            fleeTargetX = goLeft
                ? span.minX - characterSize * 0.85
                : span.maxX + characterSize * 0.85
            facingRight = !goLeft
            if traversalStyle == .rubberSlingshot {
                slingshotArmRemaining = 0.18
                slingshotAnchor = CGPoint(x: fleeTargetX, y: position.y + characterSize * 0.45)
            } else {
                slingshotArmRemaining = 0
                slingshotAnchor = nil
            }

        case .peekBackIn:
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            if let notch = notchScreen.notchRect {
                // Slide smoothly down into notch head-only peek position.
                notchPhase = .peekOut
                notchPhaseElapsed = 0
                position = CGPoint(x: notch.midX, y: max(notchScreen.playableFrame.minY, notch.minY - characterSize * 0.45))
            } else if isHiddenOffscreen || opacity < 0.5 || previousIntent == .fleeOffscreen || previousIntent == .stealthHide {
                notchPhase = .none
                let span = horizontalSpan(for: position, in: world)
                let spanMidX = (span.minX + span.maxX) * 0.5
                if position.x <= spanMidX {
                    let leftScreen = activeScreen(for: CGPoint(x: span.minX + 1, y: position.y), in: world)
                    position = CGPoint(
                        x: span.minX - characterSize * 0.55,
                        y: leftScreen.playableFrame.minY
                    )
                    facingRight = true
                } else {
                    let rightScreen = activeScreen(for: CGPoint(x: span.maxX - 1, y: position.y), in: world)
                    position = CGPoint(
                        x: span.maxX + characterSize * 0.55,
                        y: rightScreen.playableFrame.minY
                    )
                    facingRight = false
                }
            }
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero

        case .peekFromNotch:
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero
            if let notch = notchScreen.notchRect {
                // 4-phase notch catch — never teleport! Start aimAndShoot from current position.
                if notchPhase == .none {
                    notchPhase = .aimAndShoot
                    notchPhaseElapsed = 0
                    notchClimbStart = position
                    facingRight = notch.midX >= position.x
                    triggerRubberSquash(targetX: 1.12, targetY: 0.88)
                    rotationRadians = 0
                    if traversalStyle == .rubberSlingshot {
                        let shoulder = shoulderPoint()
                        rubberArmStart = shoulder
                        rubberArmEnd = shoulder
                    }
                }
                slingshotArmRemaining = 0
                slingshotAnchor = CGPoint(x: notch.midX, y: notch.minY)
            } else {
                notchPhase = .none
                let target = CGPoint(
                    x: clampX(playable.midX, in: screen),
                    y: playable.maxY - characterSize * 0.84
                )
                if hypot(target.x - position.x, target.y - position.y) > 40,
                   traversalStyle == .rubberSlingshot {
                    slingshotArmRemaining = 0.30
                    slingshotAnchor = CGPoint(x: target.x, y: playable.maxY)
                }
            }

        case .warnLowBattery(let anchor),
             .warnCriticalBattery(let anchor),
             .networkLost(let anchor):
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            let anchorScreen = world.screen
            let target = menuBarAnchorTarget(anchor: anchor, screen: anchorScreen)
            if hypot(target.x - position.x, target.y - position.y) > 20,
               traversalStyle == .rubberSlingshot || presentation.usesRubberArm {
                slingshotArmRemaining = 0.36
                slingshotAnchor = CGPoint(x: target.x, y: anchorScreen.playableFrame.maxY)
            }

        case .perchOnWindow(let targetWindow):
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            let sameWindow = (activePerchWindowID == targetWindow.windowID)
            if !sameWindow {
                perchHasArrived = false
                perchPatrolTargetX = nil
                perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
            } else {
                perchHasArrived = true
            }
            if !sameWindow,
               let liveWindow = world.windows.first(where: { $0.isTopEdgeVisible && $0.windowID == targetWindow.windowID }) {
                let winScreen = activeScreen(
                    for: CGPoint(x: liveWindow.appKitFrame.midX, y: liveWindow.appKitFrame.midY),
                    in: world
                )
                if liveWindow.appKitFrame.maxY <= winScreen.playableFrame.maxY - 40 {
                    let target = windowPerchTarget(for: liveWindow, screen: winScreen)
                    let dist = hypot(target.x - position.x, target.y - position.y)
                    if dist > 24 {
                        perchCrouchRemaining = 0.12
                        perchCrouchElapsed = 0
                        perchJumpStart = position
                        perchJumpElapsed = 0
                        perchJumpDuration = max(0.32, min(0.56, Double(dist) / 1400.0))
                        isCrouchingBeforeJump = true
                        isJumpingArc = false
                        triggerRubberSquash(targetX: 1.10, targetY: 0.90)
                        facingRight = target.x >= position.x
                        if traversalStyle == .rubberSlingshot {
                            slingshotArmRemaining = perchJumpDuration + 0.12
                            slingshotAnchor = target
                        }
                    } else {
                        perchCrouchRemaining = 0
                        perchCrouchElapsed = 0
                        isCrouchingBeforeJump = false
                        isJumpingArc = false
                    }
                }
            }

        case .peekFromWindowEdge(let window, let side):
            activePerchWindowID = nil
            perchHasArrived = false
            perchPatrolTargetX = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero
            let liveWindow = world.windows.first(where: { $0.windowID == window.windowID }) ?? window
            let target = sideEdgePeekTarget(for: liveWindow, side: side, in: world)
            facingRight = target.x >= position.x
            if hypot(target.x - position.x, target.y - position.y) > 4,
               traversalStyle == .rubberSlingshot {
                slingshotArmRemaining = 0.36
                slingshotAnchor = target
            } else {
                slingshotArmRemaining = 0
                slingshotAnchor = nil
            }

        case .dodgeCursor(let cursor):
            activePerchWindowID = nil
            perchHasArrived = false
            perchPatrolTargetX = nil
            isHiddenOffscreen = false
            opacity = 1.0
            isDodgingCursor = true
            dodgeCursorTargetX = cursor.x
            let span = horizontalSpan(for: position, in: world)
            let halfW = characterSize * 0.5
            let minX = span.minX + halfW
            let maxX = span.maxX - halfW
            var dir: CGFloat = position.x >= cursor.x ? 1 : -1
            if dir < 0 && (position.x - minX) < 110 {
                dir = 1
            } else if dir > 0 && (maxX - position.x) < 110 {
                dir = -1
            }
            velocity = CGVector(dx: dir * 290, dy: 320)
            isFalling = true
            isStraightFall = false
            facingRight = dir >= 0
            triggerRubberSquash(targetX: 0.88, targetY: 1.14)

        case .wallJumpBounce(let side):
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero
            parkourPhase = .aimCrouch
            parkourPhaseElapsed = 0
            parkourSlingStart = position
            let wallX = wallFlushX(for: side, at: position, in: world)
            let wallScreen = activeScreen(for: CGPoint(x: wallX, y: position.y), in: world)
            let wallPlayable = wallScreen.playableFrame
            let wallY = max(wallPlayable.minY, min(wallPlayable.maxY - characterSize, wallPlayable.minY + wallPlayable.height * 0.48))
            parkourWallTarget = CGPoint(x: wallX, y: wallY)
            facingRight = (side == .right)
            isCrouchingBeforeJump = true
            isJumpingArc = false
            triggerRubberSquash(targetX: 1.12, targetY: 0.88)

        case .wallCling(let side):
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero
            parkourPhase = .aimCrouch
            parkourPhaseElapsed = 0
            parkourSlingStart = position
            let wallX = wallFlushX(for: side, at: position, in: world)
            let wallScreen = activeScreen(for: CGPoint(x: wallX, y: position.y), in: world)
            let wallPlayable = wallScreen.playableFrame
            let wallY = max(wallPlayable.minY, min(wallPlayable.maxY - characterSize, wallPlayable.minY + wallPlayable.height * 0.56))
            parkourWallTarget = CGPoint(x: wallX, y: wallY)
            facingRight = (side == .right)
            isCrouchingBeforeJump = true
            isJumpingArc = false
            triggerRubberSquash(targetX: 1.12, targetY: 0.88)

        case .wallClimb(let side):
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero
            let wallX = wallFlushX(for: side, at: position, in: world)
            let wallScreen = activeScreen(for: CGPoint(x: wallX, y: position.y), in: world)
            let wallPlayable = wallScreen.playableFrame
            let startY = min(max(position.y, wallPlayable.minY), wallPlayable.minY + wallPlayable.height * 0.32)
            let targetY = max(startY + 140, min(wallPlayable.maxY - characterSize * 1.15, wallPlayable.minY + wallPlayable.height * 0.72))
            wallClimbStartX = position.x
            wallClimbStartY = position.y
            wallClimbTargetY = targetY
            wallClimbElapsed = 0
            let approachDistance = abs(wallX - position.x)
            wallClimbApproachDuration = min(1.15, max(0.24, Double(approachDistance) / 240.0))
            if approachDistance <= characterSize * 0.90 && position.y <= wallPlayable.minY + wallPlayable.height * 0.35 {
                position.x = wallX
                wallClimbPhase = .climbing
                isWallClimbing = true
                wallClimbSide = side
                climbDistance = 0
                facingRight = (side == .right)
            } else {
                wallClimbPhase = .approachWall
                facingRight = wallX >= position.x
            }

        case .menuBarHangPlay(let x):
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            velocity = .zero
            let hangScreen = activeScreen(for: CGPoint(x: x, y: position.y), in: world)
            let hangPlayable = hangScreen.playableFrame
            let clampedX = clampX(x, in: hangScreen)
            let hangY = max(hangPlayable.minY, hangPlayable.maxY - characterSize)
            menuBarPlayTarget = CGPoint(x: clampedX, y: hangY)
            menuBarPlayPhase = .aimCrouch
            menuBarPlayElapsed = 0
            menuBarPlayStart = position
            facingRight = clampedX >= position.x
            isCrouchingBeforeJump = true
            isJumpingArc = false
            triggerRubberSquash(targetX: 1.12, targetY: 0.88)

        case .rubberBounceHop:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            slingshotArmRemaining = 0
            slingshotAnchor = nil
            rubberArmStart = nil
            rubberArmEnd = nil
            rubberHopPhase = .crouching
            rubberHopCrouchElapsed = 0
            if position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                if wasOnPerch {
                    isStraightFall = true
                    velocity = CGVector(dx: 0, dy: -160)
                    rotationRadians = 0
                } else {
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .playfulStretch:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            slingshotArmRemaining = 0
            slingshotAnchor = nil
            rubberArmStart = nil
            rubberArmEnd = nil
            playfulStretchHopTriggered = false
            if position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                if wasOnPerch {
                    isStraightFall = true
                    velocity = CGVector(dx: 0, dy: -160)
                    rotationRadians = 0
                } else {
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .perchOnSearchBar(let rect):
            activePerchWindowID = nil
            isFalling = false
            isStraightFall = false
            isHiddenOffscreen = false
            opacity = 1.0
            let activeRect = world.searchBarFrame ?? rect
            let searchScreen = activeScreen(for: CGPoint(x: activeRect.midX, y: activeRect.midY), in: world)
            let target = searchBarPerchTarget(for: activeRect, screen: searchScreen)
            if !wasSearchBarPerch,
               hypot(target.x - position.x, target.y - position.y) > 28,
               traversalStyle == .rubberSlingshot {
                slingshotArmRemaining = 0.30
                slingshotAnchor = target
            }

        case .nap:
            // Fix #4 & #8: Never nap under the notch, on a window, or in mid-air.
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            slingshotArmRemaining = 0
            slingshotAnchor = nil
            rotationRadians = 0
            if position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                if wasOnPerch {
                    isStraightFall = true
                    velocity = CGVector(dx: 0, dy: -160)
                } else {
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .walkTo, .strollTo, .sprintTo:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            slingshotArmRemaining = 0
            slingshotAnchor = nil
            if position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                if wasOnPerch {
                    isStraightFall = true
                    velocity = CGVector(dx: 0, dy: -160)
                    rotationRadians = 0
                } else {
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
            slingshotArmRemaining = 0
            slingshotAnchor = nil
            rotationRadians = 0
            if activePerchWindowID == nil && position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                if wasWindowPerch || wasSearchBarPerch {
                    isStraightFall = true
                    velocity = CGVector(dx: 0, dy: -160)
                } else {
                    velocity.dy = min(velocity.dy, -40)
                }
            }

        case .relievedPowerConnected:
            let wasOnPerch = activePerchWindowID != nil || wasWindowPerch || wasSearchBarPerch
            activePerchWindowID = nil
            if position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                if wasOnPerch {
                    isStraightFall = true
                    velocity = CGVector(dx: 0, dy: -160)
                    rotationRadians = 0
                } else {
                    velocity = CGVector(dx: 0, dy: -40)
                }
            }

        case .teaseCursor(let target):
            rubberArmStart = nil
            rubberArmEnd = nil
            let center = CGPoint(x: position.x, y: position.y + characterSize * 0.5)
            let dist = hypot(target.x - center.x, target.y - center.y)
            if dist < characterSize * 1.05 && !isFalling && activePerchWindowID == nil {
                let preferredOffset: CGFloat = position.x <= target.x ? -82 : 82
                let primaryHopX = clampX(position.x + preferredOffset, for: position, in: world)
                let alternateHopX = clampX(position.x - preferredOffset, for: position, in: world)
                let hopTargetX = abs(primaryHopX - position.x) >= 48 ? primaryHopX : alternateHopX
                if abs(hopTargetX - position.x) >= 48 {
                    teaseBackHopActive = true
                    teaseBackHopLanded = false
                    teaseBackHopStart = position
                    teaseBackHopTargetX = hopTargetX
                    facingRight = target.x >= teaseBackHopTargetX
                    triggerRubberSquash(targetX: 0.90, targetY: 1.12)
                } else {
                    teaseBackHopActive = false
                }
            } else {
                teaseBackHopActive = false
            }

        case .remoteClipboardCaught:
            // Fix #11: Grounded look-up during 0.0...0.38s before hopping at 0.38s.
            phoneCatchHopTriggered = false
            if activePerchWindowID == nil && position.y > playable.minY + 2 && !isHiddenOffscreen {
                isFalling = true
                velocity.dy = min(velocity.dy, -40)
            }

        case .celebrateCleanup:
            activePerchWindowID = nil
            if presentation.usesRubberArm {
                bazookaArmRemaining = 0.38
            }
            if !isFalling && !isHiddenOffscreen {
                velocity.dy = max(velocity.dy, 190)
                isFalling = true
            }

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
            facingRight = position.x >= playable.midX
            if position.y > playable.minY + 2 && !isHiddenOffscreen && wasOnPerch {
                isStraightFall = true
                isFalling = true
                velocity = CGVector(dx: 0, dy: -160)
                rotationRadians = 0
            }

        default:
            if (wasWindowPerch || wasSearchBarPerch) && position.y > playable.minY + 2 && !isHiddenOffscreen {
                activePerchWindowID = nil
                isStraightFall = true
                isFalling = true
                velocity = CGVector(dx: 0, dy: -160)
                rotationRadians = 0
            }
        }
    }

    // MARK: - Throw & Bounce Physics (Fixes #7 & #16)

    private func stepThrown(dt: TimeInterval, world: WorldState) {
        let span = horizontalSpan(for: position, in: world)
        let halfW = characterSize * 0.5
        let minX = span.minX + halfW
        let maxX = span.maxX - halfW

        stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)

        // Apply 2D throw gravity and light aerodynamic drag
        velocity.dy -= Self.throwGravity * dt
        velocity.dx *= pow(0.88, dt)

        let prevY = position.y
        position.x += velocity.dx * dt
        position.y += velocity.dy * dt

        // Left / right outer span wall bounce
        if minX <= maxX {
            if position.x <= minX {
                position.x = minX
                let vxBefore = velocity.dx
                if vxBefore < 0 {
                    if abs(vxBefore) >= 110 {
                        emitImpactBurst(at: CGPoint(x: span.minX, y: position.y + characterSize * 0.45))
                    }
                    velocity.dx = -vxBefore * 0.68
                    facingRight = true
                    wallBonkRemaining = 0.16
                    triggerRubberSquash(targetX: 0.86, targetY: 1.15)
                }
            } else if position.x >= maxX {
                position.x = maxX
                let vxBefore = velocity.dx
                if vxBefore > 0 {
                    if abs(vxBefore) >= 110 {
                        emitImpactBurst(at: CGPoint(x: span.maxX, y: position.y + characterSize * 0.45))
                    }
                    velocity.dx = -vxBefore * 0.68
                    facingRight = false
                    wallBonkRemaining = 0.16
                    triggerRubberSquash(targetX: 0.86, targetY: 1.15)
                }
            }
        } else {
            position.x = (span.minX + span.maxX) * 0.5
        }

        // Top ceiling bounce on the screen currently occupied
        let currentPlayable = activeScreen(for: position, in: world).playableFrame
        let currentCeilingY = max(currentPlayable.minY, currentPlayable.maxY - characterSize * 0.8)
        if currentCeilingY > currentPlayable.minY && position.y >= currentCeilingY && velocity.dy > 0 {
            let vyBefore = velocity.dy
            position.y = currentCeilingY
            if vyBefore > 130 {
                emitImpactBurst(at: CGPoint(x: position.x, y: currentCeilingY + characterSize * 0.85))
            }
            velocity.dy = -vyBefore * 0.55
            wallBonkRemaining = 0.14
            triggerRubberSquash(targetX: 1.14, targetY: 0.87)
        }

        // Landing surface (floor or visible window top when falling onto it)
        let landing = landingSurface(at: position, prevY: prevY, world: world, allowWindowPerch: true, visibleOnly: true)
        if position.y <= landing.y {
            position.y = landing.y

            if velocity.dy < 0 {
                let impactSpeed = abs(velocity.dy)
                if impactSpeed >= 220 {
                    emitImpactBurst(at: CGPoint(x: position.x, y: landing.y + 4))
                }
                velocity.dy = -velocity.dy * 0.48
                velocity.dx *= 0.78

                if abs(velocity.dy) < 95 && abs(velocity.dx) < 55 {
                    settleThrow(on: landing.windowID)
                    return
                }

                if impactSpeed > 120 {
                    triggerRubberSquash(targetX: 1.15, targetY: 0.86)
                    isLandingSquash = true
                    landingSquashRemaining = 0.12
                    if landing.windowID == nil {
                        landingDustRemaining = 0.08
                    }
                }
            } else {
                // Skidding smoothly along surface when vertical bounce has died down
                velocity.dx *= pow(0.06, dt)
                if abs(velocity.dy) < 95 && abs(velocity.dx) < 55 {
                    settleThrow(on: landing.windowID)
                    return
                }
            }

            if abs(velocity.dy) < 95 && abs(velocity.dx) >= 55 {
                // Keep grounded while sliding horizontally to rest
                velocity.dy = 0
                velocity.dx *= pow(0.08, dt)
            }
        }

        let speed = hypot(velocity.dx, velocity.dy)
        if speed > 200 && (abs(velocity.dx) > 35 || velocity.dy > 150) {
            let spinDir: CGFloat = velocity.dx >= 0 ? -1.0 : 1.0
            let spinRate = min(14.0, speed * 0.012)
            rotationRadians += spinDir * spinRate * CGFloat(dt)
        } else {
            rotationRadians *= exp(-12.0 * CGFloat(dt))
        }

        if abs(velocity.dx) > 40 {
            facingRight = velocity.dx >= 0
        }
    }

    private func settleThrow(on windowID: UInt32?) {
        velocity = .zero
        rotationRadians = 0.0
        verticalBounceOffset = 0.0
        isThrown = false
        isFalling = false
        isStraightFall = false
        activePerchWindowID = windowID
        perchHasArrived = (windowID != nil)
        perchPatrolTargetX = nil
        if windowID != nil {
            perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
        }
        triggerRubberSquash(targetX: 1.12, targetY: 0.88)
        isLandingSquash = true
        landingSquashRemaining = 0.14
        if windowID == nil {
            landingDustRemaining = 0.08
        }
        onThrowSettled?(position)
    }

    // MARK: - Behavior Step Helpers

    private func stepFleeOffscreen(
        dt: TimeInterval,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        if isHiddenOffscreen {
            opacity = 0
            rubberArmStart = nil
            rubberArmEnd = nil
            return
        }

        fleeElapsed += dt
        let distance = abs(fleeTargetX - position.x)
        let remainingWindow = max(0.08, 0.42 - fleeElapsed)
        let speed = min(max(distance / remainingWindow, 1200), 2900)
        let direction: CGFloat = fleeTargetX >= position.x ? 1 : -1

        facingRight = direction >= 0
        isMoving = true
        position.x += direction * speed * dt
        velocity = CGVector(dx: direction * speed, dy: 0)
        strideDistance += abs(velocity.dx) * CGFloat(dt)
        verticalBounceOffset = abs(sin(strideDistance * 0.08)) * 3.5

        if traversalStyle == .rubberSlingshot && slingshotArmRemaining > 0, let anchor = slingshotAnchor {
            slingshotArmRemaining = max(0, slingshotArmRemaining - dt)
            isSlingshotting = true
            rubberArmStart = shoulderPoint()
            rubberArmEnd = anchor
        } else {
            rubberArmStart = nil
            rubberArmEnd = nil
        }

        let reachedLeft = direction < 0 && position.x <= fleeTargetX
        let reachedRight = direction > 0 && position.x >= fleeTargetX
        if reachedLeft || reachedRight || fleeElapsed >= 0.5 {
            position.x = fleeTargetX
            velocity = .zero
            isMoving = false
            isHiddenOffscreen = true
            opacity = 0
            verticalBounceOffset = 0
            rubberArmStart = nil
            rubberArmEnd = nil
        }
    }

    private func stepPeekBackIn(dt: TimeInterval, world: WorldState) {
        let localScreen = activeScreen(for: position, in: world)
        let notchScreen = world.allScreens.first(where: { $0.notchRect != nil }) ?? localScreen
        let playable = localScreen.playableFrame
        isHiddenOffscreen = false
        opacity = 1.0

        if let notch = notchScreen.notchRect {
            notchPhase = .peekOut
            let target = notchPeekTarget(notch: notch, screen: notchScreen)
            springMove(toward: target, dt: dt)
            isMoving = false
            rotationRadians = sin(CGFloat(intentElapsed) * 2.4) * 0.035
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            verticalBounceOffset = 0
        } else {
            notchPhase = .none
            let span = horizontalSpan(for: position, in: world)
            let halfW = characterSize * 0.5
            let fromLeft = position.x <= (span.minX + span.maxX) * 0.5
            let peekX = fromLeft
                ? span.minX + halfW + 18
                : span.maxX - halfW - 18
            facingRight = fromLeft
            let target = CGPoint(x: peekX, y: playable.minY)
            moveSmoothly(toward: target, speed: 420, dt: dt)
            resetProceduralTransforms(dt: dt, applyBreathing: !isMoving)
        }
    }

    private func stepPeekFromNotch(
        dt: TimeInterval,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let screen = world.allScreens.first(where: { $0.notchRect != nil }) ?? activeScreen(for: position, in: world)
        let playable = screen.playableFrame
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        if let notch = screen.notchRect {
            if notchPhase == .none {
                notchPhase = .aimAndShoot
                notchPhaseElapsed = 0
                notchClimbStart = position
                triggerRubberSquash(targetX: 1.12, targetY: 0.88)
            }
            notchPhaseElapsed += dt
            let notchAnchor = CGPoint(x: notch.midX, y: notch.minY)

            switch notchPhase {
            case .none:
                break

            case .aimAndShoot:
                facingRight = notch.midX >= position.x
                velocity = .zero
                isMoving = false
                stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88)
                rotationRadians = 0
                verticalBounceOffset = 0
                if traversalStyle == .rubberSlingshot {
                    isSlingshotting = true
                    let shoulder = shoulderPoint()
                    rubberArmStart = shoulder
                    let progress = CGFloat(min(max(notchPhaseElapsed / 0.18, 0), 1))
                    rubberArmEnd = dynamicRubberArmEnd(from: shoulder, toward: notchAnchor, progress: progress)
                } else {
                    isSlingshotting = false
                    rubberArmStart = nil
                    rubberArmEnd = nil
                }
                if notchPhaseElapsed >= 0.20 {
                    notchPhase = .tensionPull
                    notchPhaseElapsed = 0
                    notchClimbStart = position
                    triggerRubberSquash(targetX: 0.90, targetY: 1.12)
                }

            case .tensionPull:
                let pullProgress = CGFloat(min(max(notchPhaseElapsed / 0.10, 0), 1))
                let dx = notchAnchor.x - notchClimbStart.x
                let dy = notchAnchor.y - notchClimbStart.y
                let dist = hypot(dx, dy)
                if dist > 1 {
                    let pullDist = min(14.0, dist * 0.08) * pullProgress
                    position = CGPoint(
                        x: clampX(notchClimbStart.x + (dx / dist) * pullDist, in: screen),
                        y: max(playable.minY, notchClimbStart.y + (dy / dist) * pullDist)
                    )
                }
                facingRight = notch.midX >= position.x
                velocity = .zero
                isMoving = false
                stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12)
                let tiltAngle = min(0.22, max(-0.22, -atan2(dx, max(1, dy)) * 0.35))
                rotationRadians = tiltAngle * (0.4 + 0.6 * pullProgress)
                verticalBounceOffset = 0
                if traversalStyle == .rubberSlingshot {
                    isSlingshotting = true
                    rubberArmStart = shoulderPoint()
                    rubberArmEnd = notchAnchor
                } else {
                    isSlingshotting = false
                    rubberArmStart = nil
                    rubberArmEnd = nil
                }
                if notchPhaseElapsed >= 0.10 {
                    notchPhase = .slingshotClimb
                    notchPhaseElapsed = 0
                    notchClimbStart = position
                }

            case .slingshotClimb:
                let climbDuration: TimeInterval = 0.34
                let rawT = min(1.0, CGFloat(notchPhaseElapsed / climbDuration))
                let easeT = rubberEase(rawT)
                let climbTarget = CGPoint(
                    x: notch.midX,
                    y: max(playable.minY, notch.minY - characterSize * 0.55)
                )
                let arcOffsetX = (climbTarget.x >= notchClimbStart.x ? -1.0 : 1.0) * min(32.0, abs(climbTarget.x - notchClimbStart.x) * 0.14)
                let arcSin = sin(rawT * .pi)
                let prevPos = position
                position = CGPoint(
                    x: notchClimbStart.x + (climbTarget.x - notchClimbStart.x) * easeT + arcOffsetX * arcSin,
                    y: min(climbTarget.y, notchClimbStart.y + (climbTarget.y - notchClimbStart.y) * easeT + 20.0 * arcSin)
                )
                if dt > 0 {
                    velocity = CGVector(
                        dx: (position.x - prevPos.x) / CGFloat(dt),
                        dy: (position.y - prevPos.y) / CGFloat(dt)
                    )
                }
                if abs(climbTarget.x - notchClimbStart.x) > 2 {
                    facingRight = climbTarget.x >= notchClimbStart.x
                }
                isMoving = true
                stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.09)
                rotationRadians = (facingRight ? -0.08 : 0.08) * (1.0 - rawT)
                verticalBounceOffset = 0

                let shoulder = shoulderPoint()
                let nearNotch = hypot(notchAnchor.x - shoulder.x, notchAnchor.y - shoulder.y) < characterSize * 0.65
                if traversalStyle == .rubberSlingshot && rawT < 0.78 && !nearNotch {
                    isSlingshotting = true
                    rubberArmStart = shoulder
                    if rawT < 0.60 {
                        rubberArmEnd = notchAnchor
                    } else {
                        let retract = (rawT - 0.60) / 0.18
                        rubberArmEnd = CGPoint(
                            x: notchAnchor.x + (shoulder.x - notchAnchor.x) * retract,
                            y: notchAnchor.y + (shoulder.y - notchAnchor.y) * retract
                        )
                    }
                } else {
                    isSlingshotting = false
                    rubberArmStart = nil
                    rubberArmEnd = nil
                }

                if rawT >= 1.0 {
                    notchPhase = .peekOut
                    notchPhaseElapsed = 0
                    isMoving = false
                    isSlingshotting = false
                    rubberArmStart = nil
                    rubberArmEnd = nil
                    velocity = .zero
                    triggerRubberSquash(targetX: 1.08, targetY: 0.92)
                }

            case .peekOut:
                let target = notchPeekTarget(notch: notch, screen: screen)
                springMove(toward: target, dt: dt)
                isMoving = false
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
                rotationRadians = sin(CGFloat(intentElapsed) * 2.4) * 0.035
                stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
                verticalBounceOffset = 0
            }
        } else {
            notchPhase = .none
            let target = CGPoint(
                x: clampX(playable.midX, in: screen),
                y: max(playable.minY, playable.maxY - characterSize * 0.84)
            )
            let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
            updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
            rotationRadians = sin(CGFloat(intentElapsed) * 2.4) * 0.035
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            verticalBounceOffset = 0
        }
    }

    private func stepMenuBarHang(
        dt: TimeInterval,
        anchor: MenuBarAnchor,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let screen = world.screen
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let target = menuBarAnchorTarget(anchor: anchor, screen: screen)
        let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
        updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
        if arrived {
            rotationRadians = sin(CGFloat(intentElapsed) * 2.2) * 0.04
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
        } else {
            resetProceduralTransforms(dt: dt, applyBreathing: false)
        }
    }

    private func stepWindowPerch(
        dt: TimeInterval,
        targetWindow: WindowInfo,
        world: WorldState,
        traversalStyle: TraversalStyle,
        livePerchedWindowFrame: CGRect? = nil
    ) -> Bool {
        let localPlayable = activeScreen(for: position, in: world).playableFrame
        guard let baseWindow = world.windows.first(where: { $0.isTopEdgeVisible && $0.windowID == targetWindow.windowID }) else {
            if activePerchWindowID == targetWindow.windowID || position.y > localPlayable.minY + 2 {
                activePerchWindowID = nil
                perchHasArrived = false
                perchPatrolTargetX = nil
                isRooftopPatrolling = false
                isCrouchingBeforeJump = false
                isJumpingArc = false
                isStraightFall = true
                isFalling = true
                velocity = CGVector(dx: 0, dy: -160)
                rotationRadians = 0
            }
            return false
        }

        var liveWindow = baseWindow
        if activePerchWindowID == baseWindow.windowID, let liveFrame = livePerchedWindowFrame {
            let shiftX = liveFrame.origin.x - baseWindow.appKitFrame.origin.x
            liveWindow.appKitFrame = liveFrame
            if let sMin = liveWindow.visibleTopSpanMinX {
                liveWindow.visibleTopSpanMinX = sMin + shiftX
            }
            if let sMax = liveWindow.visibleTopSpanMaxX {
                liveWindow.visibleTopSpanMaxX = sMax + shiftX
            }
        }

        let winScreen = activeScreen(
            for: CGPoint(x: liveWindow.appKitFrame.midX, y: liveWindow.appKitFrame.midY),
            in: world
        )
        let playable = winScreen.playableFrame
        guard liveWindow.appKitFrame.maxY <= playable.maxY - 40,
              liveWindow.appKitFrame.maxY >= playable.minY,
              liveWindow.appKitFrame.intersects(playable) else {
            if activePerchWindowID == targetWindow.windowID || position.y > localPlayable.minY + 2 {
                activePerchWindowID = nil
                perchHasArrived = false
                perchPatrolTargetX = nil
                isRooftopPatrolling = false
                isCrouchingBeforeJump = false
                isJumpingArc = false
                isStraightFall = true
                isFalling = true
                velocity = CGVector(dx: 0, dy: -160)
                rotationRadians = 0
            }
            return false
        }

        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false
        isStraightFall = false

        let target = windowPerchTarget(for: liveWindow, screen: winScreen)

        // Phase 1: Crisp 0.12s crouch anticipation before jumping
        if isCrouchingBeforeJump {
            isRooftopPatrolling = false
            perchCrouchRemaining = max(0, perchCrouchRemaining - dt)
            perchCrouchElapsed += dt
            facingRight = target.x >= position.x
            stepScaleSpring(dt: dt, targetX: 1.10, targetY: 0.90)
            rotationRadians = 0
            verticalBounceOffset = 0
            velocity = .zero

            if traversalStyle == .rubberSlingshot {
                isSlingshotting = true
                let shoulder = shoulderPoint()
                rubberArmStart = shoulder
                let progress = CGFloat(min(max(perchCrouchElapsed / 0.12, 0), 1))
                rubberArmEnd = dynamicRubberArmEnd(from: shoulder, toward: target, progress: progress)
            }

            if perchCrouchRemaining <= 0 {
                isCrouchingBeforeJump = false
                isJumpingArc = true
                perchJumpStart = position
                perchJumpElapsed = 0
                triggerRubberSquash(targetX: 0.92, targetY: 1.10)
            }
            return true
        }

        // Phase 2: Springy parabolic launch arc
        if isJumpingArc {
            isRooftopPatrolling = false
            perchJumpElapsed += dt
            let t = min(1.0, CGFloat(perchJumpElapsed / max(perchJumpDuration, 0.01)))
            let linearX = perchJumpStart.x + (target.x - perchJumpStart.x) * t
            let linearY = perchJumpStart.y + (target.y - perchJumpStart.y) * t
            let arcPeak = min(
                140.0,
                max(44.0, abs(target.y - perchJumpStart.y) * 0.32 + abs(target.x - perchJumpStart.x) * 0.14)
            )
            let parabola = 4.0 * t * (1.0 - t) * arcPeak
            let maxArcY = max(playable.minY, playable.maxY - characterSize * 0.45)

            let prevPos = position
            position = CGPoint(x: linearX, y: min(linearY + parabola, maxArcY))
            if dt > 0 {
                velocity = CGVector(
                    dx: (position.x - prevPos.x) / CGFloat(dt),
                    dy: (position.y - prevPos.y) / CGFloat(dt)
                )
            }
            if abs(target.x - perchJumpStart.x) > 2 {
                facingRight = target.x >= perchJumpStart.x
            }
            isMoving = true
            stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07)
            rotationRadians = facingRight ? -0.05 : 0.05
            verticalBounceOffset = 0

            if traversalStyle == .rubberSlingshot && t < 0.85 {
                isSlingshotting = true
                rubberArmStart = shoulderPoint()
                rubberArmEnd = target
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if t >= 1.0 {
                position = target
                velocity = .zero
                isMoving = false
                isJumpingArc = false
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
                slingshotAnchor = nil
                slingshotArmRemaining = 0
                activePerchWindowID = liveWindow.windowID
                perchHasArrived = true
                perchPatrolTargetX = nil
                perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
                triggerRubberSquash(targetX: 1.12, targetY: 0.88)
                rotationRadians = 0
                isLandingSquash = true
                landingSquashRemaining = 0.14
            }
            return true
        }

        // Phase 3: Perched atop the visible window + rooftop patrol
        activePerchWindowID = liveWindow.windowID
        let liveTopY = windowPerchY(for: liveWindow, screen: winScreen)

        if isWindowDragRiding {
            position.y = liveTopY
            isRooftopPatrolling = false
            isMoving = false
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            stepScaleSpring(dt: dt, targetX: 1.07, targetY: 0.93)
            return true
        }

        if !perchHasArrived {
            let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
            updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
            if arrived {
                perchHasArrived = true
                perchPatrolTargetX = nil
                perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
            }
            resetProceduralTransforms(dt: dt, applyBreathing: arrived && !isLandingSquash)
            return true
        }

        updateSlingshotArm(dt: dt, arrived: true, traversalStyle: traversalStyle)
        position.y = liveTopY

        if isCursorAttentionBraking {
            isRooftopPatrolling = false
            isMoving = false
            velocity = .zero
            if let attentionX = cursorAttentionTargetX, abs(attentionX - position.x) > 2 {
                facingRight = attentionX >= position.x
            }
            let curiousTilt: CGFloat = facingRight ? -0.06 : 0.06
            rotationRadians += (curiousTilt - rotationRadians) * (1.0 - exp(-12.0 * CGFloat(dt)))
            verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
            resetScaleOnly(dt: dt, applyBreathing: !isLandingSquash)
            return true
        }

        let halfW = characterSize * 0.5
        let frame = liveWindow.appKitFrame
        let rawMin: CGFloat
        let rawMax: CGFloat
        if let spanMin = liveWindow.visibleTopSpanMinX,
           let spanMax = liveWindow.visibleTopSpanMaxX,
           spanMin <= spanMax {
            rawMin = spanMin + halfW * 0.6
            rawMax = spanMax - halfW * 0.6
        } else {
            rawMin = frame.minX + max(frame.width * 0.38, 76)
            rawMax = frame.maxX - halfW - 8
        }
        let allowedMin = max(playable.minX + halfW, rawMin)
        let allowedMax = min(playable.maxX - halfW, rawMax)

        if allowedMin <= allowedMax {
            position.x = min(max(position.x, allowedMin), allowedMax)
        }

        if allowedMax - allowedMin >= max(110, characterSize * 1.6) {
            if perchPatrolTargetX == nil {
                isRooftopPatrolling = false
                isMoving = false
                velocity = .zero
                perchPatrolWaitRemaining = max(0, perchPatrolWaitRemaining - dt)
                if perchPatrolWaitRemaining <= 0 {
                    var ranges: [ClosedRange<CGFloat>] = []
                    if position.x - 55 >= allowedMin {
                        ranges.append(allowedMin...(position.x - 55))
                    }
                    if position.x + 55 <= allowedMax {
                        ranges.append((position.x + 55)...allowedMax)
                    }
                    if let range = ranges.randomElement() {
                        perchPatrolTargetX = CGFloat.random(in: range)
                    }
                }
                resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
            }

            if let rawPatrolX = perchPatrolTargetX {
                let patrolX = min(max(rawPatrolX, allowedMin), allowedMax)
                perchPatrolTargetX = patrolX
                let dx = patrolX - position.x
                if abs(dx) <= 2.0 {
                    position.x = patrolX
                    position.y = liveTopY
                    velocity = .zero
                    isRooftopPatrolling = false
                    isMoving = false
                    perchPatrolTargetX = nil
                    perchPatrolWaitRemaining = 2.4
                    resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
                } else {
                    let patrolSpeed: CGFloat = 78
                    let stepX = min(abs(dx), patrolSpeed * CGFloat(dt))
                    let dir: CGFloat = dx >= 0 ? 1 : -1
                    position.x += dir * stepX
                    position.y = liveTopY
                    facingRight = dir >= 0
                    velocity = CGVector(dx: dir * patrolSpeed, dy: 0)
                    isRooftopPatrolling = true
                    isMoving = true
                    strideDistance += stepX
                    verticalBounceOffset = abs(sin(strideDistance * 0.08)) * 2.5
                    let targetLean: CGFloat = dir >= 0 ? -0.025 : 0.025
                    rotationRadians += (targetLean - rotationRadians) * (1.0 - exp(-12.0 * CGFloat(dt)))
                    resetScaleOnly(dt: dt, applyBreathing: false)
                }
            }
        } else {
            isRooftopPatrolling = false
            isMoving = false
            perchPatrolTargetX = nil
            velocity = .zero
            resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
        }

        return true
    }

    private func stepWindowEdgePeek(
        dt: TimeInterval,
        window: WindowInfo,
        side: ScreenSide,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        guard let liveWindow = world.windows.first(where: {
            $0.windowID == window.windowID && (side == .left ? $0.isLeftEdgeVisible : $0.isRightEdgeVisible)
        }) else {
            isWindowEdgePeeking = false
            windowEdgePeekSide = nil
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            let localPlayable = activeScreen(for: position, in: world).playableFrame
            if isFalling || position.y > localPlayable.minY + 2 {
                if !isStraightFall {
                    isStraightFall = true
                    isFalling = true
                    velocity = CGVector(dx: 0, dy: -160)
                    rotationRadians = 0
                }
                stepStraightFall(dt: dt, world: world, allowWindowPerch: false)
            } else {
                keepGroundedOrOnPerch(dt: dt, world: world)
                resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
            }
            return
        }

        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false
        isStraightFall = false

        let target = sideEdgePeekTarget(for: liveWindow, side: side, in: world)
        let dist = hypot(target.x - position.x, target.y - position.y)

        if !isWindowEdgePeeking && dist > 4.0 {
            let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
            if traversalStyle == .rubberSlingshot {
                isSlingshotting = true
                let shoulder = shoulderPoint()
                rubberArmStart = shoulder
                let progress = CGFloat(min(max(intentElapsed / 0.16, 0), 1))
                rubberArmEnd = dynamicRubberArmEnd(from: shoulder, toward: target, progress: progress)
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if arrived || hypot(target.x - position.x, target.y - position.y) <= 4.0 {
                position = target
                velocity = .zero
                isMoving = false
                isWindowEdgePeeking = true
                windowEdgePeekSide = side
                facingRight = (side == .left)
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
                triggerRubberSquash(targetX: 1.08, targetY: 0.92)
            } else {
                stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.06)
                rotationRadians = facingRight ? -0.06 : 0.06
                verticalBounceOffset = 0
            }
        } else {
            position = target
            velocity = .zero
            isMoving = false
            isWindowEdgePeeking = true
            windowEdgePeekSide = side
            facingRight = (side == .left)
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            rotationRadians = sin(CGFloat(intentElapsed) * 2.8) * 0.05
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
        }
    }

    private func stepDodgeCursor(
        dt: TimeInterval,
        awayFrom cursor: CGPoint,
        world: WorldState
    ) {
        isHiddenOffscreen = false
        opacity = 1.0
        isDodgingCursor = true

        if isFalling {
            let prevY = position.y
            let landing = landingSurface(
                at: position,
                prevY: prevY,
                world: world,
                allowWindowPerch: true,
                visibleOnly: true
            )
            velocity.dy -= Self.gravity * dt
            position.x = clampX(position.x + velocity.dx * CGFloat(dt), for: position, in: world)
            position.y += velocity.dy * dt
            isMoving = true
            strideDistance += abs(velocity.dx) * CGFloat(dt)
            rotationRadians = facingRight ? -0.08 : 0.08
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.10)

            if position.y <= landing.y {
                let impactSpeed = abs(velocity.dy)
                position.y = landing.y
                velocity = .zero
                isFalling = false
                isStraightFall = false
                isMoving = false
                activePerchWindowID = landing.windowID
                if landing.windowID != nil {
                    perchHasArrived = true
                    perchPatrolTargetX = nil
                    perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
                }
                facingRight = (dodgeCursorTargetX ?? cursor.x) >= position.x
                triggerRubberSquash(targetX: 1.14, targetY: 0.86)
                isLandingSquash = true
                landingSquashRemaining = 0.14
                if landing.windowID == nil {
                    landingDustRemaining = 0.08
                }
                if impactSpeed >= 220 {
                    emitImpactBurst(at: CGPoint(x: position.x, y: landing.y + 4))
                }
            }
        } else {
            keepGroundedOrOnPerch(dt: dt, world: world)
            facingRight = (dodgeCursorTargetX ?? cursor.x) >= position.x
            isMoving = false
            velocity = .zero
            resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
        }
    }

    private func stepSearchBarPerch(
        dt: TimeInterval,
        rect: CGRect,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let searchScreen = activeScreen(for: CGPoint(x: rect.midX, y: rect.midY), in: world)
        let target = searchBarPerchTarget(for: rect, screen: searchScreen)
        let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
        if arrived {
            facingRight = searchBarHangFacingRight
            isMoving = false
        }
        updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
    }

    private func stepWalk(
        dt: TimeInterval,
        targetX rawTargetX: CGFloat,
        speed: CGFloat,
        leanAngle: CGFloat,
        world: WorldState
    ) {
        isHiddenOffscreen = false
        opacity = 1.0

        if isCursorAttentionBraking {
            let prevVX = velocity.dx
            velocity.dx *= exp(-18.0 * CGFloat(dt))
            if abs(velocity.dx) < 2 { velocity.dx = 0 }
            position.x = clampX(position.x + velocity.dx * CGFloat(dt), for: position, in: world)
            let updatedFloorY = activeScreen(for: position, in: world).playableFrame.minY
            isMoving = abs(velocity.dx) > 12

            if let targetX = cursorAttentionTargetX, abs(targetX - position.x) > 2 {
                facingRight = targetX >= position.x
            }

            let slideFactor = min(1.0, abs(velocity.dx) / 140.0)
            let slideDir: CGFloat = (velocity.dx != 0 ? (velocity.dx >= 0 ? 1 : -1) : (prevVX >= 0 ? 1 : -1))
            let targetLean = isMoving ? (slideDir * 0.08 * slideFactor) : 0
            let blend = 1.0 - exp(-16.0 * CGFloat(dt))
            rotationRadians += (targetLean - rotationRadians) * blend
            verticalBounceOffset *= exp(-16.0 * CGFloat(dt))

            if position.y > updatedFloorY + 0.5 || isFalling {
                velocity.dy -= Self.gravity * dt
                position.y += velocity.dy * dt
                if position.y <= updatedFloorY {
                    let impactSpeed = abs(velocity.dy)
                    position.y = updatedFloorY
                    velocity.dy = 0
                    isFalling = false
                    isStraightFall = false
                    triggerRubberSquash(targetX: 1.08, targetY: 0.92)
                    isLandingSquash = true
                    landingSquashRemaining = 0.12
                    landingDustRemaining = 0.08
                    if impactSpeed >= 220 {
                        emitImpactBurst(at: CGPoint(x: position.x, y: updatedFloorY + 4))
                    }
                }
            } else {
                position.y = updatedFloorY
                velocity.dy = 0
                isFalling = false
                isStraightFall = false
            }

            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            return
        }

        let clampedTargetX = clampX(rawTargetX, for: position, in: world)
        let dx = clampedTargetX - position.x

        if abs(dx) > 2.0 {
            let stepX = min(abs(dx), speed * dt)
            let dir: CGFloat = dx >= 0 ? 1 : -1
            position.x += dir * stepX
            facingRight = dir >= 0
            velocity.dx = dir * speed
            isMoving = true
            strideDistance += stepX
            verticalBounceOffset = abs(sin(strideDistance * 0.08)) * 3.5
            let targetLean = dir >= 0 ? -leanAngle : leanAngle
            let blend = 1.0 - exp(-12.0 * CGFloat(dt))
            rotationRadians += (targetLean - rotationRadians) * blend
            resetScaleOnly(dt: dt, applyBreathing: false)
        } else {
            position.x = clampedTargetX
            velocity.dx = 0
            isMoving = false
            resetProceduralTransforms(dt: dt, applyBreathing: !isFalling && !isLandingSquash)
        }

        let postMoveFloorY = activeScreen(for: position, in: world).playableFrame.minY
        if position.y > postMoveFloorY + 0.5 || isFalling {
            velocity.dy -= Self.gravity * dt
            position.y += velocity.dy * dt
            if position.y <= postMoveFloorY {
                let impactSpeed = abs(velocity.dy)
                position.y = postMoveFloorY
                velocity.dy = 0
                isFalling = false
                isStraightFall = false
                triggerRubberSquash(targetX: 1.08, targetY: 0.92)
                isLandingSquash = true
                landingSquashRemaining = 0.12
                landingDustRemaining = 0.08
                if impactSpeed >= 220 {
                    emitImpactBurst(at: CGPoint(x: position.x, y: postMoveFloorY + 4))
                }
            }
        } else {
            position.y = postMoveFloorY
            velocity.dy = 0
            isFalling = false
            isStraightFall = false
        }
    }

    private func stepWallJumpBounce(
        dt: TimeInterval,
        side: ScreenSide,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let span = horizontalSpan(for: position, in: world)
        let wallEdgeX = (side == .left) ? span.minX : span.maxX
        let wallScreen = activeScreen(for: CGPoint(x: wallEdgeX, y: position.y), in: world)
        let playable = wallScreen.playableFrame
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let wallContact = CGPoint(
            x: wallEdgeX,
            y: max(playable.minY, min(playable.maxY - characterSize, playable.minY + playable.height * 0.48))
        )
        parkourPhaseElapsed += dt

        switch parkourPhase {
        case .aimCrouch:
            isCrouchingBeforeJump = true
            isJumpingArc = false
            facingRight = (side == .right)
            velocity = .zero
            isMoving = false
            rotationRadians = 0
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88)

            if traversalStyle == .rubberSlingshot {
                isSlingshotting = true
                let shoulder = shoulderPoint()
                rubberArmStart = shoulder
                let progress = CGFloat(min(max(parkourPhaseElapsed / 0.18, 0), 1))
                rubberArmEnd = dynamicRubberArmEnd(from: shoulder, toward: wallContact, progress: progress)
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if parkourPhaseElapsed >= 0.20 {
                parkourPhase = .slingToWall
                parkourPhaseElapsed = 0
                parkourSlingStart = position
                isCrouchingBeforeJump = false
                isJumpingArc = true
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
            }

        case .slingToWall:
            isCrouchingBeforeJump = false
            isJumpingArc = true
            let duration: TimeInterval = 0.30
            let t = min(1.0, CGFloat(parkourPhaseElapsed / duration))
            let easeT = rubberEase(t)
            let arcY = sin(t * .pi) * 32.0
            let prevPos = position
            let maxArcY = max(playable.minY, playable.maxY - characterSize * 0.45)
            position = CGPoint(
                x: parkourSlingStart.x + (parkourWallTarget.x - parkourSlingStart.x) * easeT,
                y: min(maxArcY, parkourSlingStart.y + (parkourWallTarget.y - parkourSlingStart.y) * easeT + arcY)
            )
            if dt > 0 {
                velocity = CGVector(
                    dx: (position.x - prevPos.x) / CGFloat(dt),
                    dy: (position.y - prevPos.y) / CGFloat(dt)
                )
            }
            facingRight = (side == .right)
            isMoving = true
            stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12)
            rotationRadians = (side == .right ? -0.10 : 0.10) * (1.0 - t * 0.4)
            verticalBounceOffset = 0

            let shoulder = shoulderPoint()
            let nearWall = hypot(wallContact.x - shoulder.x, wallContact.y - shoulder.y) < characterSize * 0.65
            if traversalStyle == .rubberSlingshot && t < 0.78 && !nearWall {
                isSlingshotting = true
                rubberArmStart = shoulder
                rubberArmEnd = wallContact
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if t >= 1.0 {
                position = parkourWallTarget
                isSlingshotting = false
                isCrouchingBeforeJump = false
                isJumpingArc = false
                rubberArmStart = nil
                rubberArmEnd = nil
                isMoving = false
                parkourPhase = .launched
                triggerRubberSquash(targetX: 0.85, targetY: 1.16)
                emitImpactBurst(at: CGPoint(x: wallEdgeX, y: position.y + characterSize * 0.45))
                wallBonkRemaining = 0.09
                let launchDirX: CGFloat = (side == .left) ? 1 : -1
                velocity = CGVector(dx: launchDirX * 680, dy: 460)
                facingRight = launchDirX >= 0
                isThrown = true
                isFalling = true
            }

        case .clinging, .launched:
            isCrouchingBeforeJump = false
            isJumpingArc = false
            keepGroundedOrOnPerch(dt: dt, world: world)
            resetProceduralTransforms(dt: dt, applyBreathing: !isFalling && !isLandingSquash)
        }
    }

    private func stepWallCling(
        dt: TimeInterval,
        side: ScreenSide,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let span = horizontalSpan(for: position, in: world)
        let wallEdgeX = (side == .left) ? span.minX : span.maxX
        let wallScreen = activeScreen(for: CGPoint(x: wallEdgeX, y: position.y), in: world)
        let playable = wallScreen.playableFrame
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let wallX = wallFlushX(for: side, at: position, in: world)
        parkourWallTarget.x = wallX

        let wallContact = CGPoint(
            x: wallEdgeX,
            y: max(playable.minY, min(playable.maxY - characterSize, playable.minY + playable.height * 0.56))
        )
        parkourPhaseElapsed += dt

        switch parkourPhase {
        case .aimCrouch:
            isWallClinging = false
            wallClingSide = nil
            isCrouchingBeforeJump = true
            isJumpingArc = false
            facingRight = (side == .right)
            velocity = .zero
            isMoving = false
            rotationRadians = 0
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88)

            if traversalStyle == .rubberSlingshot {
                isSlingshotting = true
                let shoulder = shoulderPoint()
                rubberArmStart = shoulder
                let progress = CGFloat(min(max(parkourPhaseElapsed / 0.18, 0), 1))
                rubberArmEnd = dynamicRubberArmEnd(from: shoulder, toward: wallContact, progress: progress)
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if parkourPhaseElapsed >= 0.20 {
                parkourPhase = .slingToWall
                parkourPhaseElapsed = 0
                parkourSlingStart = position
                isCrouchingBeforeJump = false
                isJumpingArc = true
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
            }

        case .slingToWall:
            isWallClinging = false
            wallClingSide = nil
            isCrouchingBeforeJump = false
            isJumpingArc = true
            let duration: TimeInterval = 0.32
            let t = min(1.0, CGFloat(parkourPhaseElapsed / duration))
            let easeT = rubberEase(t)
            let arcY = sin(t * .pi) * 28.0
            let prevPos = position
            let maxArcY = max(playable.minY, playable.maxY - characterSize * 0.45)
            position = CGPoint(
                x: parkourSlingStart.x + (parkourWallTarget.x - parkourSlingStart.x) * easeT,
                y: min(maxArcY, parkourSlingStart.y + (parkourWallTarget.y - parkourSlingStart.y) * easeT + arcY)
            )
            if dt > 0 {
                velocity = CGVector(
                    dx: (position.x - prevPos.x) / CGFloat(dt),
                    dy: (position.y - prevPos.y) / CGFloat(dt)
                )
            }
            facingRight = (side == .right)
            isMoving = true
            stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12)
            rotationRadians = (side == .right ? -0.08 : 0.08) * (1.0 - t)
            verticalBounceOffset = 0

            let shoulder = shoulderPoint()
            let nearWall = hypot(wallContact.x - shoulder.x, wallContact.y - shoulder.y) < characterSize * 0.65
            if traversalStyle == .rubberSlingshot && t < 0.78 && !nearWall {
                isSlingshotting = true
                rubberArmStart = shoulder
                rubberArmEnd = wallContact
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if t >= 1.0 {
                let distSlung = hypot(parkourWallTarget.x - parkourSlingStart.x, parkourWallTarget.y - parkourSlingStart.y)
                position = parkourWallTarget
                velocity = .zero
                isMoving = false
                isCrouchingBeforeJump = false
                isJumpingArc = false
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
                parkourPhase = .clinging
                parkourPhaseElapsed = 0
                isWallClinging = true
                wallClingSide = side
                facingRight = (side == .right)
                triggerRubberSquash(targetX: 0.88, targetY: 1.12)
                if distSlung > 40 {
                    emitImpactBurst(at: CGPoint(x: wallEdgeX, y: position.y + characterSize * 0.45))
                }
            }

        case .clinging:
            position = parkourWallTarget
            velocity = .zero
            isMoving = false
            isCrouchingBeforeJump = false
            isJumpingArc = false
            isWallClinging = true
            wallClingSide = side
            facingRight = (side == .right)
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            rotationRadians = 0
            verticalBounceOffset = sin(CGFloat(intentElapsed) * 3.5) * 2.5
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)

        case .launched:
            isCrouchingBeforeJump = false
            isJumpingArc = false
        }
    }

    private func isSeamlessWallExitTarget(_ intent: CompanionIntent) -> Bool {
        switch intent {
        case .menuBarHangPlay, .peekFromNotch, .peekBackIn, .perchOnWindow,
             .stealthHide, .fleeOffscreen, .dangling, .thrown, .wallClimb, .wallCling:
            return true
        default:
            return false
        }
    }

    private func stepWallClimb(
        dt: TimeInterval,
        side: ScreenSide,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let span = horizontalSpan(for: position, in: world)
        let wallEdgeX = (side == .left) ? span.minX : span.maxX
        let screen = activeScreen(for: CGPoint(x: wallEdgeX, y: position.y), in: world)
        let playable = screen.playableFrame
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let wallX = wallFlushX(for: side, at: position, in: world)
        let startClimbY = min(max(wallClimbStartY, playable.minY), playable.minY + playable.height * 0.32)

        wallClimbElapsed += dt

        switch wallClimbPhase {
        case .approachWall:
            isWallClimbing = false
            wallClimbSide = nil
            isWallClinging = false
            wallClingSide = nil
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil

            let t = min(1.0, CGFloat(wallClimbElapsed / max(wallClimbApproachDuration, 0.01)))
            let prevPos = position

            if t < 0.80 && abs(wallX - wallClimbStartX) > characterSize * 0.6 {
                // Walk briskly along the floor toward the side wall before hopping onto it
                let walkT = t / 0.80
                let targetFloorX = wallX + (side == .left ? characterSize * 0.35 : -characterSize * 0.35)
                let newX = wallClimbStartX + (targetFloorX - wallClimbStartX) * walkT
                let stepX = abs(newX - prevPos.x)
                position = CGPoint(x: newX, y: playable.minY)
                if dt > 0 {
                    velocity = CGVector(dx: (newX - prevPos.x) / CGFloat(dt), dy: 0)
                }
                facingRight = (newX >= prevPos.x)
                isMoving = true
                isCrouchingBeforeJump = false
                isJumpingArc = false
                strideDistance += stepX
                verticalBounceOffset = abs(sin(strideDistance * 0.08)) * 3.0
                rotationRadians = facingRight ? -0.04 : 0.04
                stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            } else {
                // Short, crisp hop onto the wall edge with zero rubber-arm clutter
                let hopStartX = (abs(wallX - wallClimbStartX) > characterSize * 0.6)
                    ? (wallX + (side == .left ? characterSize * 0.35 : -characterSize * 0.35))
                    : wallClimbStartX
                let hopBaseY = min(wallClimbStartY, playable.minY)
                let hopT = (abs(wallX - wallClimbStartX) > characterSize * 0.6)
                    ? max(0.0, min(1.0, (t - 0.80) / 0.20))
                    : t
                let arcY = sin(hopT * .pi) * 18.0
                position = CGPoint(
                    x: hopStartX + (wallX - hopStartX) * hopT,
                    y: min(playable.maxY - characterSize * 0.45, hopBaseY + (startClimbY - hopBaseY) * hopT + arcY)
                )
                if dt > 0 {
                    velocity = CGVector(
                        dx: (position.x - prevPos.x) / CGFloat(dt),
                        dy: (position.y - prevPos.y) / CGFloat(dt)
                    )
                }
                facingRight = (side == .right)
                isMoving = true
                isCrouchingBeforeJump = false
                isJumpingArc = true
                verticalBounceOffset = 0
                rotationRadians = 0
                stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.09)
            }

            if t >= 1.0 {
                position = CGPoint(x: wallX, y: startClimbY)
                velocity = .zero
                isMoving = false
                isCrouchingBeforeJump = false
                isJumpingArc = false
                wallClimbPhase = .climbing
                wallClimbElapsed = 0
                climbDistance = 0
                isWallClimbing = true
                wallClimbSide = side
                facingRight = (side == .right)
                triggerRubberSquash(targetX: 0.92, targetY: 1.09)
            }

        case .climbing:
            isWallClimbing = true
            wallClimbSide = side
            facingRight = (side == .right)
            isWallClinging = false
            wallClingSide = nil
            isCrouchingBeforeJump = false
            isJumpingArc = false
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            isMoving = true
            verticalBounceOffset = 0

            let pullWave = sin(climbDistance * 0.16)
            let surge = 0.70 + 0.50 * abs(pullWave)
            let stepY = min(max(0, wallClimbTargetY - position.y), 115.0 * surge * CGFloat(dt))
            let pullShift: CGFloat = (side == .right ? -1 : 1) * abs(pullWave) * 1.2
            position.x = wallX + pullShift
            position.y += stepY
            climbDistance += stepY
            velocity = CGVector(dx: 0, dy: dt > 0 ? stepY / CGFloat(dt) : 115)
            rotationRadians = (side == .right ? -0.055 : 0.055) * pullWave
            stepScaleSpring(dt: dt, targetX: 0.94 + 0.04 * abs(pullWave), targetY: 1.06 - 0.03 * abs(pullWave))

            if position.y >= wallClimbTargetY - 2.0 {
                position = CGPoint(x: wallX, y: wallClimbTargetY)
                velocity = .zero
                isMoving = false
                isWallClimbing = false
                isWallClinging = true
                wallClingSide = side
                wallClimbPhase = .topLookout
                wallClimbElapsed = 0
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
            }

        case .topLookout:
            position = CGPoint(x: wallX, y: wallClimbTargetY)
            velocity = .zero
            isMoving = false
            isWallClimbing = false
            isWallClinging = true
            wallClingSide = side
            isCrouchingBeforeJump = false
            isJumpingArc = false
            facingRight = (side == .right)
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            verticalBounceOffset = sin(CGFloat(intentElapsed) * 3.2) * 2.5
            rotationRadians = 0
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
        }
    }

    private func stepMenuBarHangPlay(
        dt: TimeInterval,
        x: CGFloat,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let screen = activeScreen(for: CGPoint(x: x, y: position.y), in: world)
        let playable = screen.playableFrame
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let clampedX = clampX(x, in: screen)
        let hangY = max(playable.minY, playable.maxY - characterSize)
        menuBarPlayTarget = CGPoint(x: clampedX, y: hangY)
        let topAnchor = CGPoint(x: clampedX, y: playable.maxY)
        menuBarPlayElapsed += dt

        switch menuBarPlayPhase {
        case .aimCrouch:
            isMenuBarPlayHanging = false
            isCrouchingBeforeJump = true
            isJumpingArc = false
            facingRight = clampedX >= position.x
            velocity = .zero
            isMoving = false
            rotationRadians = 0
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88)

            if traversalStyle == .rubberSlingshot {
                isSlingshotting = true
                let shoulder = shoulderPoint()
                rubberArmStart = shoulder
                let progress = CGFloat(min(max(menuBarPlayElapsed / 0.18, 0), 1))
                rubberArmEnd = dynamicRubberArmEnd(from: shoulder, toward: topAnchor, progress: progress)
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if menuBarPlayElapsed >= 0.20 {
                menuBarPlayPhase = .slingUp
                menuBarPlayElapsed = 0
                menuBarPlayStart = position
                isCrouchingBeforeJump = false
                isJumpingArc = true
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
            }

        case .slingUp:
            isMenuBarPlayHanging = false
            isCrouchingBeforeJump = false
            isJumpingArc = true
            let duration: TimeInterval = 0.34
            let t = min(1.0, CGFloat(menuBarPlayElapsed / duration))
            let easeT = rubberEase(t)
            let curveX = sin(t * .pi) * ((clampedX >= menuBarPlayStart.x ? -1.0 : 1.0) * min(28.0, abs(clampedX - menuBarPlayStart.x) * 0.14))
            let prevPos = position
            position = CGPoint(
                x: clampX(menuBarPlayStart.x + (menuBarPlayTarget.x - menuBarPlayStart.x) * easeT + curveX, in: screen),
                y: min(hangY, menuBarPlayStart.y + (hangY - menuBarPlayStart.y) * easeT)
            )
            if dt > 0 {
                velocity = CGVector(
                    dx: (position.x - prevPos.x) / CGFloat(dt),
                    dy: (position.y - prevPos.y) / CGFloat(dt)
                )
            }
            if abs(clampedX - menuBarPlayStart.x) > 2 {
                facingRight = clampedX >= menuBarPlayStart.x
            }
            isMoving = true
            stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12)
            rotationRadians = (facingRight ? -0.06 : 0.06) * (1.0 - t)
            verticalBounceOffset = 0

            let shoulder = shoulderPoint()
            let nearTop = hypot(topAnchor.x - shoulder.x, topAnchor.y - shoulder.y) < characterSize * 0.65
            if traversalStyle == .rubberSlingshot && t < 0.78 && !nearTop {
                isSlingshotting = true
                rubberArmStart = shoulder
                rubberArmEnd = topAnchor
            } else {
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
            }

            if t >= 1.0 {
                position = menuBarPlayTarget
                velocity = .zero
                isMoving = false
                isCrouchingBeforeJump = false
                isJumpingArc = false
                isSlingshotting = false
                rubberArmStart = nil
                rubberArmEnd = nil
                menuBarPlayPhase = .hanging
                menuBarPlayElapsed = 0
                isMenuBarPlayHanging = true
                triggerRubberSquash(targetX: 1.09, targetY: 0.91)
            }

        case .hanging:
            position = menuBarPlayTarget
            velocity = .zero
            isMoving = false
            isCrouchingBeforeJump = false
            isJumpingArc = false
            isMenuBarPlayHanging = true
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            verticalBounceOffset = 0
            let swingT = CGFloat(menuBarPlayElapsed)
            rotationRadians = sin(swingT * 3.4) * 0.11 * exp(-swingT * 0.35) + sin(swingT * 1.8) * 0.04
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
        }
    }

    private func stepRubberBounceHop(
        dt: TimeInterval,
        targetX rawTargetX: CGFloat,
        world: WorldState
    ) {
        let localScreen = activeScreen(for: position, in: world)
        let playable = localScreen.playableFrame
        let floorY = playable.minY
        isHiddenOffscreen = false
        opacity = 1.0

        let clampedTargetX = clampX(rawTargetX, for: position, in: world)

        if isCursorAttentionBraking {
            isRubberHopCrouching = false
            let prevVX = velocity.dx
            velocity.dx *= exp(-18.0 * CGFloat(dt))
            if abs(velocity.dx) < 2 { velocity.dx = 0 }
            position.x = clampX(position.x + velocity.dx * CGFloat(dt), for: position, in: world)
            let updatedFloorY = activeScreen(for: position, in: world).playableFrame.minY

            if let attnX = cursorAttentionTargetX, abs(attnX - position.x) > 2 {
                facingRight = attnX >= position.x
            }

            if isFalling || position.y > updatedFloorY + 0.5 {
                isRubberHopAirborne = true
                velocity.dy -= Self.gravity * CGFloat(dt)
                position.y += velocity.dy * CGFloat(dt)
                if position.y <= updatedFloorY {
                    let impactSpeed = abs(velocity.dy)
                    position.y = updatedFloorY
                    velocity.dy = 0
                    isFalling = false
                    isStraightFall = false
                    isRubberHopAirborne = false
                    triggerRubberSquash(targetX: 1.10, targetY: 0.90)
                    if impactSpeed >= 220 {
                        emitImpactBurst(at: CGPoint(x: position.x, y: updatedFloorY + 4))
                    }
                }
            } else {
                position.y = updatedFloorY
                velocity.dy = 0
                isFalling = false
                isStraightFall = false
                isRubberHopAirborne = false
            }

            isMoving = abs(velocity.dx) > 12
            let slideFactor = min(1.0, abs(velocity.dx) / 140.0)
            let slideDir: CGFloat = (velocity.dx != 0 ? (velocity.dx >= 0 ? 1 : -1) : (prevVX >= 0 ? 1 : -1))
            let targetLean = isMoving ? (slideDir * 0.08 * slideFactor) : 0
            rotationRadians += (targetLean - rotationRadians) * (1.0 - exp(-16.0 * CGFloat(dt)))
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            return
        }

        if isStraightFall && isFalling {
            isRubberHopCrouching = false
            isRubberHopAirborne = false
            stepStraightFall(dt: dt, world: world, allowWindowPerch: false)
            return
        }

        if isFalling && rubberHopPhase != .airborne {
            isRubberHopCrouching = false
            isRubberHopAirborne = false
            stepGravityDrop(dt: dt, world: world, allowWindowPerch: false)
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            return
        }

        switch rubberHopPhase {
        case .crouching:
            if abs(clampedTargetX - position.x) <= 28 {
                rubberHopPhase = .settled
                isRubberHopCrouching = false
                isRubberHopAirborne = false
                isMoving = false
                velocity = .zero
                position.y = floorY
                resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
                return
            }

            rubberHopCrouchElapsed += dt
            facingRight = clampedTargetX >= position.x
            isRubberHopCrouching = true
            isRubberHopAirborne = false
            isMoving = false
            velocity = .zero
            position.y = floorY
            rotationRadians = 0
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88)

            if rubberHopCrouchElapsed >= 0.11 {
                let dir: CGFloat = clampedTargetX >= position.x ? 1 : -1
                rubberHopPhase = .airborne
                isRubberHopCrouching = false
                isRubberHopAirborne = true
                isMoving = true
                isFalling = true
                velocity = CGVector(dx: dir * 245, dy: 410)
                facingRight = dir >= 0
                triggerRubberSquash(targetX: 0.90, targetY: 1.12)
            }

        case .airborne:
            isRubberHopCrouching = false
            isRubberHopAirborne = true
            isMoving = true
            velocity.dy -= Self.gravity * CGFloat(dt)
            position.x = clampX(position.x + velocity.dx * CGFloat(dt), for: position, in: world)
            position.y += velocity.dy * CGFloat(dt)
            let postHopFloorY = activeScreen(for: position, in: world).playableFrame.minY
            strideDistance += abs(velocity.dx) * CGFloat(dt)
            rotationRadians = facingRight ? -0.06 : 0.06
            verticalBounceOffset = 0
            stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07)

            if position.y <= postHopFloorY {
                let impactSpeed = abs(velocity.dy)
                position.y = postHopFloorY
                velocity = .zero
                isFalling = false
                isRubberHopAirborne = false
                triggerRubberSquash(targetX: 1.14, targetY: 0.87)
                isLandingSquash = true
                landingSquashRemaining = 0.12
                landingDustRemaining = 0.08
                if impactSpeed >= 220 {
                    emitImpactBurst(at: CGPoint(x: position.x, y: postHopFloorY + 4))
                }
                if abs(clampedTargetX - position.x) > 28 {
                    rubberHopPhase = .crouching
                    rubberHopCrouchElapsed = 0
                } else {
                    rubberHopPhase = .settled
                    isMoving = false
                }
            }

        case .settled:
            isRubberHopCrouching = false
            isRubberHopAirborne = false
            isMoving = false
            velocity = .zero
            position.y = floorY
            if abs(clampedTargetX - position.x) > 28 {
                rubberHopPhase = .crouching
                rubberHopCrouchElapsed = 0
            } else {
                resetProceduralTransforms(dt: dt, applyBreathing: !isLandingSquash)
            }
        }
    }

    private func stepPlayfulStretch(dt: TimeInterval, world: WorldState) {
        isHiddenOffscreen = false
        opacity = 1.0

        if isStraightFall && isFalling {
            isPlayfulStretching = false
            rubberArmStart = nil
            rubberArmEnd = nil
            stepStraightFall(dt: dt, world: world, allowWindowPerch: false)
            return
        }

        if isFalling {
            stepGravityDrop(dt: dt, world: world, allowWindowPerch: false)
        } else {
            keepGroundedOrOnPerch(dt: dt, world: world)
        }

        isPlayfulStretching = true

        if isCursorAttentionBraking {
            rubberArmStart = nil
            rubberArmEnd = nil
            isMoving = false
            if let targetX = cursorAttentionTargetX, abs(targetX - position.x) > 2 {
                facingRight = targetX >= position.x
            }
            let curiousTilt: CGFloat = facingRight ? -0.06 : 0.06
            let blend = 1.0 - exp(-12.0 * CGFloat(dt))
            rotationRadians += (curiousTilt - rotationRadians) * blend
            verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
            return
        }

        if intentElapsed < 0.18 {
            rubberArmStart = nil
            rubberArmEnd = nil
            stepScaleSpring(dt: dt, targetX: 1.06, targetY: 0.93)
            rotationRadians *= exp(-12.0 * CGFloat(dt))
        } else if intentElapsed < 0.52 {
            let p = CGFloat(sin(((intentElapsed - 0.18) / 0.34) * .pi))
            let shoulder = shoulderPoint()
            let dir: CGFloat = facingRight ? 1 : -1
            rubberArmStart = shoulder
            rubberArmEnd = CGPoint(
                x: shoulder.x + dir * characterSize * 1.15 * p,
                y: shoulder.y + characterSize * 0.95 * p
            )
            stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.10)
            rotationRadians = (facingRight ? -0.07 : 0.07) * p
        } else {
            rubberArmStart = nil
            rubberArmEnd = nil
            if intentElapsed >= 0.85 && !playfulStretchHopTriggered && !isFalling {
                playfulStretchHopTriggered = true
                velocity.dy = 290
                isFalling = true
                triggerRubberSquash(targetX: 0.89, targetY: 1.13)
            }
            if isFalling {
                stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.06)
                rotationRadians *= exp(-10.0 * CGFloat(dt))
            } else {
                stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
                rotationRadians *= exp(-14.0 * CGFloat(dt))
            }
        }
    }

    private func stepRemoteClipboardCatch(dt: TimeInterval, world: WorldState) {
        if intentElapsed >= 0.38 && !phoneCatchHopTriggered && !isHiddenOffscreen {
            phoneCatchHopTriggered = true
            activePerchWindowID = nil
            velocity.dy = 310
            isFalling = true
            isStraightFall = false
            scaleX = 0.95
            scaleY = 1.05
        }

        if isFalling {
            stepGravityDrop(dt: dt, world: world, allowWindowPerch: true)
            if isFalling {
                resetProceduralTransforms(dt: dt, applyBreathing: false)
            }
        } else {
            keepGroundedOrOnPerch(dt: dt, world: world)
            let shouldBreathe = !isLandingSquash && wallBonkRemaining <= 0
            resetProceduralTransforms(dt: dt, applyBreathing: shouldBreathe)
        }
    }

    private func keepGroundedOrOnPerch(
        dt: TimeInterval,
        world: WorldState,
        livePerchedWindowFrame: CGRect? = nil
    ) {
        let localScreen = activeScreen(for: position, in: world)
        let localPlayable = localScreen.playableFrame

        if let perchID = activePerchWindowID {
            if let baseWin = world.windows.first(where: { $0.isTopEdgeVisible && $0.windowID == perchID }) {
                var win = baseWin
                if let liveFrame = livePerchedWindowFrame {
                    let shiftX = liveFrame.origin.x - baseWin.appKitFrame.origin.x
                    win.appKitFrame = liveFrame
                    if let sMin = win.visibleTopSpanMinX {
                        win.visibleTopSpanMinX = sMin + shiftX
                    }
                    if let sMax = win.visibleTopSpanMaxX {
                        win.visibleTopSpanMaxX = sMax + shiftX
                    }
                }
                let winScreen = activeScreen(
                    for: CGPoint(x: win.appKitFrame.midX, y: win.appKitFrame.midY),
                    in: world
                )
                let playable = winScreen.playableFrame
                if win.appKitFrame.maxY <= playable.maxY - 40,
                   win.appKitFrame.maxY >= playable.minY {
                    let targetY = windowPerchY(for: win, screen: winScreen)
                    let halfW = characterSize * 0.5
                    let minX: CGFloat
                    let maxX: CGFloat
                    if let spanMin = win.visibleTopSpanMinX,
                       let spanMax = win.visibleTopSpanMaxX,
                       spanMin <= spanMax {
                        let includesLeftEdge = spanMin <= win.appKitFrame.minX + 4
                        let spanLeft = spanMin + halfW * 0.5
                        let trafficGuard = win.appKitFrame.minX + 76
                        let spanRight = spanMax - halfW * 0.5
                        let safeSpanLeft = includesLeftEdge ? max(spanLeft, min(trafficGuard, spanRight)) : spanLeft
                        minX = max(playable.minX + halfW, safeSpanLeft)
                        maxX = min(playable.maxX - halfW, spanRight)
                    } else {
                        minX = max(playable.minX + halfW, win.appKitFrame.minX + 16)
                        maxX = min(playable.maxX - halfW, win.appKitFrame.maxX - 16)
                    }
                    if minX <= maxX {
                        position.x = min(max(position.x, minX), maxX)
                    }
                    position.y = targetY
                    velocity = .zero
                    return
                }
            }
            // Perched window closed, minimized, or became occluded: straight vertical fall!
            activePerchWindowID = nil
            perchHasArrived = false
            perchPatrolTargetX = nil
            isRooftopPatrolling = false
            isStraightFall = true
            isFalling = true
            velocity = CGVector(dx: 0, dy: -160)
            rotationRadians = 0
            stepStraightFall(dt: dt, world: world, allowWindowPerch: true)
            return
        }

        let floorY = localPlayable.minY
        if position.y > floorY + 2 {
            isStraightFall = true
            isFalling = true
            velocity = CGVector(dx: 0, dy: -160)
            rotationRadians = 0
            stepStraightFall(dt: dt, world: world, allowWindowPerch: true)
            return
        }

        position.x = clampX(position.x, for: position, in: world)
        position.y = floorY
        velocity = .zero
    }

    private func stepStraightFall(dt: TimeInterval, world: WorldState, allowWindowPerch: Bool) {
        let prevY = position.y
        let landing = landingSurface(
            at: position,
            prevY: prevY,
            world: world,
            allowWindowPerch: allowWindowPerch,
            visibleOnly: true
        )

        isMoving = false
        isSlingshotting = false
        rubberArmStart = nil
        rubberArmEnd = nil
        rotationRadians = 0
        verticalBounceOffset = 0
        velocity.dx = 0
        velocity.dy -= Self.gravity * dt
        position.y += velocity.dy * dt

        if position.y <= landing.y {
            let impactSpeed = abs(velocity.dy)
            position.y = landing.y
            if impactSpeed >= 220 {
                emitImpactBurst(at: CGPoint(x: position.x, y: landing.y + 4))
            }
            if impactSpeed > 190 {
                velocity.dy = -velocity.dy * 0.24
                triggerRubberSquash(targetX: 1.12, targetY: 0.88)
                isLandingSquash = true
                landingSquashRemaining = 0.12
                if landing.windowID == nil {
                    landingDustRemaining = 0.08
                }
            } else {
                velocity = .zero
                isFalling = false
                isStraightFall = false
                activePerchWindowID = landing.windowID
                if landing.windowID != nil {
                    perchHasArrived = true
                    perchPatrolTargetX = nil
                    perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
                }
                triggerRubberSquash(targetX: 1.10, targetY: 0.90)
                isLandingSquash = true
                landingSquashRemaining = 0.14
                if landing.windowID == nil {
                    landingDustRemaining = 0.08
                }
            }
        } else {
            resetScaleOnly(dt: dt, applyBreathing: false)
        }
    }

    private func stepGravityDrop(dt: TimeInterval, world: WorldState, allowWindowPerch: Bool) {
        let prevY = position.y
        let landing = landingSurface(
            at: position,
            prevY: prevY,
            world: world,
            allowWindowPerch: allowWindowPerch,
            visibleOnly: true
        )

        velocity.dy -= Self.gravity * dt
        velocity.dx *= pow(0.08, dt)
        position.x = clampX(position.x + velocity.dx * dt, for: position, in: world)
        position.y += velocity.dy * dt

        if position.y <= landing.y {
            let impactSpeed = abs(velocity.dy)
            position.y = landing.y
            if impactSpeed >= 220 {
                emitImpactBurst(at: CGPoint(x: position.x, y: landing.y + 4))
            }
            if impactSpeed > 190 {
                // Subtle cartoon bounce on landing
                velocity.dy = -velocity.dy * 0.26
                triggerRubberSquash(targetX: 1.12, targetY: 0.88)
                isLandingSquash = true
                landingSquashRemaining = 0.12
                if landing.windowID == nil {
                    landingDustRemaining = 0.08
                }
            } else {
                velocity = .zero
                isFalling = false
                isStraightFall = false
                activePerchWindowID = landing.windowID
                if landing.windowID != nil {
                    perchHasArrived = true
                    perchPatrolTargetX = nil
                    perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
                }
                triggerRubberSquash(targetX: 1.10, targetY: 0.90)
                isLandingSquash = true
                landingSquashRemaining = 0.14
                if landing.windowID == nil {
                    landingDustRemaining = 0.08
                }
            }
        }
    }

    private func stepCursorAwarenessAndFollow(
        dt: TimeInterval,
        intent: CompanionIntent,
        liveMouseLocation: CGPoint?,
        world: WorldState
    ) {
        guard (intent == .idleSit || intent == .playfulEmote),
              !world.isDeepWorkTyping,
              !isFalling,
              !isThrown,
              !isDragging else {
            isFollowingCursor = false
            return
        }

        let effectiveMouse = liveMouseLocation ?? world.mouseLocation
        let hasValidMouse = (liveMouseLocation != nil) || (world.mouseLocation != .zero)

        if isCursorAttentionBraking {
            isFollowingCursor = false
            velocity.dx *= exp(-18.0 * CGFloat(dt))
            if abs(velocity.dx) < 2 { velocity.dx = 0 }
            isMoving = false
            let attentionX = cursorAttentionTargetX ?? (hasValidMouse ? effectiveMouse.x : nil)
            if let attentionX, abs(attentionX - position.x) > 2 {
                facingRight = attentionX >= position.x
            }
            let curiousTilt: CGFloat = facingRight ? -0.06 : 0.06
            let blend = 1.0 - exp(-12.0 * CGFloat(dt))
            rotationRadians += (curiousTilt - rotationRadians) * blend
            verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
            return
        }

        guard hasValidMouse else {
            isFollowingCursor = false
            return
        }

        let dx = effectiveMouse.x - position.x
        let dy = effectiveMouse.y - (position.y + characterSize * 0.5)
        let dist = hypot(dx, dy)

        // Immediately turn toward cursor when idle or emoting
        if abs(dx) > 4 {
            facingRight = dx >= 0
        }

        // Smoothly follow cursor along screen floor only (never walk off a window perch)
        let playable = activeScreen(for: position, in: world).playableFrame
        guard activePerchWindowID == nil, abs(position.y - playable.minY) <= 2.5 else {
            isFollowingCursor = false
            return
        }

        if dist > 220 {
            isFollowingCursor = false
            return
        }

        let sideOffset: CGFloat = position.x < effectiveMouse.x ? -55 : 55
        let targetX = clampX(effectiveMouse.x + sideOffset, for: position, in: world)
        let moveDX = targetX - position.x

        if !isFollowingCursor {
            if dist > 75 && dist <= 220 && abs(moveDX) > 6 {
                isFollowingCursor = true
            }
        }

        if isFollowingCursor {
            if abs(moveDX) <= 2.5 {
                position.x = targetX
                velocity.dx = 0
                isMoving = false
                isFollowingCursor = false
                if abs(dx) > 4 {
                    facingRight = dx >= 0
                }
            } else {
                let stepX = min(abs(moveDX), Self.followCursorSpeed * CGFloat(dt))
                let dir: CGFloat = moveDX >= 0 ? 1 : -1
                position.x += dir * stepX
                facingRight = dir >= 0
                velocity.dx = dir * Self.followCursorSpeed
                isMoving = true
                strideDistance += stepX
                verticalBounceOffset = abs(sin(strideDistance * 0.08)) * 2.5
                let targetLean: CGFloat = dir >= 0 ? -0.035 : 0.035
                let blend = 1.0 - exp(-12.0 * CGFloat(dt))
                rotationRadians += (targetLean - rotationRadians) * blend
                resetScaleOnly(dt: dt, applyBreathing: false)
            }
        }
    }

    private func stepTeaseCursorArm(dt: TimeInterval, target: CGPoint) {
        if teaseBackHopActive && intentElapsed < 0.20 {
            let p = CGFloat(min(max(intentElapsed / 0.20, 0), 1))
            let easeP = rubberEase(p)
            position = CGPoint(
                x: teaseBackHopStart.x + (teaseBackHopTargetX - teaseBackHopStart.x) * easeP,
                y: teaseBackHopStart.y + sin(p * .pi) * 24.0
            )
            isMoving = true
            facingRight = target.x >= position.x
            verticalBounceOffset = 0
            rotationRadians = (facingRight ? 0.08 : -0.08) * sin(p * .pi)
            stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12)
            rubberArmStart = nil
            rubberArmEnd = nil
            return
        }

        facingRight = target.x >= position.x
        let shoulder = shoulderPoint()
        let dx = target.x - shoulder.x
        let dy = target.y - shoulder.y
        let dist = hypot(dx, dy)
        let dirX: CGFloat = dist > 1 ? (dx / dist) : (facingRight ? 1 : -1)
        let dirY: CGFloat = dist > 1 ? (dy / dist) : 0
        let stopDist: CGFloat = max(28, min(max(dist - 12, dist * 0.85), Self.maxRubberArmLength))

        let windUpStart: TimeInterval = teaseBackHopActive ? 0.20 : 0.0
        let windUpEnd: TimeInterval = teaseBackHopActive ? 0.30 : 0.16
        let snapEnd: TimeInterval = teaseBackHopActive ? 0.58 : 0.44
        let recoilEnd: TimeInterval = teaseBackHopActive ? 0.88 : 0.76

        if intentElapsed < windUpEnd {
            let windUpDur = max(windUpEnd - windUpStart, 0.01)
            let p = CGFloat(min(max((intentElapsed - windUpStart) / windUpDur, 0), 1))
            let leanBackDir: CGFloat = facingRight ? 1.0 : -1.0
            rotationRadians = leanBackDir * 0.14 * p
            scaleX = 1.0 - 0.05 * p
            scaleY = 1.0 + 0.05 * p
            verticalBounceOffset = 0
            rubberArmStart = nil
            rubberArmEnd = nil
        } else if intentElapsed < snapEnd {
            let snapDur = max(snapEnd - windUpEnd, 0.01)
            let u = CGFloat(min(max((intentElapsed - windUpEnd) / snapDur, 0), 1))
            let factor: CGFloat
            if u < 0.55 {
                let k = u / 0.55
                factor = 1.12 * (1.0 - pow(1.0 - k, 3))
            } else {
                let k = (u - 0.55) / 0.45
                factor = 1.12 - 0.12 * (1.0 - pow(1.0 - k, 2))
            }
            let wave = sin(u * .pi * 2.0) * 4.0 * (1.0 - u)
            let perpX = -dirY
            let perpY = dirX
            let reach = min(stopDist * factor, Self.maxRubberArmLength * 1.12)

            rubberArmStart = shoulder
            rubberArmEnd = CGPoint(
                x: shoulder.x + dirX * reach + perpX * wave,
                y: shoulder.y + dirY * reach + perpY * wave
            )
            rotationRadians = (facingRight ? -0.10 : 0.10) * (1.0 - u * 0.3)
            resetScaleOnly(dt: dt, applyBreathing: false)
        } else if intentElapsed < recoilEnd {
            let recoilDur = max(recoilEnd - snapEnd, 0.01)
            let r = CGFloat(min(max((intentElapsed - snapEnd) / recoilDur, 0), 1))
            let recoil = max(0, (1.0 - r) * (1.0 + 0.18 * sin(r * .pi * 2.5)))
            let reach = stopDist * recoil

            rubberArmStart = shoulder
            rubberArmEnd = CGPoint(
                x: shoulder.x + dirX * reach,
                y: shoulder.y + dirY * reach
            )
            rotationRadians *= exp(-10.0 * CGFloat(dt))
            resetScaleOnly(dt: dt, applyBreathing: false)
        } else {
            rubberArmStart = nil
            rubberArmEnd = nil
            resetProceduralTransforms(dt: dt, applyBreathing: true)
        }
    }

    // MARK: - Procedural Transform, Rubber Spring & Impact Helpers

    private func resetPoseFlags() {
        isWallClinging = false
        wallClingSide = nil
        isWallClimbing = false
        wallClimbSide = nil
        climbDistance = 0
        isMenuBarPlayHanging = false
        isRubberHopCrouching = false
        isRubberHopAirborne = false
        isPlayfulStretching = false
        isRooftopPatrolling = false
        isWindowEdgePeeking = false
        windowEdgePeekSide = nil
        isDodgingCursor = false
        isWindowDragRiding = false
    }

    private func emitImpactBurst(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        impactBurstNonce &+= 1
        impactBurstPoint = point
        impactBurstRemaining = 0.14
    }

    private func triggerRubberSquash(
        targetX: CGFloat,
        targetY: CGFloat,
        impulseVelX: CGFloat = 0,
        impulseVelY: CGFloat = 0
    ) {
        scaleX = min(max(targetX, Self.minScaleClamp), Self.maxScaleClamp)
        scaleY = min(max(targetY, Self.minScaleClamp), Self.maxScaleClamp)
        scaleVelX = impulseVelX.isFinite ? impulseVelX : 0
        scaleVelY = impulseVelY.isFinite ? impulseVelY : 0
    }

    private func stepScaleSpring(dt: TimeInterval, targetX: CGFloat, targetY: CGFloat) {
        guard dt > 0, dt.isFinite else { return }
        let stiffness: CGFloat = 290
        let damping: CGFloat = 16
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
        }
    }

    private func dynamicRubberArmEnd(from start: CGPoint, toward anchor: CGPoint, progress: CGFloat) -> CGPoint {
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

    private func rubberEase(_ t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        return 1.0 - pow(1.0 - clamped, 2.5)
    }

    private func springMove(toward target: CGPoint, dt: TimeInterval) {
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

        if hypot(target.x - position.x, target.y - position.y) < 0.5 && hypot(velocity.dx, velocity.dy) < 5 {
            position = target
            velocity = .zero
        }
    }

    private func resetProceduralTransforms(dt: TimeInterval, applyBreathing: Bool) {
        rotationRadians *= exp(-16.0 * CGFloat(dt))
        verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
        if abs(rotationRadians) < 0.0005 { rotationRadians = 0 }
        if abs(verticalBounceOffset) < 0.05 { verticalBounceOffset = 0 }
        resetScaleOnly(dt: dt, applyBreathing: applyBreathing)
    }

    private func resetScaleOnly(dt: TimeInterval, applyBreathing: Bool) {
        if applyBreathing {
            breathingPhase += CGFloat(dt) * 2.6
            let targetY = 1.0 + 0.015 * sin(breathingPhase)
            let targetX = 1.0 / targetY
            stepScaleSpring(dt: dt, targetX: targetX, targetY: targetY)
        } else {
            stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0)
        }
    }

    // MARK: - Geometry & Target Helpers

    @discardableResult
    private func moveSmoothly(toward target: CGPoint, speed: CGFloat, dt: TimeInterval) -> Bool {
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

        let stepDist = min(dist, max(speed * dt, dist * min(1, CGFloat(dt * 12))))
        position.x += (dx / dist) * stepDist
        position.y += (dy / dist) * stepDist
        velocity = CGVector(dx: (dx / dist) * speed, dy: (dy / dist) * speed)
        isMoving = true
        return hypot(target.x - position.x, target.y - position.y) <= 2.0
    }

    private func updateSlingshotArm(
        dt: TimeInterval,
        arrived: Bool,
        traversalStyle: TraversalStyle
    ) {
        guard traversalStyle == .rubberSlingshot else {
            rubberArmStart = nil
            rubberArmEnd = nil
            isSlingshotting = false
            return
        }

        if slingshotArmRemaining > 0 {
            slingshotArmRemaining = max(0, slingshotArmRemaining - dt)
        }

        let shoulder = shoulderPoint()
        let nearAnchor = slingshotAnchor.map {
            hypot($0.x - shoulder.x, $0.y - shoulder.y) < characterSize * 0.65
        } ?? true

        if (!arrived || slingshotArmRemaining > 0), !nearAnchor, let anchor = slingshotAnchor {
            isSlingshotting = true
            rubberArmStart = shoulder
            rubberArmEnd = anchor
        } else {
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            slingshotAnchor = nil
        }
    }

    private func menuBarAnchorTarget(anchor: MenuBarAnchor, screen: ScreenGeometry) -> CGPoint {
        let playable = screen.playableFrame
        let rawX: CGFloat
        switch anchor {
        case .batteryIcon:
            rawX = screen.batteryAnchorX
        case .wifiIcon:
            rawX = screen.wifiAnchorX
        }
        let targetX = clampX(rawX, in: screen)
        let targetY = max(playable.minY, playable.maxY - characterSize)
        return CGPoint(x: targetX, y: targetY)
    }

    private func windowPerchTarget(for window: WindowInfo, screen: ScreenGeometry) -> CGPoint {
        let frame = window.appKitFrame
        let halfW = characterSize * 0.5
        let preferredX = frame.minX + frame.width * 0.68
        let rawX: CGFloat

        if let spanMin = window.visibleTopSpanMinX,
           let spanMax = window.visibleTopSpanMaxX,
           spanMin <= spanMax {
            let includesLeftEdge = spanMin <= frame.minX + 4
            let spanLeft = spanMin + halfW * 0.5
            let spanRight = spanMax - halfW * 0.5
            let trafficLightSafe = frame.minX + max(frame.width * 0.38, 76)
            let lowerBound = includesLeftEdge ? max(spanLeft, min(trafficLightSafe, spanRight)) : spanLeft
            let upperBound = max(lowerBound, spanRight)
            rawX = min(max(preferredX, lowerBound), upperBound)
        } else {
            // Perch along top-right 62% of the window title bar so top-left traffic lights stay clear.
            let safeLeft = frame.minX + max(frame.width * 0.38, 76)
            let upperBound = frame.maxX - halfW - 8
            let lowerBound = min(safeLeft, upperBound)
            rawX = min(max(preferredX, lowerBound), max(lowerBound, upperBound))
        }

        let clampedX = clampX(rawX, in: screen)
        let clampedY = windowPerchY(for: window, screen: screen)
        return CGPoint(x: clampedX, y: clampedY)
    }

    private func windowPerchY(for window: WindowInfo, screen: ScreenGeometry) -> CGFloat {
        let playable = screen.playableFrame
        let topLimit = max(playable.minY, playable.maxY - 40)
        return min(max(window.appKitFrame.maxY, playable.minY), topLimit)
    }

    private func searchBarPerchTarget(for rect: CGRect, screen: ScreenGeometry) -> CGPoint {
        let playable = screen.playableFrame
        // Fix #11: Hang onto the side edge of Spotlight/Raycast (prefer right edge unless overflowing).
        let preferRight = (rect.maxX + characterSize <= playable.maxX)
        let rawX: CGFloat
        if preferRight {
            rawX = rect.maxX + characterSize * 0.26
            searchBarHangFacingRight = false
        } else {
            rawX = rect.minX - characterSize * 0.26
            searchBarHangFacingRight = true
        }
        let targetX = clampX(rawX, in: screen)
        let maxY = max(playable.minY, playable.maxY - characterSize)
        let targetY = min(max(rect.maxY - characterSize * 0.72, playable.minY), maxY)
        return CGPoint(x: targetX, y: targetY)
    }

    private func notchPeekTarget(notch: CGRect, screen: ScreenGeometry) -> CGPoint {
        let playable = screen.playableFrame
        let minNotchX = notch.minX + characterSize * 0.35
        let maxNotchX = notch.maxX - characterSize * 0.35
        let x: CGFloat
        if minNotchX <= maxNotchX {
            x = min(max(notch.midX, minNotchX), maxNotchX)
        } else {
            x = clampX(notch.midX, in: screen)
        }
        // Fix #10: Top-aligned head-only peek flush against the bottom edge of the hardware notch (0px gap).
        let y = notch.minY - characterSize
        return CGPoint(x: x, y: max(playable.minY, y))
    }

    private func sideEdgePeekTarget(for window: WindowInfo, side: ScreenSide, in world: WorldState) -> CGPoint {
        let wf = window.appKitFrame
        let winScreen = activeScreen(for: CGPoint(x: wf.midX, y: wf.midY), in: world)
        let playable = winScreen.playableFrame
        let rawX: CGFloat = (side == .left)
            ? (wf.minX - characterSize * 0.24)
            : (wf.maxX + characterSize * 0.24)
        let targetX = clampX(rawX, for: CGPoint(x: wf.midX, y: wf.midY), in: world)
        let rawY = wf.minY + wf.height * 0.62 - characterSize * 0.5
        let maxY = max(playable.minY, playable.maxY - characterSize)
        let targetY = min(max(rawY, playable.minY), maxY)
        return CGPoint(x: targetX, y: targetY)
    }

    private func landingSurface(
        at point: CGPoint,
        prevY: CGFloat,
        world: WorldState,
        allowWindowPerch: Bool,
        visibleOnly: Bool = true
    ) -> (y: CGFloat, windowID: UInt32?) {
        let playable = activeScreen(for: point, in: world).playableFrame
        let floorY = playable.minY
        var bestY = floorY
        var bestWindowID: UInt32?

        guard allowWindowPerch else {
            return (floorY, nil)
        }

        for window in world.windows {
            if visibleOnly && !window.isTopEdgeVisible { continue }
            let wf = window.appKitFrame
            let winPlayable = activeScreen(for: CGPoint(x: wf.midX, y: wf.midY), in: world).playableFrame
            let topLimit = winPlayable.maxY - 40
            let spanMin = window.visibleTopSpanMinX ?? wf.minX
            let spanMax = window.visibleTopSpanMaxX ?? wf.maxX
            let minX = spanMin + 12
            let maxX = spanMax - 12
            guard minX <= maxX, point.x >= minX && point.x <= maxX else { continue }
            let surfaceY = wf.maxY
            if surfaceY <= topLimit && surfaceY >= winPlayable.minY && prevY >= surfaceY - 8 && surfaceY > bestY {
                bestY = surfaceY
                bestWindowID = window.windowID
            }
        }

        return (bestY, bestWindowID)
    }

    // MARK: - Multi-Monitor, Window-Drag Riding & Ground Shadow Helpers

    private func activeScreen(for point: CGPoint, in world: WorldState) -> ScreenGeometry {
        if let exact = world.allScreens.first(where: { $0.frame.contains(point) }) {
            return exact
        }
        if let inclusive = world.allScreens.first(where: {
            point.x >= $0.frame.minX && point.x <= $0.frame.maxX
                && point.y >= $0.frame.minY && point.y <= $0.frame.maxY
        }) {
            return inclusive
        }
        var bestScreen = world.screen
        var bestScore = CGFloat.greatestFiniteMagnitude
        for screen in world.allScreens {
            let f = screen.frame
            let dx = max(f.minX - point.x, 0, point.x - f.maxX)
            let dy = max(f.minY - point.y, 0, point.y - f.maxY)
            let distSq = dx * dx + dy * dy
            if distSq < bestScore {
                bestScore = distSq
                bestScreen = screen
            }
        }
        return bestScreen
    }

    private func horizontalSpan(for point: CGPoint, in world: WorldState) -> (minX: CGFloat, maxX: CGFloat) {
        let anchor = activeScreen(for: point, in: world)
        let sorted = world.allScreens.sorted {
            if $0.frame.minX != $1.frame.minX {
                return $0.frame.minX < $1.frame.minX
            }
            return $0.frame.minY < $1.frame.minY
        }
        guard let anchorIndex = sorted.firstIndex(where: { $0 == anchor }) else {
            return (anchor.playableFrame.minX, anchor.playableFrame.maxX)
        }

        func yBandsOverlap(_ a: ScreenGeometry, _ b: ScreenGeometry) -> Bool {
            min(a.frame.maxY, b.frame.maxY) > max(a.frame.minY, b.frame.minY)
        }

        func areContiguous(_ left: ScreenGeometry, _ right: ScreenGeometry) -> Bool {
            guard yBandsOverlap(left, right) else { return false }
            return abs(left.frame.maxX - right.frame.minX) <= 8 || left.frame.intersects(right.frame)
        }

        var minX = anchor.playableFrame.minX
        var maxX = anchor.playableFrame.maxX

        var leftCurrent = anchor
        if anchorIndex > 0 {
            for idx in stride(from: anchorIndex - 1, through: 0, by: -1) {
                let candidate = sorted[idx]
                if areContiguous(candidate, leftCurrent) {
                    minX = min(minX, candidate.playableFrame.minX)
                    leftCurrent = candidate
                } else if candidate.frame.maxX < leftCurrent.frame.minX - 8 {
                    break
                }
            }
        }

        var rightCurrent = anchor
        if anchorIndex + 1 < sorted.count {
            for idx in (anchorIndex + 1)..<sorted.count {
                let candidate = sorted[idx]
                if areContiguous(rightCurrent, candidate) {
                    maxX = max(maxX, candidate.playableFrame.maxX)
                    rightCurrent = candidate
                } else if candidate.frame.minX > rightCurrent.frame.maxX + 8 {
                    break
                }
            }
        }

        return (minX, maxX)
    }

    private func recoverFromUnpluggedScreenIfNeeded(intent: CompanionIntent, world: WorldState) {
        guard !isDragging,
              !isHiddenOffscreen,
              intent != .stealthHide,
              intent != .fleeOffscreen,
              intent != .peekBackIn else {
            return
        }
        let insideAnyScreen = world.allScreens.contains { screen in
            let f = screen.frame
            return position.x >= f.minX - 2 && position.x <= f.maxX + 2
                && position.y >= f.minY - 2 && position.y <= f.maxY + 2
        }
        guard !insideAnyScreen else { return }

        activeScreenGeometry = world.screen
        let playable = world.screen.playableFrame
        let halfW = characterSize * 0.5
        let minX = playable.minX + halfW
        let maxX = playable.maxX - halfW
        let clampedX = minX <= maxX ? min(max(position.x, minX), maxX) : playable.midX
        let maxY = max(playable.minY, playable.maxY - characterSize * 0.8)
        let clampedY = min(max(position.y, playable.minY), maxY)
        position = CGPoint(x: clampedX, y: clampedY)
    }

    private func updateWindowDragRiding(
        dt: TimeInterval,
        world: WorldState,
        livePerchedWindowFrame: CGRect?
    ) {
        if windowShakeDecayTimer > 0 {
            windowShakeDecayTimer = max(0, windowShakeDecayTimer - dt)
            if windowShakeDecayTimer == 0 {
                windowShakeReversals = 0
                lastWindowDragDirX = 0
            }
        }

        guard let perchID = activePerchWindowID else {
            lastTrackedWindowID = nil
            lastTrackedWindowFrame = nil
            isWindowDragRiding = false
            return
        }

        let currentFrame = livePerchedWindowFrame
            ?? world.windows.first(where: { $0.windowID == perchID })?.appKitFrame

        var didShakeOff = false
        isWindowDragRiding = false

        if lastTrackedWindowID == perchID,
           let prevFrame = lastTrackedWindowFrame,
           let liveFrame = currentFrame {
            let dx = liveFrame.origin.x - prevFrame.origin.x
            let dy = liveFrame.origin.y - prevFrame.origin.y

            if abs(dx) > 0.4 || abs(dy) > 0.4 {
                position.x += dx
                position.y += dy
                if let patrolX = perchPatrolTargetX {
                    perchPatrolTargetX = patrolX + dx
                }

                let moveDT = max(dt, 1.0 / 60.0)
                let winVX = dx / CGFloat(moveDT)
                let winVY = dy / CGFloat(moveDT)
                let winSpeed = hypot(winVX, winVY)

                isWindowDragRiding = true
                rotationRadians = min(max(-winVX * 0.00032, -0.26), 0.26)
                triggerRubberSquash(targetX: 1.07, targetY: 0.93)

                if abs(dx) >= 8 {
                    let dirX: CGFloat = dx > 0 ? 1 : -1
                    if lastWindowDragDirX != 0 && dirX != lastWindowDragDirX {
                        windowShakeReversals += 1
                    }
                    lastWindowDragDirX = dirX
                    windowShakeDecayTimer = 0.65
                }

                if windowShakeReversals >= 3 || winSpeed >= 1350 {
                    activePerchWindowID = nil
                    lastTrackedWindowID = nil
                    lastTrackedWindowFrame = nil
                    isWindowDragRiding = false
                    windowShakeReversals = 0
                    lastWindowDragDirX = 0
                    perchHasArrived = false
                    perchPatrolTargetX = nil
                    isRooftopPatrolling = false

                    isThrown = true
                    isFalling = true
                    isStraightFall = false
                    velocity = CGVector(
                        dx: min(max(winVX * 0.55, -900), 900),
                        dy: max(320, min(680, abs(winVX) * 0.30 + max(0, winVY * 0.4)))
                    )
                    if abs(velocity.dx) > 20 {
                        facingRight = velocity.dx >= 0
                    }
                    emitImpactBurst(at: CGPoint(x: position.x, y: position.y + characterSize * 0.4))
                    triggerRubberSquash(targetX: 0.88, targetY: 1.14)
                    didShakeOff = true
                }
            }
        }

        if !didShakeOff {
            lastTrackedWindowID = activePerchWindowID
            lastTrackedWindowFrame = currentFrame
        }
    }

    private func updateShadowSurfaceY(
        intent: CompanionIntent,
        world: WorldState,
        livePerchedWindowFrame: CGRect? = nil
    ) {
        if isHiddenOffscreen
            || opacity <= 0.01
            || isNotchPeekActive
            || notchPhase != .none
            || isMenuBarPlayHanging
            || isWallClinging
            || isWallClimbing
            || isWindowEdgePeeking
            || isSlingshotting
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
             .wallJumpBounce,
             .peekFromWindowEdge,
             .stealthHide,
             .fleeOffscreen:
            shadowSurfaceY = nil
            return
        default:
            break
        }

        var bestY = activeScreenGeometry.playableFrame.minY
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

    private func wallFlushX(for side: ScreenSide, at point: CGPoint, in world: WorldState) -> CGFloat {
        let span = horizontalSpan(for: point, in: world)
        let inset = characterSize * 0.24
        return side == .left ? (span.minX + inset) : (span.maxX - inset)
    }

    private func clampX(_ x: CGFloat, for point: CGPoint, in world: WorldState) -> CGFloat {
        let span = horizontalSpan(for: point, in: world)
        let halfW = characterSize * 0.5
        let minX = span.minX + halfW
        let maxX = span.maxX - halfW
        guard minX <= maxX else { return (span.minX + span.maxX) * 0.5 }
        return min(max(x, minX), maxX)
    }

    private func clampX(_ x: CGFloat, in screen: ScreenGeometry) -> CGFloat {
        let playable = screen.playableFrame
        let halfW = characterSize * 0.5
        let minX = playable.minX + halfW
        let maxX = playable.maxX - halfW
        guard minX <= maxX else { return playable.midX }
        return min(max(x, minX), maxX)
    }
}
