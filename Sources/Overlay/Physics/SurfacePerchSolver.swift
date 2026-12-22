import Foundation
import CoreGraphics
import MacAndChibiCore

/// Solves window rooftop perching (crouch -> parabolic jump arc -> rooftop patrol),
/// live window-drag riding & rapid-shake fling-off, and window side-edge peeking.
@MainActor
internal struct SurfacePerchSolver {
    // Window perch jump arc state
    private var perchCrouchRemaining: TimeInterval = 0
    private var perchCrouchElapsed: TimeInterval = 0
    private var perchJumpStart: CGPoint = .zero
    private var perchJumpElapsed: TimeInterval = 0
    private var perchJumpDuration: TimeInterval = 0.36

    // Rooftop patrol state
    private var perchHasArrived: Bool = false
    private var perchPatrolWaitRemaining: TimeInterval = 2.6
    private var perchPatrolTargetX: CGFloat?

    // Window-drag riding & shake-off state
    private var lastTrackedWindowID: UInt32?
    private var lastTrackedWindowFrame: CGRect?
    private var lastWindowDragDirX: CGFloat = 0
    private var windowShakeReversals: Int = 0
    private var windowShakeDecayTimer: TimeInterval = 0

    // Side-edge peek launch trail origin
    private var edgePeekStartPoint: CGPoint = .zero

    mutating func resetForDrag() {
        lastTrackedWindowID = nil
        lastTrackedWindowFrame = nil
        lastWindowDragDirX = 0
        windowShakeReversals = 0
        windowShakeDecayTimer = 0
        perchHasArrived = false
        perchPatrolTargetX = nil
        perchCrouchRemaining = 0
        perchCrouchElapsed = 0
        perchJumpElapsed = 0
    }

    mutating func resetPatrol() {
        perchHasArrived = false
        perchPatrolTargetX = nil
    }

    mutating func markLandedOnWindow(_ windowID: UInt32?) {
        perchHasArrived = (windowID != nil)
        perchPatrolTargetX = nil
        if windowID != nil {
            perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
        }
    }

    // MARK: - Window Perch Entry & Step

    mutating func enterWindowPerch(
        engine: PhysicsEngine,
        targetWindow: WindowInfo,
        ctx: PhysicsStepContext
    ) {
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        let sameWindow = (engine.activePerchWindowID == targetWindow.windowID)
        if !sameWindow {
            perchHasArrived = false
            perchPatrolTargetX = nil
            perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
        } else {
            perchHasArrived = true
        }

        if !sameWindow,
           let liveWindow = ctx.world.windows.first(where: { $0.isTopEdgeVisible && $0.windowID == targetWindow.windowID }) {
            let winScreen = ctx.layout.activeScreen(
                for: CGPoint(x: liveWindow.appKitFrame.midX, y: liveWindow.appKitFrame.midY),
                in: ctx.world
            )
            if liveWindow.appKitFrame.maxY <= winScreen.playableFrame.maxY - 40 {
                let target = ctx.layout.windowPerchTarget(for: liveWindow, screen: winScreen)
                let dist = hypot(target.x - engine.position.x, target.y - engine.position.y)
                if dist > 24 {
                    perchCrouchRemaining = 0.12
                    perchCrouchElapsed = 0
                    perchJumpStart = engine.position
                    perchJumpElapsed = 0
                    perchJumpDuration = max(0.32, min(0.56, Double(dist) / 1400.0))
                    engine.isCrouchingBeforeJump = true
                    engine.isJumpingArc = false
                    engine.triggerElasticSquash(targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
                    engine.facingRight = target.x >= engine.position.x
                    if ctx.usesElasticTether {
                        engine.anchorSolver.armTraversal(duration: perchJumpDuration + 0.12, anchor: target, origin: engine.centerPoint())
                    }
                } else {
                    perchCrouchRemaining = 0
                    perchCrouchElapsed = 0
                    engine.isCrouchingBeforeJump = false
                    engine.isJumpingArc = false
                }
            }
        }
    }

    /// Returns `true` when window perch handled the frame, or `false` if the window vanished / became occluded.
    mutating func stepWindowPerch(
        engine: PhysicsEngine,
        targetWindow: WindowInfo,
        ctx: PhysicsStepContext
    ) -> Bool {
        let dt = ctx.dt
        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let localFloorY = ctx.layout.floorY(for: engine.position, in: localScreen)

        guard let baseWindow = ctx.world.windows.first(where: { $0.isTopEdgeVisible && $0.windowID == targetWindow.windowID }) else {
            if engine.activePerchWindowID == targetWindow.windowID || engine.position.y > localFloorY + 2 {
                dropFromLostPerch(engine: engine)
            }
            return false
        }

        var liveWindow = baseWindow
        if engine.activePerchWindowID == baseWindow.windowID, let liveFrame = ctx.livePerchedWindowFrame {
            let shiftX = liveFrame.origin.x - baseWindow.appKitFrame.origin.x
            liveWindow.appKitFrame = liveFrame
            if let sMin = liveWindow.visibleTopSpanMinX {
                liveWindow.visibleTopSpanMinX = sMin + shiftX
            }
            if let sMax = liveWindow.visibleTopSpanMaxX {
                liveWindow.visibleTopSpanMaxX = sMax + shiftX
            }
        }

        let winScreen = ctx.layout.activeScreen(
            for: CGPoint(x: liveWindow.appKitFrame.midX, y: liveWindow.appKitFrame.midY),
            in: ctx.world
        )
        let playable = winScreen.playableFrame
        guard liveWindow.appKitFrame.maxY <= playable.maxY - 40,
              liveWindow.appKitFrame.maxY >= playable.minY,
              liveWindow.appKitFrame.intersects(playable) else {
            if engine.activePerchWindowID == targetWindow.windowID || engine.position.y > localFloorY + 2 {
                dropFromLostPerch(engine: engine)
            }
            return false
        }

        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false
        engine.isStraightFall = false

        let target = ctx.layout.windowPerchTarget(for: liveWindow, screen: winScreen)

        // Phase 1: Crisp 0.12s crouch anticipation before jumping
        if engine.isCrouchingBeforeJump {
            engine.isRooftopPatrolling = false
            perchCrouchRemaining = max(0, perchCrouchRemaining - dt)
            perchCrouchElapsed += dt
            engine.facingRight = target.x >= engine.position.x
            engine.stepScaleSpring(dt: dt, targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
            engine.rotationRadians = 0
            engine.verticalBounceOffset = 0
            engine.velocity = .zero

            if ctx.usesElasticTether {
                engine.isUsingTraversalAbility = true
                let shoulder = engine.shoulderPoint()
                let progress = CGFloat(min(max(perchCrouchElapsed / 0.12, 0), 1))
                let tip = engine.dynamicTetherEnd(from: shoulder, toward: target, progress: progress)
                engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: progress)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if perchCrouchRemaining <= 0 {
                engine.isCrouchingBeforeJump = false
                engine.isJumpingArc = true
                perchJumpStart = engine.position
                perchJumpElapsed = 0
                engine.triggerElasticSquash(targetX: 0.92, targetY: 1.10, motionProfile: ctx.motionProfile)
            }
            return true
        }

        // Phase 2: Springy parabolic launch arc
        if engine.isJumpingArc {
            engine.isRooftopPatrolling = false
            perchJumpElapsed += dt
            let t = min(1.0, CGFloat(perchJumpElapsed / max(perchJumpDuration, 0.01)))
            let linearX = perchJumpStart.x + (target.x - perchJumpStart.x) * t
            let linearY = perchJumpStart.y + (target.y - perchJumpStart.y) * t
            let arcPeak = min(
                140.0,
                max(44.0, abs(target.y - perchJumpStart.y) * 0.32 + abs(target.x - perchJumpStart.x) * 0.14)
            )
            let parabola = 4.0 * t * (1.0 - t) * arcPeak
            let maxArcY = max(playable.minY, playable.maxY - engine.characterSize * 0.45)

            let prevPos = engine.position
            engine.position = CGPoint(x: linearX, y: min(linearY + parabola, maxArcY))
            if dt > 0 {
                engine.velocity = CGVector(
                    dx: (engine.position.x - prevPos.x) / CGFloat(dt),
                    dy: (engine.position.y - prevPos.y) / CGFloat(dt)
                )
            }
            if abs(target.x - perchJumpStart.x) > 2 {
                engine.facingRight = target.x >= perchJumpStart.x
            }
            engine.isMoving = true
            engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07, motionProfile: ctx.motionProfile)
            engine.rotationRadians = engine.facingRight ? -0.05 : 0.05
            engine.verticalBounceOffset = 0

            if ctx.usesElasticTether && t < 0.85 {
                engine.isUsingTraversalAbility = true
                engine.setEffect(kind: .tether, start: engine.shoulderPoint(), end: target, progress: 1.0 - t)
            } else if ctx.usesTrailTraversal && t < 0.92 {
                engine.isUsingTraversalAbility = true
                let trailOrigin = CGPoint(x: perchJumpStart.x, y: perchJumpStart.y + engine.characterSize * 0.48)
                engine.setEffect(kind: .tether, start: trailOrigin, end: engine.centerPoint(), progress: t)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if t >= 1.0 {
                engine.position = target
                engine.velocity = .zero
                engine.isMoving = false
                engine.isJumpingArc = false
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
                engine.anchorSolver.clearTraversal()
                engine.activePerchWindowID = liveWindow.windowID
                perchHasArrived = true
                perchPatrolTargetX = nil
                perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
                engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
                engine.rotationRadians = 0
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.14
            }
            return true
        }

        // Phase 3: Perched atop visible window + rooftop patrol
        engine.activePerchWindowID = liveWindow.windowID
        let liveTopY = ctx.layout.windowPerchY(for: liveWindow, screen: winScreen)

        if engine.isWindowDragRiding {
            engine.position.y = liveTopY
            engine.isRooftopPatrolling = false
            engine.isMoving = false
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            engine.stepScaleSpring(dt: dt, targetX: 1.07, targetY: 0.93, motionProfile: ctx.motionProfile)
            return true
        }

        if !perchHasArrived {
            let arrived = engine.moveSmoothly(toward: target, speed: PhysicsEngine.traversalSpeed, dt: dt)
            engine.anchorSolver.updateTraversalEffect(engine: engine, arrived: arrived, ctx: ctx)
            if arrived {
                perchHasArrived = true
                perchPatrolTargetX = nil
                perchPatrolWaitRemaining = TimeInterval.random(in: 2.2...3.8)
            }
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            return true
        }

        engine.anchorSolver.updateTraversalEffect(engine: engine, arrived: true, ctx: ctx)
        engine.position.y = liveTopY

        if engine.isCursorAttentionBraking {
            engine.isRooftopPatrolling = false
            engine.isMoving = false
            engine.velocity = .zero
            if let attentionX = engine.cursorAttentionTargetX, abs(attentionX - engine.position.x) > 2 {
                engine.facingRight = attentionX >= engine.position.x
            }
            let curiousTilt: CGFloat = engine.facingRight ? -0.06 : 0.06
            engine.rotationRadians += (curiousTilt - engine.rotationRadians) * (1.0 - exp(-12.0 * CGFloat(dt)))
            engine.verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            return true
        }

        let halfW = engine.characterSize * 0.5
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
            engine.position.x = min(max(engine.position.x, allowedMin), allowedMax)
        }

        if allowedMax - allowedMin >= max(110, engine.characterSize * 1.6) {
            if perchPatrolTargetX == nil {
                engine.isRooftopPatrolling = false
                engine.isMoving = false
                engine.velocity = .zero
                perchPatrolWaitRemaining = max(0, perchPatrolWaitRemaining - dt)
                if perchPatrolWaitRemaining <= 0 {
                    var ranges: [ClosedRange<CGFloat>] = []
                    if engine.position.x - 55 >= allowedMin {
                        ranges.append(allowedMin...(engine.position.x - 55))
                    }
                    if engine.position.x + 55 <= allowedMax {
                        ranges.append((engine.position.x + 55)...allowedMax)
                    }
                    if let range = ranges.randomElement() {
                        perchPatrolTargetX = CGFloat.random(in: range)
                    }
                }
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }

            if let rawPatrolX = perchPatrolTargetX {
                let patrolX = min(max(rawPatrolX, allowedMin), allowedMax)
                perchPatrolTargetX = patrolX
                let dx = patrolX - engine.position.x
                if abs(dx) <= 2.0 {
                    engine.position.x = patrolX
                    engine.position.y = liveTopY
                    engine.velocity = .zero
                    engine.isRooftopPatrolling = false
                    engine.isMoving = false
                    perchPatrolTargetX = nil
                    perchPatrolWaitRemaining = 2.4
                    engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
                } else {
                    let patrolSpeed = PhysicsEngine.strollSpeed * ctx.effectiveSpeedMultiplier
                    let stepX = min(abs(dx), patrolSpeed * CGFloat(dt))
                    let dir: CGFloat = dx >= 0 ? 1 : -1
                    engine.position.x += dir * stepX
                    engine.position.y = liveTopY
                    engine.facingRight = dir >= 0
                    engine.velocity = CGVector(dx: dir * patrolSpeed, dy: 0)
                    engine.isRooftopPatrolling = true
                    engine.isMoving = true
                    engine.strideDistance += stepX
                    engine.verticalBounceOffset = abs(sin(engine.strideDistance * 0.08)) * 2.5
                    let targetLean: CGFloat = dir >= 0 ? -0.025 : 0.025
                    engine.rotationRadians += (targetLean - engine.rotationRadians) * (1.0 - exp(-12.0 * CGFloat(dt)))
                    engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
                }
            }
        } else {
            engine.isRooftopPatrolling = false
            engine.isMoving = false
            perchPatrolTargetX = nil
            engine.velocity = .zero
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }

        return true
    }

    // MARK: - Window Side-Edge Peek

    mutating func enterWindowEdgePeek(
        engine: PhysicsEngine,
        window: WindowInfo,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        perchHasArrived = false
        perchPatrolTargetX = nil
        engine.isFalling = false
        engine.isStraightFall = false
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.velocity = .zero
        edgePeekStartPoint = engine.centerPoint()

        let liveWindow = ctx.world.windows.first(where: { $0.windowID == window.windowID }) ?? window
        let target = ctx.layout.windowSideEdgeTarget(for: liveWindow, side: side, metrics: ctx.poseMetrics, in: ctx.world)
        engine.facingRight = target.x >= engine.position.x
        if hypot(target.x - engine.position.x, target.y - engine.position.y) > 4,
           ctx.usesElasticTether {
            engine.anchorSolver.armTraversal(duration: 0.36, anchor: target, origin: edgePeekStartPoint)
        } else {
            engine.anchorSolver.clearTraversal()
        }
    }

    mutating func stepWindowEdgePeek(
        engine: PhysicsEngine,
        window: WindowInfo,
        side: ScreenSide,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        guard let liveWindow = ctx.world.windows.first(where: {
            $0.windowID == window.windowID && (side == .left ? $0.isLeftEdgeVisible : $0.isRightEdgeVisible)
        }) else {
            engine.isWindowEdgePeeking = false
            engine.windowEdgePeekSide = nil
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
            let localFloorY = ctx.layout.floorY(for: engine.position, in: localScreen)
            if engine.isFalling || engine.position.y > localFloorY + 2 {
                if !engine.isStraightFall {
                    engine.beginStraightFall()
                }
                engine.groundSolver.stepStraightFall(engine: engine, allowWindowPerch: false, ctx: ctx)
            } else {
                engine.groundSolver.keepGroundedOrOnPerch(engine: engine, ctx: ctx)
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }
            return
        }

        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isFalling = false
        engine.isStraightFall = false

        let target = ctx.layout.windowSideEdgeTarget(for: liveWindow, side: side, metrics: ctx.poseMetrics, in: ctx.world)
        let dist = hypot(target.x - engine.position.x, target.y - engine.position.y)

        if !engine.isWindowEdgePeeking && dist > 4.0 {
            let arrived = engine.moveSmoothly(toward: target, speed: PhysicsEngine.traversalSpeed, dt: dt)
            if ctx.usesElasticTether {
                engine.isUsingTraversalAbility = true
                let shoulder = engine.shoulderPoint()
                let progress = CGFloat(min(max(engine.intentElapsed / 0.16, 0), 1))
                let tip = engine.dynamicTetherEnd(from: shoulder, toward: target, progress: progress)
                engine.setEffect(kind: .tether, start: shoulder, end: tip, progress: progress)
            } else if ctx.usesTrailTraversal {
                engine.isUsingTraversalAbility = true
                engine.setEffect(kind: .tether, start: edgePeekStartPoint, end: engine.centerPoint(), progress: 1.0)
            } else {
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
            }

            if arrived || hypot(target.x - engine.position.x, target.y - engine.position.y) <= 4.0 {
                engine.position = target
                engine.velocity = .zero
                engine.isMoving = false
                engine.isWindowEdgePeeking = true
                engine.windowEdgePeekSide = side
                engine.facingRight = (side == .left)
                engine.isUsingTraversalAbility = false
                engine.clearEffect()
                engine.triggerElasticSquash(targetX: 1.08, targetY: 0.92, motionProfile: ctx.motionProfile)
            } else {
                engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.06, motionProfile: ctx.motionProfile)
                engine.rotationRadians = engine.facingRight ? -0.06 : 0.06
                engine.verticalBounceOffset = 0
            }
        } else {
            engine.position = target
            engine.velocity = .zero
            engine.isMoving = false
            engine.isWindowEdgePeeking = true
            engine.windowEdgePeekSide = side
            engine.facingRight = (side == .left)
            engine.isUsingTraversalAbility = false
            engine.clearEffect()
            engine.rotationRadians = sin(CGFloat(engine.intentElapsed) * 2.8) * 0.05
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Window-Drag Riding & Rapid Shake-Off

    mutating func updateWindowDragRiding(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        if windowShakeDecayTimer > 0 {
            windowShakeDecayTimer = max(0, windowShakeDecayTimer - dt)
            if windowShakeDecayTimer == 0 {
                windowShakeReversals = 0
                lastWindowDragDirX = 0
            }
        }

        guard let perchID = engine.activePerchWindowID else {
            lastTrackedWindowID = nil
            lastTrackedWindowFrame = nil
            engine.isWindowDragRiding = false
            return
        }

        let currentFrame = ctx.livePerchedWindowFrame
            ?? ctx.world.windows.first(where: { $0.windowID == perchID })?.appKitFrame

        var didShakeOff = false
        engine.isWindowDragRiding = false

        if lastTrackedWindowID == perchID,
           let prevFrame = lastTrackedWindowFrame,
           let liveFrame = currentFrame {
            let dx = liveFrame.origin.x - prevFrame.origin.x
            let dy = liveFrame.origin.y - prevFrame.origin.y

            if abs(dx) > 0.4 || abs(dy) > 0.4 {
                engine.position.x += dx
                engine.position.y += dy
                if let patrolX = perchPatrolTargetX {
                    perchPatrolTargetX = patrolX + dx
                }

                let moveDT = max(dt, 1.0 / 60.0)
                let winVX = dx / CGFloat(moveDT)
                let winVY = dy / CGFloat(moveDT)
                let winSpeed = hypot(winVX, winVY)

                engine.isWindowDragRiding = true
                engine.rotationRadians = min(max(-winVX * 0.00032, -0.26), 0.26)
                engine.triggerElasticSquash(targetX: 1.07, targetY: 0.93, motionProfile: ctx.motionProfile)

                if abs(dx) >= 8 {
                    let dirX: CGFloat = dx > 0 ? 1 : -1
                    if lastWindowDragDirX != 0 && dirX != lastWindowDragDirX {
                        windowShakeReversals += 1
                    }
                    lastWindowDragDirX = dirX
                    windowShakeDecayTimer = 0.65
                }

                if windowShakeReversals >= 3 || winSpeed >= 1350 {
                    engine.activePerchWindowID = nil
                    lastTrackedWindowID = nil
                    lastTrackedWindowFrame = nil
                    engine.isWindowDragRiding = false
                    windowShakeReversals = 0
                    lastWindowDragDirX = 0
                    perchHasArrived = false
                    perchPatrolTargetX = nil
                    engine.isRooftopPatrolling = false

                    engine.isThrown = true
                    engine.isFalling = true
                    engine.isStraightFall = false
                    engine.velocity = CGVector(
                        dx: min(max(winVX * 0.55, -900), 900),
                        dy: max(320, min(680, abs(winVX) * 0.30 + max(0, winVY * 0.4)))
                    )
                    if abs(engine.velocity.dx) > 20 {
                        engine.facingRight = engine.velocity.dx >= 0
                    }
                    engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: engine.position.y + engine.characterSize * 0.4))
                    engine.triggerElasticSquash(targetX: 0.88, targetY: 1.14, motionProfile: ctx.motionProfile)
                    didShakeOff = true
                }
            }
        }

        if !didShakeOff {
            lastTrackedWindowID = engine.activePerchWindowID
            lastTrackedWindowFrame = currentFrame
        }
    }

    private mutating func dropFromLostPerch(engine: PhysicsEngine) {
        engine.activePerchWindowID = nil
        perchHasArrived = false
        perchPatrolTargetX = nil
        engine.isRooftopPatrolling = false
        engine.isCrouchingBeforeJump = false
        engine.isJumpingArc = false
        engine.beginStraightFall()
    }
}
