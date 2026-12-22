import AppKit
import QuartzCore
import MacAndChibiCore

/// Coordinates PhysicsEngine, GPU PetWindow/PetCanvasView, and on-demand EffectsOverlayWindow.
/// Uses an adaptive RunLoop timer (60 Hz when moving/interacting, 20 Hz for calm ambient
/// particles/bubbles) and drops into an ultra-low-CPU Idle Sleep state (hardware GPU breathing
/// + 4Hz/1Hz coalesced watchdog) while calm or hidden. Completely decoupled from Brain,
/// CharacterKit, and character traits.
@MainActor
public final class PetOverlayController: NSObject {
    // MARK: - Public Properties & Callbacks

    public let physics: PhysicsEngine
    public var onUserEvent: ((MacEvent) -> Void)?
    public var onDropPayloadReceived: ((DropPayload) -> Void)?
    public var onBeforePasteboardWrite: (() -> Void)?
    public var onThrowSettled: ((CGPoint) -> Void)?
    public var onCursorAttentionChanged: ((Bool) -> Void)?

    public private(set) var isHiddenByUser: Bool = false
    public private(set) var isInIdleSleep: Bool = false
    public private(set) var currentTargetFPS: Int = 60

    public var debugHasAttachedSpriteLayer: Bool {
        petCanvasView.layer != nil && petCanvasView.spriteLayer.superlayer === petCanvasView.layer
    }

    public var debugHasActiveOverlayEffects: Bool {
        effectsWindow.hasActiveVisuals
    }

    public var debugIsPetWindowVisible: Bool {
        petWindow.isVisible && petWindow.alphaValue > 0.01
    }

    // MARK: - Windows & Views

    private let petCanvasView: PetCanvasView
    private let petWindow: PetWindow
    private let effectsWindow: EffectsOverlayWindow

    // MARK: - Scheduling & Runtime State

    private var activeFrameTimer: Timer?
    private var idleWatchdogTimer: Timer?
    private var idleWatchdogInterval: TimeInterval = 0
    private var lastTickTimestamp: CFTimeInterval = 0
    private var animationElapsed: TimeInterval = 0
    private var isStarted: Bool = false
    private var calmStateElapsed: TimeInterval = 0
    private var recentWakeImpulseRemaining: TimeInterval = 0
    private var tickFrameCounter: UInt64 = 0

    private var latestIntent: CompanionIntent = .idleSit
    private var latestPresentation: IntentPresentation = IntentPresentation(primaryPose: .idle_sit)
    private var latestBubbleText: String?
    private var previewBubbleText: String?
    private var previewBubbleExpiresAt: CFTimeInterval = 0
    private var latestWorld: WorldState
    private var latestPack: (any CharacterPack)?
    private var latestVitality: VitalitySnapshot = VitalitySnapshot()
    private var latestBubbleThemeMode: BubbleThemeMode = .auto

    // Per-pack GPU caches (CGImage directly -> zero NSImage bridging per frame)
    private var spriteCache: [String: [PoseID: CGImage]] = [:]
    private var rendererCache: [String: (any CharacterEffectRenderer)?] = [:]
    private var lastRenderedPose: PoseID?

    // Cursor linger & fast-approach tracker
    private var cursorLingerElapsed: TimeInterval = 0
    private var cursorLingerAnchor: CGPoint?
    private var hasFiredCursorLingerForVisit: Bool = false
    private var cursorAwayElapsed: TimeInterval = 0
    private var lastReportedCursorAttention: Bool = false
    private var prevMouseSamplePoint: CGPoint?
    private var prevMouseSampleTime: CFTimeInterval = 0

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

        super.init()
        wireCanvasCallbacks()
        wirePhysicsCallbacks()
    }

    // MARK: - Public Lifecycle & Updates

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        lastTickTimestamp = CACurrentMediaTime()
        calmStateElapsed = 0
        recentWakeImpulseRemaining = 0.65
        tickFrameCounter = 0

        if !isHiddenByUser {
            petWindow.orderFrontRegardless()
        }

        enterActiveMode()
        renderCurrentFrame(dt: 0)
    }

    public func stop() {
        isStarted = false
        tearDownScheduling()
        isInIdleSleep = false
        currentTargetFPS = 0
        calmStateElapsed = 0
        recentWakeImpulseRemaining = 0
        tickFrameCounter = 0
        resetGlobalCursorLinger()
        petCanvasView.setIdleBreathingEnabled(false)
        petCanvasView.cancelHoverTracking()
        petWindow.orderOut(nil)
        effectsWindow.forceOrderOut()
    }

    public func update(
        intent: CompanionIntent,
        presentation: IntentPresentation,
        bubbleText: String?,
        world: WorldState,
        pack: any CharacterPack,
        vitality: VitalitySnapshot = VitalitySnapshot(),
        preferences: CompanionPreferences? = nil
    ) {
        let packChanged = latestPack?.id != pack.id
        let intentOrVisualChanged = latestIntent != intent
            || latestPresentation != presentation
            || latestBubbleText != bubbleText
            || packChanged
            || latestWorld.screen != world.screen
            || latestWorld.allScreens != world.allScreens

        if latestIntent != intent || latestPresentation != presentation {
            animationElapsed = 0
        }

        latestIntent = intent
        latestPresentation = presentation
        latestBubbleText = bubbleText
        latestWorld = world
        latestPack = pack
        latestVitality = vitality
        if let preferences {
            latestBubbleThemeMode = preferences.bubbleThemeMode
            effectsWindow.setBubbleThemeMode(preferences.bubbleThemeMode)
        }

        if packChanged {
            lastRenderedPose = nil
        }

        if intentOrVisualChanged && isStarted && !isHiddenByUser {
            if intent == .stealthHide {
                stepPhysicsImmediate()
                effectsWindow.forceOrderOut()
                petWindow.setNotchOverlayMode(false)
                petWindow.updateLayout(
                    bottomCenter: physics.position,
                    characterSize: physics.characterSize,
                    opacity: 0,
                    isHidden: true
                )
                petWindow.updateShadow(
                    relativeSurfaceY: 0,
                    characterSize: physics.characterSize,
                    visible: false
                )
                petWindow.orderOut(nil)
                enterIdleSleep(hidden: true)
            } else {
                wakeToActiveMode()
                if physics.isHiddenOffscreen || physics.opacity <= 0.01 {
                    stepPhysicsImmediate()
                }
                if !petWindow.isVisible {
                    petWindow.orderFrontRegardless()
                }
                renderCurrentFrame(dt: 0)
            }
        }
    }

    public func setBubbleThemeMode(_ mode: BubbleThemeMode) {
        latestBubbleThemeMode = mode
        effectsWindow.setBubbleThemeMode(mode)
        if isStarted && !isHiddenByUser {
            renderCurrentFrame(dt: 0)
        }
    }

    /// Temporarily displays a sample comic bubble above the companion (used by Settings Preview).
    public func showPreviewBubble(_ text: String, duration: TimeInterval = 3.2) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        previewBubbleText = trimmed
        previewBubbleExpiresAt = CACurrentMediaTime() + max(1.2, duration)
        if isStarted && !isHiddenByUser {
            wakeToActiveMode()
            renderCurrentFrame(dt: 0)
        }
    }

    public func setCharacterSize(_ size: CGFloat) {
        let clamped = PhysicsEngine.clampSize(size)
        physics.characterSize = clamped
        petCanvasView.characterSize = clamped
        if isStarted && !isHiddenByUser {
            wakeToActiveMode()
            renderCurrentFrame(dt: 0)
        }
    }

    public func setHiddenByUser(_ hidden: Bool) {
        guard isHiddenByUser != hidden else { return }
        isHiddenByUser = hidden

        if hidden {
            resetGlobalCursorLinger()
            petCanvasView.setIdleBreathingEnabled(false)
            petCanvasView.cancelHoverTracking()
            petWindow.setNotchOverlayMode(false)
            petWindow.updateLayout(
                bottomCenter: physics.position,
                characterSize: physics.characterSize,
                opacity: 0,
                isHidden: true
            )
            petWindow.updateShadow(relativeSurfaceY: 0, characterSize: physics.characterSize, visible: false)
            petWindow.orderOut(nil)
            effectsWindow.forceOrderOut()
            if isStarted {
                enterIdleSleep(hidden: true)
            }
        } else if isStarted {
            petWindow.orderFrontRegardless()
            lastTickTimestamp = CACurrentMediaTime()
            wakeToActiveMode()
            renderCurrentFrame(dt: 0)
        }
    }

    // MARK: - Active / Idle Sleep Scheduling

    private var activeBubbleText: String? {
        if let preview = previewBubbleText {
            if CACurrentMediaTime() <= previewBubbleExpiresAt {
                return preview
            }
            previewBubbleText = nil
        }
        return latestBubbleText
    }

    private var requiresHighRateAnimation: Bool {
        recentWakeImpulseRemaining > 0
            || !physics.isCalmForIdleSleep
            || cursorLingerElapsed > 0
            || petCanvasView.isDragHoveringContent
            || physics.activeEffectState != nil
            || latestPresentation.effectCue != .none
    }

    private var hasCalmAmbientVisuals: Bool {
        effectsWindow.hasActiveVisuals
            || activeBubbleText != nil
            || latestPresentation.particle != .none
    }

    private var isHighActivityState: Bool {
        requiresHighRateAnimation || hasCalmAmbientVisuals
    }

    private func wakeToActiveMode() {
        recentWakeImpulseRemaining = 0.65
        calmStateElapsed = 0
        guard isStarted else { return }
        if isInIdleSleep || activeFrameTimer == nil || currentTargetFPS != 60 {
            enterActiveMode(fps: 60)
        }
    }

    private func enterActiveMode(fps: Int = 60) {
        isInIdleSleep = false
        idleWatchdogTimer?.invalidate()
        idleWatchdogTimer = nil
        idleWatchdogInterval = 0
        petCanvasView.setIdleBreathingEnabled(false)
        lastTickTimestamp = CACurrentMediaTime()
        configureActiveTimer(fps: fps)
    }

    private func configureActiveTimer(fps: Int) {
        let clampedFPS = max(10, min(60, fps))
        if activeFrameTimer != nil && currentTargetFPS == clampedFPS {
            return
        }
        activeFrameTimer?.invalidate()
        currentTargetFPS = clampedFPS
        let interval: TimeInterval = 1.0 / Double(clampedFPS)
        let tolerance: TimeInterval = clampedFPS >= 60 ? 0.002 : 0.015
        let timer = Timer(
            timeInterval: interval,
            target: self,
            selector: #selector(handleActiveFrameTimer(_:)),
            userInfo: nil,
            repeats: true
        )
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        activeFrameTimer = timer
    }

    private func enterIdleSleep(hidden: Bool) {
        isInIdleSleep = true
        activeFrameTimer?.invalidate()
        activeFrameTimer = nil

        let shouldBreathe = !hidden
            && !isHiddenByUser
            && !physics.isHiddenOffscreen
            && latestIntent != .nap
            && latestIntent != .stealthHide
            && !physics.isNotchPeekActive
            && !physics.isMenuBarPlayHanging
            && !physics.isWallClinging
        petCanvasView.setIdleBreathingEnabled(shouldBreathe)

        let desiredInterval: TimeInterval = hidden ? 1.0 : 0.25
        let desiredTolerance: TimeInterval = hidden ? 0.30 : 0.08
        currentTargetFPS = hidden ? 1 : 4

        guard idleWatchdogTimer == nil || abs(idleWatchdogInterval - desiredInterval) > 0.05 else {
            return
        }
        idleWatchdogTimer?.invalidate()
        idleWatchdogInterval = desiredInterval
        let timer = Timer(
            timeInterval: desiredInterval,
            target: self,
            selector: #selector(handleIdleWatchdogTick),
            userInfo: nil,
            repeats: true
        )
        timer.tolerance = desiredTolerance
        RunLoop.main.add(timer, forMode: .common)
        idleWatchdogTimer = timer
    }

    private func tearDownScheduling() {
        activeFrameTimer?.invalidate()
        activeFrameTimer = nil
        idleWatchdogTimer?.invalidate()
        idleWatchdogTimer = nil
        idleWatchdogInterval = 0
    }

    // MARK: - Frame Ticks

    @objc private func handleActiveFrameTimer(_ timer: Timer) {
        stepFrame(now: CACurrentMediaTime())
    }

    @objc private func handleIdleWatchdogTick() {
        let now = CACurrentMediaTime()
        let wallDT = min(max(now - lastTickTimestamp, 0), 1.0)
        lastTickTimestamp = now

        if isHiddenByUser || physics.isHiddenOffscreen || latestIntent == .stealthHide {
            if effectsWindow.hasActiveVisuals {
                effectsWindow.forceOrderOut()
            }
            if petWindow.isVisible {
                petWindow.orderOut(nil)
            }
            return
        }

        // Check if cursor entered attention zone or approached fast
        let mouseLocation = NSEvent.mouseLocation
        let companionCenter = CGPoint(x: physics.position.x, y: physics.position.y + physics.characterSize * 0.5)
        let engageRadius = max(115, physics.characterSize * 1.65)
        if hypot(mouseLocation.x - companionCenter.x, mouseLocation.y - companionCenter.y) <= engageRadius {
            wakeToActiveMode()
            stepFrame(now: now)
            return
        }

        // Check perched window movement at low frequency (4Hz) while idle
        if let perchID = physics.activePerchWindowID,
           let liveFrame = WindowSensor.liveWindowFrame(for: perchID) {
            if abs(liveFrame.maxY - physics.position.y) > 1.5
                || physics.position.x < liveFrame.minX
                || physics.position.x > liveFrame.maxX {
                wakeToActiveMode()
                stepFrame(now: now)
                return
            }
        }

        // Advance lightweight idle blink / multi-frame sprite cycle at 4Hz without waking full physics
        animationElapsed += wallDT
        if let pack = latestPack {
            let poseContext = physics.makePoseContext(
                intent: latestIntent,
                presentation: latestPresentation,
                animationElapsed: animationElapsed,
                isDragHoveringContent: petCanvasView.isDragHoveringContent
            )
            let pose = pack.resolvePose(context: poseContext)
            if pose != lastRenderedPose {
                lastRenderedPose = pose
                if let img = resolveCachedCGImage(for: pose, pack: pack) {
                    petCanvasView.setSpriteContents(cgImage: img)
                }
            }
        }

        if previewBubbleText != nil && now > previewBubbleExpiresAt {
            previewBubbleText = nil
            renderCurrentFrame(dt: 0)
        }
    }

    private func stepFrame(now: CFTimeInterval) {
        let wallDT = min(max(now - lastTickTimestamp, 0), 0.25)
        let dt = min(wallDT, 0.08)
        lastTickTimestamp = now

        if recentWakeImpulseRemaining > 0 {
            recentWakeImpulseRemaining = max(0, recentWakeImpulseRemaining - wallDT)
        }

        guard !isHiddenByUser else {
            enterIdleSleep(hidden: true)
            return
        }

        tickFrameCounter &+= 1
        petCanvasView.pollAutoReleaseThrowIfNeeded(now: now)

        let mouseLocation = NSEvent.mouseLocation
        updateGlobalCursorLinger(dt: dt, mouseLocation: mouseLocation, now: now)

        animationElapsed += dt

        // Only poll WindowSensor.liveWindowFrame when actually perched on a window:
        // 30Hz while actively drag-riding, 10Hz while calmly perched, 0Hz otherwise.
        let livePerchFrame: CGRect?
        if let perchID = physics.activePerchWindowID {
            let strideDivisor: UInt64 = physics.isWindowDragRiding ? 2 : 6
            livePerchFrame = (tickFrameCounter % strideDivisor == 0)
                ? WindowSensor.liveWindowFrame(for: perchID)
                : nil
        } else {
            livePerchFrame = nil
        }

        let pack = latestPack
        let motionProfile = pack?.motionProfile ?? MotionProfile()
        let abilityProfile = pack?.abilityProfile ?? AbilityProfile()
        let currentMetrics = pack?.metrics(for: lastRenderedPose ?? latestPresentation.primaryPose) ?? SpriteMetrics()

        physics.step(
            dt: dt,
            intent: latestIntent,
            presentation: latestPresentation,
            world: latestWorld,
            motionProfile: motionProfile,
            abilityProfile: abilityProfile,
            vitality: latestVitality,
            poseMetrics: currentMetrics,
            liveMouseLocation: mouseLocation,
            livePerchedWindowFrame: livePerchFrame
        )

        renderCurrentFrame(dt: dt)

        if physics.isHiddenOffscreen || latestIntent == .stealthHide {
            calmStateElapsed = 0
            enterIdleSleep(hidden: true)
        } else if requiresHighRateAnimation {
            calmStateElapsed = 0
            if currentTargetFPS != 60 {
                configureActiveTimer(fps: 60)
            }
        } else if hasCalmAmbientVisuals {
            calmStateElapsed = 0
            if currentTargetFPS != 20 {
                configureActiveTimer(fps: 20)
            }
        } else {
            calmStateElapsed += wallDT
            if calmStateElapsed >= 0.50 {
                enterIdleSleep(hidden: false)
            }
        }
    }

    // MARK: - Rendering

    private func renderCurrentFrame(dt: TimeInterval) {
        let hidden = isHiddenByUser
            || latestIntent == .stealthHide
            || physics.isHiddenOffscreen
            || physics.opacity <= 0.01
        let pack = latestPack

        let pose: PoseID
        let poseMetrics: SpriteMetrics
        if let pack {
            let poseContext = physics.makePoseContext(
                intent: latestIntent,
                presentation: latestPresentation,
                animationElapsed: animationElapsed,
                isDragHoveringContent: petCanvasView.isDragHoveringContent
            )
            pose = pack.resolvePose(context: poseContext)
            poseMetrics = pack.metrics(for: pose)
            lastRenderedPose = pose
            if let cgImage = resolveCachedCGImage(for: pose, pack: pack) {
                petCanvasView.setSpriteContents(cgImage: cgImage)
            }
        } else {
            pose = latestPresentation.primaryPose
            poseMetrics = SpriteMetrics()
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
        petCanvasView.isTopAnchored = poseMetrics.isTopAnchored

        petWindow.setNotchOverlayMode(physics.isNotchPeekActive && !hidden)
        petWindow.updateLayout(
            bottomCenter: physics.position,
            characterSize: physics.characterSize,
            opacity: physics.opacity,
            isHidden: hidden
        )

        if hidden {
            if petWindow.isVisible {
                petWindow.orderOut(nil)
            }
            if effectsWindow.hasActiveVisuals {
                effectsWindow.forceOrderOut()
            }
        } else if isStarted && !petWindow.isVisible {
            petWindow.orderFrontRegardless()
        }

        if let shadowY = physics.shadowSurfaceY, !hidden {
            petWindow.updateShadow(
                relativeSurfaceY: shadowY - physics.position.y,
                characterSize: physics.characterSize,
                visible: true
            )
        } else {
            petWindow.updateShadow(
                relativeSurfaceY: 0,
                characterSize: physics.characterSize,
                visible: false
            )
        }

        let activeParticle = resolvedParticle(hidden: hidden)
        let renderer = pack.flatMap { cachedEffectRenderer(for: $0) }
        let traversalStyle = pack?.abilityProfile.traversalStyle ?? .dashJump

        effectsWindow.update(
            dt: dt,
            screen: physics.activeScreenGeometry,
            characterBottomCenter: physics.position,
            characterSize: physics.characterSize,
            effectState: physics.activeEffectState,
            effectRenderer: renderer,
            traversalStyle: traversalStyle,
            particle: activeParticle,
            effectCue: latestPresentation.effectCue,
            bubbleText: hidden ? nil : activeBubbleText,
            bubbleThemeMode: latestBubbleThemeMode,
            isHidden: hidden,
            intentElapsed: physics.intentElapsed,
            isDragHoveringContent: petCanvasView.isDragHoveringContent,
            visualTopRatio: poseMetrics.visualTopRatio,
            visualBottomRatio: poseMetrics.visualBottomRatio,
            impactBurstNonce: physics.impactBurstNonce,
            impactBurstPoint: physics.impactBurstPoint,
            petWindowNumber: petWindow.windowNumber
        )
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
        if latestPresentation.particle == .dustPuff && !physics.isBracingWind {
            if case .wallSlideDown = latestIntent {
                return .dustPuff
            }
            return .none
        }
        if (physics.isThrown || physics.isFalling) && latestPresentation.particle == .impactBurst {
            return .none
        }
        return latestPresentation.particle
    }

    // MARK: - Sprite & Renderer Caches

    private func resolveCachedCGImage(for pose: PoseID, pack: any CharacterPack) -> CGImage? {
        if let direct = cachedCGImage(for: pose, pack: pack) {
            return direct
        }
        let fallback = pack.fallbackPose(for: pose)
        if fallback != pose, let img = cachedCGImage(for: fallback, pack: pack) {
            return img
        }
        if let primary = cachedCGImage(for: latestPresentation.primaryPose, pack: pack) {
            return primary
        }
        return cachedCGImage(for: .idle_sit, pack: pack)
    }

    private func cachedCGImage(for pose: PoseID, pack: any CharacterPack) -> CGImage? {
        if let cached = spriteCache[pack.id]?[pose] {
            return cached
        }
        guard let url = pack.spriteURL(for: pose),
              let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        var packCache = spriteCache[pack.id] ?? [:]
        packCache[pose] = cgImage
        spriteCache[pack.id] = packCache
        return cgImage
    }

    private func cachedEffectRenderer(for pack: any CharacterPack) -> (any CharacterEffectRenderer)? {
        if let existing = rendererCache[pack.id] {
            return existing
        }
        let created = pack.makeEffectRenderer()
        rendererCache[pack.id] = created
        return created
    }

    // MARK: - Cursor Attention & Fast-Approach Dodge

    private func setCursorAttentionReported(_ active: Bool) {
        guard lastReportedCursorAttention != active else { return }
        lastReportedCursorAttention = active
        onCursorAttentionChanged?(active)
    }

    private func resetGlobalCursorLinger() {
        cursorLingerElapsed = 0
        cursorLingerAnchor = nil
        hasFiredCursorLingerForVisit = false
        cursorAwayElapsed = 0
        prevMouseSamplePoint = nil
        prevMouseSampleTime = 0
        physics.isCursorAttentionBraking = false
        physics.cursorAttentionTargetX = nil
        setCursorAttentionReported(false)
    }

    private func updateGlobalCursorLinger(dt: TimeInterval, mouseLocation: CGPoint, now: CFTimeInterval) {
        let isTeasingCursor: Bool
        if case .teaseCursor = latestIntent {
            isTeasingCursor = true
        } else {
            isTeasingCursor = false
        }

        let isHardResetRequired = isHiddenByUser
            || physics.isHiddenOffscreen
            || physics.isDragging
            || latestWorld.isDeepWorkTyping
            || latestWorld.isFullScreenActive
            || latestWorld.isScreenSharingActive
            || latestWorld.isFocusModeActive
            || latestWorld.isCameraOrMicActive
            || isTeasingCursor

        guard !isHardResetRequired else {
            resetGlobalCursorLinger()
            return
        }

        var cursorSpeed: CGFloat = 0
        if let prevPt = prevMouseSamplePoint, prevMouseSampleTime > 0 {
            let sampleDT = now - prevMouseSampleTime
            if sampleDT >= 0.008 && sampleDT <= 0.15 {
                cursorSpeed = hypot(mouseLocation.x - prevPt.x, mouseLocation.y - prevPt.y) / CGFloat(sampleDT)
            }
        }
        prevMouseSamplePoint = mouseLocation
        prevMouseSampleTime = now

        if physics.isThrown {
            physics.isCursorAttentionBraking = false
            physics.cursorAttentionTargetX = nil
            setCursorAttentionReported(false)
            return
        }

        let companionCenter = CGPoint(
            x: physics.position.x,
            y: physics.position.y + physics.characterSize * 0.5
        )
        let dist = hypot(mouseLocation.x - companionCenter.x, mouseLocation.y - companionCenter.y)
        let dodgeRadius = max(58, physics.characterSize * 0.85)

        let isDodgingIntent: Bool
        if case .dodgeCursor = latestIntent {
            isDodgingIntent = true
        } else {
            isDodgingIntent = false
        }
        let isAirborne = physics.isThrown
            || physics.isFalling
            || physics.isJumpingArc
            || physics.isHopAirborne
            || physics.isUsingTraversalAbility
            || physics.isWallClimbing
            || physics.isMenuBarPlayHanging

        if dist <= dodgeRadius,
           cursorSpeed >= 1150,
           !physics.isDodgingCursor,
           !isDodgingIntent,
           !isAirborne {
            physics.isCursorAttentionBraking = false
            physics.cursorAttentionTargetX = nil
            setCursorAttentionReported(false)
            wakeToActiveMode()
            onUserEvent?(.userCursorApproachedFast)
            return
        }

        let engageRadius = max(115, physics.characterSize * 1.65)
        let sustainRadius = max(180, physics.characterSize * 2.50)

        if dist <= engageRadius || (cursorLingerElapsed > 0 && dist <= sustainRadius) {
            cursorAwayElapsed = 0

            if let anchor = cursorLingerAnchor {
                let anchorDelta = hypot(mouseLocation.x - anchor.x, mouseLocation.y - anchor.y)
                if anchorDelta <= 75 || dist <= engageRadius {
                    cursorLingerElapsed += dt
                    if anchorDelta > 75 {
                        cursorLingerAnchor = mouseLocation
                    }
                } else {
                    cursorLingerElapsed = max(0, cursorLingerElapsed - dt * 1.5)
                    cursorLingerAnchor = mouseLocation
                }
            } else {
                cursorLingerAnchor = mouseLocation
                cursorLingerElapsed += dt
            }

            if hasFiredCursorLingerForVisit {
                if cursorLingerElapsed >= 4.8 {
                    cursorLingerElapsed = 0
                    cursorLingerAnchor = mouseLocation
                    hasFiredCursorLingerForVisit = false
                }
                physics.isCursorAttentionBraking = false
                physics.cursorAttentionTargetX = nil
                setCursorAttentionReported(false)
                return
            }

            if cursorLingerElapsed >= 1.40 {
                hasFiredCursorLingerForVisit = true
                physics.isCursorAttentionBraking = false
                physics.cursorAttentionTargetX = nil
                setCursorAttentionReported(false)
                onUserEvent?(.userHoverLingered)
            } else if cursorLingerElapsed >= 0.15 {
                physics.isCursorAttentionBraking = true
                physics.cursorAttentionTargetX = mouseLocation.x
                setCursorAttentionReported(true)
            } else {
                physics.isCursorAttentionBraking = false
                physics.cursorAttentionTargetX = nil
                setCursorAttentionReported(false)
            }
        } else {
            cursorAwayElapsed += dt
            if cursorAwayElapsed >= 0.35 {
                resetGlobalCursorLinger()
            }
        }
    }

    // MARK: - Wiring

    private func wireCanvasCallbacks() {
        petCanvasView.onDoubleClicked = { [weak self] in
            guard let self else { return }
            self.wakeToActiveMode()
            self.onUserEvent?(.userDoubleClicked)
        }
        petCanvasView.onHoverLingered = { [weak self] in
            guard let self, !self.hasFiredCursorLingerForVisit else { return }
            self.hasFiredCursorLingerForVisit = true
            self.physics.isCursorAttentionBraking = false
            self.physics.cursorAttentionTargetX = nil
            self.setCursorAttentionReported(false)
            self.wakeToActiveMode()
            self.onUserEvent?(.userHoverLingered)
        }
        petCanvasView.onDragStarted = { [weak self] in
            guard let self else { return }
            self.wakeToActiveMode()
            self.physics.beginDrag(at: self.physics.position)
            self.onUserEvent?(.userDragStarted)
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onDragMoved = { [weak self] newBottomCenter in
            guard let self else { return }
            self.physics.dragTo(newBottomCenter)
            self.stepPhysicsImmediate()
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onDragEnded = { [weak self] finalBottomCenter, releaseVelocity in
            guard let self else { return }
            self.wakeToActiveMode()
            self.physics.endDrag(
                at: finalBottomCenter,
                releaseVelocity: releaseVelocity,
                world: self.latestWorld
            )
            self.onUserEvent?(.userDragEnded(position: finalBottomCenter))
            self.stepPhysicsImmediate()
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onDragHoverChanged = { [weak self] _ in
            guard let self else { return }
            self.wakeToActiveMode()
            self.renderCurrentFrame(dt: 0)
        }
        petCanvasView.onBeforePasteboardWrite = { [weak self] in
            self?.onBeforePasteboardWrite?()
        }
        petCanvasView.onContentDroppedToClipboard = { [weak self] kind in
            guard let self else { return }
            self.wakeToActiveMode()
            self.onUserEvent?(.contentDroppedToClipboard(kind: kind))
        }
        petCanvasView.onDropPayloadReceived = { [weak self] payload in
            guard let self else { return }
            self.wakeToActiveMode()
            self.onDropPayloadReceived?(payload)
        }
    }

    private func stepPhysicsImmediate() {
        let pack = latestPack
        physics.step(
            dt: 1.0 / 60.0,
            intent: latestIntent,
            presentation: latestPresentation,
            world: latestWorld,
            motionProfile: pack?.motionProfile ?? MotionProfile(),
            abilityProfile: pack?.abilityProfile ?? AbilityProfile(),
            vitality: latestVitality,
            poseMetrics: pack?.metrics(for: lastRenderedPose ?? latestPresentation.primaryPose) ?? SpriteMetrics(),
            liveMouseLocation: NSEvent.mouseLocation
        )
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
