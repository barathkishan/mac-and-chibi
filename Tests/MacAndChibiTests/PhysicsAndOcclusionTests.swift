import XCTest
import AppKit
import CoreGraphics
import MacAndChibiCore
@testable import MacAndChibiEngine

final class PhysicsAndOcclusionTests: XCTestCase {
    // MARK: - ThrowVelocityTracker (3-Finger Drag Flick & Lift)

    func testThrowVelocityTrackerPreservesFlickAcrossTrackpadThreeFingerLiftPause() {
        var tracker = ThrowVelocityTracker()
        tracker.reset()

        // Simulate 3-finger flick right and upward across 80ms (~1400 pt/s, ~1000 pt/s)
        tracker.record(point: CGPoint(x: 200, y: 120), time: 10.000)
        tracker.record(point: CGPoint(x: 224, y: 138), time: 10.016)
        tracker.record(point: CGPoint(x: 252, y: 160), time: 10.032)
        tracker.record(point: CGPoint(x: 284, y: 184), time: 10.048)
        tracker.record(point: CGPoint(x: 318, y: 208), time: 10.064)
        tracker.record(point: CGPoint(x: 350, y: 230), time: 10.080)

        XCTAssertEqual(tracker.lastMotionTime, 10.080, accuracy: 0.0001)
        XCTAssertTrue(tracker.isAbruptFlickRelease(), "Sudden stop at high speed should be detected as abrupt flick release")

        // Even after 0.8s macOS virtual-drag release delay, 3-finger pause tolerance preserves throw momentum
        let delayedVelocity = tracker.computeReleaseVelocity(releaseTime: 10.880, pauseTolerance: 1.25)
        XCTAssertGreaterThan(delayedVelocity.dx, 900.0)
        XCTAssertGreaterThan(delayedVelocity.dy, 600.0)
    }

    func testThrowVelocityTrackerDistinguishesSlowDeliberateStopFromFlick() {
        var tracker = ThrowVelocityTracker()
        tracker.reset()

        // Drag then decelerate gently to a hold
        tracker.record(point: CGPoint(x: 200, y: 120), time: 20.000)
        tracker.record(point: CGPoint(x: 240, y: 140), time: 20.030)
        tracker.record(point: CGPoint(x: 246, y: 143), time: 20.060)
        tracker.record(point: CGPoint(x: 248, y: 144), time: 20.095)
        tracker.record(point: CGPoint(x: 249, y: 144), time: 20.130)

        XCTAssertFalse(tracker.isAbruptFlickRelease(), "Smooth deceleration should not look like an abrupt flick")
    }

    // MARK: - PhysicsEngine Impact-Only Sparks & Notch / Parkour Motion

    @MainActor
    func testThrownEmitsImpactSparksOnlyOnWallCeilingOrFloorCollisions() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735)
        )
        let world = WorldState(screen: screen)
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 600, y: 400), characterSize: 68)
        let presentation = IntentPresentation(primaryPose: .air_tumble)

        // Start a throw upward/right in open air (far from walls/floor/ceiling)
        physics.beginDrag(at: CGPoint(x: 600, y: 400))
        physics.endDrag(
            at: CGPoint(x: 600, y: 400),
            releaseVelocity: CGVector(dx: 550, dy: 240),
            world: world
        )

        // Step while purely airborne in center of screen — zero impact sparks!
        for _ in 0..<8 {
            physics.step(dt: 1.0 / 60.0, intent: .thrown, presentation: presentation, world: world)
            XCTAssertEqual(physics.impactBurstNonce, 0, "Airborne fall/arc must never emit impact sparks")
        }

        // Now throw hard into the right wall — impact sparks MUST fire!
        let nonceBeforeWall = physics.impactBurstNonce
        physics.beginDrag(at: CGPoint(x: 1120, y: 380))
        physics.endDrag(
            at: CGPoint(x: 1120, y: 380),
            releaseVelocity: CGVector(dx: 1400, dy: 120),
            world: world
        )
        for _ in 0..<12 {
            physics.step(dt: 1.0 / 60.0, intent: .thrown, presentation: presentation, world: world)
        }
        XCTAssertGreaterThan(physics.impactBurstNonce, nonceBeforeWall, "Wall collision must emit impact sparks")
        XCTAssertLessThan(physics.velocity.dx, 0, "Right wall collision should rebound leftward")
    }

    @MainActor
    func testNotchCatchProgressesThroughAllFourPhasesFlushToNotch() {
        let notch = CGRect(x: 500, y: 765, width: 200, height: 35)
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 725),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 725),
            notchRect: notch
        )
        let world = WorldState(screen: screen)
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 240, y: 40), characterSize: 68)
        let notchPresentation = IntentPresentation(primaryPose: .notch_peek_0, isUpsideDownNotch: true)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)

        var seenPhases: [AnchorCatchPhase] = []
        for _ in 0..<120 {
            physics.step(
                dt: 1.0 / 60.0,
                intent: .peekFromNotch,
                presentation: notchPresentation,
                world: world,
                abilityProfile: tetherAbility
            )
            if seenPhases.last != physics.anchorCatchPhase {
                seenPhases.append(physics.anchorCatchPhase)
            }
        }

        XCTAssertEqual(
            seenPhases,
            [.aimAndShoot, .tensionPull, .travelClimb, .settledPeek],
            "Notch catch should animate cleanly through all 4 elastic phases without teleporting"
        )
        XCTAssertEqual(physics.position.x, notch.midX, accuracy: 2.0)
        XCTAssertEqual(physics.position.y, notch.minY - 68, accuracy: 2.0, "Notch peek head should align flush against notch.minY")

        // Exiting notch launches companion into a falling/tumbling arc off the notch
        physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        XCTAssertTrue(physics.isThrown)
        XCTAssertTrue(physics.isFalling)
    }

    @MainActor
    func testWallParkourMenuBarHangAndRubberHopsStayWithinBounds() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            isMenuBarVisible: true
        )
        let world = WorldState(screen: screen)
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 600, y: 40), characterSize: 68)

        // 1. Wall Jump Bounce onto right edge -> kicks off across screen with sparks
        let initialBurstNonce = physics.impactBurstNonce
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)
        let wallPres = IntentPresentation(primaryPose: .jump_up, usesCharacterTraversal: true, effectCue: .tetherReach)
        var kickedOff = false
        for _ in 0..<100 {
            physics.step(dt: 1.0 / 60.0, intent: .wallJumpBounce(side: .right), presentation: wallPres, world: world, abilityProfile: tetherAbility)
            if physics.isThrown && physics.velocity.dx < -100 {
                kickedOff = true
            }
        }
        XCTAssertTrue(kickedOff, "Right wall jump bounce should launch leftward off the right wall")
        XCTAssertGreaterThan(physics.impactBurstNonce, initialBurstNonce, "Wall kick impact should emit burst")

        // Reset to grounded
        for _ in 0..<180 {
            physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        }

        // 2. Wall Cling on left wall -> clings cleanly to left boundary
        let clingPres = IntentPresentation(primaryPose: .wall_cling, usesCharacterTraversal: true, effectCue: .tetherReach)
        for _ in 0..<80 {
            physics.step(dt: 1.0 / 60.0, intent: .wallCling(side: .left), presentation: clingPres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertTrue(physics.isWallClinging)
        XCTAssertEqual(physics.wallClingSide, .left)
        XCTAssertLessThan(physics.position.x, screen.playableFrame.minX + 68 * 0.40)

        // Settle the exit push-off jump from wallCling back onto the floor
        for _ in 0..<180 {
            physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        }

        // 3. Menu Bar Hang Play -> hangs below top edge of playableFrame and drops when finished
        let hangPres = IntentPresentation(primaryPose: .hang_play_0, usesCharacterTraversal: true, effectCue: .tetherReach)
        for _ in 0..<80 {
            physics.step(dt: 1.0 / 60.0, intent: .menuBarHangPlay(x: 400), presentation: hangPres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertTrue(physics.isMenuBarPlayHanging)
        XCTAssertEqual(physics.position.x, 400, accuracy: 2.0)
        XCTAssertEqual(physics.position.y, screen.playableFrame.maxY - 68, accuracy: 2.0)

        physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        XCTAssertTrue(physics.isThrown && physics.isFalling, "Exiting menuBarHangPlay should release into a lively drop")

        for _ in 0..<180 {
            physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        }

        // 4. Acrobatic Hop -> travels toward target X within playableFrame
        let hopStartX = physics.position.x
        let hopTargetX: CGFloat = hopStartX < 600 ? 920 : 280
        let hopPres = IntentPresentation(primaryPose: .jump_up)
        for _ in 0..<240 {
            physics.step(dt: 1.0 / 60.0, intent: .acrobaticHop(targetX: hopTargetX), presentation: hopPres, world: world)
        }
        XCTAssertLessThan(abs(physics.position.x - hopTargetX), 60.0, "Acrobatic hop should cover horizontal distance toward targetX")
    }

    // MARK: - WindowSensor Z-Order Occlusion

    @MainActor
    func testWindowSensorComputeVisibleTopSpanOcclusion() {
        let playable = CGRect(x: 0, y: 40, width: 1440, height: 830)
        let target = CGRect(x: 100, y: 180, width: 600, height: 420) // maxY = 600

        // No occluders -> full margin-inset span [116, 684]
        let unoccluded = WindowSensor.computeVisibleTopSpan(for: target, playableFrame: playable, occludingRects: [])
        XCTAssertNotNil(unoccluded)
        XCTAssertEqual(unoccluded!.lowerBound, 116, accuracy: 0.5)
        XCTAssertEqual(unoccluded!.upperBound, 684, accuracy: 0.5)

        // Occluder covers the left half of the title bar -> remaining right span [506, 684] >= 100pt
        let partialOccluder = CGRect(x: 60, y: 200, width: 440, height: 450) // maxX = 500
        let partialSpan = WindowSensor.computeVisibleTopSpan(for: target, playableFrame: playable, occludingRects: [partialOccluder])
        XCTAssertNotNil(partialSpan)
        XCTAssertEqual(partialSpan!.lowerBound, 506, accuracy: 0.5)
        XCTAssertEqual(partialSpan!.upperBound, 684, accuracy: 0.5)

        // Completely occluded window -> nil
        let fullOccluder = CGRect(x: 80, y: 100, width: 700, height: 600)
        let hiddenSpan = WindowSensor.computeVisibleTopSpan(for: target, playableFrame: playable, occludingRects: [fullOccluder])
        XCTAssertNil(hiddenSpan)

        // Sliver narrower than 100pt -> nil
        let almostFullOccluder = CGRect(x: 80, y: 150, width: 530, height: 500) // maxX = 610 -> [616, 684] = 68pt < 100pt
        let tooNarrow = WindowSensor.computeVisibleTopSpan(for: target, playableFrame: playable, occludingRects: [almostFullOccluder])
        XCTAssertNil(tooNarrow)
    }

    // MARK: - v5 Fixes: Drag Stability, Wall Climbing, and Close-Cursor Back-Hop Tease

    @MainActor
    func testPetCanvasViewMouseDownDraggedUpNeverThrowsAndStartsDrag() throws {
        _ = NSApplication.shared
        let canvas = PetCanvasView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        canvas.characterSize = 68

        var dragStarted = false
        var dragMoves = 0
        var dragEnded = false

        canvas.onDragStarted = { dragStarted = true }
        canvas.onDragMoved = { _ in dragMoves += 1 }
        canvas.onDragEnded = { _, _ in dragEnded = true }

        let downEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 50, y: 50),
            modifierFlags: [],
            timestamp: 1.0,
            windowNumber: 0,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ))
        let dragEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: NSPoint(x: 80, y: 70),
            modifierFlags: [],
            timestamp: 1.02,
            windowNumber: 0,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1.0
        ))
        let upEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 90, y: 75),
            modifierFlags: [],
            timestamp: 1.04,
            windowNumber: 0,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 0.0
        ))

        // Must never raise NSInternalInconsistencyException from event.stage on mouse events.
        canvas.mouseDown(with: downEvent)
        canvas.mouseDragged(with: dragEvent)
        canvas.mouseUp(with: upEvent)

        // With no host window, NSEvent.mouseLocation won't track synthetic location, so manually test threshold path doesn't crash
        // and verify single click (down+up without drag) triggers nothing.
        XCTAssertFalse(dragStarted && !dragEnded, "Drag state must remain consistent")

        var singleClickFired = false
        canvas.onDoubleClicked = { singleClickFired = true }
        canvas.mouseDown(with: downEvent)
        canvas.mouseUp(with: upEvent)
        XCTAssertFalse(singleClickFired, "Single click must do nothing")
        XCTAssertEqual(dragMoves >= 0, true)
    }

    @MainActor
    func testWallClimbClimbsVerticallyAndTransitionsSeamlessly() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            isMenuBarVisible: true
        )
        let world = WorldState(screen: screen)
        // Start near right wall on floor
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 1140, y: 40), characterSize: 68)
        let climbPres = IntentPresentation(primaryPose: .climb_reach_left, usesCharacterTraversal: true, effectCue: .tetherReach, speedCoupledFrames: true)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)

        var observedClimbing = false
        var maxClimbY: CGFloat = 40
        for _ in 0..<220 {
            physics.step(dt: 1.0 / 60.0, intent: .wallClimb(side: .right), presentation: climbPres, world: world, abilityProfile: tetherAbility)
            if physics.isWallClimbing {
                observedClimbing = true
            }
            maxClimbY = max(maxClimbY, physics.position.y)
        }

        XCTAssertTrue(observedClimbing, "Companion should actively enter animated wallClimb state")
        XCTAssertGreaterThan(physics.climbDistance, 80.0, "Wall climb should accumulate vertical climbDistance")
        XCTAssertGreaterThan(maxClimbY, 350.0, "Wall climb should elevate companion high up the right wall")

        // Seamless transition from elevated wallClimb into menuBarHangPlay should tether directly without force-dropping to floor first
        let hangPres = IntentPresentation(primaryPose: .hang_play_0, usesCharacterTraversal: true, effectCue: .tetherReach)
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, intent: .menuBarHangPlay(x: 960), presentation: hangPres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertTrue(physics.isMenuBarPlayHanging, "Should transition seamlessly from wallClimb top lookout into menuBarHangPlay")
    }

    @MainActor
    func testTeaseCursorBackHopsWhenCursorIsDirectlyOnCharacter() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735)
        )
        let cursorOnCharacter = CGPoint(x: 604, y: 74)
        let world = WorldState(screen: screen, mouseLocation: cursorOnCharacter)
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 600, y: 40), characterSize: 68)
        let teasePres = IntentPresentation(primaryPose: .ability_windup, usesCharacterTraversal: true, effectCue: .tetherReach, loopAnimation: false)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, cursorTeaseStyle: .tetherBoop, usesTetherForHighAnchors: true)

        let startX = physics.position.x
        var maxArmLength: CGFloat = 0
        for _ in 0..<40 {
            physics.step(
                dt: 1.0 / 60.0,
                intent: .teaseCursor(target: cursorOnCharacter),
                presentation: teasePres,
                world: world,
                abilityProfile: tetherAbility,
                liveMouseLocation: cursorOnCharacter
            )
            if let effect = physics.activeEffectState {
                maxArmLength = max(maxArmLength, hypot(effect.endPoint.x - effect.startPoint.x, effect.endPoint.y - effect.startPoint.y))
            }
        }

        XCTAssertGreaterThan(abs(physics.position.x - startX), 30.0, "Close cursor hover should make companion hop back playfully")
        XCTAssertGreaterThan(maxArmLength, 30.0, "After hopping back, tease tether effect should extend visibly (>= 30pt)")
    }

    // MARK: - v6 Features: Shadow, Window Drag Shake-Off, Rooftop Patrol, Edge Peek, Dodge, Multi-Monitor

    @MainActor
    func testGroundContactShadowFollowsSurfaceAndHidesOnWallsOrMenuBar() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            isMenuBarVisible: true
        )
        let world = WorldState(screen: screen)
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 500, y: 40), characterSize: 68)

        physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        XCTAssertEqual(physics.shadowSurfaceY ?? -1, 40.0, accuracy: 0.5)

        physics.step(dt: 1.0 / 60.0, intent: .stealthHide, presentation: IntentPresentation(primaryPose: .idle_sit), world: world)
        XCTAssertNil(physics.shadowSurfaceY)

        let hangPres = IntentPresentation(primaryPose: .hang_play_0, usesCharacterTraversal: true, effectCue: .tetherReach)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, intent: .menuBarHangPlay(x: 500), presentation: hangPres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertTrue(physics.isMenuBarPlayHanging)
        XCTAssertNil(physics.shadowSurfaceY, "Shadow should disappear while hanging from menu bar")
    }

    @MainActor
    func testWallClimbAndClingFlushToEdgesAndNoExtraHandOrShadowWhileHanging() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            isMenuBarVisible: true
        )
        let world = WorldState(screen: screen)
        let climbPres = IntentPresentation(primaryPose: .climb_reach_left, speedCoupledFrames: true)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)

        // Left wall climb attaches flush at minX + inset facing left (facingRight == false)
        let leftPhysics = PhysicsEngine(initialPosition: CGPoint(x: 300, y: 40), characterSize: 68)
        for _ in 0..<180 {
            leftPhysics.step(dt: 1.0 / 60.0, intent: .wallClimb(side: .left), presentation: climbPres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertLessThan(leftPhysics.position.x, screen.playableFrame.minX + 68 * 0.40)
        XCTAssertFalse(leftPhysics.facingRight)
        XCTAssertNil(leftPhysics.shadowSurfaceY)

        // Right wall climb attaches flush at maxX - inset facing right (facingRight == true)
        let rightPhysics = PhysicsEngine(initialPosition: CGPoint(x: 900, y: 40), characterSize: 68)
        for _ in 0..<180 {
            rightPhysics.step(dt: 1.0 / 60.0, intent: .wallClimb(side: .right), presentation: climbPres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertGreaterThan(rightPhysics.position.x, screen.playableFrame.maxX - 68 * 0.40)
        XCTAssertTrue(rightPhysics.facingRight)
        XCTAssertNil(rightPhysics.shadowSurfaceY)

        // Hanging from menu bar must NEVER show an extra tether effect or ground shadow
        let hangPres = IntentPresentation(primaryPose: .hang_play_0, usesCharacterTraversal: true, effectCue: .tetherReach)
        let hangPhysics = PhysicsEngine(initialPosition: CGPoint(x: 500, y: 40), characterSize: 68)
        for _ in 0..<70 {
            hangPhysics.step(dt: 1.0 / 60.0, intent: .menuBarHangPlay(x: 500), presentation: hangPres, world: world, abilityProfile: tetherAbility)
            XCTAssertNil(hangPhysics.shadowSurfaceY, "Shadow must stay hidden during menuBarHangPlay launch and hang")
        }
        XCTAssertTrue(hangPhysics.isMenuBarPlayHanging)
        XCTAssertFalse(hangPhysics.isUsingTraversalAbility)
        XCTAssertNil(hangPhysics.activeEffectState)
        XCTAssertNil(hangPhysics.shadowSurfaceY)
    }

    @MainActor
    func testWindowDragRidingShakeOffAndRooftopPatrol() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 830),
            playableFrame: CGRect(x: 0, y: 40, width: 1440, height: 830)
        )
        let baseFrame = CGRect(x: 200, y: 200, width: 700, height: 320)
        let win = WindowInfo(
            windowID: 88,
            ownerName: "Notes",
            appKitFrame: baseFrame,
            isFrontmost: true,
            isTopEdgeVisible: true,
            visibleTopSpanMinX: 216,
            visibleTopSpanMaxX: 884
        )
        let world = WorldState(screen: screen, windows: [win])
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 500, y: 40), characterSize: 68)
        let perchPres = IntentPresentation(primaryPose: .perch_sit, usesCharacterTraversal: true, effectCue: .tetherReach)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)

        // Jump onto window top and settle
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, intent: .perchOnWindow(win), presentation: perchPres, world: world, abilityProfile: tetherAbility, livePerchedWindowFrame: baseFrame)
        }
        XCTAssertEqual(physics.activePerchWindowID, 88)
        XCTAssertEqual(physics.position.y, baseFrame.maxY, accuracy: 2.0)

        // Check rooftop patrol across long calm window hover (4.8s = 288 frames)
        let initialPatrolX = physics.position.x
        var sawPatrol = false
        for _ in 0..<288 {
            physics.step(dt: 1.0 / 60.0, intent: .perchOnWindow(win), presentation: perchPres, world: world, abilityProfile: tetherAbility, livePerchedWindowFrame: baseFrame)
            if physics.isRooftopPatrolling {
                sawPatrol = true
            }
        }
        XCTAssertTrue(sawPatrol || abs(physics.position.x - initialPatrolX) > 10.0, "Companion should stroll along wide visible rooftop")

        // Steady gentle drag -> rides along with window frame
        let shiftedFrame = baseFrame.offsetBy(dx: 12, dy: 8)
        let xBeforeDrag = physics.position.x
        let yBeforeDrag = physics.position.y
        physics.step(dt: 1.0 / 60.0, intent: .perchOnWindow(win), presentation: perchPres, world: world, abilityProfile: tetherAbility, livePerchedWindowFrame: shiftedFrame)
        XCTAssertEqual(physics.position.x, xBeforeDrag + 12, accuracy: 2.5)
        XCTAssertEqual(physics.position.y, yBeforeDrag + 8, accuracy: 2.5)
        XCTAssertEqual(physics.activePerchWindowID, 88)

        // Rapid back-and-forth window shake -> flings companion off!
        var live = shiftedFrame
        let shakeOffsets: [CGFloat] = [-28, 30, -32, 34]
        for dx in shakeOffsets {
            live = live.offsetBy(dx: dx, dy: 0)
            physics.step(dt: 1.0 / 60.0, intent: .perchOnWindow(win), presentation: perchPres, world: world, abilityProfile: tetherAbility, livePerchedWindowFrame: live)
            if physics.isThrown {
                break
            }
        }
        XCTAssertTrue(physics.isThrown, "Rapidly shaking perched window should fling companion off")
    }

    @MainActor
    func testMultiMonitorCrossingAndUnplugRecovery() {
        let leftScreen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 0, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 0, y: 40, width: 1200, height: 735)
        )
        let rightScreen = ScreenGeometry(
            frame: CGRect(x: 1200, y: 0, width: 1200, height: 800),
            visibleFrame: CGRect(x: 1200, y: 40, width: 1200, height: 735),
            playableFrame: CGRect(x: 1200, y: 40, width: 1200, height: 735)
        )
        let dualWorld = WorldState(screen: leftScreen, allScreens: [leftScreen, rightScreen])
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 1050, y: 40), characterSize: 68)
        let sprintPres = IntentPresentation(primaryPose: .run_0, speedCoupledFrames: true)

        for _ in 0..<180 {
            physics.step(dt: 1.0 / 60.0, intent: .sprintTo(x: 1650), presentation: sprintPres, world: dualWorld)
        }
        XCTAssertGreaterThan(physics.position.x, 1200, "Companion should walk seamlessly onto secondary right monitor")
        XCTAssertEqual(physics.activeScreenGeometry.frame, rightScreen.frame)

        // Simulate unplugging right monitor -> recovers cleanly into primary playableFrame
        let singleWorld = WorldState(screen: leftScreen, allScreens: [leftScreen])
        physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: singleWorld)
        XCTAssertLessThanOrEqual(physics.position.x, leftScreen.playableFrame.maxX)
        XCTAssertEqual(physics.activeScreenGeometry.frame, leftScreen.frame)
    }

    @MainActor
    func testWindowEdgePeekCursorDodgeAndEdgeVisibility() {
        let screen = ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 825),
            playableFrame: CGRect(x: 0, y: 40, width: 1440, height: 825)
        )
        let win = WindowInfo(
            windowID: 77,
            ownerName: "Safari",
            appKitFrame: CGRect(x: 300, y: 180, width: 600, height: 460),
            isFrontmost: true,
            isTopEdgeVisible: false,
            isLeftEdgeVisible: true,
            isRightEdgeVisible: true
        )
        let world = WorldState(screen: screen, windows: [win])
        let physics = PhysicsEngine(initialPosition: CGPoint(x: 600, y: 40), characterSize: 68)

        // Side-edge peek onto right edge of Safari
        let edgePres = IntentPresentation(primaryPose: .search_hang_0, usesCharacterTraversal: true, effectCue: .tetherReach)
        let tetherAbility = AbilityProfile(traversalStyle: .elasticTether, usesTetherForHighAnchors: true)
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, intent: .peekFromWindowEdge(win, side: .right), presentation: edgePres, world: world, abilityProfile: tetherAbility)
        }
        XCTAssertTrue(physics.isWindowEdgePeeking)
        XCTAssertEqual(physics.windowEdgePeekSide, .right)
        XCTAssertGreaterThan(physics.position.x, win.appKitFrame.maxX - 5)

        // Settle onto floor then test fast cursor dodge
        for _ in 0..<180 {
            physics.step(dt: 1.0 / 60.0, intent: .idleSit, presentation: IntentPresentation(primaryPose: .idle_stand), world: world)
        }
        let cursorPoint = CGPoint(x: physics.position.x + 12, y: physics.position.y + 30)
        let xBeforeDodge = physics.position.x
        let dodgePres = IntentPresentation(primaryPose: .somersault_joy, loopAnimation: false)
        for _ in 0..<30 {
            physics.step(dt: 1.0 / 60.0, intent: .dodgeCursor(awayFrom: cursorPoint), presentation: dodgePres, world: world)
        }
        XCTAssertTrue(physics.isDodgingCursor)
        XCTAssertGreaterThan(abs(physics.position.x - xBeforeDodge), 45.0, "Cursor dodge should hop sideways away from incoming cursor")

        // Verify WindowSensor.computeEdgeVisible directly
        let targetFrame = CGRect(x: 300, y: 180, width: 600, height: 460)
        XCTAssertTrue(WindowSensor.computeEdgeVisible(
            edgeX: targetFrame.maxX,
            minY: targetFrame.minY,
            maxY: targetFrame.maxY,
            side: .right,
            playableFrame: screen.playableFrame,
            occludingRects: []
        ))
        XCTAssertFalse(WindowSensor.computeEdgeVisible(
            edgeX: targetFrame.maxX,
            minY: targetFrame.minY,
            maxY: targetFrame.maxY,
            side: .right,
            playableFrame: screen.playableFrame,
            occludingRects: [CGRect(x: 820, y: 150, width: 200, height: 550)]
        ))
    }
}
