import Foundation
import CoreGraphics
import MacAndChibiCore

/// Solves 4-phase notch catch & flush peek, menu bar hanging, Spotlight/Raycast side-hang,
/// wall cling & wall jump bounce, offscreen flee/peek-back, and character-ability driven
/// `.teaseCursor`, `.signatureFlourish`, and `.celebrateCleanup`.
@MainActor
internal struct AnchorTraversalSolver {
    private enum ParkourPhase {
        case aimCrouch
        case slingToWall
        case clinging
        case launched
    }

    private enum MenuBarPlayPhase {
        case aimCrouch
        case slingUp
        case hanging
    }

    // 4-phase notch catch state
    private var notchPhaseElapsed: TimeInterval = 0
    private var notchClimbStart: CGPoint = .zero

    // Parkour wall cling / bounce state
    private var parkourPhase: ParkourPhase = .aimCrouch
    private var parkourPhaseElapsed: TimeInterval = 0
    private var parkourSlingStart: CGPoint = .zero
    private var parkourWallTarget: CGPoint = .zero

    // Menu bar play hang state
    private var menuBarPlayPhase: MenuBarPlayPhase = .aimCrouch
    private var menuBarPlayElapsed: TimeInterval = 0
    private var menuBarPlayStart: CGPoint = .zero
    private var menuBarPlayTarget: CGPoint = .zero

    // Generic point-to-point traversal arm / trail state
    private var traversalArmRemaining: TimeInterval = 0
    private var traversalAnchor: CGPoint?
    private var traversalOrigin: CGPoint = .zero

    // Offscreen flee state
    private var fleeElapsed: TimeInterval = 0
    private var fleeTargetX: CGFloat = 0

    // Search bar side-hang facing
    private var searchBarHangFacingRight: Bool = false

    // Tease cursor back-hop state
    private var teaseBackHopActive: Bool = false
    private var teaseBackHopLanded: Bool = false
    private var teaseBackHopStart: CGPoint = .zero
    private var teaseBackHopTargetX: CGFloat = 0
    private var teaseWaveHopTriggered: Bool = false

    // Signature flourish state
    private var flourishHopTriggered: Bool = false

    // Cleanup burst overlay timer (only for .tetherStrike packs)
    private var cleanupBurstRemaining: TimeInterval = 0

    mutating func resetForDrag() {
        notchPhaseElapsed = 0
        traversalArmRemaining = 0
        traversalAnchor = nil
        cleanupBurstRemaining = 0
        teaseBackHopActive = false
        teaseBackHopLanded = false
        teaseWaveHopTriggered = false
        flourishHopTriggered = false
        menuBarPlayPhase = .aimCrouch
        menuBarPlayElapsed = 0
        parkourPhase = .aimCrouch
        parkourPhaseElapsed = 0
    }

    mutating func resetNotchPhase() {
        notchPhaseElapsed = 0
    }

    mutating func clearTraversal() {
        traversalArmRemaining = 0
        traversalAnchor = nil
    }

    mutating func armTraversal(duration: TimeInterval, anchor: CGPoint, origin: CGPoint) {
        traversalArmRemaining = duration
        traversalAnchor = anchor
        traversalOrigin = origin
    }

    // MARK: - Elevated Anchor Exit Launches

    /// Returns `true` if exiting an elevated anchor launched the companion into an airborne arc
    /// (bypassing standard entry setup for the incoming intent).
    mutating func handleElevatedExitIfNeeded(
        engine: PhysicsEngine,
        previousIntent: CompanionIntent?,
        wasWindowEdgePeeking: Bool,
        wasElevatedClimbingWindow: Bool,
        localFloorY: CGFloat,
        ctx: PhysicsStepContext
    ) -> Bool {
        let intent = ctx.intent
        let world = ctx.world
        let layout = ctx.layout
        let localScreen = layout.activeScreen(for: engine.position, in: world)
        let notchScreen = world.allScreens.first(where: { $0.notchRect != nil }) ?? localScreen

        let wasNotchIntent = (previousIntent == .peekFromNotch || previousIntent == .peekBackIn)
        let isNotchIntent = (intent == .peekFromNotch || intent == .peekBackIn)
        let wasElevatedOnNotch = (engine.anchorCatchPhase == .travelClimb || engine.anchorCatchPhase == .settledPeek)
            || (wasNotchIntent && notchScreen.notchRect != nil && engine.position.y > notchScreen.playableFrame.minY + 20)

        if wasNotchIntent && !isNotchIntent && intent != .stealthHide && intent != .fleeOffscreen && wasElevatedOnNotch {
            engine.anchorCatchPhase = .none
            notchPhaseElapsed = 0
            clearTraversal()
            engine.clearEffect()
            engine.isUsingTraversalAbility = false
            engine.activePerchWindowID = nil
            engine.isStraightFall = false
            engine.isThrown = true
            engine.isFalling = true
            engine.velocity = CGVector(dx: engine.facingRight ? 160 : -160, dy: -170)
            engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            return true
        }

        // Exiting window edge peek hops playfully away from the edge
        if case .peekFromWindowEdge(_, let prevSide) = previousIntent {
            let isStillEdgePeek: Bool
            if case .peekFromWindowEdge = intent { isStillEdgePeek = true } else { isStillEdgePeek = false }
            if !isStillEdgePeek && intent != .stealthHide && intent != .fleeOffscreen && !engine.isStraightFall
                && (wasWindowEdgePeeking || engine.position.y > localFloorY + 12) {
                clearTraversal()
                engine.clearEffect()
                engine.isUsingTraversalAbility = false
                engine.activePerchWindowID = nil
                engine.isStraightFall = false
                engine.isThrown = true
                engine.isFalling = true
                let pushVX: CGFloat = (prevSide == .left) ? -220 : 220
                engine.velocity = CGVector(dx: pushVX, dy: 180)
                engine.facingRight = pushVX >= 0
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                return true
            }
        }

        // Exiting wallCling playfully pushes off the wall (except seamless wall exits)
        if case .wallCling(let clingSide) = previousIntent {
            let isStillCling: Bool
            if case .wallCling = intent { isStillCling = true } else { isStillCling = false }
            if !isStillCling && !engine.wallClimbSolver.isSeamlessWallExitTarget(intent) {
                clearTraversal()
                engine.clearEffect()
                engine.isUsingTraversalAbility = false
                engine.activePerchWindowID = nil
                engine.isStraightFall = false
                engine.isThrown = true
                engine.isFalling = true
                let pushVX: CGFloat = (clingSide == .left) ? 260 : -260
                engine.velocity = CGVector(dx: pushVX, dy: 210)
                engine.facingRight = pushVX >= 0
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                return true
            }
        }

        // Exiting wallClimb playfully pushes off the wall (except seamless wall/slide transitions)
        if case .wallClimb(let prevSide) = previousIntent {
            if !engine.wallClimbSolver.isSeamlessWallExitTarget(intent) {
                clearTraversal()
                engine.clearEffect()
                engine.isUsingTraversalAbility = false
                engine.activePerchWindowID = nil
                engine.isStraightFall = false
                engine.isThrown = true
                engine.isFalling = true
                let pushVX: CGFloat = (prevSide == .left) ? 340 : -340
                engine.velocity = CGVector(dx: pushVX, dy: 240)
                engine.facingRight = pushVX >= 0
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                return true
            }
        }

        // Exiting mid-climb on a window side edge pushes cleanly away from the window edge
        if case .climbWindowToRooftop(_, let prevSide) = previousIntent,
           wasElevatedClimbingWindow,
           !engine.wallClimbSolver.isSeamlessWallExitTarget(intent) {
            clearTraversal()
            engine.clearEffect()
            engine.isUsingTraversalAbility = false
            engine.activePerchWindowID = nil
            engine.isStraightFall = false
            engine.isThrown = true
            engine.isFalling = true
            let pushVX: CGFloat = (prevSide == .left) ? -220 : 220
            engine.velocity = CGVector(dx: pushVX, dy: 160)
            engine.facingRight = pushVX >= 0
            engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            return true
        }

        // Exiting menuBarHangPlay kicks off left/right/down based on horizontal position
        if case .menuBarHangPlay(let hangX) = previousIntent {
            let isStillHangPlay: Bool
            if case .menuBarHangPlay = intent { isStillHangPlay = true } else { isStillHangPlay = false }
            let wasElevatedHang = (menuBarPlayPhase == .slingUp || menuBarPlayPhase == .hanging)
                || (engine.position.y > localFloorY + 20)
            if !isStillHangPlay && !isNotchIntent && intent != .stealthHide && intent != .fleeOffscreen && wasElevatedHang {
                clearTraversal()
                engine.clearEffect()
                engine.isUsingTraversalAbility = false
                engine.activePerchWindowID = nil
                engine.isStraightFall = false
                engine.isThrown = true
                engine.isFalling = true
                let hangScreen = layout.activeScreen(for: CGPoint(x: hangX, y: engine.position.y), in: world)
                let hangPlayable = hangScreen.playableFrame
                let clampedX = layout.clampX(hangX, in: hangScreen)
                let kickVX: CGFloat
                let kickVY: CGFloat
                if clampedX < hangPlayable.minX + hangPlayable.width * 0.35 {
                    kickVX = -460
                    kickVY = -100
                } else if clampedX > hangPlayable.maxX - hangPlayable.width * 0.35 {
                    kickVX = 460
                    kickVY = -100
                } else {
                    kickVX = engine.facingRight ? 150 : -150
                    kickVY = -140
                }
                engine.velocity = CGVector(dx: kickVX, dy: kickVY)
                engine.facingRight = kickVX >= 0
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                return true
            }
        }

        return false
    }

    // MARK: - Flee Offscreen & Peek Back In

    mutating func enterFleeOffscreen(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        fleeElapsed = 0
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
        let goLeft = engine.position.x < (span.minX + span.maxX) * 0.5
        fleeTargetX = goLeft
            ? span.minX - engine.characterSize * 0.85
            : span.maxX + engine.characterSize * 0.85
        engine.facingRight = !goLeft
        if ctx.usesElasticTether {
            armTraversal(
                duration: 0.18,
                anchor: CGPoint(x: fleeTargetX, y: engine.position.y + engine.characterSize * 0.45),
                origin: engine.centerPoint()
            )
        } else {
            clearTraversal()
            traversalOrigin = engine.centerPoint()
        }
    }

    mutating func stepFleeOffscreen(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        if engine.isHiddenOffscreen {
            engine.opacity = 0
            engine.clearEffect()
            return
        }

        fleeElapsed += dt
        let distance = abs(fleeTargetX - engine.position.x)
        let remainingWindow = max(0.08, 0.42 - fleeElapsed)
        let speed = min(max(distance / remainingWindow, 1200), 2900)
        let direction: CGFloat = fleeTargetX >= engine.position.x ? 1 : -1

        engine.facingRight = direction >= 0
        engine.isMoving = true
        engine.position.x += direction * speed * CGFloat(dt)
        engine.velocity = CGVector(dx: direction * speed, dy: 0)
        engine.strideDistance += abs(engine.velocity.dx) * CGFloat(dt)
        engine.verticalBounceOffset = abs(sin(engine.strideDistance * 0.08)) * 3.5

        if ctx.usesElasticTether && traversalArmRemaining > 0, let anchor = traversalAnchor {
            traversalArmRemaining = max(0, traversalArmRemaining - dt)
            engine.isUsingTraversalAbility = true
            engine.setEffect(kind: .tether, start: engine.shoulderPoint(), end: anchor, progress: 1.0)
        } else if ctx.usesTrailTraversal && fleeElapsed < 0.35 {
            engine.isUsingTraversalAbility = true
            engine.setEffect(kind: .tether, start: traversalOrigin, end: engine.centerPoint(), progress: 1.0)
        } else {
            engine.clearEffect()
        }

        let reachedLeft = direction < 0 && engine.position.x <= fleeTargetX
        let reachedRight = direction > 0 && engine.position.x >= fleeTargetX
        if reachedLeft || reachedRight || fleeElapsed >= 0.5 {
            engine.position.x = fleeTargetX
            engine.velocity = .zero
            engine.isMoving = false
            engine.isHiddenOffscreen = true
            engine.opacity = 0
            engine.verticalBounceOffset = 0
            engine.clearEffect()
        }
    }

    mutating func enterPeekBackIn(
        engine: PhysicsEngine,
        previousIntent: CompanionIntent?,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let notchScreen = ctx.world.allScreens.first(where: { $0.notchRect != nil }) ?? localScreen

        if let notch = notchScreen.notchRect {
            engine.anchorCatchPhase = .settledPeek
            notchPhaseElapsed = 0
            engine.position = CGPoint(
                x: notch.midX,
                y: max(notchScreen.playableFrame.minY, notch.minY - engine.characterSize * 0.45)
            )
        } else if engine.isHiddenOffscreen || engine.opacity < 0.5 || previousIntent == .fleeOffscreen || previousIntent == .stealthHide {
            engine.anchorCatchPhase = .none
            let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
            let spanMidX = (span.minX + span.maxX) * 0.5
            if engine.position.x <= spanMidX {
                let leftScreen = ctx.layout.activeScreen(for: CGPoint(x: span.minX + 1, y: engine.position.y), in: ctx.world)
                let floorY = ctx.layout.floorY(for: CGPoint(x: span.minX + 1, y: leftScreen.playableFrame.minY), in: leftScreen)
                engine.position = CGPoint(x: span.minX - engine.characterSize * 0.55, y: floorY)
                engine.facingRight = true
            } else {
                let rightScreen = ctx.layout.activeScreen(for: CGPoint(x: span.maxX - 1, y: engine.position.y), in: ctx.world)
                let floorY = ctx.layout.floorY(for: CGPoint(x: span.maxX - 1, y: rightScreen.playableFrame.minY), in: rightScreen)
                engine.position = CGPoint(x: span.maxX + engine.characterSize * 0.55, y: floorY)
                engine.facingRight = false
            }
        }
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.velocity = .zero
    }

    mutating func stepPeekBackIn(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let notchScreen = ctx.world.allScreens.first(where: { $0.notchRect != nil }) ?? localScreen
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        if let notch = notchScreen.notchRect {
            engine.anchorCatchPhase = .settledPeek
            let target = ctx.layout.notchPeekTarget(notch: notch, screen: notchScreen, metrics: ctx.poseMetrics)
            engine.springMove(toward: target, dt: dt)
            engine.isMoving = false
            engine.rotationRadians = sin(CGFloat(engine.intentElapsed) * 2.4) * 0.035
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            engine.verticalBounceOffset = 0
        } else {
            engine.anchorCatchPhase = .none
            let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
            let halfW = engine.characterSize * 0.5
            let fromLeft = engine.position.x <= (span.minX + span.maxX) * 0.5
            let peekX = fromLeft ? (span.minX + halfW + 18) : (span.maxX - halfW - 18)
            engine.facingRight = fromLeft
            let floorY = ctx.layout.floorY(for: CGPoint(x: peekX, y: localScreen.playableFrame.minY), in: localScreen)
            let target = CGPoint(x: peekX, y: floorY)
            engine.moveSmoothly(toward: target, speed: 420 * ctx.effectiveSpeedMultiplier, dt: dt)
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - 4-Phase Notch Catch & Flush Peek (.peekFromNotch)

    mutating func enterPeekFromNotch(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.velocity = .zero

        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let notchScreen = ctx.world.allScreens.first(where: { $0.notchRect != nil }) ?? localScreen

        if let notch = notchScreen.notchRect {
            if engine.anchorCatchPhase == .none {
                engine.anchorCatchPhase = .aimAndShoot
                notchPhaseElapsed = 0
                notchClimbStart = engine.position
                engine.facingRight = notch.midX >= engine.position.x
                engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
                engine.rotationRadians = 0
                if ctx.usesElasticTether {
                    let shoulder = engine.shoulderPoint()
                    engine.setEffect(kind: .tether, start: shoulder, end: shoulder, progress: 0)
                }
            }
            traversalArmRemaining = 0
            traversalAnchor = CGPoint(x: notch.midX, y: notch.minY)
            traversalOrigin = engine.centerPoint()
        } else {
            engine.anchorCatchPhase = .none
            let playable = localScreen.playableFrame
            let target = CGPoint(
                x: ctx.layout.clampX(playable.midX, in: localScreen),
                y: max(playable.minY, playable.maxY - engine.characterSize * 0.84)
            )
            if hypot(target.x - engine.position.x, target.y - engine.position.y) > 40 {
                armTraversal(duration: 0.30, anchor: CGPoint(x: target.x, y: playable.maxY), origin: engine.centerPoint())
            } else {
                clearTraversal()
            }
        }
    }

    mutating func stepPeekFromNotch(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        let screen = ctx.world.allScreens.first(where: { $0.notchRect != nil })
            ?? ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let playable = screen.playableFrame
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false

        if let notch = screen.notchRect {
            if engine.anchorCatchPhase == .none {
                engine.anchorCatchPhase = .aimAndShoot
                notchPhaseElapsed = 0
                notchClimbStart = engine.position
                engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
            }
            notchPhaseElapsed += dt
            let notchAnchor = CGPoint(x: notch.midX, y: notch.minY)

            switch engine.anchorCatchPhase {
            case .none:
                break

            case .aimAndShoot:
                engine.facingRight = notch.midX >= engine.position.x
                engine.velocity = .zero
                engine.isMoving = false
                engine.stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
                engine.rotationRadians = 0
                engine.verticalBounceOffset = 0
                if ctx.usesElasticTether {
                    engine.isUsingTraversalAbility = true
                    let shoulder = engine.shoulderPoint()
                    let progress = CGFloat(min(max(notchPhaseElapsed / 0.18, 0), 1))
                    let tip = engine.dynamicTetherEnd(from: shoulder, toward: notchAnchor, progress: progress)
                    engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: progress)
                } else {
                    engine.isUsingTraversalAbility = false
                    engine.clearEffect()
                }
                if notchPhaseElapsed >= 0.20 {
                    engine.anchorCatchPhase = .tensionPull
                    notchPhaseElapsed = 0
                    notchClimbStart = engine.position
                    engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                }

            case .tensionPull:
                let pullProgress = CGFloat(min(max(notchPhaseElapsed / 0.10, 0), 1))
                let dx = notchAnchor.x - notchClimbStart.x
                let dy = notchAnchor.y - notchClimbStart.y
                let dist = hypot(dx, dy)
                if dist > 1 {
                    let pullDist = min(14.0, dist * 0.08) * pullProgress
                    engine.position = CGPoint(
                        x: ctx.layout.clampX(notchClimbStart.x + (dx / dist) * pullDist, in: screen),
                        y: max(playable.minY, notchClimbStart.y + (dy / dist) * pullDist)
                    )
                }
                engine.facingRight = notch.midX >= engine.position.x
                engine.velocity = .zero
                engine.isMoving = false
                engine.stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                let tiltAngle = min(0.22, max(-0.22, -atan2(dx, max(1, dy)) * 0.35))
                engine.rotationRadians = tiltAngle * (0.4 + 0.6 * pullProgress)
                engine.verticalBounceOffset = 0
                if ctx.usesElasticTether {
                    engine.isUsingTraversalAbility = true
                    engine.setEffect(kind: .tether, start: engine.shoulderPoint(), end: notchAnchor, progress: 1.0)
                } else {
                    engine.isUsingTraversalAbility = false
                    engine.clearEffect()
                }
                if notchPhaseElapsed >= 0.10 {
                    engine.anchorCatchPhase = .travelClimb
                    notchPhaseElapsed = 0
                    notchClimbStart = engine.position
                }

            case .travelClimb:
                let climbDuration: TimeInterval = 0.34
                let rawT = min(1.0, CGFloat(notchPhaseElapsed / climbDuration))
                let easeT = engine.elasticEase(rawT)
                let climbTarget = CGPoint(
                    x: notch.midX,
                    y: max(playable.minY, notch.minY - engine.characterSize * 0.55)
                )
                let arcOffsetX = (climbTarget.x >= notchClimbStart.x ? -1.0 : 1.0)
                    * min(32.0, abs(climbTarget.x - notchClimbStart.x) * 0.14)
                let arcSin = sin(rawT * .pi)
                let prevPos = engine.position
                engine.position = CGPoint(
                    x: notchClimbStart.x + (climbTarget.x - notchClimbStart.x) * easeT + arcOffsetX * arcSin,
                    y: min(climbTarget.y, notchClimbStart.y + (climbTarget.y - notchClimbStart.y) * easeT + 20.0 * arcSin)
                )
                if dt > 0 {
                    engine.velocity = CGVector(
                        dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                        dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                    )
                }
                if abs(climbTarget.x - notchClimbStart.x) > 2 {
                    engine.facingRight = climbTarget.x >= notchClimbStart.x
                }
                engine.isMoving = true
                engine.stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.09, motionProfile: ctx.motionProfile)
                engine.rotationRadians = (engine.facingRight ? -0.08 : 0.08) * (1.0 - rawT)
                engine.verticalBounceOffset = 0

                let shoulder = engine.shoulderPoint()
                let nearNotch = hypot(notchAnchor.x - shoulder.x, notchAnchor.y - shoulder.y) < engine.characterSize * 0.65
                if ctx.usesElasticTether && rawT < 0.78 && !nearNotch {
                    engine.isUsingTraversalAbility = true
                    if rawT < 0.60 {
                        engine.setEffect(kind: .tether, start: shoulder, end: notchAnchor, progress: 1.0)
                    } else {
                        let retract = (rawT - 0.60) / 0.18
                        let tip = CGPoint(
                            x: notchAnchor.x + (shoulder.x - notchAnchor.x) * retract,
                            y: notchAnchor.y + (shoulder.y - notchAnchor.y) * retract
                        )
                        engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: 1.0 - retract)
                    }
                } else if ctx.usesTrailTraversal && rawT < 0.92 {
                    engine.isUsingTraversalAbility = true
                    let trailOrigin = CGPoint(x: notchClimbStart.x, y: notchClimbStart.y + engine.characterSize * 0.48)
                    engine.setEffect(kind: .tether, start: trailOrigin, end: engine.centerPoint(), progress: rawT)
                } else {
                    engine.isUsingTraversalAbility = false
                    engine.clearEffect()
                }

                if rawT >= 1.0 {
                    engine.anchorCatchPhase = .settledPeek
                    notchPhaseElapsed = 0
                    engine.isMoving = false
                    engine.isUsingTraversalAbility = false
                    engine.clearEffect()
                    engine.velocity = .zero
                    engine.triggerElasticSquash(targetX: 1.08, targetY: 0.92, motionProfile: ctx.motionProfile)
                }

            case .settledPeek:
                let target = ctx.layout.notchPeekTarget(notch: notch, screen: screen, metrics: ctx.poseMetrics)
                engine.springMove(toward: target, dt: dt)
                engine.isMoving = false
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
                engine.rotationRadians = sin(CGFloat(engine.intentElapsed) * 2.4) * 0.035
                engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
                engine.verticalBounceOffset = 0
            }
        } else {
            engine.anchorCatchPhase = .none
            let target = CGPoint(
                x: ctx.layout.clampX(playable.midX, in: screen),
                y: max(playable.minY, playable.maxY - engine.characterSize * 0.84)
            )
            let arrived = engine.moveSmoothly(toward: target, speed: PhysicsEngine.traversalSpeed, dt: dt)
            updateTraversalEffect(engine: engine, arrived: arrived, ctx: ctx)
            engine.rotationRadians = sin(CGFloat(engine.intentElapsed) * 2.4) * 0.035
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            engine.verticalBounceOffset = 0
        }
    }

    // MARK: - Menu Bar Alert Hang & Playful Hang

    mutating func enterMenuBarAlertHang(
        engine: PhysicsEngine,
        anchor: MenuBarAnchor,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        let anchorScreen = ctx.world.screen
        let target = ctx.layout.menuBarHangTarget(anchor: anchor, screen: anchorScreen, metrics: ctx.poseMetrics)
        if hypot(target.x - engine.position.x, target.y - engine.position.y) > 20,
           ctx.usesElasticTether || ctx.usesTrailTraversal || ctx.presentation.usesCharacterTraversal {
            armTraversal(
                duration: 0.36,
                anchor: CGPoint(x: target.x, y: anchorScreen.playableFrame.maxY),
                origin: engine.centerPoint()
            )
        } else {
            clearTraversal()
        }
    }

    mutating func stepMenuBarAlertHang(
        engine: PhysicsEngine,
        anchor: MenuBarAnchor,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let screen = ctx.world.screen
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false

        let target = ctx.layout.menuBarHangTarget(anchor: anchor, screen: screen, metrics: ctx.poseMetrics)
        let arrived = engine.moveSmoothly(toward: target, speed: PhysicsEngine.traversalSpeed, dt: dt)
        if arrived {
            // Strict zero extra tether while hanging
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            clearTraversal()
            engine.rotationRadians = sin(CGFloat(engine.intentElapsed) * 2.2) * 0.04
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        } else {
            updateTraversalEffect(engine: engine, arrived: false, ctx: ctx)
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    mutating func enterMenuBarHangPlay(
        engine: PhysicsEngine,
        x: CGFloat,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.velocity = .zero

        let hangScreen = ctx.layout.activeScreen(for: CGPoint(x: x, y: engine.position.y), in: ctx.world)
        menuBarPlayTarget = ctx.layout.menuBarHangTarget(x: x, screen: hangScreen, metrics: ctx.poseMetrics)
        menuBarPlayPhase = .aimCrouch
        menuBarPlayElapsed = 0
        menuBarPlayStart = engine.position
        engine.facingRight = menuBarPlayTarget.x >= engine.position.x
        engine.isCrouchingBeforeJump = true
        engine.isJumpingArc = false
        engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
    }

    mutating func stepMenuBarHangPlay(
        engine: PhysicsEngine,
        x: CGFloat,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let screen = ctx.layout.activeScreen(for: CGPoint(x: x, y: engine.position.y), in: ctx.world)
        let playable = screen.playableFrame
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false

        menuBarPlayTarget = ctx.layout.menuBarHangTarget(x: x, screen: screen, metrics: ctx.poseMetrics)
        let topAnchor = CGPoint(x: menuBarPlayTarget.x, y: playable.maxY)
        menuBarPlayElapsed += dt

        switch menuBarPlayPhase {
        case .aimCrouch:
            engine.isMenuBarPlayHanging = false
            engine.isCrouchingBeforeJump = true
            engine.isJumpingArc = false
            engine.facingRight = menuBarPlayTarget.x >= engine.position.x
            engine.velocity = .zero
            engine.isMoving = false
            engine.rotationRadians = 0
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)

            if ctx.usesElasticTether {
                engine.isUsingTraversalAbility = true
                let shoulder = engine.shoulderPoint()
                let progress = CGFloat(min(max(menuBarPlayElapsed / 0.18, 0), 1))
                let tip = engine.dynamicTetherEnd(from: shoulder, toward: topAnchor, progress: progress)
                engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: progress)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if menuBarPlayElapsed >= 0.20 {
                menuBarPlayPhase = .slingUp
                menuBarPlayElapsed = 0
                menuBarPlayStart = engine.position
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = true
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            }

        case .slingUp:
            engine.isMenuBarPlayHanging = false
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = true
            let duration: TimeInterval = 0.34
            let t = min(1.0, CGFloat(menuBarPlayElapsed / duration))
            let easeT = engine.elasticEase(t)
            let curveX = sin(t * .pi)
                * ((menuBarPlayTarget.x >= menuBarPlayStart.x ? -1.0 : 1.0)
                   * min(28.0, abs(menuBarPlayTarget.x - menuBarPlayStart.x) * 0.14))
            let prevPos = engine.position
            engine.position = CGPoint(
                x: ctx.layout.clampX(menuBarPlayStart.x + (menuBarPlayTarget.x - menuBarPlayStart.x) * easeT + curveX, in: screen),
                y: min(menuBarPlayTarget.y, menuBarPlayStart.y + (menuBarPlayTarget.y - menuBarPlayStart.y) * easeT)
            )
            if dt > 0 {
                engine.velocity = CGVector(
                    dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                    dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                )
            }
            if abs(menuBarPlayTarget.x - menuBarPlayStart.x) > 2 {
                engine.facingRight = menuBarPlayTarget.x >= menuBarPlayStart.x
            }
            engine.isMoving = true
            engine.stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            engine.rotationRadians = (engine.facingRight ? -0.06 : 0.06) * (1.0 - t)
            engine.verticalBounceOffset = 0

            let shoulder = engine.shoulderPoint()
            let nearTop = hypot(topAnchor.x - shoulder.x, topAnchor.y - shoulder.y) < engine.characterSize * 0.65
            if ctx.usesElasticTether && t < 0.78 && !nearTop {
                engine.isUsingTraversalAbility = true
                engine.setEffect(kind: .tether, start: shoulder, end: topAnchor, progress: 1.0 - t)
            } else if ctx.usesTrailTraversal && t < 0.90 {
                engine.isUsingTraversalAbility = true
                let trailOrigin = CGPoint(x: menuBarPlayStart.x, y: menuBarPlayStart.y + engine.characterSize * 0.48)
                engine.setEffect(kind: .tether, start: trailOrigin, end: engine.centerPoint(), progress: t)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if t >= 1.0 {
                engine.position = menuBarPlayTarget
                engine.velocity = .zero
                engine.isMoving = false
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = false
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
                menuBarPlayPhase = .hanging
                menuBarPlayElapsed = 0
                engine.isMenuBarPlayHanging = true
                engine.triggerElasticSquash(targetX: 1.09, targetY: 0.91, motionProfile: ctx.motionProfile)
            }

        case .hanging:
            // Strict guardrail: ZERO extra tether while hanging; clean damped pendulum swing!
            engine.position = menuBarPlayTarget
            engine.velocity = .zero
            engine.isMoving = false
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = false
            engine.isMenuBarPlayHanging = true
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            engine.verticalBounceOffset = 0
            let swingT = CGFloat(menuBarPlayElapsed)
            engine.rotationRadians = sin(swingT * 3.4) * 0.11 * exp(-swingT * 0.35) + sin(swingT * 1.8) * 0.04
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Search Bar Side-Hang (.perchOnSearchBar)

    mutating func enterSearchBarPerch(
        engine: PhysicsEngine,
        rect: CGRect,
        wasSearchBarPerch: Bool,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        let activeRect = ctx.world.searchBarFrame ?? rect
        let searchScreen = ctx.layout.activeScreen(for: CGPoint(x: activeRect.midX, y: activeRect.midY), in: ctx.world)
        let resolved = ctx.layout.searchBarSideTarget(for: activeRect, screen: searchScreen, metrics: ctx.poseMetrics)
        searchBarHangFacingRight = resolved.facingRight
        if !wasSearchBarPerch,
           hypot(resolved.point.x - engine.position.x, resolved.point.y - engine.position.y) > 28,
           ctx.usesElasticTether || ctx.usesTrailTraversal {
            armTraversal(duration: 0.30, anchor: resolved.point, origin: engine.centerPoint())
        } else {
            clearTraversal()
        }
    }

    mutating func stepSearchBarPerch(
        engine: PhysicsEngine,
        rect: CGRect,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false

        let searchScreen = ctx.layout.activeScreen(for: CGPoint(x: rect.midX, y: rect.midY), in: ctx.world)
        let resolved = ctx.layout.searchBarSideTarget(for: rect, screen: searchScreen, metrics: ctx.poseMetrics)
        searchBarHangFacingRight = resolved.facingRight
        let arrived = engine.moveSmoothly(toward: resolved.point, speed: PhysicsEngine.traversalSpeed, dt: dt)
        if arrived {
            engine.facingRight = searchBarHangFacingRight
            engine.isMoving = false
        }
        updateTraversalEffect(engine: engine, arrived: arrived, ctx: ctx)
    }

    // MARK: - Wall Jump Bounce & Wall Cling

    mutating func enterWallJumpBounce(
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
        parkourPhase = .aimCrouch
        parkourPhaseElapsed = 0
        parkourSlingStart = engine.position
        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        let wallScreen = ctx.layout.activeScreen(for: CGPoint(x: wallX, y: engine.position.y), in: ctx.world)
        let wallPlayable = wallScreen.playableFrame
        let wallY = max(wallPlayable.minY, min(wallPlayable.maxY - engine.characterSize, wallPlayable.minY + wallPlayable.height * 0.48))
        parkourWallTarget = CGPoint(x: wallX, y: wallY)
        engine.facingRight = (side == .right)
        engine.isCrouchingBeforeJump = true
        engine.isJumpingArc = false
        engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
    }

    mutating func stepWallJumpBounce(
        engine: PhysicsEngine,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
        let wallEdgeX = (side == .left) ? span.minX : span.maxX
        let wallScreen = ctx.layout.activeScreen(for: CGPoint(x: wallEdgeX, y: engine.position.y), in: ctx.world)
        let playable = wallScreen.playableFrame
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false

        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        parkourWallTarget.x = wallX

        let wallContact = CGPoint(
            x: wallEdgeX,
            y: max(playable.minY, min(playable.maxY - engine.characterSize, playable.minY + playable.height * 0.48))
        )
        parkourPhaseElapsed += dt

        switch parkourPhase {
        case .aimCrouch:
            engine.isCrouchingBeforeJump = true
            engine.isJumpingArc = false
            engine.facingRight = (side == .right)
            engine.velocity = .zero
            engine.isMoving = false
            engine.rotationRadians = 0
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)

            if ctx.usesElasticTether {
                engine.isUsingTraversalAbility = true
                let shoulder = engine.shoulderPoint()
                let progress = CGFloat(min(max(parkourPhaseElapsed / 0.18, 0), 1))
                let tip = engine.dynamicTetherEnd(from: shoulder, toward: wallContact, progress: progress)
                engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: progress)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if parkourPhaseElapsed >= 0.20 {
                parkourPhase = .slingToWall
                parkourPhaseElapsed = 0
                parkourSlingStart = engine.position
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = true
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            }

        case .slingToWall:
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = true
            let duration: TimeInterval = 0.30
            let t = min(1.0, CGFloat(parkourPhaseElapsed / duration))
            let easeT = engine.elasticEase(t)
            let arcY = sin(t * .pi) * 32.0
            let prevPos = engine.position
            let maxArcY = max(playable.minY, playable.maxY - engine.characterSize * 0.45)
            engine.position = CGPoint(
                x: parkourSlingStart.x + (parkourWallTarget.x - parkourSlingStart.x) * easeT,
                y: min(maxArcY, parkourSlingStart.y + (parkourWallTarget.y - parkourSlingStart.y) * easeT + arcY)
            )
            if dt > 0 {
                engine.velocity = CGVector(
                    dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                    dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                )
            }
            engine.facingRight = (side == .right)
            engine.isMoving = true
            engine.stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            engine.rotationRadians = (side == .right ? -0.10 : 0.10) * (1.0 - t * 0.4)
            engine.verticalBounceOffset = 0

            let shoulder = engine.shoulderPoint()
            let nearWall = hypot(wallContact.x - shoulder.x, wallContact.y - shoulder.y) < engine.characterSize * 0.65
            if ctx.usesElasticTether && t < 0.78 && !nearWall {
                engine.isUsingTraversalAbility = true
                engine.setEffect(kind: .tether, start: shoulder, end: wallContact, progress: 1.0 - t)
            } else if ctx.usesTrailTraversal && t < 0.90 {
                engine.isUsingTraversalAbility = true
                let trailOrigin = CGPoint(x: parkourSlingStart.x, y: parkourSlingStart.y + engine.characterSize * 0.48)
                engine.setEffect(kind: .tether, start: trailOrigin, end: engine.centerPoint(), progress: t)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if t >= 1.0 {
                engine.position = parkourWallTarget
                engine.isUsingTraversalAbility = false
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = false
                engine.clearEffect()
                engine.isMoving = false
                parkourPhase = .launched
                engine.triggerElasticSquash(targetX: 0.85, targetY: 1.16, motionProfile: ctx.motionProfile)
                engine.emitImpactBurst(at: CGPoint(x: wallEdgeX, y: engine.position.y + engine.characterSize * 0.45))
                engine.wallBonkRemaining = 0.09
                let launchDirX: CGFloat = (side == .left) ? 1 : -1
                let bouncePower: CGFloat = ctx.motionProfile.canWallBounce ? 1.0 : 0.45
                engine.velocity = CGVector(dx: launchDirX * 680 * bouncePower, dy: 460 * bouncePower)
                engine.facingRight = launchDirX >= 0
                engine.isThrown = true
                engine.isFalling = true
            }

        case .clinging, .launched:
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = false
            engine.groundSolver.keepGroundedOrOnPerch(engine: engine, ctx: ctx)
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    mutating func enterWallCling(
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
        parkourPhase = .aimCrouch
        parkourPhaseElapsed = 0
        parkourSlingStart = engine.position
        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        let wallScreen = ctx.layout.activeScreen(for: CGPoint(x: wallX, y: engine.position.y), in: ctx.world)
        let wallPlayable = wallScreen.playableFrame
        let wallY = max(wallPlayable.minY, min(wallPlayable.maxY - engine.characterSize, wallPlayable.minY + wallPlayable.height * 0.56))
        parkourWallTarget = CGPoint(x: wallX, y: wallY)
        engine.facingRight = (side == .right)
        engine.isCrouchingBeforeJump = true
        engine.isJumpingArc = false
        engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
    }

    mutating func stepWallCling(
        engine: PhysicsEngine,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
        let wallEdgeX = (side == .left) ? span.minX : span.maxX
        let wallScreen = ctx.layout.activeScreen(for: CGPoint(x: wallEdgeX, y: engine.position.y), in: ctx.world)
        let playable = wallScreen.playableFrame
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false

        let wallX = ctx.layout.wallFlushX(side: side, at: engine.position, metrics: ctx.poseMetrics, in: ctx.world)
        parkourWallTarget.x = wallX

        let wallContact = CGPoint(
            x: wallEdgeX,
            y: max(playable.minY, min(playable.maxY - engine.characterSize, playable.minY + playable.height * 0.56))
        )
        parkourPhaseElapsed += dt

        switch parkourPhase {
        case .aimCrouch:
            engine.isWallClinging = false
            engine.wallClingSide = nil
            engine.isCrouchingBeforeJump = true
            engine.isJumpingArc = false
            engine.facingRight = (side == .right)
            engine.velocity = .zero
            engine.isMoving = false
            engine.rotationRadians = 0
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)

            if ctx.usesElasticTether {
                engine.isUsingTraversalAbility = true
                let shoulder = engine.shoulderPoint()
                let progress = CGFloat(min(max(parkourPhaseElapsed / 0.18, 0), 1))
                let tip = engine.dynamicTetherEnd(from: shoulder, toward: wallContact, progress: progress)
                engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: progress)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if parkourPhaseElapsed >= 0.20 {
                parkourPhase = .slingToWall
                parkourPhaseElapsed = 0
                parkourSlingStart = engine.position
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = true
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            }

        case .slingToWall:
            engine.isWallClinging = false
            engine.wallClingSide = nil
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = true
            let duration: TimeInterval = 0.32
            let t = min(1.0, CGFloat(parkourPhaseElapsed / duration))
            let easeT = engine.elasticEase(t)
            let arcY = sin(t * .pi) * 28.0
            let prevPos = engine.position
            let maxArcY = max(playable.minY, playable.maxY - engine.characterSize * 0.45)
            engine.position = CGPoint(
                x: parkourSlingStart.x + (parkourWallTarget.x - parkourSlingStart.x) * easeT,
                y: min(maxArcY, parkourSlingStart.y + (parkourWallTarget.y - parkourSlingStart.y) * easeT + arcY)
            )
            if dt > 0 {
                engine.velocity = CGVector(
                    dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                    dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                )
            }
            engine.facingRight = (side == .right)
            engine.isMoving = true
            engine.stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            engine.rotationRadians = (side == .right ? -0.08 : 0.08) * (1.0 - t)
            engine.verticalBounceOffset = 0

            let shoulder = engine.shoulderPoint()
            let nearWall = hypot(wallContact.x - shoulder.x, wallContact.y - shoulder.y) < engine.characterSize * 0.65
            if ctx.usesElasticTether && t < 0.78 && !nearWall {
                engine.isUsingTraversalAbility = true
                engine.setEffect(kind: .tether, start: shoulder, end: wallContact, progress: 1.0 - t)
            } else if ctx.usesTrailTraversal && t < 0.90 {
                engine.isUsingTraversalAbility = true
                let trailOrigin = CGPoint(x: parkourSlingStart.x, y: parkourSlingStart.y + engine.characterSize * 0.48)
                engine.setEffect(kind: .tether, start: trailOrigin, end: engine.centerPoint(), progress: t)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if t >= 1.0 {
                let distSlung = hypot(parkourWallTarget.x - parkourSlingStart.x, parkourWallTarget.y - parkourSlingStart.y)
                engine.position = parkourWallTarget
                engine.velocity = .zero
                engine.isMoving = false
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = false
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
                parkourPhase = .clinging
                parkourPhaseElapsed = 0
                engine.isWallClinging = true
                engine.wallClingSide = side
                engine.facingRight = (side == .right)
                engine.triggerElasticSquash(targetX: 0.88, targetY: 1.12, motionProfile: ctx.motionProfile)
                if distSlung > 40 {
                    engine.emitImpactBurst(at: CGPoint(x: wallEdgeX, y: engine.position.y + engine.characterSize * 0.45))
                }
            }

        case .clinging:
            engine.position = parkourWallTarget
            engine.velocity = .zero
            engine.isMoving = false
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = false
            engine.isWallClinging = true
            engine.wallClingSide = side
            engine.facingRight = (side == .right)
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            engine.rotationRadians = 0
            engine.verticalBounceOffset = sin(CGFloat(engine.intentElapsed) * 3.5) * 2.5
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)

        case .launched:
            engine.isCrouchingBeforeJump = false
            engine.isJumpingArc = false
        }
    }

    // MARK: - Character-Ability Driven Behaviors (.teaseCursor, .signatureFlourish, .celebrateCleanup)

    mutating func enterTeaseCursor(
        engine: PhysicsEngine,
        target: CGPoint,
        ctx: PhysicsStepContext
    ) {
        engine.clearEffect()
        teaseWaveHopTriggered = false
        let center = CGPoint(x: engine.position.x, y: engine.position.y + engine.characterSize * 0.5)
        let dist = hypot(target.x - center.x, target.y - center.y)
        if dist < engine.characterSize * 1.05 && !engine.isFalling && engine.activePerchWindowID == nil {
            let preferredOffset: CGFloat = engine.position.x <= target.x ? -82 : 82
            let primaryHopX = ctx.layout.clampX(engine.position.x + preferredOffset, for: engine.position, in: ctx.world)
            let alternateHopX = ctx.layout.clampX(engine.position.x - preferredOffset, for: engine.position, in: ctx.world)
            let hopTargetX = abs(primaryHopX - engine.position.x) >= 48 ? primaryHopX : alternateHopX
            if abs(hopTargetX - engine.position.x) >= 48 {
                teaseBackHopActive = true
                teaseBackHopLanded = false
                teaseBackHopStart = engine.position
                teaseBackHopTargetX = hopTargetX
                engine.facingRight = target.x >= teaseBackHopTargetX
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            } else {
                teaseBackHopActive = false
            }
        } else {
            teaseBackHopActive = false
        }
    }

    mutating func stepTeaseCursor(
        engine: PhysicsEngine,
        target: CGPoint,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        if teaseBackHopActive && engine.intentElapsed < 0.20 {
            let p = CGFloat(min(max(engine.intentElapsed / 0.20, 0), 1))
            let easeP = engine.elasticEase(p)
            engine.position = CGPoint(
                x: teaseBackHopStart.x + (teaseBackHopTargetX - teaseBackHopStart.x) * easeP,
                y: teaseBackHopStart.y + sin(p * .pi) * 24.0
            )
            engine.isMoving = true
            engine.facingRight = target.x >= engine.position.x
            engine.verticalBounceOffset = 0
            engine.rotationRadians = (engine.facingRight ? 0.08 : -0.08) * sin(p * .pi)
            engine.stepScaleSpring(dt: dt, targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            engine.clearEffect()
            return
        }

        if teaseBackHopActive && !teaseBackHopLanded {
            teaseBackHopLanded = true
            engine.position = CGPoint(x: teaseBackHopTargetX, y: teaseBackHopStart.y)
            engine.velocity = .zero
            engine.isMoving = false
            engine.triggerElasticSquash(targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
        }

        if engine.isStraightFall && engine.isFalling {
            engine.groundSolver.stepStraightFall(engine: engine, allowWindowPerch: true, ctx: ctx)
        } else if engine.isFalling {
            engine.groundSolver.stepGravityDrop(engine: engine, allowWindowPerch: true, ctx: ctx)
        } else {
            engine.groundSolver.keepGroundedOrOnPerch(engine: engine, ctx: ctx)
        }

        let effectiveMouse = ctx.liveMouseLocation ?? ctx.world.mouseLocation
        let liveTarget = (effectiveMouse == .zero) ? target : effectiveMouse
        engine.facingRight = liveTarget.x >= engine.position.x

        switch ctx.abilityProfile.cursorTeaseStyle {
        case .tetherBoop:
            stepTetherBoop(engine: engine, target: liveTarget, ctx: ctx)

        case .quickStepPose:
            // Sharp martial stance & quick energetic hop — strictly ZERO tether!
            engine.clearEffect()
            let posePhase = engine.intentElapsed - (teaseBackHopActive ? 0.20 : 0.0)
            if posePhase < 0.16 {
                let p = CGFloat(min(max(posePhase / 0.16, 0), 1))
                engine.rotationRadians = (engine.facingRight ? 0.12 : -0.12) * p
                engine.stepScaleSpring(dt: dt, targetX: 1.08, targetY: 0.92, motionProfile: ctx.motionProfile)
            } else if posePhase < 0.50 {
                engine.rotationRadians = engine.facingRight ? -0.14 : 0.14
                engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07, motionProfile: ctx.motionProfile)
            } else {
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }

        case .playfulWave:
            // Cheerful mini hop & friendly wave sway — strictly ZERO tether!
            engine.clearEffect()
            let wavePhase = engine.intentElapsed - (teaseBackHopActive ? 0.20 : 0.0)
            if wavePhase >= 0.08 && !teaseWaveHopTriggered && !engine.isFalling && engine.activePerchWindowID == nil {
                teaseWaveHopTriggered = true
                engine.velocity.dy = 210
                engine.isFalling = true
                engine.triggerElasticSquash(targetX: 0.92, targetY: 1.09, motionProfile: ctx.motionProfile)
            }
            if wavePhase < 0.65 {
                engine.rotationRadians = sin(CGFloat(wavePhase) * 14.0) * 0.09
                engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            } else {
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }
        }
    }

    private func stepTetherBoop(
        engine: PhysicsEngine,
        target: CGPoint,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let shoulder = engine.shoulderPoint()
        let dx = target.x - shoulder.x
        let dy = target.y - shoulder.y
        let dist = hypot(dx, dy)
        let dirX: CGFloat = dist > 1 ? (dx / dist) : (engine.facingRight ? 1 : -1)
        let dirY: CGFloat = dist > 1 ? (dy / dist) : 0
        let maxReach = max(60, ctx.abilityProfile.maxTetherReach)
        let stopDist: CGFloat = max(28, min(max(dist - 12, dist * 0.85), maxReach))

        let windUpStart: TimeInterval = teaseBackHopActive ? 0.20 : 0.0
        let windUpEnd: TimeInterval = teaseBackHopActive ? 0.30 : 0.16
        let snapEnd: TimeInterval = teaseBackHopActive ? 0.58 : 0.44
        let recoilEnd: TimeInterval = teaseBackHopActive ? 0.88 : 0.76

        if engine.intentElapsed < windUpEnd {
            let windUpDur = max(windUpEnd - windUpStart, 0.01)
            let p = CGFloat(min(max((engine.intentElapsed - windUpStart) / windUpDur, 0), 1))
            let leanBackDir: CGFloat = engine.facingRight ? 1.0 : -1.0
            engine.rotationRadians = leanBackDir * 0.14 * p
            engine.scaleX = 1.0 - 0.05 * p
            engine.scaleY = 1.0 + 0.05 * p
            engine.verticalBounceOffset = 0
            engine.clearEffect()
        } else if engine.intentElapsed < snapEnd {
            let snapDur = max(snapEnd - windUpEnd, 0.01)
            let u = CGFloat(min(max((engine.intentElapsed - windUpEnd) / snapDur, 0), 1))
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
            let reach = min(stopDist * factor, maxReach * 1.12)
            let endPt = CGPoint(
                x: shoulder.x + dirX * reach + perpX * wave,
                y: shoulder.y + dirY * reach + perpY * wave
            )
            engine.setEffect(kind: .cursorInteract, start: shoulder, end: endPt, progress: u)
            engine.rotationRadians = (engine.facingRight ? -0.10 : 0.10) * (1.0 - u * 0.3)
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        } else if engine.intentElapsed < recoilEnd {
            let recoilDur = max(recoilEnd - snapEnd, 0.01)
            let r = CGFloat(min(max((engine.intentElapsed - snapEnd) / recoilDur, 0), 1))
            let recoil = max(0, (1.0 - r) * (1.0 + 0.18 * sin(r * .pi * 2.5)))
            let reach = stopDist * recoil
            let endPt = CGPoint(
                x: shoulder.x + dirX * reach,
                y: shoulder.y + dirY * reach
            )
            engine.setEffect(kind: .cursorInteract, start: shoulder, end: endPt, progress: 1.0 - r)
            engine.rotationRadians *= exp(-10.0 * CGFloat(dt))
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        } else {
            engine.clearEffect()
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    mutating func enterSignatureFlourish(
        engine: PhysicsEngine,
        wasOnPerch: Bool,
        localFloorY: CGFloat
    ) {
        engine.activePerchWindowID = nil
        clearTraversal()
        engine.clearEffect()
        flourishHopTriggered = false
        if engine.position.y > localFloorY + 2 && !engine.isHiddenOffscreen {
            if wasOnPerch {
                engine.beginStraightFall()
            } else {
                engine.isFalling = true
                engine.velocity.dy = min(engine.velocity.dy, -40)
            }
        }
    }

    mutating func stepSignatureFlourish(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        if engine.isStraightFall && engine.isFalling {
            engine.isFlourishing = false
            engine.clearEffect()
            engine.groundSolver.stepStraightFall(engine: engine, allowWindowPerch: false, ctx: ctx)
            return
        }

        if engine.isFalling {
            engine.groundSolver.stepGravityDrop(engine: engine, allowWindowPerch: false, ctx: ctx)
        } else {
            engine.groundSolver.keepGroundedOrOnPerch(engine: engine, ctx: ctx)
        }

        engine.isFlourishing = true

        if engine.isCursorAttentionBraking {
            engine.clearEffect()
            engine.isMoving = false
            if let targetX = engine.cursorAttentionTargetX, abs(targetX - engine.position.x) > 2 {
                engine.facingRight = targetX >= engine.position.x
            }
            let curiousTilt: CGFloat = engine.facingRight ? -0.06 : 0.06
            engine.rotationRadians += (curiousTilt - engine.rotationRadians) * (1.0 - exp(-12.0 * CGFloat(dt)))
            engine.verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            return
        }

        switch ctx.abilityProfile.flourishStyle {
        case .tetherStretch:
            if engine.intentElapsed < 0.18 {
                engine.clearEffect()
                engine.stepScaleSpring(dt: dt, targetX: 1.06, targetY: 0.93, motionProfile: ctx.motionProfile)
                engine.rotationRadians *= exp(-12.0 * CGFloat(dt))
            } else if engine.intentElapsed < 0.52 {
                let p = CGFloat(sin(((engine.intentElapsed - 0.18) / 0.34) * .pi))
                let shoulder = engine.shoulderPoint()
                let dir: CGFloat = engine.facingRight ? 1 : -1
                let tip = CGPoint(
                    x: shoulder.x + dir * engine.characterSize * 1.15 * p,
                    y: shoulder.y + engine.characterSize * 0.95 * p
                )
                engine.setEffect(kind: .flourish, start: shoulder, end: tip, progress: p)
                engine.stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.10, motionProfile: ctx.motionProfile)
                engine.rotationRadians = (engine.facingRight ? -0.07 : 0.07) * p
            } else {
                engine.clearEffect()
                if engine.intentElapsed >= 0.85 && !flourishHopTriggered && !engine.isFalling {
                    flourishHopTriggered = true
                    engine.velocity.dy = 290
                    engine.isFalling = true
                    engine.triggerElasticSquash(targetX: 0.89, targetY: 1.13, motionProfile: ctx.motionProfile)
                }
                if engine.isFalling {
                    engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.06, motionProfile: ctx.motionProfile)
                    engine.rotationRadians *= exp(-10.0 * CGFloat(dt))
                } else {
                    engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
                    engine.rotationRadians *= exp(-14.0 * CGFloat(dt))
                }
            }

        case .martialForm:
            // Crisp martial form stance + upward power hop — ZERO tether!
            engine.clearEffect()
            if engine.intentElapsed < 0.22 {
                engine.stepScaleSpring(dt: dt, targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
                engine.rotationRadians = engine.facingRight ? 0.08 : -0.08
            } else if engine.intentElapsed < 0.65 {
                if !flourishHopTriggered && !engine.isFalling {
                    flourishHopTriggered = true
                    engine.velocity.dy = 310
                    engine.isFalling = true
                    engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                }
                engine.rotationRadians = engine.facingRight ? -0.14 : 0.14
                engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07, motionProfile: ctx.motionProfile)
            } else {
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }

        case .cheerSpin:
            // Energetic celebratory spin hop — ZERO tether!
            engine.clearEffect()
            if engine.intentElapsed < 0.14 {
                engine.stepScaleSpring(dt: dt, targetX: 1.09, targetY: 0.91, motionProfile: ctx.motionProfile)
                engine.rotationRadians = 0
            } else if engine.intentElapsed < 0.62 {
                if !flourishHopTriggered && !engine.isFalling {
                    flourishHopTriggered = true
                    engine.velocity.dy = 330
                    engine.isFalling = true
                    engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
                }
                let u = CGFloat(min(max((engine.intentElapsed - 0.14) / 0.44, 0), 1))
                let spinDir: CGFloat = engine.facingRight ? -1.0 : 1.0
                engine.rotationRadians = spinDir * (.pi * 2.0) * engine.elasticEase(u)
                engine.stepScaleSpring(dt: dt, targetX: 0.95, targetY: 1.06, motionProfile: ctx.motionProfile)
            } else {
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }
        }
    }

    mutating func enterCelebrateCleanup(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        engine.activePerchWindowID = nil
        if ctx.abilityProfile.cleanupBurstStyle == .tetherStrike
            && (ctx.presentation.usesCharacterTraversal || ctx.presentation.effectCue == .cleanupBurst) {
            cleanupBurstRemaining = 0.38
        } else {
            cleanupBurstRemaining = 0
        }
        if !engine.isFalling && !engine.isHiddenOffscreen {
            engine.velocity.dy = max(engine.velocity.dy, 190)
            engine.isFalling = true
        }
    }

    mutating func stepCleanupBurstOverlay(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        guard cleanupBurstRemaining > 0 else { return }
        cleanupBurstRemaining = max(0, cleanupBurstRemaining - ctx.dt)
        if cleanupBurstRemaining > 0 && ctx.abilityProfile.cleanupBurstStyle == .tetherStrike {
            let shoulder = engine.shoulderPoint()
            let dir: CGFloat = engine.facingRight ? 1 : -1
            let reach = engine.characterSize * 1.45
            let endPt = CGPoint(x: shoulder.x + dir * reach, y: shoulder.y - engine.characterSize * 0.12)
            let progress = CGFloat(cleanupBurstRemaining / 0.38)
            engine.setEffect(kind: .cleanupBurst, start: shoulder, end: endPt, progress: progress)
        } else {
            engine.clearEffect()
        }
    }

    // MARK: - Shared Traversal Arm / Trail Helper

    mutating func updateTraversalEffect(
        engine: PhysicsEngine,
        arrived: Bool,
        ctx: PhysicsStepContext
    ) {
        if traversalArmRemaining > 0 {
            traversalArmRemaining = max(0, traversalArmRemaining - ctx.dt)
        }

        if arrived {
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            traversalAnchor = nil
            traversalArmRemaining = 0
            return
        }

        if ctx.usesElasticTether {
            let shoulder = engine.shoulderPoint()
            let nearAnchor = traversalAnchor.map {
                hypot($0.x - shoulder.x, $0.y - shoulder.y) < engine.characterSize * 0.65
            } ?? true
            if !nearAnchor, let anchor = traversalAnchor {
                engine.isUsingTraversalAbility = true
                engine.setEffect(kind: .tether, start: shoulder, end: anchor, progress: 1.0)
                return
            }
        } else if ctx.usesTrailTraversal {
            engine.isUsingTraversalAbility = true
            engine.setEffect(kind: .tether, start: traversalOrigin, end: engine.centerPoint(), progress: 1.0)
            return
        }

        engine.isUsingTraversalAbility = false
        engine.clearEffect()
    }
}
