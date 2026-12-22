import AppKit
import CoreGraphics
import MacAndChibiCore

@MainActor
private final class EffectsCanvasView: NSView {
    let particleSystem = ParticleSystem()

    private var activeEffectState: CharacterEffectState?
    private var effectRenderer: (any CharacterEffectRenderer)?
    private var traversalStyle: TraversalStyle = .dashJump
    private var lastEffectsDirtyRect: CGRect = .null

    var hasActiveEffects: Bool {
        activeEffectState != nil || particleSystem.isActive
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override var isOpaque: Bool { false }

    func clearAllVisuals() {
        activeEffectState = nil
        particleSystem.reset()
        lastEffectsDirtyRect = .null
        if !bounds.isEmpty {
            setNeedsDisplay(bounds)
            if window != nil {
                displayIfNeeded()
            }
        }
    }

    func stepAndInvalidate(
        dt: TimeInterval,
        particleKind: ParticleKind,
        effectCue: EffectCue,
        characterLocalBottomCenter: CGPoint,
        characterSize: CGFloat,
        localEffectState: CharacterEffectState?,
        effectRenderer: (any CharacterEffectRenderer)?,
        traversalStyle: TraversalStyle,
        isHidden: Bool,
        intentElapsed: TimeInterval,
        isDragHoveringContent: Bool,
        impactBurstNonce: UInt64,
        localImpactPoint: CGPoint?
    ) {
        self.effectRenderer = effectRenderer
        self.traversalStyle = traversalStyle
        self.activeEffectState = isHidden ? nil : localEffectState

        particleSystem.step(
            dt: dt,
            particleKind: particleKind,
            effectCue: effectCue,
            characterLocalBottomCenter: characterLocalBottomCenter,
            characterSize: characterSize,
            actionEndPoint: localEffectState?.endPoint,
            canvasSize: bounds.size,
            isHidden: isHidden,
            intentElapsed: intentElapsed,
            isDragHoveringContent: isDragHoveringContent,
            impactBurstNonce: impactBurstNonce,
            localImpactPoint: localImpactPoint
        )

        let currentRect = computeActiveEffectsBounds()
        let dirtyRect: CGRect
        if lastEffectsDirtyRect.isNull {
            dirtyRect = currentRect
        } else if currentRect.isNull {
            dirtyRect = lastEffectsDirtyRect
        } else {
            dirtyRect = lastEffectsDirtyRect.union(currentRect)
        }
        lastEffectsDirtyRect = currentRect

        if !dirtyRect.isNull && !dirtyRect.isEmpty {
            setNeedsDisplay(dirtyRect)
        }
    }

    private func computeActiveEffectsBounds() -> CGRect {
        var rect = particleSystem.activeBounds(in: bounds)

        if let state = activeEffectState {
            let effectRect: CGRect
            if let renderer = effectRenderer {
                effectRect = renderer.dirtyBounds(for: state)
            } else {
                effectRect = BuiltInTraversalRenderers.dirtyBounds(for: state, style: traversalStyle)
            }
            if !effectRect.isNull && !effectRect.isEmpty {
                rect = rect.isNull ? effectRect : rect.union(effectRect)
            }
        }

        return rect.isNull ? .null : rect.intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let nsContext = NSGraphicsContext.current else { return }

        nsContext.saveGraphicsState()
        defer { nsContext.restoreGraphicsState() }
        nsContext.shouldAntialias = true

        if let state = activeEffectState {
            let cgContext = nsContext.cgContext
            if let renderer = effectRenderer {
                renderer.render(in: cgContext, state: state)
            } else {
                BuiltInTraversalRenderers.render(in: cgContext, state: state, style: traversalStyle)
            }
        }

        particleSystem.draw(in: bounds)
    }
}

/// On-demand, click-through full-screen overlay panel rendering character-specific effects,
/// ambient particles, and smartly positioned ComicBubbleView.
/// Automatically orders itself out whenever no bubbles, particles, or effects are active
/// so WindowServer composites zero full-screen pixels while idle.
@MainActor
public final class EffectsOverlayWindow: NSPanel {
    public let bubbleView: ComicBubbleView
    private let effectsCanvas: EffectsCanvasView

    private var displayedBubbleText: String?
    private var isBubbleShown: Bool = false
    private var isBubbleFadingOut: Bool = false
    private var isOrderedOnScreen: Bool = false

    public var hasActiveVisuals: Bool {
        isBubbleShown || isBubbleFadingOut || effectsCanvas.hasActiveEffects
    }

    public init(screenFrame: NSRect = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)) {
        self.effectsCanvas = EffectsCanvasView(frame: NSRect(origin: .zero, size: screenFrame.size))
        self.bubbleView = ComicBubbleView(frame: .zero)

        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = true
        self.animationBehavior = .none

        self.bubbleView.alphaValue = 0
        self.bubbleView.isHidden = true
        self.effectsCanvas.addSubview(self.bubbleView)
        self.contentView = self.effectsCanvas
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    public func setBubbleThemeMode(_ mode: BubbleThemeMode) {
        bubbleView.themeMode = mode
    }

    public func forceOrderOut() {
        isOrderedOnScreen = false
        isBubbleShown = false
        isBubbleFadingOut = false
        displayedBubbleText = nil
        bubbleView.alphaValue = 0
        bubbleView.isHidden = true
        effectsCanvas.clearAllVisuals()
        orderOut(nil)
    }

    public func update(
        dt: TimeInterval,
        screen: ScreenGeometry,
        characterBottomCenter: CGPoint,
        characterSize: CGFloat,
        effectState: CharacterEffectState?,
        effectRenderer: (any CharacterEffectRenderer)?,
        traversalStyle: TraversalStyle,
        particle: ParticleKind,
        effectCue: EffectCue,
        bubbleText: String?,
        bubbleThemeMode: BubbleThemeMode = .auto,
        isHidden: Bool,
        intentElapsed: TimeInterval = 0,
        isDragHoveringContent: Bool = false,
        visualTopRatio: CGFloat = 0.86,
        visualBottomRatio: CGFloat = 0.0,
        impactBurstNonce: UInt64 = 0,
        impactBurstPoint: CGPoint? = nil,
        petWindowNumber: Int = 0
    ) {
        if !ignoresMouseEvents {
            ignoresMouseEvents = true
        }
        bubbleView.themeMode = bubbleThemeMode

        let targetFrame = screen.frame.size == .zero
            ? (NSScreen.main?.frame ?? frame)
            : screen.frame

        if abs(frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(frame.origin.y - targetFrame.origin.y) > 0.5
            || abs(frame.size.width - targetFrame.size.width) > 0.5
            || abs(frame.size.height - targetFrame.size.height) > 0.5
        {
            setFrame(targetFrame, display: false)
            effectsCanvas.frame = NSRect(origin: .zero, size: frame.size)
        }

        let actualFrame = self.frame
        let origin = actualFrame.origin
        let localCharacterPos = CGPoint(
            x: characterBottomCenter.x - origin.x,
            y: characterBottomCenter.y - origin.y
        )
        let localImpactPoint = impactBurstPoint.map {
            CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)
        }
        let localEffectState = effectState.map { state in
            CharacterEffectState(
                kind: state.kind,
                startPoint: CGPoint(x: state.startPoint.x - origin.x, y: state.startPoint.y - origin.y),
                endPoint: CGPoint(x: state.endPoint.x - origin.x, y: state.endPoint.y - origin.y),
                characterBottomCenter: CGPoint(x: state.characterBottomCenter.x - origin.x, y: state.characterBottomCenter.y - origin.y),
                characterSize: state.characterSize,
                facingRight: state.facingRight,
                animationTime: state.animationTime,
                progress: state.progress
            )
        }

        effectsCanvas.stepAndInvalidate(
            dt: dt,
            particleKind: particle,
            effectCue: effectCue,
            characterLocalBottomCenter: localCharacterPos,
            characterSize: characterSize,
            localEffectState: localEffectState,
            effectRenderer: effectRenderer,
            traversalStyle: traversalStyle,
            isHidden: isHidden,
            intentElapsed: intentElapsed,
            isDragHoveringContent: !isHidden && isDragHoveringContent,
            impactBurstNonce: impactBurstNonce,
            localImpactPoint: localImpactPoint
        )

        updateBubble(
            bubbleText: bubbleText,
            isHidden: isHidden,
            screen: screen,
            windowFrame: actualFrame,
            characterBottomCenter: characterBottomCenter,
            characterSize: characterSize,
            visualTopRatio: visualTopRatio,
            visualBottomRatio: visualBottomRatio
        )

        syncWindowVisibility(isHidden: isHidden, petWindowNumber: petWindowNumber)
    }

    private func syncWindowVisibility(isHidden: Bool, petWindowNumber: Int) {
        let shouldBeVisible = !isHidden && hasActiveVisuals
        if shouldBeVisible {
            if !isOrderedOnScreen {
                isOrderedOnScreen = true
                orderFrontRegardless()
                if petWindowNumber > 0 {
                    order(.above, relativeTo: petWindowNumber)
                }
            }
        } else if isOrderedOnScreen {
            if isHidden {
                effectsCanvas.clearAllVisuals()
            }
            isOrderedOnScreen = false
            orderOut(nil)
        }
    }

    private func updateBubble(
        bubbleText: String?,
        isHidden: Bool,
        screen: ScreenGeometry,
        windowFrame: NSRect,
        characterBottomCenter: CGPoint,
        characterSize: CGFloat,
        visualTopRatio: CGFloat,
        visualBottomRatio: CGFloat
    ) {
        let trimmed = bubbleText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveText = (isHidden || trimmed == nil || trimmed!.isEmpty) ? nil : trimmed

        guard let text = effectiveText else {
            if isBubbleShown {
                isBubbleShown = false
                isBubbleFadingOut = true
                displayedBubbleText = nil
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.20
                    bubbleView.animator().alphaValue = 0.0
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.isBubbleFadingOut = false
                        guard !self.isBubbleShown else { return }
                        self.bubbleView.isHidden = true
                        if !self.hasActiveVisuals && self.isOrderedOnScreen {
                            self.isOrderedOnScreen = false
                            self.orderOut(nil)
                        }
                    }
                }
            }
            return
        }

        isBubbleFadingOut = false
        let targetScale = min(max(characterSize / 84.0, 0.72), 1.32)
        bubbleView.scaleFactor = targetScale

        let bubbleSize = bubbleView.preferredSize(for: text)
        let clampedTopRatio = min(max(visualTopRatio, 0.35), 1.0)
        let clampedBottomRatio = min(max(visualBottomRatio, 0.0), 0.75)
        let visualTopY = characterBottomCenter.y + characterSize * clampedTopRatio
        let visualBottomY = characterBottomCenter.y + characterSize * clampedBottomRatio
        let snugGap = max(2.0, round(characterSize * 0.04))

        let topQuarterThreshold = windowFrame.minY + windowFrame.height * 0.75
        let effectiveMenuBarH = screen.isMenuBarVisible ? screen.menuBarHeight : 4.0
        let wouldClipMenuBar = visualTopY + bubbleSize.height + snugGap + 4 > windowFrame.maxY - effectiveMenuBarH
        let nearNotch: Bool
        if let notch = screen.notchRect {
            nearNotch = visualTopY + 18 >= notch.minY - 8
        } else {
            nearNotch = false
        }
        let shouldFlipBelow = (characterBottomCenter.y >= topQuarterThreshold) || wouldClipMenuBar || nearNotch

        let tailPlacement: ComicBubbleView.TailPlacement = shouldFlipBelow ? .top : .bottom
        let rawBubbleY = shouldFlipBelow
            ? (visualBottomY - snugGap - bubbleSize.height)
            : (visualTopY + snugGap)

        let minBubbleY = windowFrame.minY + 6
        let maxBubbleY = max(minBubbleY, windowFrame.maxY - effectiveMenuBarH - bubbleSize.height - 4)
        let clampedBubbleY = min(max(rawBubbleY, minBubbleY), maxBubbleY)

        let horizontalMargin: CGFloat = 10
        let minBubbleX = windowFrame.minX + horizontalMargin
        let maxBubbleX = max(minBubbleX, windowFrame.maxX - bubbleSize.width - horizontalMargin)
        let desiredBubbleX = characterBottomCenter.x - bubbleSize.width * 0.5
        let clampedBubbleX = min(max(desiredBubbleX, minBubbleX), maxBubbleX)

        let localFrame = NSRect(
            x: round(clampedBubbleX - windowFrame.origin.x),
            y: round(clampedBubbleY - windowFrame.origin.y),
            width: bubbleSize.width,
            height: bubbleSize.height
        )

        if bubbleView.text != text {
            bubbleView.text = text
        }
        if bubbleView.tailPlacement != tailPlacement {
            bubbleView.tailPlacement = tailPlacement
        }
        bubbleView.tailTargetX = characterBottomCenter.x - clampedBubbleX
        if abs(bubbleView.frame.origin.x - localFrame.origin.x) > 0.25
            || abs(bubbleView.frame.origin.y - localFrame.origin.y) > 0.25
            || abs(bubbleView.frame.size.width - localFrame.size.width) > 0.25
            || abs(bubbleView.frame.size.height - localFrame.size.height) > 0.25
        {
            bubbleView.frame = localFrame
        }

        if !isBubbleShown || displayedBubbleText != text {
            let wasHidden = !isBubbleShown
            isBubbleShown = true
            displayedBubbleText = text
            if wasHidden {
                bubbleView.isHidden = false
                bubbleView.alphaValue = 0.0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    bubbleView.animator().alphaValue = 1.0
                }
            }
        }
    }
}
