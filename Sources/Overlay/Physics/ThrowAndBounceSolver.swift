import Foundation
import CoreGraphics
import MacAndChibiCore

/// Solves 2D ballistic throwing, cross-monitor display traversal, restitution-driven
/// wall/ceiling/floor bounces, impact-only sparks, and unplugged display recovery.
@MainActor
internal struct ThrowAndBounceSolver {
    func stepThrown(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        let dt = ctx.dt
        let span = ctx.layout.horizontalSpan(for: engine.position, in: ctx.world)
        let halfW = engine.characterSize * 0.5
        let minX = span.minX + halfW
        let maxX = span.maxX - halfW

        let floorRestitution = ctx.effectiveBounceRestitution
        let wallRestitution = min(0.85, floorRestitution * 1.42)
        let ceilingRestitution = min(0.75, floorRestitution * 1.15)

        engine.stepScaleSpring(dt: dt, targetX: 1.0, targetY: 1.0, motionProfile: ctx.motionProfile)

        // Apply 2D ballistic throw gravity and light aerodynamic drag
        engine.velocity.dy -= ctx.effectiveThrowGravity * CGFloat(dt)
        engine.velocity.dx *= pow(0.88, CGFloat(dt))

        let prevY = engine.position.y
        engine.position.x += engine.velocity.dx * CGFloat(dt)
        engine.position.y += engine.velocity.dy * CGFloat(dt)

        // Outer contiguous multi-monitor span wall bounce (seamless cross-monitor flight!)
        if minX <= maxX {
            if engine.position.x <= minX {
                engine.position.x = minX
                let vxBefore = engine.velocity.dx
                if vxBefore < 0 {
                    if abs(vxBefore) >= 110 {
                        engine.emitImpactBurst(at: CGPoint(x: span.minX, y: engine.position.y + engine.characterSize * 0.45))
                    }
                    engine.velocity.dx = -vxBefore * wallRestitution
                    engine.facingRight = true
                    engine.wallBonkRemaining = 0.16
                    engine.triggerElasticSquash(targetX: 0.86, targetY: 1.15, motionProfile: ctx.motionProfile)
                }
            } else if engine.position.x >= maxX {
                engine.position.x = maxX
                let vxBefore = engine.velocity.dx
                if vxBefore > 0 {
                    if abs(vxBefore) >= 110 {
                        engine.emitImpactBurst(at: CGPoint(x: span.maxX, y: engine.position.y + engine.characterSize * 0.45))
                    }
                    engine.velocity.dx = -vxBefore * wallRestitution
                    engine.facingRight = false
                    engine.wallBonkRemaining = 0.16
                    engine.triggerElasticSquash(targetX: 0.86, targetY: 1.15, motionProfile: ctx.motionProfile)
                }
            }
        } else {
            engine.position.x = (span.minX + span.maxX) * 0.5
        }

        // Top ceiling bounce on the display currently occupied (supports asymmetric monitor heights)
        let currentScreen = ctx.layout.activeScreen(for: engine.position, in: ctx.world)
        let currentPlayable = currentScreen.playableFrame
        let currentFloorY = ctx.layout.floorY(for: engine.position, in: currentScreen)
        let currentCeilingY = max(currentFloorY, currentPlayable.maxY - engine.characterSize * 0.8)
        if currentCeilingY > currentFloorY && engine.position.y >= currentCeilingY && engine.velocity.dy > 0 {
            let vyBefore = engine.velocity.dy
            engine.position.y = currentCeilingY
            if vyBefore > 130 {
                engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: currentCeilingY + engine.characterSize * 0.85))
            }
            engine.velocity.dy = -vyBefore * ceilingRestitution
            engine.wallBonkRemaining = 0.14
            engine.triggerElasticSquash(targetX: 1.14, targetY: 0.87, motionProfile: ctx.motionProfile)
        }

        // Landing surface (floor / rising Dock lip / visible window rooftop)
        let landing = landingSurface(
            engine: engine,
            at: engine.position,
            prevY: prevY,
            world: ctx.world,
            layout: ctx.layout,
            allowWindowPerch: true,
            visibleOnly: true
        )
        if engine.position.y <= landing.y {
            engine.position.y = landing.y

            if engine.velocity.dy < 0 {
                let impactSpeed = abs(engine.velocity.dy)
                if impactSpeed >= 220 {
                    engine.emitImpactBurst(at: CGPoint(x: engine.position.x, y: landing.y + 4))
                }
                engine.velocity.dy = -engine.velocity.dy * floorRestitution
                engine.velocity.dx *= 0.78

                if abs(engine.velocity.dy) < 95 && abs(engine.velocity.dx) < 55 {
                    settleThrow(engine: engine, on: landing.windowID, ctx: ctx)
                    return
                }

                if impactSpeed > 120 {
                    engine.triggerElasticSquash(targetX: 1.15, targetY: 0.86, motionProfile: ctx.motionProfile)
                    engine.isLandingSquash = true
                    engine.landingSquashRemaining = 0.12
                    if landing.windowID == nil {
                        engine.landingDustRemaining = 0.08
                    }
                }
            } else {
                // Skidding smoothly along surface when vertical bounce has died down
                engine.velocity.dx *= pow(0.06, CGFloat(dt))
                if abs(engine.velocity.dy) < 95 && abs(engine.velocity.dx) < 55 {
                    settleThrow(engine: engine, on: landing.windowID, ctx: ctx)
                    return
                }
            }

            if abs(engine.velocity.dy) < 95 && abs(engine.velocity.dx) >= 55 {
                // Keep grounded while sliding horizontally to rest
                engine.velocity.dy = 0
                engine.velocity.dx *= pow(0.08, CGFloat(dt))
            }
        }

        let speed = hypot(engine.velocity.dx, engine.velocity.dy)
        if speed > 200 && (abs(engine.velocity.dx) > 35 || engine.velocity.dy > 150) {
            let spinDir: CGFloat = engine.velocity.dx >= 0 ? -1.0 : 1.0
            let spinRate = min(14.0, speed * 0.012)
            engine.rotationRadians += spinDir * spinRate * CGFloat(dt)
        } else {
            engine.rotationRadians *= exp(-12.0 * CGFloat(dt))
        }

        if abs(engine.velocity.dx) > 40 {
            engine.facingRight = engine.velocity.dx >= 0
        }
    }

    func settleThrow(engine: PhysicsEngine, on windowID: UInt32?, ctx: PhysicsStepContext) {
        engine.velocity = .zero
        engine.rotationRadians = 0.0
        engine.verticalBounceOffset = 0.0
        engine.isThrown = false
        engine.isFalling = false
        engine.isStraightFall = false
        engine.activePerchWindowID = windowID
        engine.surfacePerchSolver.markLandedOnWindow(windowID)
        engine.triggerElasticSquash(targetX: 1.12, targetY: 0.88, motionProfile: ctx.motionProfile)
        engine.isLandingSquash = true
        engine.landingSquashRemaining = 0.14
        if windowID == nil {
            engine.landingDustRemaining = 0.08
        }
        engine.onThrowSettled?(engine.position)
    }

    func recoverFromUnpluggedScreenIfNeeded(engine: PhysicsEngine, ctx: PhysicsStepContext) {
        guard !engine.isDragging,
              !engine.isHiddenOffscreen,
              ctx.intent != .stealthHide,
              ctx.intent != .fleeOffscreen,
              ctx.intent != .peekBackIn else {
            return
        }
        guard !ctx.layout.isWithinAnyScreen(engine.position, margin: 2, in: ctx.world) else {
            return
        }

        engine.activeScreenGeometry = ctx.world.screen
        let playable = ctx.world.screen.playableFrame
        let halfW = engine.characterSize * 0.5
        let minX = playable.minX + halfW
        let maxX = playable.maxX - halfW
        let clampedX = minX <= maxX ? min(max(engine.position.x, minX), maxX) : playable.midX
        let floorAtX = ctx.layout.floorY(for: CGPoint(x: clampedX, y: playable.minY), in: ctx.world.screen)
        let maxY = max(floorAtX, playable.maxY - engine.characterSize * 0.8)
        let clampedY = min(max(engine.position.y, floorAtX), maxY)
        engine.position = CGPoint(x: clampedX, y: clampedY)
    }

    func landingSurface(
        engine: PhysicsEngine,
        at point: CGPoint,
        prevY: CGFloat,
        world: WorldState,
        layout: LayoutMetrics,
        allowWindowPerch: Bool,
        visibleOnly: Bool = true
    ) -> (y: CGFloat, windowID: UInt32?) {
        let currentScreen = layout.activeScreen(for: point, in: world)
        let floorY = layout.floorY(for: point, in: currentScreen)
        var bestY = floorY
        var bestWindowID: UInt32?

        guard allowWindowPerch else {
            return (floorY, nil)
        }

        for window in world.windows {
            if visibleOnly && !window.isTopEdgeVisible { continue }
            let wf = window.appKitFrame
            let winScreen = layout.activeScreen(for: CGPoint(x: wf.midX, y: wf.midY), in: world)
            let winPlayable = winScreen.playableFrame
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
}
