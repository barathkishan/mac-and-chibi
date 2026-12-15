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
            x: initialWorld.screen.visibleFrame.midX,
            y: initialWorld.screen.visibleFrame.minY
        )

        self.latestWorld = initialWorld
        self.physics = PhysicsEngine(initialPosition: startPos, characterSize: clampedSize)
        self.petCanvasView = PetCanvasView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: clampedSize + PetWindow.spritePadding,
                height: clampedSize + PetWindow.spritePadding
            )
        )
        self.petCanvasView.characterSize = clampedSize
        self.petWindow = PetWindow(contentView: self.petCanvasView, initialSize: clampedSize)
        self.effectsWindow = EffectsOverlayWindow(screenFrame: initialWorld.screen.frame)

        wireCanvasCallbacks()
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
            traversalStyle: traversalStyle
        )

        renderCurrentFrame(dt: dt)
    }

    private func renderCurrentFrame(dt: TimeInterval) {
        let hidden = isHiddenByUser || physics.isHiddenOffscreen || physics.opacity <= 0.01

        let spriteID = resolvedSpriteID()
        if let pack = latestPack {
            petCanvasView.image = cachedSprite(for: spriteID, pack: pack)
                ?? cachedSprite(for: latestPresentation.primarySprite, pack: pack)
                ?? cachedSprite(for: .idle_sit, pack: pack)
        }

        petCanvasView.facingRight = physics.facingRight
        petCanvasView.characterSize = physics.characterSize

        petWindow.updateLayout(
            bottomCenter: physics.position,
            characterSize: physics.characterSize,
            opacity: physics.opacity,
            isHidden: isHiddenByUser || physics.isHiddenOffscreen
        )

        let activeParticle: ParticleKind = (hidden || physics.isDragging)
            ? .none
            : latestPresentation.particle

        effectsWindow.update(
            dt: dt,
            screen: latestWorld.screen,
            characterBottomCenter: physics.position,
            characterSize: physics.characterSize,
            rubberArmStart: physics.rubberArmStart,
            rubberArmEnd: physics.rubberArmEnd,
            particle: activeParticle,
            bubbleText: hidden ? nil : latestBubbleText,
            isHidden: hidden
        )
    }

    private func resolvedSpriteID() -> CharacterSpriteID {
        if physics.isDragging || physics.isFalling {
            return .drag_dangle
        }
        if physics.isSlingshotting {
            return .gomu_grab
        }
        if case .walkTo = latestIntent {
            if !physics.isMoving {
                return .idle_sit
            }
            let interval = max(0.08, latestPresentation.frameInterval)
            let frameIndex = Int(animationElapsed / interval) % 2
            let secondFrame = latestPresentation.alternateSprite ?? .walk_2
            return frameIndex == 0 ? latestPresentation.primarySprite : secondFrame
        }
        if let alternate = latestPresentation.alternateSprite, latestPresentation.frameInterval > 0 {
            let interval = max(0.06, latestPresentation.frameInterval)
            let frameIndex = Int(animationElapsed / interval) % 2
            return frameIndex == 0 ? latestPresentation.primarySprite : alternate
        }
        return latestPresentation.primarySprite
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
        }
        petCanvasView.onDragMoved = { [weak self] newBottomCenter in
            self?.physics.dragTo(newBottomCenter)
        }
        petCanvasView.onDragEnded = { [weak self] finalBottomCenter in
            guard let self else { return }
            self.physics.endDrag(at: finalBottomCenter, world: self.latestWorld)
            self.onUserEvent?(.userDragEnded(position: finalBottomCenter))
        }
        petCanvasView.onBeforePasteboardWrite = { [weak self] in
            self?.onBeforePasteboardWrite?()
        }
        petCanvasView.onContentDroppedToClipboard = { [weak self] in
            self?.onUserEvent?(.contentDroppedToClipboard)
        }
    }

    private static func makeInitialWorldState() -> WorldState {
        guard let main = NSScreen.main else {
            return WorldState()
        }
        let geometry = ScreenGeometry(
            frame: main.frame,
            visibleFrame: main.visibleFrame,
            notchRect: nil,
            batteryAnchorX: main.frame.maxX - 110,
            wifiAnchorX: main.frame.maxX - 144,
            menuBarHeight: max(24, main.frame.maxY - main.visibleFrame.maxY)
        )
        return WorldState(screen: geometry)
    }
}
