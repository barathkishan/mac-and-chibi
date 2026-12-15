import Foundation
import CoreGraphics
import MacAndChibiCore

/// Pure 2D platformer & rubber-slingshot physics engine for the desktop companion.
/// All coordinates use AppKit screen coordinates (bottom-left origin), where
/// `position` represents the bottom-center of the character sprite.
@MainActor
public final class PhysicsEngine {
    // MARK: - Public State

    public private(set) var position: CGPoint
    public private(set) var velocity: CGVector = .zero
    public private(set) var facingRight: Bool = true
    public private(set) var isDragging: Bool = false
    public private(set) var isFalling: Bool = false
    public private(set) var isMoving: Bool = false
    public private(set) var isHiddenOffscreen: Bool = false
    public private(set) var opacity: CGFloat = 1.0
    public private(set) var rubberArmStart: CGPoint?
    public private(set) var rubberArmEnd: CGPoint?
    public private(set) var isSlingshotting: Bool = false
    public private(set) var activePerchWindowID: UInt32?

    public var characterSize: CGFloat {
        didSet {
            let clamped = Self.clampSize(characterSize)
            if characterSize != clamped {
                characterSize = clamped
            }
        }
    }

    // MARK: - Private Physics & Transition State

    private var hasInitializedPosition: Bool
    private var lastIntent: CompanionIntent?
    private var slingshotArmRemaining: TimeInterval = 0
    private var slingshotAnchor: CGPoint?
    private var fleeElapsed: TimeInterval = 0
    private var fleeTargetX: CGFloat = 0
    private var teaseArmProgress: CGFloat = 0
    private var bazookaArmRemaining: TimeInterval = 0
    private var lastDragTime: TimeInterval = 0

    // Tuning constants
    private static let minSize: CGFloat = 48
    private static let maxSize: CGFloat = 128
    private static let defaultSize: CGFloat = 68
    private static let walkSpeed: CGFloat = 155
    private static let slingshotSpeed: CGFloat = 1050
    private static let gravity: CGFloat = 1750
    private static let maxRubberArmLength: CGFloat = 220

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
        let offsetX = facingRight ? characterSize * 0.16 : -characterSize * 0.16
        return CGPoint(
            x: position.x + offsetX,
            y: position.y + characterSize * 0.46
        )
    }

    // MARK: - Drag Lifecycle

    public func beginDrag(at point: CGPoint) {
        isDragging = true
        isFalling = false
        isMoving = false
        isHiddenOffscreen = false
        isSlingshotting = false
        opacity = 1.0
        activePerchWindowID = nil
        rubberArmStart = nil
        rubberArmEnd = nil
        slingshotArmRemaining = 0
        bazookaArmRemaining = 0
        velocity = .zero
        position = point
        hasInitializedPosition = true
        lastDragTime = CFAbsoluteTimeGetCurrent()
    }

    public func dragTo(_ point: CGPoint) {
        guard isDragging else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let dt = max(now - lastDragTime, 1.0 / 120.0)
        lastDragTime = now

        let dx = point.x - position.x
        let dy = point.y - position.y
        velocity = CGVector(
            dx: max(min(dx / dt, 900), -900),
            dy: max(min(dy / dt, 900), -900)
        )
        if abs(dx) > 1.5 {
            facingRight = dx >= 0
        }
        position = point
    }

    public func endDrag(at point: CGPoint, world: WorldState) {
        position = clampHorizontal(point, in: world.screen)
        isDragging = false
        isFalling = true
        isMoving = false
        activePerchWindowID = nil
        // Preserve gentle horizontal momentum on release while letting gravity pull downward.
        velocity = CGVector(dx: velocity.dx * 0.25, dy: min(velocity.dy * 0.2, 120))
    }

    // MARK: - Simulation Step

    public func step(
        dt rawDT: TimeInterval,
        intent: CompanionIntent,
        presentation: IntentPresentation,
        world: WorldState,
        traversalStyle: TraversalStyle = .rubberSlingshot
    ) {
        let dt = min(max(rawDT, 0), 0.05)
        let screen = world.screen

        if !hasInitializedPosition {
            position = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY)
            hasInitializedPosition = true
        }

        if isDragging {
            rubberArmStart = nil
            rubberArmEnd = nil
            isSlingshotting = false
            return
        }

        handleIntentTransitionIfNeeded(
            intent: intent,
            presentation: presentation,
            world: world,
            traversalStyle: traversalStyle
        )

        isMoving = false
        isSlingshotting = false
        if case .teaseCursor = intent {
            // Handled in teaseCursor branch
        } else {
            teaseArmProgress = 0
            rubberArmStart = nil
            rubberArmEnd = nil
        }

        switch intent {
        case .stealthHide:
            opacity = 0
            isHiddenOffscreen = true
            isFalling = false
            velocity = .zero
            activePerchWindowID = nil
            rubberArmStart = nil
            rubberArmEnd = nil
            return

        case .fleeOffscreen:
            stepFleeOffscreen(dt: dt, world: world, traversalStyle: traversalStyle)
            return

        case .peekBackIn:
            stepPeekBackIn(dt: dt, world: world)
            return

        case .peekFromNotch:
            stepPeekFromNotch(dt: dt, world: world, traversalStyle: traversalStyle)
            return

        case .warnLowBattery(let anchor),
             .warnCriticalBattery(let anchor),
             .networkLost(let anchor):
            stepMenuBarHang(dt: dt, anchor: anchor, world: world, traversalStyle: traversalStyle)
            return

        case .perchOnWindow(let targetWindow):
            if stepWindowPerch(
                dt: dt,
                targetWindow: targetWindow,
                world: world,
                traversalStyle: traversalStyle
            ) {
                return
            }
            // Target window vanished — fall cleanly with cartoon gravity below.

        case .perchOnSearchBar(let rect):
            let activeRect = world.searchBarFrame ?? rect
            stepSearchBarPerch(dt: dt, rect: activeRect, world: world, traversalStyle: traversalStyle)
            return

        case .walkTo(let targetX):
            activePerchWindowID = nil
            stepWalk(dt: dt, targetX: targetX, world: world)
            return

        case .teaseCursor(let target):
            opacity = 1.0
            isHiddenOffscreen = false
            if isFalling {
                stepGravityDrop(dt: dt, world: world)
            } else {
                keepGroundedOrOnPerch(dt: dt, world: world)
            }
            stepTeaseCursorArm(dt: dt, target: target)
            return

        case .dangling:
            opacity = 1.0
            isHiddenOffscreen = false
            isFalling = true
            stepGravityDrop(dt: dt, world: world)
            return

        default:
            break
        }

        // Default grounded / perched / falling behavior for reactive & idle intents.
        opacity = 1.0
        isHiddenOffscreen = false

        if isFalling {
            stepGravityDrop(dt: dt, world: world)
        } else {
            keepGroundedOrOnPerch(dt: dt, world: world)
        }

        // Optional celebratory Gomu Bazooka arm flash (e.g. Trash emptied)
        if bazookaArmRemaining > 0 {
            bazookaArmRemaining = max(0, bazookaArmRemaining - dt)
            let shoulder = shoulderPoint()
            let dir: CGFloat = facingRight ? 1 : -1
            let reach = characterSize * 1.45
            rubberArmStart = shoulder
            rubberArmEnd = CGPoint(x: shoulder.x + dir * reach, y: shoulder.y - characterSize * 0.12)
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

        let screen = world.screen

        switch intent {
        case .fleeOffscreen:
            fleeElapsed = 0
            activePerchWindowID = nil
            isFalling = false
            isHiddenOffscreen = false
            opacity = 1.0
            let goLeft = position.x < screen.frame.midX
            fleeTargetX = goLeft
                ? screen.frame.minX - characterSize * 0.85
                : screen.frame.maxX + characterSize * 0.85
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
            if isHiddenOffscreen || opacity < 0.5 || previousIntent == .fleeOffscreen || previousIntent == .stealthHide {
                if let notch = screen.notchRect {
                    position = CGPoint(x: notch.midX, y: notch.minY + 4)
                } else if position.x <= screen.frame.midX {
                    position = CGPoint(
                        x: screen.frame.minX - characterSize * 0.55,
                        y: screen.visibleFrame.minY
                    )
                    facingRight = true
                } else {
                    position = CGPoint(
                        x: screen.frame.maxX + characterSize * 0.55,
                        y: screen.visibleFrame.minY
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
            isHiddenOffscreen = false
            opacity = 1.0
            if let notch = screen.notchRect {
                let target = notchPeekTarget(notch: notch, screen: screen)
                if hypot(target.x - position.x, target.y - position.y) > 40,
                   traversalStyle == .rubberSlingshot {
                    slingshotArmRemaining = 0.32
                    slingshotAnchor = CGPoint(x: target.x, y: notch.minY)
                }
            }

        case .warnLowBattery(let anchor),
             .warnCriticalBattery(let anchor),
             .networkLost(let anchor):
            activePerchWindowID = nil
            isFalling = false
            isHiddenOffscreen = false
            opacity = 1.0
            let target = menuBarAnchorTarget(anchor: anchor, screen: screen)
            if hypot(target.x - position.x, target.y - position.y) > 20,
               traversalStyle == .rubberSlingshot || presentation.usesRubberArm {
                slingshotArmRemaining = 0.36
                slingshotAnchor = CGPoint(
                    x: target.x,
                    y: screen.frame.maxY - screen.menuBarHeight
                )
            }

        case .perchOnWindow(let targetWindow):
            isFalling = false
            isHiddenOffscreen = false
            opacity = 1.0
            let sameWindow = (activePerchWindowID == targetWindow.windowID)
            if !sameWindow,
               let liveWindow = world.windows.first(where: { $0.windowID == targetWindow.windowID }) {
                let target = windowPerchTarget(for: liveWindow, screen: screen)
                if hypot(target.x - position.x, target.y - position.y) > 28,
                   traversalStyle == .rubberSlingshot {
                    slingshotArmRemaining = 0.34
                    slingshotAnchor = target
                }
            }

        case .perchOnSearchBar(let rect):
            let wasSearchBarPerch: Bool
            if case .perchOnSearchBar = previousIntent {
                wasSearchBarPerch = true
            } else {
                wasSearchBarPerch = false
            }
            activePerchWindowID = nil
            isFalling = false
            isHiddenOffscreen = false
            opacity = 1.0
            let activeRect = world.searchBarFrame ?? rect
            let target = searchBarPerchTarget(for: activeRect, screen: screen)
            if !wasSearchBarPerch,
               hypot(target.x - position.x, target.y - position.y) > 28,
               traversalStyle == .rubberSlingshot {
                slingshotArmRemaining = 0.30
                slingshotAnchor = target
            }

        case .walkTo:
            activePerchWindowID = nil
            slingshotArmRemaining = 0
            slingshotAnchor = nil

        case .relievedPowerConnected:
            activePerchWindowID = nil
            if position.y > screen.visibleFrame.minY + 2 {
                isFalling = true
                velocity = CGVector(dx: 0, dy: -40)
            }

        case .teaseCursor:
            if case .teaseCursor = previousIntent {
                // Keep arm smoothly extended as cursor moves.
            } else {
                teaseArmProgress = 0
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
             .remoteClipboardCaught,
             .wakeStartled,
             .celebrateMilestone:
            if !isFalling && !isHiddenOffscreen && activePerchWindowID == nil {
                velocity.dy = max(velocity.dy, 220)
                isFalling = true
            }

        case .externalDeviceMounted:
            activePerchWindowID = nil
            facingRight = position.x >= screen.visibleFrame.midX

        default:
            break
        }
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
            rubberArmStart = nil
            rubberArmEnd = nil
        }
    }

    private func stepPeekBackIn(dt: TimeInterval, world: WorldState) {
        let screen = world.screen
        isHiddenOffscreen = false
        opacity = 1.0

        let target: CGPoint
        if let notch = screen.notchRect {
            target = notchPeekTarget(notch: notch, screen: screen)
        } else {
            let halfW = characterSize * 0.5
            let fromLeft = position.x <= screen.frame.midX
            let peekX = fromLeft
                ? screen.visibleFrame.minX + halfW + 18
                : screen.visibleFrame.maxX - halfW - 18
            facingRight = fromLeft
            target = CGPoint(x: peekX, y: screen.visibleFrame.minY)
        }

        moveSmoothly(toward: target, speed: 420, dt: dt)
    }

    private func stepPeekFromNotch(
        dt: TimeInterval,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) {
        let screen = world.screen
        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false

        let target: CGPoint
        if let notch = screen.notchRect {
            target = notchPeekTarget(notch: notch, screen: screen)
        } else {
            target = CGPoint(
                x: clampX(screen.visibleFrame.midX, in: screen),
                y: screen.frame.maxY - screen.menuBarHeight - characterSize * 0.68
            )
        }

        let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
        updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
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
    }

    private func stepWindowPerch(
        dt: TimeInterval,
        targetWindow: WindowInfo,
        world: WorldState,
        traversalStyle: TraversalStyle
    ) -> Bool {
        guard let liveWindow = world.windows.first(where: { $0.windowID == targetWindow.windowID }) else {
            if activePerchWindowID == targetWindow.windowID || position.y > world.screen.visibleFrame.minY + 2 {
                activePerchWindowID = nil
                isFalling = true
                velocity = CGVector(dx: 0, dy: -40)
            }
            return false
        }

        isHiddenOffscreen = false
        opacity = 1.0
        isFalling = false
        activePerchWindowID = liveWindow.windowID

        let target = windowPerchTarget(for: liveWindow, screen: world.screen)
        let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
        updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
        return true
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

        let target = searchBarPerchTarget(for: rect, screen: world.screen)
        let arrived = moveSmoothly(toward: target, speed: Self.slingshotSpeed, dt: dt)
        updateSlingshotArm(dt: dt, arrived: arrived, traversalStyle: traversalStyle)
    }

    private func stepWalk(dt: TimeInterval, targetX rawTargetX: CGFloat, world: WorldState) {
        let screen = world.screen
        isHiddenOffscreen = false
        opacity = 1.0

        let clampedTargetX = clampX(rawTargetX, in: screen)
        let dx = clampedTargetX - position.x
        let floorY = screen.visibleFrame.minY

        if abs(dx) > 2.0 {
            let stepX = min(abs(dx), Self.walkSpeed * dt)
            let dir: CGFloat = dx >= 0 ? 1 : -1
            position.x += dir * stepX
            facingRight = dir >= 0
            velocity.dx = dir * Self.walkSpeed
            isMoving = true
        } else {
            position.x = clampedTargetX
            velocity.dx = 0
            isMoving = false
        }

        if position.y > floorY + 0.5 || isFalling {
            velocity.dy -= Self.gravity * dt
            position.y += velocity.dy * dt
            if position.y <= floorY {
                position.y = floorY
                velocity.dy = 0
                isFalling = false
            }
        } else {
            position.y = floorY
            velocity.dy = 0
        }
    }

    private func keepGroundedOrOnPerch(dt: TimeInterval, world: WorldState) {
        let screen = world.screen

        if let perchID = activePerchWindowID {
            if let win = world.windows.first(where: { $0.windowID == perchID }) {
                let targetY = windowPerchY(for: win, screen: screen)
                let minX = max(screen.visibleFrame.minX + characterSize * 0.5, win.appKitFrame.minX + 16)
                let maxX = min(screen.visibleFrame.maxX - characterSize * 0.5, win.appKitFrame.maxX - 16)
                if minX <= maxX {
                    position.x = min(max(position.x, minX), maxX)
                }
                position.y = targetY
                velocity = .zero
                return
            } else {
                // Perched window closed or vanished: start falling with gravity!
                activePerchWindowID = nil
                isFalling = true
                velocity = CGVector(dx: 0, dy: -40)
                stepGravityDrop(dt: dt, world: world)
                return
            }
        }

        let floorY = screen.visibleFrame.minY
        if position.y > floorY + 2 {
            isFalling = true
            velocity = CGVector(dx: 0, dy: -40)
            stepGravityDrop(dt: dt, world: world)
            return
        }

        position.x = clampX(position.x, in: screen)
        position.y = floorY
        velocity = .zero
    }

    private func stepGravityDrop(dt: TimeInterval, world: WorldState) {
        let screen = world.screen
        let landing = landingSurface(at: position, world: world)

        velocity.dy -= Self.gravity * dt
        velocity.dx *= pow(0.08, dt)
        position.x = clampX(position.x + velocity.dx * dt, in: screen)
        position.y += velocity.dy * dt

        if position.y <= landing.y {
            position.y = landing.y
            if abs(velocity.dy) > 190 {
                // Subtle cartoon bounce on landing
                velocity.dy = -velocity.dy * 0.26
            } else {
                velocity = .zero
                isFalling = false
                activePerchWindowID = landing.windowID
            }
        }
    }

    private func stepTeaseCursorArm(dt: TimeInterval, target: CGPoint) {
        teaseArmProgress = min(1.0, teaseArmProgress + CGFloat(dt / 0.16))
        facingRight = target.x >= position.x

        let shoulder = shoulderPoint()
        let dx = target.x - shoulder.x
        let dy = target.y - shoulder.y
        let dist = hypot(dx, dy)

        let fullEnd: CGPoint
        if dist > 1 {
            let clamped = min(dist, Self.maxRubberArmLength)
            fullEnd = CGPoint(
                x: shoulder.x + (dx / dist) * clamped,
                y: shoulder.y + (dy / dist) * clamped
            )
        } else {
            fullEnd = CGPoint(x: shoulder.x + (facingRight ? 28 : -28), y: shoulder.y + 12)
        }

        rubberArmStart = shoulder
        rubberArmEnd = CGPoint(
            x: shoulder.x + (fullEnd.x - shoulder.x) * teaseArmProgress,
            y: shoulder.y + (fullEnd.y - shoulder.y) * teaseArmProgress
        )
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

        if (!arrived || slingshotArmRemaining > 0), let anchor = slingshotAnchor {
            isSlingshotting = true
            rubberArmStart = shoulderPoint()
            rubberArmEnd = anchor
        } else {
            isSlingshotting = false
            rubberArmStart = nil
            rubberArmEnd = nil
            slingshotAnchor = nil
        }
    }

    private func menuBarAnchorTarget(anchor: MenuBarAnchor, screen: ScreenGeometry) -> CGPoint {
        let rawX: CGFloat
        switch anchor {
        case .batteryIcon:
            rawX = screen.batteryAnchorX
        case .wifiIcon:
            rawX = screen.wifiAnchorX
        }
        let targetX = clampX(rawX, in: screen)
        let targetY = max(
            screen.visibleFrame.minY,
            screen.frame.maxY - screen.menuBarHeight - characterSize
        )
        return CGPoint(x: targetX, y: targetY)
    }

    private func windowPerchTarget(for window: WindowInfo, screen: ScreenGeometry) -> CGPoint {
        let frame = window.appKitFrame
        let halfW = characterSize * 0.5
        // Perch along top-right 60% of the window title bar so top-left traffic lights stay clear.
        let safeLeft = frame.minX + max(frame.width * 0.40, 72)
        let preferredX = frame.minX + frame.width * 0.72
        let upperBound = frame.maxX - halfW - 6
        let lowerBound = min(safeLeft, upperBound)
        let rawX = min(max(preferredX, lowerBound), max(lowerBound, upperBound))
        let clampedX = clampX(rawX, in: screen)
        let clampedY = windowPerchY(for: window, screen: screen)
        return CGPoint(x: clampedX, y: clampedY)
    }

    private func windowPerchY(for window: WindowInfo, screen: ScreenGeometry) -> CGFloat {
        let topLimit = screen.frame.maxY - screen.menuBarHeight - characterSize * 0.45
        return min(max(window.appKitFrame.maxY, screen.visibleFrame.minY), topLimit)
    }

    private func searchBarPerchTarget(for rect: CGRect, screen: ScreenGeometry) -> CGPoint {
        let targetX = clampX(rect.midX, in: screen)
        let maxY = screen.frame.maxY - screen.menuBarHeight - characterSize * 0.45
        let targetY = min(max(rect.maxY, screen.visibleFrame.minY), maxY)
        return CGPoint(x: targetX, y: targetY)
    }

    private func notchPeekTarget(notch: CGRect, screen: ScreenGeometry) -> CGPoint {
        let minNotchX = notch.minX + characterSize * 0.35
        let maxNotchX = notch.maxX - characterSize * 0.35
        let x: CGFloat
        if minNotchX <= maxNotchX {
            x = min(max(notch.midX, minNotchX), maxNotchX)
        } else {
            x = clampX(notch.midX, in: screen)
        }
        // Tuck top ~35% behind notch so eyes & hat brim peek below notch bottom edge.
        let y = min(
            notch.minY - characterSize * 0.65,
            screen.frame.maxY - characterSize * 0.45
        )
        return CGPoint(x: x, y: max(screen.visibleFrame.minY, y))
    }

    private func landingSurface(at point: CGPoint, world: WorldState) -> (y: CGFloat, windowID: UInt32?) {
        let floorY = world.screen.visibleFrame.minY
        var bestY = floorY
        var bestWindowID: UInt32?

        for window in world.windows {
            let wf = window.appKitFrame
            let minX = wf.minX + 12
            let maxX = wf.maxX - 12
            guard minX <= maxX, point.x >= minX && point.x <= maxX else { continue }
            let surfaceY = wf.maxY
            if surfaceY <= point.y + 8 && surfaceY > bestY {
                let topLimit = world.screen.frame.maxY - world.screen.menuBarHeight - characterSize * 0.45
                if surfaceY <= topLimit {
                    bestY = surfaceY
                    bestWindowID = window.windowID
                }
            }
        }

        return (bestY, bestWindowID)
    }

    private func clampX(_ x: CGFloat, in screen: ScreenGeometry) -> CGFloat {
        let halfW = characterSize * 0.5
        let minX = screen.visibleFrame.minX + halfW
        let maxX = screen.visibleFrame.maxX - halfW
        guard minX <= maxX else { return screen.visibleFrame.midX }
        return min(max(x, minX), maxX)
    }

    private func clampHorizontal(_ point: CGPoint, in screen: ScreenGeometry) -> CGPoint {
        CGPoint(
            x: clampX(point.x, in: screen),
            y: max(screen.visibleFrame.minY, min(point.y, screen.frame.maxY - characterSize * 0.35))
        )
    }
}
