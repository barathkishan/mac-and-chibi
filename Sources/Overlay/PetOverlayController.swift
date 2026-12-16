import AppKit
import QuartzCore
import MacAndChibiCore

/// Coordinates PhysicsEngine, PetWindow, PetCanvasView, and EffectsOverlayWindow
/// on a 60 FPS MainActor loop while remaining decoupled from Brain & CharacterKit.
@MainActor
public final class PetOverlayController {
    // MARK: - Public Properties & Callbacks

    public let physics: PhysicsEngine
    public var onUserEvent: ((MacEvent) -> Void)?
    public var onBeforePasteboardWrite: (() -> Void)?
    public var onThrowSettled: ((CGPoint) -> Void)?
    public private(set) var isHiddenByUser: Bool = false

    // MARK: - Windows & Views

    private let petCanvasView: PetCanvasView
    private let petWindow: PetWindow
    private let effectsWindow: EffectsOverlayWindow

    // MARK: - Runtime State

    private var timer: Timer?
    private var lastTickTimestamp: CFTimeInterval = 0
    private var animationElapsed: TimeInterval = 0
    private var isStarted: Bool = false

    private var latestIntent: CompanionIntent = .idleSit
    private var latestPresentation: IntentPresentation = IntentPresentation(primarySprite: .idle_sit)
    private var latestBubbleText: String?
    private var latestWorld: WorldState
    private var latestPack: (any CharacterPack)?

    // Cached sprites per CharacterPack.id
    private var spriteCache: [String: [CharacterSpriteID: NSImage]] = [:]

    // MARK: - Init

    public init(initialSize: CGFloat = 68) {
        let clampedSize = PhysicsEngine.clampSize(initialSize)
        let initialWorld = Self.makeInitialWorldState()
        let startPos = CGPoint(
            x: initialWorld.screen.playableFrame.midX,
            y: initialWorld.screen.playableFrame.minY
        )
        let padding = PetWindow.padding(for: clampedSize)

        self.latestWorld = initialWorld
        self.physics = PhysicsEngine(initialPosition: startPos, characterSize: clampedSize)
        self.petCanvasView = PetCanvasView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: clampedSize + padding,
                height: clampedSize + padding
            )
        )
        self.petCanvasView.characterSize = clampedSize
        self.petWindow = PetWindow(contentView: self.petCanvasView, initialSize: clampedSize)
        self.effectsWindow = EffectsOverlayWindow(screenFrame: initialWorld.screen.frame)

        wireCanvasCallbacks()
        wirePhysicsCallbacks()
    }

    // MARK: - Public Lifecycle & Updates

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        lastTickTimestamp = CACurrentMediaTime()

        if !isHiddenByUser {
            showWindows()
        }

        let newTimer = Timer(
            timeInterval: 1.0 / 60.0,
            target: self,
            selector: #selector(handleFrameTick),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
        renderCurrentFrame(dt: 0)
    }

    public func stop() {
        isStarted = false
        timer?.invalidate()
        timer = nil
        petCanvasView.cancelHoverTracking()
        petWindow.orderOut(nil)
        effectsWindow.orderOut(nil)
    }

    public func update(
        intent: CompanionIntent,
        presentation: IntentPresentation,
        bubbleText: String?,
        world: WorldState,
        pack: CharacterPack
    ) {
        if latestIntent != intent || latestPresentation != presentation {
            animationElapsed = 0
        }
        latestIntent = intent
        latestPresentation = presentation
        latestBubbleText = bubbleText
        latestWorld = world
        latestPack = pack
    }

    public func setCharacterSize(_ size: CGFloat) {
        let clamped = PhysicsEngine.clampSize(size)
        physics.characterSize = clamped
        petCanvasView.characterSize = clamped
        if isStarted && !isHiddenByUser {
            renderCurrentFrame(dt: 0)
        }
    }

    public func setHiddenByUser(_ hidden: Bool) {
        guard isHiddenByUser != hidden else { return }
        isHiddenByUser = hidden

        if hidden {
            petCanvasView.cancelHoverTracking()
            petWindow.setNotchOverlayMode(false)
            petWindow.updateLayout(
                bottomCenter: physics.position,
                characterSize: physics.characterSize,
                opacity: 0,
                isHidden: true
            )
            effectsWindow.update(
                dt: 0,
                screen: latestWorld.screen,
                characterBottomCenter: physics.position,
                characterSize: physics.characterSize,
                rubberArmStart: nil,
                rubberArmEnd: nil,
                particle: .none,
                bubbleText: nil,
                isHidden: true
            )
            petWindow.orderOut(nil)
            effectsWindow.orderOut(nil)
        } else if isStarted {
            showWindows()
            lastTickTimestamp = CACurrentMediaTime()
            renderCurrentFrame(dt: 0)
        }
    }

    // MARK: - Private Loop & Rendering

    @objc private func handleFrameTick() {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastTickTimestamp, 0), 0.05)
        lastTickTimestamp = now

        guard !isHiddenByUser else { return }

        animationElapsed += dt
        let traversalStyle = latestPack?.traversalStyle ?? .rubberSlingshot
        physics.step(
            dt: dt,
            intent: latestIntent,
            presentation: latestPresentation,
            world: latestWorld,
            traversalStyle: traversalStyle,
            liveMouseLocation: NSEvent.mouseLocation
        )

        renderCurrentFrame(dt: dt)
    }

    private func renderCurrentFrame(dt: TimeInterval) {
        let hidden = isHiddenByUser || physics.isHiddenOffscreen || physics.opacity <= 0.01

        let spriteID = resolvedSpriteID()
        if let pack = latestPack {
            petCanvasView.image = cachedSprite(for: spriteID, pack: pack)
                ?? cachedSprite(for: fallbackSpriteID(for: spriteID), pack: pack)
                ?? cachedSprite(for: latestPresentation.primarySprite, pack: pack)
                ?? cachedSprite(for: .idle_sit, pack: pack)
        }

        let isDropHover = petCanvasView.isDragHoveringContent
        let effectiveFacingRight: Bool
        let effectiveVerticalOffset: CGFloat
        if isDropHover {
            let mouseX = NSEvent.mouseLocation.x
            if abs(mouseX - physics.position.x) > 4 {
                effectiveFacingRight = mouseX >= physics.position.x
            } else {
                effectiveFacingRight = physics.facingRight
            }
            effectiveVerticalOffset = abs(sin(CGFloat(animationElapsed) * 10.0)) * 4.0
        } else {
            effectiveFacingRight = physics.facingRight
            effectiveVerticalOffset = physics.verticalBounceOffset
        }

        petCanvasView.facingRight = effectiveFacingRight
        petCanvasView.characterSize = physics.characterSize
        petCanvasView.scaleX = physics.scaleX
        petCanvasView.scaleY = physics.scaleY
        petCanvasView.rotationRadians = physics.rotationRadians
        petCanvasView.verticalOffset = effectiveVerticalOffset
        petCanvasView.isTopAnchored = (
            spriteID == .hang_tired
            || spriteID == .notch_head_0
            || spriteID == .notch_head_1
            || spriteID == .notch_head_2
            || spriteID == .notch_head_3
        )

        petWindow.setNotchOverlayMode(physics.isNotchPeekActive && !hidden)
        petWindow.updateLayout(
            bottomCenter: physics.position,
            characterSize: physics.characterSize,
            opacity: physics.opacity,
            isHidden: isHiddenByUser || physics.isHiddenOffscreen
        )

        let activeParticle = resolvedParticle(hidden: hidden)
        let visualBounds = Self.visualVerticalBounds(for: spriteID)

        effectsWindow.update(
            dt: dt,
            screen: latestWorld.screen,
            characterBottomCenter: physics.position,
            characterSize: physics.characterSize,
            rubberArmStart: physics.rubberArmStart,
            rubberArmEnd: physics.rubberArmEnd,
            particle: activeParticle,
            bubbleText: hidden ? nil : latestBubbleText,
            isHidden: hidden,
            triggersIncomingParcelArc: latestPresentation.triggersIncomingParcelArc,
            intentElapsed: physics.intentElapsed,
            isDragHoveringContent: petCanvasView.isDragHoveringContent,
            visualTopRatio: visualBounds.topRatio,
            visualBottomRatio: visualBounds.bottomRatio
        )
    }

    private static func visualVerticalBounds(for spriteID: CharacterSpriteID) -> (bottomRatio: CGFloat, topRatio: CGFloat) {
        switch spriteID {
        case .idle_sit, .full_belly, .gear2, .jump_crouch:
            return (0.0, 0.69)
        case .perch_sit, .catch_happy, .drop_ready:
            return (0.0, 0.78)
        case .nap, .peek_notch:
            return (0.0, 0.59)
        case .drag_dangle, .jump_up, .wall_bonk, .phone_leap_catch, .search_hang_0, .search_hang_1:
            return (0.11, 0.89)
        case .fall_straight:
            return (0.07, 0.93)
        case .air_tumble:
            return (0.21, 0.79)
        case .hang_tired:
            return (0.11, 1.0)
        case .notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3:
            return (0.50, 1.0)
        case .notch_down_0, .notch_down_1, .notch_down_2, .notch_down_3:
            return (0.14, 1.0)
        default:
            return (0.0, 0.86)
        }
    }

    private func resolvedParticle(hidden: Bool) -> ParticleKind {
        guard !hidden, !physics.isDragging else { return .none }
        let isSprint: Bool
        if case .sprintTo = latestIntent {
            isSprint = true
        } else {
            isSprint = false
        }
        if physics.isMoving && !physics.isFalling && (isSprint || physics.isFollowingCursor) {
            return .dustPuff
        }
        if physics.isLandingDustBurst && latestPresentation.particle == .none {
            return .dustPuff
        }
        if latestPresentation.particle == .dustPuff {
            return .none
        }
        return latestPresentation.particle
    }

    private func resolvedSpriteID() -> CharacterSpriteID {
        if physics.isDragging {
            return .drag_dangle
        }
        if petCanvasView.isDragHoveringContent {
            return .drop_ready
        }
        if physics.wallBonkRemaining > 0 {
            return .wall_bonk
        }
        if physics.isThrown {
            return .air_tumble
        }
        if physics.isStraightFall && physics.isFalling {
            return .fall_straight
        }
        switch physics.notchPhase {
        case .crouch:
            return .jump_crouch
        case .slingshotClimb:
            return .jump_up
        case .peekOut:
            let notchFrames: [CharacterSpriteID] = [.notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3]
            let interval = max(0.14, latestPresentation.frameInterval)
            let index = Int(animationElapsed / interval) % notchFrames.count
            return notchFrames[index]
        case .none:
            break
        }
        if physics.isCrouchingBeforeJump {
            return .jump_crouch
        }
        if physics.isJumpingArc {
            return .jump_up
        }
        if physics.isSlingshotting {
            return .gomu_grab
        }
        if physics.isFalling && latestIntent != .remoteClipboardCaught {
            return .drag_dangle
        }
        if physics.isFollowingCursor && physics.isMoving {
            let strollFrames: [CharacterSpriteID] = [.stroll_0, .stroll_1, .stroll_2, .stroll_3]
            let index = Int(physics.strideDistance / 20) % strollFrames.count
            return strollFrames[index]
        }

        switch latestIntent {
        case .remoteClipboardCaught:
            if physics.intentElapsed < 0.38 {
                return .phone_look_up
            } else if physics.intentElapsed < 0.78 {
                return .phone_leap_catch
            } else {
                return .phone_victory
            }

        case .teaseCursor:
            return physics.intentElapsed < 0.18 ? .tease_windup : .gomu_grab

        case .walkTo, .strollTo, .sprintTo:
            if !physics.isMoving {
                return .idle_stand
            }

        default:
            break
        }

        let frames = latestPresentation.frames
        guard !frames.isEmpty else {
            return latestPresentation.primarySprite
        }

        if latestPresentation.speedCoupledFrames {
            let strideStep: CGFloat = frames.count >= 5 ? 22 : 26
            let index = Int(physics.strideDistance / strideStep) % frames.count
            return frames[index]
        }

        if frames.count > 1 && latestPresentation.frameInterval > 0 {
            let interval = max(0.06, latestPresentation.frameInterval)
            let rawIndex = Int(animationElapsed / interval)
            let index = latestPresentation.loopAnimation
                ? (rawIndex % frames.count)
                : min(rawIndex, frames.count - 1)
            return frames[index]
        }

        return frames[0]
    }

    private func fallbackSpriteID(for spriteID: CharacterSpriteID) -> CharacterSpriteID {
        switch spriteID {
        case .wall_bonk:
            return .shocked_loud
        case .air_tumble, .fall_straight:
            return .drag_dangle
        case .drop_ready:
            return .catch_happy
        case .jump_crouch:
            return .idle_sit
        case .jump_up:
            return .catch_happy
        case .phone_look_up:
            return .peek_notch
        case .phone_leap_catch, .phone_victory:
            return .catch_happy
        case .tease_windup:
            return .gomu_grab
        case .idle_stand, .idle_blink, .idle_hat_adjust, .idle_shadow_punch:
            return .idle_sit
        case .notch_down_0, .notch_down_1, .notch_down_2, .notch_down_3,
             .notch_head_0, .notch_head_1, .notch_head_2, .notch_head_3:
            return .peek_notch
        case .search_hang_0, .search_hang_1:
            return .hang_tired
        case .run_0, .run_1, .run_2, .run_3, .run_4, .run_5,
             .walk_a, .walk_b,
             .stroll_0, .stroll_1, .stroll_2, .stroll_3:
            return .walk_1
        default:
            return latestPresentation.primarySprite
        }
    }

    private func cachedSprite(for spriteID: CharacterSpriteID, pack: CharacterPack) -> NSImage? {
        if let cached = spriteCache[pack.id]?[spriteID] {
            return cached
        }
        guard let url = pack.spriteURL(for: spriteID),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        var packCache = spriteCache[pack.id] ?? [:]
        packCache[spriteID] = image
        spriteCache[pack.id] = packCache
        return image
    }

    private func showWindows() {
        petWindow.orderFrontRegardless()
        effectsWindow.orderFrontRegardless()
        effectsWindow.order(.above, relativeTo: petWindow.windowNumber)
    }

    private func wireCanvasCallbacks() {
        petCanvasView.onDoubleClicked = { [weak self] in
            self?.onUserEvent?(.userDoubleClicked)
        }
        petCanvasView.onHoverLingered = { [weak self] in
            self?.onUserEvent?(.userHoverLingered)
        }
        petCanvasView.onDragStarted = { [weak self] in
            guard let self else { return }
            self.physics.beginDrag(at: self.physics.position)
            self.onUserEvent?(.userDragStarted)
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onDragMoved = { [weak self] newBottomCenter in
            guard let self else { return }
            self.physics.dragTo(newBottomCenter)
            let traversalStyle = self.latestPack?.traversalStyle ?? .rubberSlingshot
            self.physics.step(
                dt: 1.0 / 60.0,
                intent: self.latestIntent,
                presentation: self.latestPresentation,
                world: self.latestWorld,
                traversalStyle: traversalStyle,
                liveMouseLocation: NSEvent.mouseLocation
            )
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onDragEnded = { [weak self] finalBottomCenter, releaseVelocity in
            guard let self else { return }
            self.physics.endDrag(
                at: finalBottomCenter,
                releaseVelocity: releaseVelocity,
                world: self.latestWorld
            )
            self.onUserEvent?(.userDragEnded(position: finalBottomCenter))
            let traversalStyle = self.latestPack?.traversalStyle ?? .rubberSlingshot
            self.physics.step(
                dt: 1.0 / 60.0,
                intent: self.latestIntent,
                presentation: self.latestPresentation,
                world: self.latestWorld,
                traversalStyle: traversalStyle,
                liveMouseLocation: NSEvent.mouseLocation
            )
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onDragHoverChanged = { [weak self] _ in
            guard let self else { return }
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onBeforePasteboardWrite = { [weak self] in
            self?.onBeforePasteboardWrite?()
        }
        petCanvasView.onContentDroppedToClipboard = { [weak self] in
            self?.onUserEvent?(.contentDroppedToClipboard)
        }
    }

    private func wirePhysicsCallbacks() {
        physics.onThrowSettled = { [weak self] settledPosition in
            guard let self else { return }
            self.onThrowSettled?(settledPosition)
            self.onUserEvent?(.throwSettled(position: settledPosition))
        }
    }

    private static func makeInitialWorldState() -> WorldState {
        guard let main = NSScreen.main else {
            return WorldState()
        }
        let geometry = ScreenGeometry(
            frame: main.frame,
            visibleFrame: main.visibleFrame,
            playableFrame: main.visibleFrame,
            notchRect: nil,
            batteryAnchorX: main.frame.maxX - 110,
            wifiAnchorX: main.frame.maxX - 144,
            menuBarHeight: max(24, main.frame.maxY - main.visibleFrame.maxY)
        )
        return WorldState(screen: geometry)
    }
}
