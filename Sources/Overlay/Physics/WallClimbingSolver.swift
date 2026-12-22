import Foundation
import CoreGraphics
import MacAndChibiCore

/// Solves 4-beat biomechanical wall climbing (`reachLeft -> pullLeft -> reachRight -> pullRight`
/// with grip micro-pause, cubic ease-out heave, hip sway, lean, and stamina-aware `pauseBreath`),
/// calm wall sliding (`.wallSlideDown`), and tall window side-edge climbing + rooftop mantling
/// (`.climbWindowToRooftop`).
@MainActor
internal struct WallClimbingSolver {
    private enum OuterWallPhase {
        case approachWall
        case climbing
        case topLookout
    }

    private enum WindowClimbPhase {
        case approachEdge
        case climbingEdge
        case ledgeVault
        case settledOnRooftop
    }

    private enum CycleBeat {
        case reachLeft
        case pullLeft
        case reachRight
        case pullRight
        case pauseBreath
    }

    // Outer screen wall climbing state
    private var outerPhase: OuterWallPhase = .approachWall
    private var outerElapsed: TimeInterval = 0
    private var outerStartX: CGFloat = 0
    private var outerStartY: CGFloat = 0
    private var outerTargetY: CGFloat = 0
    private var outerApproachDuration: TimeInterval = 0.28

    // 4-beat biomechanical cycle state (shared between screen wall & window side climbing)
    private var cycleBeat: CycleBeat = .reachLeft
    private var beatElapsed: TimeInterval = 0
    private var pullStartY: CGFloat = 0
    private var restCooldownRemaining: TimeInterval = 0

    // Wall slide down state
    private var slideVelocityY: CGFloat = 0

    // Window side-edge climb & mantle state
    private var windowClimbTargetID: UInt32?
    private var windowClimbPhase: WindowClimbPhase = .approachEdge
    private var windowClimbElapsed: TimeInterval = 0
    private var windowApproachStart: CGPoint = .zero
    private var windowApproachDuration: TimeInterval = 0.28
    private var vaultStartPoint: CGPoint = .zero
    private var vaultTargetPoint: CGPoint = .zero
    private var vaultElapsed: TimeInterval = 0

    private static let gripMicroPauseDuration: TimeInterval = 0.06
    private static let fatigueBreathDuration: TimeInterval = 1.20
    private static let fatigueStaminaThreshold: Double = 0.35
    private static let hipSwayAmplitude: CGFloat = 1.5
    private static let climbLeanRadians: CGFloat = 0.05
    private static let heaveFractionOfSize: CGFloat = 0.35
    private static let ledgeVaultDuration: TimeInterval = 0.26

    mutating func resetForDrag() {
        outerPhase = .approachWall
        outerElapsed = 0
        cycleBeat = .reachLeft
        beatElapsed = 0
        pullStartY = 0
        restCooldownRemaining = 0
        slideVelocityY = 0
        windowClimbTargetID = nil
        windowClimbPhase = .approachEdge
        windowClimbElapsed = 0
        vaultElapsed = 0
    }

    func isElevatedWindowClimb(engine: PhysicsEngine) -> Bool {
        windowClimbTargetID != nil && (windowClimbPhase == .climbingEdge || windowClimbPhase == .ledgeVault)
    }

    func isSeamlessWallExitTarget(_ intent: CompanionIntent) -> Bool {
        switch intent {
        case .menuBarHangPlay, .peekFromNotch, .peekBackIn, .perchOnWindow,
             .stealthHide, .fleeOffscreen, .dangling, .thrown,
             .wallClimb, .wallCling, .wallSlideDown, .climbWindowToRooftop:
            return true
        default:
            return false
        }
    }

    // MARK: - Outer Screen Wall Climb (.wallClimb)

    mutating func enterWallClimb(
        engine: PhysicsEngine,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.velocity = .zero

        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        let wallScreen = ctx.layout.activeScreen(for: CGPoint(x: wallX, y: engine.position.y), in: ctx.world)
        let wallPlayable = wallScreen.playableFrame
        let floorY = ctx.layout.floorY(for: CGPoint(x: wallX, y: wallPlayable.minY), in: wallScreen)
        let startY = min(max(engine.position.y, floorY), wallPlayable.minY + wallPlayable.height * 0.32)
        let targetY = max(
            startY + 140,
            min(wallPlayable.maxY - engine.characterSize * 1.15, wallPlayable.minY + wallPlayable.height * 0.72)
        )

        outerStartX = engine.position.x
        outerStartY = engine.position.y
        outerTargetY = targetY
        outerElapsed = 0
        resetCycle(startY: startY)

        let approachDistance = abs(wallX - engine.position.x)
        outerApproachDuration = min(1.15, max(0.24, Double(approachDistance) / Double(240.0 * ctx.effectiveSpeedMultiplier)))

        if approachDistance <= engine.characterSize * 0.90 && engine.position.y <= wallPlayable.minY + wallPlayable.height * 0.35 {
            engine.position.x = wallX
            engine.position.y = max(engine.position.y, floorY)
            outerPhase = .climbing
            engine.isWallClimbing = true
            engine.wallClimbSide = side
            engine.climbDistance = 0
            engine.climbStep = .reachLeft
            pullStartY = engine.position.y
            engine.facingRight = (side == .right)
        } else {
            outerPhase = .approachWall
            engine.climbStep = .none
            engine.facingRight = wallX >= engine.position.x
        }
    }

    mutating func stepWallClimb(
        engine: PhysicsEngine,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        let screen = ctx.layout.activeScreen(for: CGPoint(x: wallX, y: engine.position.y), in: ctx.world)
        let playable = screen.playableFrame
        let floorY = ctx.layout.floorY(for: CGPoint(x: wallX, y: playable.minY), in: screen)
        let startClimbY = min(max(outerStartY, floorY), playable.minY + playable.height * 0.32)

        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false
        engine.clearEffect()
        engine.isUsingTraversalAbility = false

        outerElapsed += dt

        switch outerPhase {
        case .approachWall:
            engine.isWallClimbing = false
            engine.wallClimbSide = nil
            engine.isWallClinging = false
            engine.wallClingSide = nil
            engine.climbStep = .none

            let t = min(1.0, CGFloat(outerElapsed / max(outerApproachDuration, 0.01)))
            let prevPos = engine.position

            if t < 0.80 && abs(wallX - outerStartX) > engine.characterSize * 0.6 {
                let walkT = t / 0.80
                let targetFloorX = wallX + (side == .left ? engine.characterSize * 0.35 : -engine.characterSize * 0.35)
                let newX = outerStartX + (targetFloorX - outerStartX) * walkT
                let stepX = abs(newX - prevPos.x)
                let walkFloorY = ctx.layout.floorY(for: CGPoint(x: newX, y: floorY), in: screen)
                engine.position = CGPoint(x: newX, y: walkFloorY)
                if dt > 0 {
                    engine.velocity = CGVector(dx: (newX - prevPos.x) / CGFloat(dt), dy: 0)
                }
                engine.facingRight = (newX >= prevPos.x)
                engine.isMoving = true
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = false
                engine.strideDistance += stepX
                engine.verticalBounceOffset = abs(sin(engine.strideDistance * 0.08)) * 3.0
                engine.rotationRadians = engine.facingRight ? -0.04 : 0.04
                engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            } else {
                let hopStartX = (abs(wallX - outerStartX) > engine.characterSize * 0.6)
                    ? (wallX + (side == .left ? engine.characterSize * 0.35 : -engine.characterSize * 0.35))
                    : outerStartX
                let hopBaseY = min(outerStartY, floorY)
                let hopT = (abs(wallX - outerStartX) > engine.characterSize * 0.6)
                    ? max(0.0, min(1.0, (t - 0.80) / 0.20))
                    : t
                let arcY = sin(hopT * .pi) * 18.0
                engine.position = CGPoint(
                    x: hopStartX + (wallX - hopStartX) * hopT,
                    y: min(playable.maxY - engine.characterSize * 0.45, hopBaseY + (startClimbY - hopBaseY) * hopT + arcY)
                )
                if dt > 0 {
                    engine.velocity = CGVector(
                        dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                        dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                    )
                }
                engine.facingRight = (side == .right)
                engine.isMoving = true
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = true
                engine.verticalBounceOffset = 0
                engine.rotationRadians = 0
                engine.stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.09, motionProfile: ctx.motionProfile)
            }

            if t >= 1.0 {
                engine.position = CGPoint(x: wallX, y: startClimbY)
                engine.velocity = .zero
                engine.isMoving = false
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = false
                outerPhase = .climbing
                outerElapsed = 0
                engine.climbDistance = 0
                engine.isWallClimbing = true
                engine.wallClimbSide = side
                engine.facingRight = (side == .right)
                resetCycle(startY: startClimbY)
                engine.climbStep = .reachLeft
                engine.triggerElasticSquash(targetX: 0.92, targetY: 1.09, motionProfile: ctx.motionProfile)
            }

        case .climbing:
            engine.isWallClimbing = true
            engine.wallClimbSide = side
            engine.facingRight = (side == .right)
            engine.isWallClinging = false
            engine.wallClingSide = nil
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = false
            engine.verticalBounceOffset = 0

            // Away-from-bezel normal keeps hip sway strictly inside the visible screen
            let swayNormal: CGFloat = (side == .left) ? 1.0 : -1.0
            let reachedTop = advanceBiomechanicalClimbBeat(
                engine: engine,
                anchorX: wallX,
                swayNormal: swayNormal,
                targetY: outerTargetY,
                ctx: ctx
            )

            if reachedTop {
                engine.position = CGPoint(x: wallX, y: outerTargetY)
                engine.velocity = .zero
                engine.isMoving = false
                engine.isWallClimbing = false
                engine.isWallClinging = true
                engine.wallClingSide = side
                engine.climbStep = .none
                outerPhase = .topLookout
                outerElapsed = 0
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            }

        case .topLookout:
            engine.position = CGPoint(x: wallX, y: outerTargetY)
            engine.velocity = .zero
            engine.isMoving = false
            engine.isWallClimbing = false
            engine.isWallClinging = true
            engine.wallClingSide = side
            engine.climbStep = .none
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = false
            engine.facingRight = (side == .right)
            engine.verticalBounceOffset = sin(CGFloat(engine.intentElapsed) * 3.2) * 2.5
            engine.rotationRadians = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Calm Controlled Wall Slide Down (.wallSlideDown)

    mutating func enterWallSlideDown(
        engine: PhysicsEngine,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.clearEffect()
        engine.isUsingTraversalAbility = false
        slideVelocityY = 0
        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        engine.position.x = wallX
        engine.facingRight = (side == .right)
        engine.wallClimbSide = side
        engine.climbStep = .slideDown
    }

    mutating func stepWallSlideDown(
        engine: PhysicsEngine,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        let screen = ctx.layout.activeScreen(for: CGPoint(x: wallX, y: engine.position.y), in: ctx.world)
        let floorY = ctx.layout.floorY(for: CGPoint(x: wallX, y: engine.position.y), in: screen)

        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false
        engine.isWallClimbing = false
        engine.isWallClinging = false
        engine.wallClimbSide = side
        engine.facingRight = (side == .right)
        engine.position.x = wallX

        if engine.position.y > floorY + 1.0 {
            let maxSlideSpeed: CGFloat = 150.0 * min(max(ctx.motionProfile.gravityScale, 0.65), 1.35)
            slideVelocityY = min(maxSlideSpeed, slideVelocityY + 420.0 * CGFloat(dt))
            let dropY = min(engine.position.y - floorY, slideVelocityY * CGFloat(dt))
            engine.position.y -= dropY
            engine.velocity = CGVector(dx: 0, dy: -slideVelocityY)
            engine.isMoving = true
            engine.climbStep = .slideDown
            engine.verticalBounceOffset = 0
            // Subtle brace lean against the wall during friction descent
            engine.rotationRadians = (side == .right) ? 0.04 : -0.04
            engine.stepScaleSpring(dt: dt, targetX: 0.96, targetY: 1.04, motionProfile: ctx.motionProfile)

            if engine.position.y <= floorY + 1.0 {
                engine.position.y = floorY
                engine.velocity = .zero
                engine.isMoving = false
                engine.climbStep = .none
                engine.triggerElasticSquash(targetX: 1.09, targetY: 0.91, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.12
                engine.landingDustRemaining = 0.08
            }
        } else {
            engine.position.y = floorY
            engine.velocity = .zero
            engine.isMoving = false
            engine.climbStep = .none
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Window Side-Edge Climb & Rooftop Mantle (.climbWindowToRooftop)

    mutating func enterClimbWindowToRooftop(
        engine: PhysicsEngine,
        window: WindowInfo,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.surfacePerchSolver.resetPatrol()
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.velocity = .zero
        engine.clearEffect()
        engine.isUsingTraversalAbility = false

        let liveWindow = ctx.world.windows.first(where: { $0.windowID == window.windowID }) ?? window
        windowClimbTargetID = liveWindow.windowID
        windowClimbElapsed = 0
        vaultElapsed = 0

        let anchorX = ctx.layout.windowClimbAnchorX(for: liveWindow, side: side, metrics: ctx.poseMetrics, in: ctx.world)
        let winScreen = ctx.layout.activeScreen(
            for: CGPoint(x: liveWindow.appKitFrame.midX, y: liveWindow.appKitFrame.midY),
            in: ctx.world
        )
        let floorY = ctx.layout.floorY(for: CGPoint(x: anchorX, y: winScreen.playableFrame.minY), in: winScreen)
        let startClimbY = max(floorY, min(liveWindow.appKitFrame.minY + liveWindow.appKitFrame.height * 0.22, liveWindow.appKitFrame.maxY - engine.characterSize * 0.8))

        let dist = hypot(anchorX - engine.position.x, startClimbY - engine.position.y)
        windowApproachStart = engine.position
        windowApproachDuration = min(0.95, max(0.22, Double(dist) / Double(280.0 * ctx.effectiveSpeedMultiplier)))
        resetCycle(startY: startClimbY)

        if dist <= engine.characterSize * 0.75 {
            engine.position = CGPoint(x: anchorX, y: startClimbY)
            windowClimbPhase = .climbingEdge
            engine.isWallClimbing = true
            engine.wallClimbSide = side
            engine.climbDistance = 0
            engine.climbStep = .reachLeft
            pullStartY = startClimbY
            engine.facingRight = (side == .left)
        } else {
            windowClimbPhase = .approachEdge
            engine.climbStep = .none
            engine.facingRight = anchorX >= engine.position.x
        }
    }

    mutating func stepClimbWindowToRooftop(
        engine: PhysicsEngine,
        window: WindowInfo,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        guard let liveWindow = ctx.world.windows.first(where: { $0.windowID == window.windowID }) else {
            abortWindowClimbIntoFall(engine: engine, ctx: ctx)
            return
        }

        let sideVisible = (side == .left) ? liveWindow.isLeftEdgeVisible : liveWindow.isRightEdgeVisible
        if windowClimbPhase != .settledOnRooftop && windowClimbPhase != .ledgeVault && !sideVisible {
            abortWindowClimbIntoFall(engine: engine, ctx: ctx)
            return
        }

        let winScreen = ctx.layout.activeScreen(
            for: CGPoint(x: liveWindow.appKitFrame.midX, y: liveWindow.appKitFrame.midY),
            in: ctx.world
        )
        let playable = winScreen.playableFrame
        guard liveWindow.appKitFrame.maxY <= playable.maxY - 40,
              liveWindow.appKitFrame.maxY >= playable.minY else {
            abortWindowClimbIntoFall(engine: engine, ctx: ctx)
            return
        }

        let anchorX = ctx.layout.windowClimbAnchorX(for: liveWindow, side: side, metrics: ctx.poseMetrics, in: ctx.world)
        let floorY = ctx.layout.floorY(for: CGPoint(x: anchorX, y: playable.minY), in: winScreen)
        let startClimbY = max(floorY, min(liveWindow.appKitFrame.minY + liveWindow.appKitFrame.height * 0.22, liveWindow.appKitFrame.maxY - engine.characterSize * 0.6))
        let mantleTriggerY = max(startClimbY + 24, liveWindow.appKitFrame.maxY - engine.characterSize * 0.22)

        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false
        engine.isStraightFall = false
        engine.clearEffect()
        engine.isUsingTraversalAbility = false

        windowClimbElapsed += dt

        switch windowClimbPhase {
        case .approachEdge:
            engine.isWallClimbing = false
            engine.wallClimbSide = nil
            engine.climbStep = .none

            let t = min(1.0, CGFloat(windowClimbElapsed / max(windowApproachDuration, 0.01)))
            let prevPos = engine.position
            let easeT = engine.elasticEase(t)
            let arcY = sin(t * .pi) * 20.0
            engine.position = CGPoint(
                x: windowApproachStart.x + (anchorX - windowApproachStart.x) * easeT,
                y: max(floorY, windowApproachStart.y + (startClimbY - windowApproachStart.y) * easeT + arcY)
            )
            if dt > 0 {
                engine.velocity = CGVector(
                    dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                    dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                )
            }
            engine.facingRight = anchorX >= windowApproachStart.x
            engine.isMoving = true
            engine.isJumpingArc = t > 0.35
            engine.verticalBounceOffset = 0
            engine.rotationRadians = engine.facingRight ? -0.05 : 0.05
            engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07, motionProfile: ctx.motionProfile)

            if t >= 1.0 {
                engine.position = CGPoint(x: anchorX, y: startClimbY)
                engine.velocity = .zero
                engine.isMoving = false
                engine.isJumpingArc = false
                windowClimbPhase = .climbingEdge
                windowClimbElapsed = 0
                engine.climbDistance = 0
                engine.isWallClimbing = true
                engine.wallClimbSide = side
                engine.facingRight = (side == .left)
                resetCycle(startY: startClimbY)
                engine.climbStep = .reachLeft
                engine.triggerElasticSquash(targetX: 0.92, targetY: 1.08, motionProfile: ctx.motionProfile)
            }

        case .climbingEdge:
            engine.isWallClimbing = true
            engine.wallClimbSide = side
            // Face inward toward the window wall being climbed
            engine.facingRight = (side == .left)
            engine.isWallClinging = false
            engine.verticalBounceOffset = 0

            // Hip sway leans outward away from the window edge
            let swayNormal: CGFloat = (side == .left) ? -1.0 : 1.0
            let reachedLedge = advanceBiomechanicalClimbBeat(
                engine: engine,
                anchorX: anchorX,
                swayNormal: swayNormal,
                targetY: mantleTriggerY,
                ctx: ctx
            )

            if reachedLedge {
                windowClimbPhase = .ledgeVault
                vaultElapsed = 0
                vaultStartPoint = CGPoint(x: anchorX, y: mantleTriggerY)
                vaultTargetPoint = computeRooftopMantlePoint(
                    for: liveWindow,
                    side: side,
                    screen: winScreen,
                    engine: engine,
                    ctx: ctx
                )
                engine.isWallClimbing = false
                engine.climbStep = .ledgeVault
                engine.facingRight = (side == .left)
                engine.triggerElasticSquash(targetX: 0.93, targetY: 1.09, motionProfile: ctx.motionProfile)
            }

        case .ledgeVault:
            vaultElapsed += dt
            let t = min(1.0, CGFloat(vaultElapsed / Self.ledgeVaultDuration))
            let easeT = 1.0 - pow(1.0 - t, 3)
            let arcLift = sin(t * .pi) * 18.0
            let prevPos = engine.position

            let liveTarget = computeRooftopMantlePoint(
                for: liveWindow,
                side: side,
                screen: winScreen,
                engine: engine,
                ctx: ctx
            )
            vaultTargetPoint = liveTarget

            engine.position = CGPoint(
                x: vaultStartPoint.x + (vaultTargetPoint.x - vaultStartPoint.x) * easeT,
                y: min(playable.maxY - engine.characterSize * 0.4, vaultStartPoint.y + (vaultTargetPoint.y - vaultStartPoint.y) * easeT + arcLift)
            )
            if dt > 0 {
                engine.velocity = CGVector(
                    dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                    dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                )
            }
            engine.isMoving = true
            engine.isWallClimbing = false
            engine.climbStep = .ledgeVault
            engine.facingRight = (side == .left)
            engine.verticalBounceOffset = 0
            engine.rotationRadians = (side == .left ? -0.12 : 0.12) * sin(t * .pi)
            engine.stepScaleSpring(dt: dt, targetX: 0.93, targetY: 1.08, motionProfile: ctx.motionProfile)

            if t >= 1.0 {
                engine.position = vaultTargetPoint
                engine.velocity = .zero
                engine.isMoving = false
                engine.climbStep = .none
                engine.rotationRadians = 0
                engine.activePerchWindowID = liveWindow.windowID
                engine.surfacePerchSolver.markLandedOnWindow(liveWindow.windowID)
                windowClimbPhase = .settledOnRooftop
                engine.triggerElasticSquash(targetX: 1.11, targetY: 0.89, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.13
            }

        case .settledOnRooftop:
            engine.climbStep = .none
            engine.isWallClimbing = false
            engine.isMoving = false
            engine.activePerchWindowID = liveWindow.windowID
            engine.groundSolver.keepGroundedOrOnPerch(engine: engine, ctx: ctx)
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - 4-Beat Biomechanical Climbing Engine

    private mutating func resetCycle(startY: CGFloat) {
        cycleBeat = .reachLeft
        beatElapsed = 0
        pullStartY = startY
        restCooldownRemaining = 0
    }

    /// Advances the 4-beat climbing cycle (`reachLeft -> pullLeft -> reachRight -> pullRight`
    /// plus fatigue-aware `pauseBreath`). Returns `true` when `engine.position.y` reaches `targetY`.
    private mutating func advanceBiomechanicalClimbBeat(
        engine: PhysicsEngine,
        anchorX: CGFloat,
        swayNormal: CGFloat,
        targetY: CGFloat,
        ctx: PhysicsStepContext
    ) -> Bool {
        let dt = ctx.dt
        if restCooldownRemaining > 0 {
            restCooldownRemaining = max(0, restCooldownRemaining - dt)
        }

        let cadence = max(0.24, min(0.95, ctx.motionProfile.climbCadence * ctx.vitality.climbCadenceMultiplier))
        let pullDuration = max(0.09, cadence * 0.36)
        let heaveAmount = engine.characterSize * Self.heaveFractionOfSize

        beatElapsed += dt

        switch cycleBeat {
        case .reachLeft:
            engine.climbStep = .reachLeft
            engine.isMoving = true
            engine.position.x = anchorX
            engine.velocity = .zero
            engine.rotationRadians = -swayNormal * Self.climbLeanRadians
            engine.stepScaleSpring(dt: dt, targetX: 0.96, targetY: 1.04, motionProfile: ctx.motionProfile)

            if beatElapsed >= Self.gripMicroPauseDuration {
                beatElapsed = 0
                pullStartY = engine.position.y
                cycleBeat = .pullLeft
            }

        case .pullLeft:
            engine.climbStep = .pullLeft
            engine.isMoving = true
            let u = min(1.0, CGFloat(beatElapsed / pullDuration))
            // Cubic ease-out heave
            let eased = 1.0 - pow(1.0 - u, 3)
            let prevY = engine.position.y
            let nextY = min(targetY, pullStartY + heaveAmount * eased)
            let deltaY = max(0, nextY - prevY)

            let hipSway = swayNormal * sin(u * .pi) * Self.hipSwayAmplitude
            engine.position.x = anchorX + hipSway
            engine.position.y = nextY
            engine.climbDistance += deltaY
            engine.velocity = CGVector(dx: 0, dy: dt > 0 ? deltaY / CGFloat(dt) : 0)
            engine.rotationRadians = -swayNormal * Self.climbLeanRadians * (1.0 - 0.3 * u)
            engine.stepScaleSpring(dt: dt, targetX: 0.95, targetY: 1.05, motionProfile: ctx.motionProfile)

            if nextY >= targetY - 1.5 {
                return true
            }
            if beatElapsed >= pullDuration {
                beatElapsed = 0
                pullStartY = engine.position.y
                cycleBeat = .reachRight
            }

        case .reachRight:
            engine.climbStep = .reachRight
            engine.isMoving = true
            engine.position.x = anchorX
            engine.velocity = .zero
            engine.rotationRadians = swayNormal * Self.climbLeanRadians
            engine.stepScaleSpring(dt: dt, targetX: 0.96, targetY: 1.04, motionProfile: ctx.motionProfile)

            if beatElapsed >= Self.gripMicroPauseDuration {
                beatElapsed = 0
                pullStartY = engine.position.y
                cycleBeat = .pullRight
            }

        case .pullRight:
            engine.climbStep = .pullRight
            engine.isMoving = true
            let u = min(1.0, CGFloat(beatElapsed / pullDuration))
            let eased = 1.0 - pow(1.0 - u, 3)
            let prevY = engine.position.y
            let nextY = min(targetY, pullStartY + heaveAmount * eased)
            let deltaY = max(0, nextY - prevY)

            let hipSway = swayNormal * sin(u * .pi) * Self.hipSwayAmplitude
            engine.position.x = anchorX + hipSway
            engine.position.y = nextY
            engine.climbDistance += deltaY
            engine.velocity = CGVector(dx: 0, dy: dt > 0 ? deltaY / CGFloat(dt) : 0)
            engine.rotationRadians = swayNormal * Self.climbLeanRadians * (1.0 - 0.3 * u)
            engine.stepScaleSpring(dt: dt, targetX: 0.95, targetY: 1.05, motionProfile: ctx.motionProfile)

            if nextY >= targetY - 1.5 {
                return true
            }
            if beatElapsed >= pullDuration {
                beatElapsed = 0
                pullStartY = engine.position.y
                if ctx.vitality.stamina < Self.fatigueStaminaThreshold && restCooldownRemaining <= 0 {
                    cycleBeat = .pauseBreath
                } else {
                    cycleBeat = .reachLeft
                }
            }

        case .pauseBreath:
            engine.climbStep = .pauseBreath
            engine.isMoving = false
            engine.position.x = anchorX
            engine.velocity = .zero
            engine.rotationRadians = 0
            let breathPulse = 1.0 + 0.025 * sin(CGFloat(beatElapsed) * 5.2)
            engine.stepScaleSpring(dt: dt, targetX: 1.0 / breathPulse, targetY: breathPulse, motionProfile: ctx.motionProfile)

            if beatElapsed >= Self.fatigueBreathDuration {
                beatElapsed = 0
                restCooldownRemaining = 2.6
                pullStartY = engine.position.y
                cycleBeat = .reachLeft
            }
        }

        return engine.position.y >= targetY - 1.5
    }

    private func computeRooftopMantlePoint(
        for window: WindowInfo,
        side: ScreenSide,
        screen: ScreenGeometry,
        engine: PhysicsEngine,
        ctx: PhysicsStepContext
    ) -> CGPoint {
        let wf = window.appKitFrame
        let halfW = engine.characterSize * 0.5
        let inwardInset = max(halfW * 0.9, 32)
        let preferredX: CGFloat = (side == .left)
            ? min(wf.maxX - inwardInset, wf.minX + max(inwardInset, 82))
            : max(wf.minX + inwardInset, wf.maxX - inwardInset)

        let clampedX: CGFloat
        if let spanMin = window.visibleTopSpanMinX,
           let spanMax = window.visibleTopSpanMaxX,
           spanMin <= spanMax {
            let lo = spanMin + halfW * 0.5
            let hi = max(lo, spanMax - halfW * 0.5)
            clampedX = ctx.layout.clampX(min(max(preferredX, lo), hi), in: screen)
        } else {
            clampedX = ctx.layout.clampX(preferredX, in: screen)
        }
        let topY = ctx.layout.windowPerchY(for: window, screen: screen)
        return CGPoint(x: clampedX, y: topY)
    }

    private mutating func abortWindowClimbIntoFall(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        windowClimbTargetID = nil
        engine.isWallClimbing = false
        engine.wallClimbSide = nil
        engine.climbStep = .none
        engine.activePerchWindowID = nil
        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let floorY = ctx.layout.floorY(for: engine.position, in: localScreen)
        if engine.position.y > floorY + 2 {
            if !engine.isStraightFall {
                engine.beginStraightFall()
            }
            engine.groundSolver.stepStraightFall(engine: engine, allowWindowPerch: false, ctx: ctx)
        } else {
            engine.groundSolver.keepGroundedOrOnPerch(engine: engine, ctx: ctx)
            engine.resetProceduralTransforms(dt: ctx.dt, motionProfile: ctx.motionProfile)
        }
    }
}
