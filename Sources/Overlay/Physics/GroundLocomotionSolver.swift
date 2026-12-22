import Foundation
import CoreGraphics
import MacAndChibiCore

/// Solves grounded locomotion (stroll/walk/sprint), acrobatic hops, cursor dodge & follow,
/// environmental reactions (braceWind, recoverBreath, selfRecharge, quietCallMode),
/// smooth hopping onto rising auto-hide Dock lips (S33), and vertical drops.
@MainActor
internal struct GroundLocomotionSolver {
    private enum AcrobaticHopPhase {
        case crouching
        case airborne
        case settled
    }

    private var hopPhase: AcrobaticHopPhase = .crouching
    private var hopCrouchElapsed: TimeInterval = 0
    private var dodgeCursorTargetX: CGFloat?
    private var phoneCatchHopTriggered: Bool = false

    // Rising auto-hide Dock (S33) smooth lip-hop state
    private var isDockHopActive: Bool = false
    private var dockHopElapsed: TimeInterval = 0
    private var dockHopStartY: CGFloat = 0
    private var dockHopTargetY: CGFloat = 0
    private static let dockHopDuration: TimeInterval = 0.18

    mutating func resetForDrag() {
        hopPhase = .crouching
        hopCrouchElapsed = 0
        dodgeCursorTargetX = nil
        phoneCatchHopTriggered = false
        isDockHopActive = false
        dockHopElapsed = 0
    }

    // MARK: - Intent Entry Helpers

    mutating func enterAcrobaticHop(
        engine: PhysicsEngine,
        wasOnPerch: Bool,
        localFloorY: CGFloat
    ) {
        engine.activePerchWindowID = nil
        engine.anchorSolver.clearTraversal()
        engine.clearEffect()
        hopPhase = .crouching
        hopCrouchElapsed = 0
        if engine.position.y > localFloorY + 2 && !engine.isHiddenOffscreen {
            if wasOnPerch {
                engine.beginStraightFall()
            } else {
                engine.isFalling = true
                engine.velocity.dy = min(engine.velocity.dy, -40)
            }
        }
    }

    mutating func enterDodgeCursor(
        engine: PhysicsEngine,
        cursor: CGPoint,
        ctx: PhysicsStepContext
    ) {
        engine.activePerchWindowID = nil
        engine.surfacePerchSolver.resetPatrol()
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isDodgingCursor = true
        dodgeCursorTargetX = cursor.x

        let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
        let halfW = engine.characterSize * 0.5
        let minX = span.minX + halfW
        let maxX = span.maxX - halfW
        var dir: CGFloat = engine.position.x >= cursor.x ? 1 : -1
        if dir < 0 && (engine.position.x - minX) < 110 {
            dir = 1
        } else if dir > 0 && (maxX - engine.position.x) < 110 {
            dir = -1
        }
        let speedScale = ctx.effectiveSpeedMultiplier
        engine.velocity = CGVector(dx: dir * 290 * speedScale, dy: 320)
        engine.isFalling = true
        engine.isStraightFall = false
        engine.facingRight = dir >= 0
        engine.triggerElasticSquash(targetX: 0.88, targetY: 1.14, motionProfile: ctx.motionProfile)
    }

    mutating func enterRemoteClipboardCatch(engine: PhysicsEngine, localFloorY: CGFloat) {
        phoneCatchHopTriggered = false
        if engine.activePerchWindowID == nil && engine.position.y > localFloorY + 2 && !engine.isHiddenOffscreen {
            engine.isFalling = true
            engine.velocity.dy = min(engine.velocity.dy, -40)
        }
    }

    // MARK: - Walk / Stroll / Sprint

    mutating func stepWalk(
        engine: PhysicsEngine,
        targetX rawTargetX: CGFloat,
        baseSpeed: CGFloat,
        leanAngle: CGFloat,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let speed = baseSpeed * ctx.effectiveSpeedMultiplier
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        if engine.isCursorAttentionBraking {
            let prevVX = engine.velocity.dx
            engine.velocity.dx *= exp(-18.0 * CGFloat(dt))
            if abs(engine.velocity.dx) < 2 { engine.velocity.dx = 0 }
            engine.position.x = ctx.layout.clampX(
                engine.position.x + engine.velocity.dx * CGFloat(dt),
                for: engine.position,
                in: ctx.world
            )
            let updatedScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
            let updatedFloorY = ctx.layout.floorY(for: engine.position, in: updatedScreen)
            engine.isMoving = abs(engine.velocity.dx) > 12

            if let targetX = engine.cursorAttentionTargetX, abs(targetX - engine.position.x) > 2 {
                engine.facingRight = targetX >= engine.position.x
            }

            let slideFactor = min(1.0, abs(engine.velocity.dx) / 140.0)
            let slideDir: CGFloat = (engine.velocity.dx != 0 ? (engine.velocity.dx >= 0 ? 1 : -1) : (prevVX >= 0 ? 1 : -1))
            let targetLean = engine.isMoving ? (slideDir * 0.08 * slideFactor) : 0
            let blend = 1.0 - exp(-16.0 * CGFloat(dt))
            engine.rotationRadians += (targetLean - engine.rotationRadians) * blend
            engine.verticalBounceOffset *= exp(-16.0 * CGFloat(dt))

            settleVerticalOntoFloor(engine: engine, floorY: updatedFloorY, ctx: ctx)
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            return
        }

        let clampedTargetX = ctx.layout.clampX(rawTargetX, for: engine.position, in: ctx.world)
        let dx = clampedTargetX - engine.position.x

        if abs(dx) > 2.0 {
            let stepX = min(abs(dx), speed * CGFloat(dt))
            let dir: CGFloat = dx >= 0 ? 1 : -1
            engine.position.x += dir * stepX
            engine.facingRight = dir >= 0
            engine.velocity.dx = dir * speed
            engine.isMoving = true
            engine.strideDistance += stepX
            engine.verticalBounceOffset = abs(sin(engine.strideDistance * 0.08)) * 3.5
            let targetLean = dir >= 0 ? -leanAngle : leanAngle
            let blend = 1.0 - exp(-12.0 * CGFloat(dt))
            engine.rotationRadians += (targetLean - engine.rotationRadians) * blend
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        } else {
            engine.position.x = clampedTargetX
            engine.velocity.dx = 0
            engine.isMoving = false
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }

        let postScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let postFloorY = ctx.layout.floorY(for: engine.position, in: postScreen)
        settleVerticalOntoFloor(engine: engine, floorY: postFloorY, ctx: ctx)
    }

    // MARK: - Acrobatic Hop

    mutating func stepAcrobaticHop(
        engine: PhysicsEngine,
        targetX rawTargetX: CGFloat,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let floorY = ctx.layout.floorY(for: engine.position, in: localScreen)
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        let clampedTargetX = ctx.layout.clampX(rawTargetX, for: engine.position, in: ctx.world)

        if engine.isCursorAttentionBraking {
            engine.isHopCrouching = false
            let prevVX = engine.velocity.dx
            engine.velocity.dx *= exp(-18.0 * CGFloat(dt))
            if abs(engine.velocity.dx) < 2 { engine.velocity.dx = 0 }
            engine.position.x = ctx.layout.clampX(
                engine.position.x + engine.velocity.dx * CGFloat(dt),
                for: engine.position,
                in: ctx.world
            )
            let updatedScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
            let updatedFloorY = ctx.layout.floorY(for: engine.position, in: updatedScreen)

            if let attnX = engine.cursorAttentionTargetX, abs(attnX - engine.position.x) > 2 {
                engine.facingRight = attnX >= engine.position.x
            }

            if engine.isFalling || engine.position.y > updatedFloorY + 0.5 {
                engine.isHopAirborne = true
                engine.velocity.dy -= ctx.effectiveGravity * CGFloat(dt)
                engine.position.y += engine.velocity.dy * CGFloat(dt)
                if engine.position.y <= updatedFloorY {
                    let impactSpeed = abs(engine.velocity.dy)
                    engine.position.y = updatedFloorY
                    engine.velocity.dy = 0
                    engine.isFalling = false
                    engine.isStraightFall = false
                    engine.isHopAirborne = false
                    engine.triggerElasticSquash(targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
                    if impactSpeed >= 220 {
                        engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: updatedFloorY + 4))
                    }
                }
            } else {
                engine.position.y = updatedFloorY
                engine.velocity.dy = 0
                engine.isFalling = false
                engine.isStraightFall = false
                engine.isHopAirborne = false
            }

            engine.isMoving = abs(engine.velocity.dx) > 12
            let slideFactor = min(1.0, abs(engine.velocity.dx) / 140.0)
            let slideDir: CGFloat = (engine.velocity.dx != 0 ? (engine.velocity.dx >= 0 ? 1 : -1) : (prevVX >= 0 ? 1 : -1))
            let targetLean = engine.isMoving ? (slideDir * 0.08 * slideFactor) : 0
            engine.rotationRadians += (targetLean - engine.rotationRadians) * (1.0 - exp(-16.0 * CGFloat(dt)))
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            return
        }

        if engine.isStraightFall && engine.isFalling {
            engine.isHopCrouching = false
            engine.isHopAirborne = false
            stepStraightFall(engine: engine, allowWindowPerch: false, ctx: ctx)
            return
        }

        if engine.isFalling && hopPhase != .airborne {
            engine.isHopCrouching = false
            engine.isHopAirborne = false
            stepGravityDrop(engine: engine, allowWindowPerch: false, ctx: ctx)
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            return
        }

        switch hopPhase {
        case .crouching:
            if abs(clampedTargetX - engine.position.x) <= 28 {
                hopPhase = .settled
                engine.isHopCrouching = false
                engine.isHopAirborne = false
                engine.isMoving = false
                engine.velocity = .zero
                engine.position.y = floorY
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
                return
            }

            hopCrouchElapsed += dt
            engine.facingRight = clampedTargetX >= engine.position.x
            engine.isHopCrouching = true
            engine.isHopAirborne = false
            engine.isMoving = false
            engine.velocity = .zero
            engine.position.y = floorY
            engine.rotationRadians = 0
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)

            if hopCrouchElapsed >= 0.11 {
                let dir: CGFloat = clampedTargetX >= engine.position.x ? 1 : -1
                hopPhase = .airborne
                engine.isHopCrouching = false
                engine.isHopAirborne = true
                engine.isMoving = true
                engine.isFalling = true
                let speedScale = ctx.effectiveSpeedMultiplier
                engine.velocity = CGVector(dx: dir * 245 * speedScale, dy: 410)
                engine.facingRight = dir >= 0
                engine.triggerElasticSquash(targetX: 0.90, targetY: 1.12, motionProfile: ctx.motionProfile)
            }

        case .airborne:
            engine.isHopCrouching = false
            engine.isHopAirborne = true
            engine.isMoving = true
            engine.velocity.dy -= ctx.effectiveGravity * CGFloat(dt)
            engine.position.x = ctx.layout.clampX(
                engine.position.x + engine.velocity.dx * CGFloat(dt),
                for: engine.position,
                in: ctx.world
            )
            engine.position.y += engine.velocity.dy * CGFloat(dt)
            let postScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
            let postHopFloorY = ctx.layout.floorY(for: engine.position, in: postScreen)
            engine.strideDistance += abs(engine.velocity.dx) * CGFloat(dt)
            engine.rotationRadians = engine.facingRight ? -0.06 : 0.06
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 0.94, targetY: 1.07, motionProfile: ctx.motionProfile)

            if engine.position.y <= postHopFloorY {
                let impactSpeed = abs(engine.velocity.dy)
                engine.position.y = postHopFloorY
                engine.velocity = .zero
                engine.isFalling = false
                engine.isHopAirborne = false
                engine.triggerElasticSquash(targetX: 1.14, targetY: 0.87, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.12
                engine.landingDustRemaining = 0.08
                if impactSpeed >= 220 {
                    engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: postHopFloorY + 4))
                }
                if abs(clampedTargetX - engine.position.x) > 28 {
                    hopPhase = .crouching
                    hopCrouchElapsed = 0
                } else {
                    hopPhase = .settled
                    engine.isMoving = false
                }
            }

        case .settled:
            engine.isHopCrouching = false
            engine.isHopAirborne = false
            engine.isMoving = false
            engine.velocity = .zero
            engine.position.y = floorY
            if abs(clampedTargetX - engine.position.x) > 28 {
                hopPhase = .crouching
                hopCrouchElapsed = 0
            } else {
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }
        }
    }

    // MARK: - Cursor Dodge

    mutating func stepDodgeCursor(
        engine: PhysicsEngine,
        awayFrom cursor: CGPoint,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isDodgingCursor = true

        if engine.isFalling {
            let prevY = engine.position.y
            let landing = engine.throwSolver.landingSurface(
                engine: engine,
                at: engine.position,
                prevY: prevY,
                world: ctx.world,
                layout: ctx.layout,
                allowWindowPerch: true,
                visibleOnly: true
            )
            engine.velocity.dy -= ctx.effectiveGravity * CGFloat(dt)
            engine.position.x = ctx.layout.clampX(
                engine.position.x + engine.velocity.dx * CGFloat(dt),
                for: engine.position,
                in: ctx.world
            )
            engine.position.y += engine.velocity.dy * CGFloat(dt)
            engine.isMoving = true
            engine.strideDistance += abs(engine.velocity.dx) * CGFloat(dt)
            engine.rotationRadians = engine.facingRight ? -0.08 : 0.08
            engine.verticalBounceOffset = 0
            engine.stepScaleSpring(dt: dt, targetX: 0.92, targetY: 1.10, motionProfile: ctx.motionProfile)

            if engine.position.y <= landing.y {
                let impactSpeed = abs(engine.velocity.dy)
                engine.position.y = landing.y
                engine.velocity = .zero
                engine.isFalling = false
                engine.isStraightFall = false
                engine.isMoving = false
                engine.activePerchWindowID = landing.windowID
                engine.surfacePerchSolver.markLandedOnWindow(landing.windowID)
                engine.facingRight = (dodgeCursorTargetX ?? cursor.x) >= engine.position.x
                engine.triggerElasticSquash(targetX: 1.14, targetY: 0.86, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.14
                if landing.windowID == nil {
                    engine.landingDustRemaining = 0.08
                }
                if impactSpeed >= 220 {
                    engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: landing.y + 4))
                }
            }
        } else {
            keepGroundedOrOnPerch(engine: engine, ctx: ctx)
            engine.facingRight = (dodgeCursorTargetX ?? cursor.x) >= engine.position.x
            engine.isMoving = false
            engine.velocity = .zero
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Environmental Reactions (Brace Wind, Recover Breath, Self-Recharge, Quiet Call Mode)

    mutating func stepBraceWind(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isBracingWind = true

        if engine.isStraightFall && engine.isFalling {
            stepStraightFall(engine: engine, allowWindowPerch: true, ctx: ctx)
        } else if engine.isFalling {
            stepGravityDrop(engine: engine, allowWindowPerch: true, ctx: ctx)
        } else {
            keepGroundedOrOnPerch(engine: engine, ctx: ctx)
        }

        let leanSign: CGFloat = engine.facingRight ? -1.0 : 1.0
        let flutter = sin(CGFloat(engine.intentElapsed) * 20.0) * 0.025
        let targetLean = leanSign * 0.13 + flutter
        engine.rotationRadians += (targetLean - engine.rotationRadians) * (1.0 - exp(-14.0 * CGFloat(dt)))
        engine.verticalBounceOffset = 0
        engine.stepScaleSpring(dt: dt, targetX: 1.06, targetY: 0.94, motionProfile: ctx.motionProfile)
    }

    mutating func stepRecoverBreath(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0
        engine.isRecoveringBreath = true

        if engine.isStraightFall && engine.isFalling {
            stepStraightFall(engine: engine, allowWindowPerch: true, ctx: ctx)
        } else if engine.isFalling {
            stepGravityDrop(engine: engine, allowWindowPerch: true, ctx: ctx)
        } else {
            keepGroundedOrOnPerch(engine: engine, ctx: ctx)
        }

        engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
    }

    mutating func stepSelfRecharge(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        if engine.isStraightFall && engine.isFalling {
            stepStraightFall(engine: engine, allowWindowPerch: false, ctx: ctx)
        } else if engine.isFalling {
            stepGravityDrop(engine: engine, allowWindowPerch: false, ctx: ctx)
        } else {
            keepGroundedOrOnPerch(engine: engine, ctx: ctx)
        }

        engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
    }

    mutating func stepQuietCallMode(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        engine.isHiddenOffscreen = false
        engine.opacity = 1.0

        if engine.isStraightFall && engine.isFalling {
            stepStraightFall(engine: engine, allowWindowPerch: false, ctx: ctx)
            return
        }
        if engine.isFalling {
            stepGravityDrop(engine: engine, allowWindowPerch: false, ctx: ctx)
            return
        }

        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let corner = ctx.layout.cornerQuietTarget(currentPosition: engine.position, in: localScreen)
        let dx = corner.point.x - engine.position.x

        if abs(dx) > 4.0 {
            let calmSpeed = PhysicsEngine.strollSpeed * 0.85 * ctx.effectiveSpeedMultiplier
            let stepX = min(abs(dx), calmSpeed * CGFloat(dt))
            let dir: CGFloat = dx >= 0 ? 1 : -1
            engine.position.x += dir * stepX
            engine.facingRight = dir >= 0
            engine.velocity = CGVector(dx: dir * calmSpeed, dy: 0)
            engine.isMoving = true
            engine.strideDistance += stepX
            engine.verticalBounceOffset = abs(sin(engine.strideDistance * 0.08)) * 2.2
            let targetLean: CGFloat = dir >= 0 ? -0.02 : 0.02
            engine.rotationRadians += (targetLean - engine.rotationRadians) * (1.0 - exp(-12.0 * CGFloat(dt)))
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)

            let updatedFloorY = ctx.layout.floorY(for: engine.position, in: localScreen)
            settleVerticalOntoFloor(engine: engine, floorY: updatedFloorY, ctx: ctx)
        } else {
            engine.position.x = corner.point.x
            engine.facingRight = corner.facingRight
            engine.velocity = .zero
            engine.isMoving = false
            keepGroundedOrOnPerch(engine: engine, ctx: ctx)
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Choreographed Remote Clipboard Catch

    mutating func stepRemoteClipboardCatch(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        if engine.intentElapsed >= 0.38 && !phoneCatchHopTriggered && !engine.isHiddenOffscreen {
            phoneCatchHopTriggered = true
            engine.activePerchWindowID = nil
            engine.velocity.dy = 310
            engine.isFalling = true
            engine.isStraightFall = false
            engine.scaleX = 0.95
            engine.scaleY = 1.05
        }

        if engine.isFalling {
            stepGravityDrop(engine: engine, allowWindowPerch: true, ctx: ctx)
            if engine.isFalling {
                engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
            }
        } else {
            keepGroundedOrOnPerch(engine: engine, ctx: ctx)
            engine.resetProceduralTransforms(dt: dt, motionProfile: ctx.motionProfile)
        }
    }

    // MARK: - Grounding, Rising Auto-Hide Dock Hop (S33), & Vertical Drops

    mutating func keepGroundedOrOnPerch(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        let localScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)

        if let perchID = engine.activePerchWindowID {
            if let baseWin = ctx.world.windows.first(where: { $0.isTopEdgeVisible && $0.windowID == perchID }) {
                var win = baseWin
                if let liveFrame = ctx.livePerchedWindowFrame {
                    let shiftX = liveFrame.origin.x - baseWin.appKitFrame.origin.x
                    win.appKitFrame = liveFrame
                    if let sMin = win.visibleTopSpanMinX {
                        win.visibleTopSpanMinX = sMin + shiftX
                    }
                    if let sMax = win.visibleTopSpanMaxX {
                        win.visibleTopSpanMaxX = sMax + shiftX
                    }
                }
                let winScreen = ctx.layout.activeScreen(
                    for: CGPoint(x: win.appKitFrame.midX, y: win.appKitFrame.midY),
                    in: ctx.world
                )
                let playable = winScreen.playableFrame
                if win.appKitFrame.maxY <= playable.maxY - 40,
                   win.appKitFrame.maxY >= playable.minY {
                    let targetY = ctx.layout.windowPerchY(for: win, screen: winScreen)
                    let halfW = engine.characterSize * 0.5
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
                        engine.position.x = min(max(engine.position.x, minX), maxX)
                    }
                    engine.position.y = targetY
                    engine.velocity = .zero
                    return
                }
            }
            // Perched window closed, minimized, or became occluded: straight vertical fall!
            engine.activePerchWindowID = nil
            engine.surfacePerchSolver.resetPatrol()
            engine.isRooftopPatrolling = false
            engine.beginStraightFall()
            stepStraightFall(engine: engine, allowWindowPerch: true, ctx: ctx)
            return
        }

        let floorY = ctx.layout.floorY(for: engine.position, in: localScreen)

        // Smooth hop onto a rising auto-hide Dock lip (S33)
        if isDockHopActive {
            dockHopTargetY = floorY
            dockHopElapsed += dt
            let t = min(1.0, CGFloat(dockHopElapsed / Self.dockHopDuration))
            let arc = sin(t * .pi) * 12.0
            let linearY = dockHopStartY + (dockHopTargetY - dockHopStartY) * engine.elasticEase(t)
            engine.position.y = linearY + arc
            engine.position.x = ctx.layout.clampX(engine.position.x, for: engine.position, in: ctx.world)
            if t >= 1.0 {
                isDockHopActive = false
                engine.position.y = dockHopTargetY
                engine.velocity = .zero
                engine.triggerElasticSquash(targetX: 1.08, targetY: 0.92, motionProfile: ctx.motionProfile)
            }
            return
        }

        if engine.position.y < floorY - 4.0 {
            isDockHopActive = true
            dockHopElapsed = 0
            dockHopStartY = engine.position.y
            dockHopTargetY = floorY
            engine.triggerElasticSquash(targetX: 0.93, targetY: 1.08, motionProfile: ctx.motionProfile)
            return
        }

        if engine.position.y > floorY + 2 {
            engine.beginStraightFall()
            stepStraightFall(engine: engine, allowWindowPerch: true, ctx: ctx)
            return
        }

        engine.position.x = ctx.layout.clampX(engine.position.x, for: engine.position, in: ctx.world)
        engine.position.y = floorY
        engine.velocity = .zero
    }

    private mutating func settleVerticalOntoFloor(
        engine: PhysicsEngine,
        floorY: CGFloat,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        if engine.position.y < floorY - 4.0 && !engine.isFalling {
            // Smooth upward step/hop onto rising Dock lip while walking across it
            let liftSpeed: CGFloat = 460
            engine.position.y = min(floorY, engine.position.y + liftSpeed * CGFloat(dt))
            engine.velocity.dy = 0
            engine.isFalling = false
            engine.isStraightFall = false
            return
        }

        if engine.position.y > floorY + 0.5 || engine.isFalling {
            engine.velocity.dy -= ctx.effectiveGravity * CGFloat(dt)
            engine.position.y += engine.velocity.dy * CGFloat(dt)
            if engine.position.y <= floorY {
                let impactSpeed = abs(engine.velocity.dy)
                engine.position.y = floorY
                engine.velocity.dy = 0
                engine.isFalling = false
                engine.isStraightFall = false
                engine.triggerElasticSquash(targetX: 1.08, targetY: 0.92, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.12
                engine.landingDustRemaining = 0.08
                if impactSpeed >= 220 {
                    engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: floorY + 4))
                }
            }
        } else {
            engine.position.y = floorY
            engine.velocity.dy = 0
            engine.isFalling = false
            engine.isStraightFall = false
        }
    }

    mutating func stepStraightFall(
        engine: PhysicsEngine,
        allowWindowPerch: Bool,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let prevY = engine.position.y
        let landing = engine.throwSolver.landingSurface(
            engine: engine,
            at: engine.position,
            prevY: prevY,
            world: ctx.world,
            layout: ctx.layout,
            allowWindowPerch: allowWindowPerch,
            visibleOnly: true
        )

        engine.isMoving = false
        engine.isUsingTraversalAbility = false
        engine.clearEffect()
        engine.rotationRadians = 0
        engine.verticalBounceOffset = 0
        engine.velocity.dx = 0
        engine.velocity.dy -= ctx.effectiveGravity * CGFloat(dt)
        engine.position.y += engine.velocity.dy * CGFloat(dt)

        if engine.position.y <= landing.y {
            let impactSpeed = abs(engine.velocity.dy)
            engine.position.y = landing.y
            if impactSpeed >= 220 {
                engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: landing.y + 4))
            }
            if impactSpeed > 190 {
                engine.velocity.dy = -engine.velocity.dy * 0.24
                engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.12
                if landing.windowID == nil {
                    engine.landingDustRemaining = 0.08
                }
            } else {
                engine.velocity = .zero
                engine.isFalling = false
                engine.isStraightFall = false
                engine.activePerchWindowID = landing.windowID
                engine.surfacePerchSolver.markLandedOnWindow(landing.windowID)
                engine.triggerElasticSquash(targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.14
                if landing.windowID == nil {
                    engine.landingDustRemaining = 0.08
                }
            }
        } else {
            engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
        }
    }

    mutating func stepGravityDrop(
        engine: PhysicsEngine,
        allowWindowPerch: Bool,
        ctx: PhysicsStepContext
    ) {
        let dt = ctx.dt
        let prevY = engine.position.y
        let landing = engine.throwSolver.landingSurface(
            engine: engine,
            at: engine.position,
            prevY: prevY,
            world: ctx.world,
            layout: ctx.layout,
            allowWindowPerch: allowWindowPerch,
            visibleOnly: true
        )

        engine.velocity.dy -= ctx.effectiveGravity * CGFloat(dt)
        engine.velocity.dx *= pow(0.08, CGFloat(dt))
        engine.position.x = ctx.layout.clampX(
            engine.position.x + engine.velocity.dx * CGFloat(dt),
            for: engine.position,
            in: ctx.world
        )
        engine.position.y += engine.velocity.dy * CGFloat(dt)

        if engine.position.y <= landing.y {
            let impactSpeed = abs(engine.velocity.dy)
            engine.position.y = landing.y
            if impactSpeed >= 220 {
                engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: landing.y + 4))
            }
            if impactSpeed > 190 {
                engine.velocity.dy = -engine.velocity.dy * 0.26
                engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.12
                if landing.windowID == nil {
                    engine.landingDustRemaining = 0.08
                }
            } else {
                engine.velocity = .zero
                engine.isFalling = false
                engine.isStraightFall = false
                engine.activePerchWindowID = landing.windowID
                engine.surfacePerchSolver.markLandedOnWindow(landing.windowID)
                engine.triggerElasticSquash(targetX: 1.10, targetY: 0.90, motionProfile: ctx.motionProfile)
                engine.isLandingSquash = true
                engine.landingSquashRemaining = 0.14
                if landing.windowID == nil {
                    engine.landingDustRemaining = 0.08
                }
            }
        }
    }

    // MARK: - Cursor Awareness & Follow

    mutating func stepCursorAwarenessAndFollow(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        guard (ctx.intent == .idleSit || ctx.intent == .playfulEmote),
              !ctx.world.isDeepWorkTyping,
              !engine.isFalling,
              !engine.isThrown,
              !engine.isDragging,
              !isDockHopActive else {
            engine.isFollowingCursor = false
            return
        }

        let effectiveMouse = ctx.liveMouseLocation ?? ctx.world.mouseLocation
        let hasValidMouse = (ctx.liveMouseLocation != nil) || (ctx.world.mouseLocation != .zero)

        if engine.isCursorAttentionBraking {
            engine.isFollowingCursor = false
            engine.velocity.dx *= exp(-18.0 * CGFloat(dt))
            if abs(engine.velocity.dx) < 2 { engine.velocity.dx = 0 }
            engine.isMoving = false
            let attentionX = engine.cursorAttentionTargetX ?? (hasValidMouse ? effectiveMouse.x : nil)
            if let attentionX, abs(attentionX - engine.position.x) > 2 {
                engine.facingRight = attentionX >= engine.position.x
            }
            let curiousTilt: CGFloat = engine.facingRight ? -0.06 : 0.06
            let blend = 1.0 - exp(-12.0 * CGFloat(dt))
            engine.rotationRadians += (curiousTilt - engine.rotationRadians) * blend
            engine.verticalBounceOffset *= exp(-16.0 * CGFloat(dt))
            return
        }

        guard hasValidMouse else {
            engine.isFollowingCursor = false
            return
        }

        let dx = effectiveMouse.x - engine.position.x
        let dy = effectiveMouse.y - (engine.position.y + engine.characterSize * 0.5)
        let dist = hypot(dx, dy)

        if abs(dx) > 4 {
            engine.facingRight = dx >= 0
        }

        // Smoothly follow cursor along screen floor only (never walk off a window perch)
        let currentScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let currentFloorY = ctx.layout.floorY(for: engine.position, in: currentScreen)
        guard engine.activePerchWindowID == nil, abs(engine.position.y - currentFloorY) <= 2.5 else {
            engine.isFollowingCursor = false
            return
        }

        if dist > 220 {
            engine.isFollowingCursor = false
            return
        }

        let sideOffset: CGFloat = engine.position.x < effectiveMouse.x ? -55 : 55
        let targetX = ctx.layout.clampX(effectiveMouse.x + sideOffset, for: engine.position, in: ctx.world)
        let moveDX = targetX - engine.position.x

        if !engine.isFollowingCursor {
            if dist > 75 && dist <= 220 && abs(moveDX) > 6 {
                engine.isFollowingCursor = true
            }
        }

        if engine.isFollowingCursor {
            if abs(moveDX) <= 2.5 {
                engine.position.x = targetX
                engine.velocity.dx = 0
                engine.isMoving = false
                engine.isFollowingCursor = false
                if abs(dx) > 4 {
                    engine.facingRight = dx >= 0
                }
            } else {
                let followSpeed = PhysicsEngine.followCursorSpeed * ctx.effectiveSpeedMultiplier
                let stepX = min(abs(moveDX), followSpeed * CGFloat(dt))
                let dir: CGFloat = moveDX >= 0 ? 1 : -1
                engine.position.x += dir * stepX
                engine.facingRight = dir >= 0
                engine.velocity.dx = dir * followSpeed
                engine.isMoving = true
                engine.strideDistance += stepX
                engine.verticalBounceOffset = abs(sin(engine.strideDistance * 0.08)) * 2.5
                let targetLean: CGFloat = dir >= 0 ? -0.035 : 0.035
                let blend = 1.0 - exp(-12.0 * CGFloat(dt))
                engine.rotationRadians += (targetLean - engine.rotationRadians) * blend
                engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)
            }
        }
    }
}
