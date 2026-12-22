import AppKit
import CoreGraphics
import QuartzCore
import UniformTypeIdentifiers
import MacAndChibiCore

/// Tracks recent drag motion samples over a short ring-buffer window to compute
/// direct flick velocity and detect abrupt 3-finger trackpad flick releases.
public struct ThrowVelocityTracker: Sendable {
    private struct Sample: Sendable {
        let point: CGPoint
        let time: CFTimeInterval
    }

    private var samples: [Sample] = []
    public private(set) var lastMotionTime: CFTimeInterval = 0

    private static let maxHistorySeconds: TimeInterval = 0.24
    private static let minMotionDelta: CGFloat = 0.4
    private static let maxThrowVelocity: CGFloat = 2400.0

    public var lastPoint: CGPoint? {
        samples.last?.point
    }

    public init() {}

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        lastMotionTime = 0
    }

    public mutating func record(point: CGPoint, time: CFTimeInterval) {
        guard point.x.isFinite, point.y.isFinite, time.isFinite else { return }

        let didMove: Bool
        if let prev = samples.last {
            didMove = hypot(point.x - prev.point.x, point.y - prev.point.y) > Self.minMotionDelta
            if didMove {
                lastMotionTime = time
            }
        } else {
            didMove = true
            lastMotionTime = time
        }

        // Keep at most one trailing stationary sample so jitter never crowds out the flick window.
        if !didMove, let last = samples.last, last.time > lastMotionTime {
            samples[samples.count - 1] = Sample(point: point, time: time)
        } else {
            samples.append(Sample(point: point, time: time))
        }

        let referenceTime = lastMotionTime > 0 ? lastMotionTime : time
        let cutoff = referenceTime - Self.maxHistorySeconds
        if samples.count > 2 {
            var firstKeepIndex = 0
            while firstKeepIndex < samples.count - 2 && samples[firstKeepIndex].time < cutoff {
                firstKeepIndex += 1
            }
            if firstKeepIndex > 0 {
                samples.removeFirst(firstKeepIndex)
            }
        }
    }

    public func windowedVelocity(endingAt endTime: CFTimeInterval, window: TimeInterval = 0.085) -> CGVector {
        guard endTime.isFinite, window > 0 else { return .zero }

        let eligible = samples.filter { $0.time <= endTime }
        guard let last = eligible.last else { return .zero }

        let startBound = endTime - window
        if let earliest = eligible.first(where: { $0.time >= startBound }) {
            let dt = last.time - earliest.time
            if dt >= 0.012 {
                return safeVelocity(from: earliest.point, to: last.point, dt: dt)
            }
        }

        if eligible.count >= 2 {
            let prev = eligible[eligible.count - 2]
            let dt = last.time - prev.time
            if dt >= 0.002 {
                return safeVelocity(from: prev.point, to: last.point, dt: dt)
            }
        }

        return .zero
    }

    public func peakRecentSpeed(endingAt endTime: CFTimeInterval, lookback: TimeInterval = 0.14) -> (velocity: CGVector, speed: CGFloat) {
        guard endTime.isFinite, lookback > 0 else { return (.zero, 0) }

        let startBound = endTime - lookback
        let windowSamples = samples.filter { $0.time >= startBound && $0.time <= endTime }
        guard windowSamples.count >= 2 else {
            let fallback = windowedVelocity(endingAt: endTime, window: lookback)
            let speed = hypot(fallback.dx, fallback.dy)
            return (fallback, speed)
        }

        var bestVelocity: CGVector = .zero
        var bestSpeed: CGFloat = 0

        // Prefer ~35ms-65ms sub-windows (allowing 30ms-75ms to cover 60Hz/120Hz frame spacing).
        for i in 0 ..< (windowSamples.count - 1) {
            for j in (i + 1) ..< windowSamples.count {
                let dt = windowSamples[j].time - windowSamples[i].time
                if dt >= 0.030 && dt <= 0.075 {
                    let v = safeVelocity(from: windowSamples[i].point, to: windowSamples[j].point, dt: dt)
                    let speed = hypot(v.dx, v.dy)
                    if speed > bestSpeed {
                        bestSpeed = speed
                        bestVelocity = v
                    }
                }
            }
        }

        if bestSpeed == 0 {
            for i in 0 ..< (windowSamples.count - 1) {
                for j in (i + 1) ..< windowSamples.count {
                    let dt = windowSamples[j].time - windowSamples[i].time
                    if dt >= 0.008 {
                        let v = safeVelocity(from: windowSamples[i].point, to: windowSamples[j].point, dt: dt)
                        let speed = hypot(v.dx, v.dy)
                        if speed > bestSpeed {
                            bestSpeed = speed
                            bestVelocity = v
                        }
                    }
                }
            }
        }

        if bestSpeed == 0 {
            let fallback = windowedVelocity(endingAt: endTime, window: lookback)
            return (fallback, hypot(fallback.dx, fallback.dy))
        }

        return (bestVelocity, bestSpeed)
    }

    public func isAbruptFlickRelease() -> Bool {
        guard lastMotionTime > 0 else { return false }
        let endVel = windowedVelocity(endingAt: lastMotionTime, window: 0.055)
        let peak = peakRecentSpeed(endingAt: lastMotionTime, lookback: 0.12)
        return peak.speed >= 120 && hypot(endVel.dx, endVel.dy) >= 60
    }

    public func isFastAbruptFlick() -> Bool {
        guard lastMotionTime > 0 else { return false }
        let endVel = windowedVelocity(endingAt: lastMotionTime, window: 0.055)
        let peak = peakRecentSpeed(endingAt: lastMotionTime, lookback: 0.12)
        return peak.speed >= 300 && hypot(endVel.dx, endVel.dy) >= 180
    }

    public func computeReleaseVelocity(releaseTime: CFTimeInterval, pauseTolerance: TimeInterval = 0.22) -> CGVector {
        guard releaseTime.isFinite,
              lastMotionTime > 0,
              (releaseTime - lastMotionTime) <= pauseTolerance else {
            return .zero
        }

        let recentVel = windowedVelocity(endingAt: lastMotionTime, window: 0.085)
        let peak = peakRecentSpeed(endingAt: lastMotionTime, lookback: 0.14)

        var chosen = recentVel
        let currentSpeed = hypot(chosen.dx, chosen.dy)
        if peak.speed > currentSpeed {
            if currentSpeed > 10 {
                let dot = chosen.dx * peak.velocity.dx + chosen.dy * peak.velocity.dy
                if dot > 0 {
                    let scale = peak.speed / currentSpeed
                    chosen = CGVector(dx: chosen.dx * scale, dy: chosen.dy * scale)
                }
            } else {
                chosen = peak.velocity
            }
        }

        let speed = hypot(chosen.dx, chosen.dy)
        if speed > 160 {
            chosen = CGVector(dx: chosen.dx * 1.35, dy: chosen.dy * 1.35)
        }

        return clampVelocity(chosen)
    }

    private func safeVelocity(from a: CGPoint, to b: CGPoint, dt: TimeInterval) -> CGVector {
        guard dt > 0 else { return .zero }
        let vx = (b.x - a.x) / CGFloat(dt)
        let vy = (b.y - a.y) / CGFloat(dt)
        guard vx.isFinite, vy.isFinite else { return .zero }
        return CGVector(dx: vx, dy: vy)
    }

    private func clampVelocity(_ v: CGVector) -> CGVector {
        guard v.dx.isFinite, v.dy.isFinite else { return .zero }
        let limit = Self.maxThrowVelocity
        return CGVector(
            dx: min(max(v.dx, -limit), limit),
            dy: min(max(v.dy, -limit), limit)
        )
    }
}

/// GPU-accelerated CALayer companion canvas handling crisp nearest-neighbor sprite rendering,
/// hardware CABasicAnimation idle breathing, strict interaction rules (hover, double-click,
/// drag — ignoring single clicks), and zero-history typed Drop-to-Clipboard.
@MainActor
public final class PetCanvasView: NSView {
    // MARK: - GPU Layers

    public let spriteLayer: CALayer = CALayer()
    private let dropOuterRingLayer: CAShapeLayer = CAShapeLayer()
    private let dropInnerRingLayer: CAShapeLayer = CAShapeLayer()

    private static let idleBreathingAnimationKey = "MacAndChibi.idleBreathing"
    private static let fallbackBadgeImage: CGImage? = makeFallbackBadgeImage()
    private static let disabledLayerActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "frame": NSNull(),
        "transform": NSNull(),
        "anchorPoint": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull(),
        "path": NSNull()
    ]

    // MARK: - Visual State

    public var image: NSImage? {
        didSet {
            if image !== oldValue {
                let extracted = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                let size = image?.size ?? .zero
                setSpriteContents(cgImage: extracted, logicalSize: size)
            }
        }
    }

    public var cgImage: CGImage? {
        get { currentCGImage }
        set {
            if newValue !== currentCGImage {
                let size = newValue.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                setSpriteContents(cgImage: newValue, logicalSize: size)
            }
        }
    }

    public var facingRight: Bool = true {
        didSet {
            if facingRight != oldValue {
                syncSpriteLayer()
                if isIdleBreathingEnabled {
                    installIdleBreathingAnimation()
                }
            }
        }
    }

    public var characterSize: CGFloat = 68 {
        didSet {
            if abs(characterSize - oldValue) > 0.01 {
                syncSpriteLayer()
                syncDropHighlightLayers()
            }
        }
    }

    public var scaleX: CGFloat = 1.0 {
        didSet {
            if abs(scaleX - oldValue) > 0.0005 {
                syncSpriteTransformOnly()
            }
        }
    }

    public var scaleY: CGFloat = 1.0 {
        didSet {
            if abs(scaleY - oldValue) > 0.0005 {
                syncSpriteTransformOnly()
            }
        }
    }

    public var rotationRadians: CGFloat = 0.0 {
        didSet {
            if abs(rotationRadians - oldValue) > 0.0005 {
                syncSpriteLayer()
            }
        }
    }

    public var verticalOffset: CGFloat = 0.0 {
        didSet {
            if abs(verticalOffset - oldValue) > 0.05 {
                syncSpriteLayer()
            }
        }
    }

    public var isTopAnchored: Bool = false {
        didSet {
            if isTopAnchored != oldValue {
                syncSpriteLayer()
            }
        }
    }

    public private(set) var isDragHoveringContent: Bool = false
    public private(set) var isIdleBreathingEnabled: Bool = false

    // MARK: - Callbacks

    public var onHoverLingered: (() -> Void)?
    public var onHoverPositionChanged: ((CGPoint) -> Void)?
    public var onDoubleClicked: (() -> Void)?
    public var onDragStarted: (() -> Void)?
    public var onDragMoved: ((CGPoint) -> Void)?
    public var onDragEnded: ((CGPoint, CGVector) -> Void)?
    public var onDragHoverChanged: ((Bool) -> Void)?
    public var onBeforePasteboardWrite: (() -> Void)?
    public var onContentDroppedToClipboard: ((DropContentKind) -> Void)?
    /// Fires with the full ephemeral DropPayload (when wired, handles Drop-to-Do routing or local clipboard).
    public var onDropPayloadReceived: ((DropPayload) -> Void)?

    // MARK: - Private Layer & Interaction State

    private var currentCGImage: CGImage?
    private var currentImageSize: CGSize = .zero
    private var breathingFacingRight: Bool = true

    private var trackingArea: NSTrackingArea?
    private var mouseDownScreenPoint: CGPoint = .zero
    private var dragOffsetFromBottomCenter: CGPoint = .zero
    private var isDraggingSession: Bool = false
    private var lastDragTarget: CGPoint = .zero
    private var velocityTracker = ThrowVelocityTracker()
    private var autoReleasedCurrentDrag: Bool = false

    private static let dragThreshold: CGFloat = 4.0
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "tif"
    ]
    private static let audioExtensions: Set<String> = [
        "m4a", "mp3", "wav", "ogg", "flac", "webm", "aac", "aiff", "caf", "opus"
    ]

    // MARK: - Init

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureView()
    }

    private func configureView() {
        // Explicit AppKit layer-hosting order: assign `layer` BEFORE `wantsLayer = true`
        // so `self.layer` is guaranteed non-nil immediately during `init(frame:)`.
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.clear.cgColor
        rootLayer.masksToBounds = false
        rootLayer.actions = Self.disabledLayerActions
        self.layer = rootLayer
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        dropOuterRingLayer.fillColor = nil
        dropOuterRingLayer.strokeColor = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.28, alpha: 0.28).cgColor
        dropOuterRingLayer.lineWidth = 4.5
        dropOuterRingLayer.isHidden = true
        dropOuterRingLayer.zPosition = 5
        dropOuterRingLayer.actions = Self.disabledLayerActions

        dropInnerRingLayer.fillColor = nil
        dropInnerRingLayer.strokeColor = NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.36, alpha: 0.88).cgColor
        dropInnerRingLayer.lineWidth = 1.8
        dropInnerRingLayer.isHidden = true
        dropInnerRingLayer.zPosition = 6
        dropInnerRingLayer.actions = Self.disabledLayerActions

        spriteLayer.magnificationFilter = .linear
        spriteLayer.minificationFilter = .trilinear
        spriteLayer.contentsGravity = .resize
        spriteLayer.backgroundColor = NSColor.clear.cgColor
        spriteLayer.zPosition = 10
        spriteLayer.contents = Self.fallbackBadgeImage
        spriteLayer.actions = Self.disabledLayerActions

        ensureSublayersAttached()

        registerForDraggedTypes([.fileURL, .tiff, .png, .string, .URL])
        syncSpriteLayer()
        syncDropHighlightLayers()
    }

    private func ensureSublayersAttached() {
        if self.layer == nil {
            let rootLayer = CALayer()
            rootLayer.backgroundColor = NSColor.clear.cgColor
            rootLayer.masksToBounds = false
            rootLayer.actions = Self.disabledLayerActions
            self.layer = rootLayer
            wantsLayer = true
        }
        guard let rootLayer = self.layer else { return }

        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.contentsScale = backingScale
        rootLayer.masksToBounds = false
        if dropOuterRingLayer.superlayer !== rootLayer {
            rootLayer.addSublayer(dropOuterRingLayer)
        }
        if dropInnerRingLayer.superlayer !== rootLayer {
            rootLayer.addSublayer(dropInnerRingLayer)
        }
        if spriteLayer.superlayer !== rootLayer {
            rootLayer.addSublayer(spriteLayer)
        }
        CATransaction.commit()
    }

    public override var isOpaque: Bool { false }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ensureSublayersAttached()
        syncSpriteLayer()
        syncDropHighlightLayers()
    }

    public override func layout() {
        super.layout()
        ensureSublayersAttached()
        syncSpriteLayer()
        syncDropHighlightLayers()
    }

    public func cancelHoverTracking() {
        // Global hover dwell tracking is coordinated by PetOverlayController.
    }

    /// Directly assigns a cached `CGImage` without re-bridging through `NSImage`.
    public func setSpriteContents(cgImage: CGImage?, logicalSize: CGSize? = nil) {
        ensureSublayersAttached()
        let resolvedSize: CGSize
        if let logicalSize, logicalSize.width > 0, logicalSize.height > 0 {
            resolvedSize = logicalSize
        } else if let cgImage {
            resolvedSize = CGSize(width: cgImage.width, height: cgImage.height)
        } else {
            resolvedSize = CGSize(width: characterSize, height: characterSize)
        }

        let contentChanged = (cgImage !== currentCGImage)
        let sizeChanged = abs(resolvedSize.width - currentImageSize.width) > 0.5
            || abs(resolvedSize.height - currentImageSize.height) > 0.5
        guard contentChanged || sizeChanged else { return }

        currentCGImage = cgImage
        currentImageSize = resolvedSize

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contents = cgImage ?? Self.fallbackBadgeImage
        CATransaction.commit()
        syncSpriteLayer()
    }

    /// Enables or disables zero-CPU-wakeup hardware GPU breathing via `CABasicAnimation`
    /// on `spriteLayer.transform` while the companion is calm/idle.
    public func setIdleBreathingEnabled(_ enabled: Bool) {
        if enabled {
            if isIdleBreathingEnabled && breathingFacingRight == facingRight
                && spriteLayer.animation(forKey: Self.idleBreathingAnimationKey) != nil {
                return
            }
            isIdleBreathingEnabled = true
            breathingFacingRight = facingRight
            installIdleBreathingAnimation()
        } else {
            guard isIdleBreathingEnabled || spriteLayer.animation(forKey: Self.idleBreathingAnimationKey) != nil else {
                return
            }
            isIdleBreathingEnabled = false
            spriteLayer.removeAnimation(forKey: Self.idleBreathingAnimationKey)
            syncSpriteTransformOnly()
        }
    }

    // MARK: - GPU Layer Geometry & Transforms

    private func installIdleBreathingAnimation() {
        breathingFacingRight = facingRight
        let baseTransform = makeCurrentTransform()
        let peakTransform = CATransform3DScale(baseTransform, 0.986, 1.018, 1.0)

        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: baseTransform)
        animation.toValue = NSValue(caTransform3D: peakTransform)
        animation.duration = 1.25
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.isRemovedOnCompletion = false
        spriteLayer.add(animation, forKey: Self.idleBreathingAnimationKey)
    }

    private func makeCurrentTransform() -> CATransform3D {
        let flipX: CGFloat = facingRight ? 1.0 : -1.0
        var transform = CATransform3DIdentity
        if abs(rotationRadians) > 0.0005 {
            transform = CATransform3DRotate(transform, rotationRadians, 0, 0, 1)
        }
        transform = CATransform3DScale(transform, scaleX * flipX, scaleY, 1.0)
        return transform
    }

    private func syncSpriteLayer() {
        let spriteBounds = currentSpriteBounds()
        let contentSize = (currentImageSize.width > 0 && currentImageSize.height > 0)
            ? currentImageSize
            : CGSize(width: characterSize, height: characterSize)
        let drawRect = isTopAnchored
            ? aspectFitTopAnchoredRect(for: contentSize, inside: spriteBounds)
            : aspectFitBottomAnchoredRect(for: contentSize, inside: spriteBounds)

        // Strict pivot priority: check isTopAnchored FIRST so hanging/notch poses always pivot from top hands!
        let isMidAirRotation = abs(rotationRadians) > 0.18
        let anchorPoint: CGPoint
        let pivotPoint: CGPoint
        if isTopAnchored {
            anchorPoint = CGPoint(x: 0.5, y: 1.0)
            pivotPoint = CGPoint(x: drawRect.midX, y: drawRect.maxY)
        } else if isMidAirRotation {
            anchorPoint = CGPoint(x: 0.5, y: 0.5)
            pivotPoint = CGPoint(x: drawRect.midX, y: drawRect.midY)
        } else {
            anchorPoint = CGPoint(x: 0.5, y: 0.0)
            pivotPoint = CGPoint(x: drawRect.midX, y: drawRect.minY)
        }

        let transform = makeCurrentTransform()
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contentsScale = backingScale
        spriteLayer.anchorPoint = anchorPoint
        spriteLayer.bounds = CGRect(origin: .zero, size: drawRect.size)
        spriteLayer.position = CGPoint(x: pivotPoint.x, y: pivotPoint.y + verticalOffset)
        spriteLayer.transform = transform
        CATransaction.commit()
    }

    private func syncSpriteTransformOnly() {
        let transform = makeCurrentTransform()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.transform = transform
        CATransaction.commit()
    }

    private func syncDropHighlightLayers() {
        let spriteRect = currentSpriteBounds()
        let outerRect = spriteRect.insetBy(dx: -4, dy: -4)
        let innerRect = spriteRect.insetBy(dx: -2, dy: -2)
        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 12, cornerHeight: 12, transform: nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropOuterRingLayer.path = outerPath
        dropInnerRingLayer.path = innerPath
        dropOuterRingLayer.isHidden = !isDragHoveringContent
        dropInnerRingLayer.isHidden = !isDragHoveringContent
        CATransaction.commit()
    }

    private func currentSpriteBounds() -> CGRect {
        let spriteOriginX = round((bounds.width - characterSize) * 0.5)
        let spriteOriginY = round((bounds.height - characterSize) * 0.5)
        return CGRect(
            x: spriteOriginX,
            y: spriteOriginY,
            width: characterSize,
            height: characterSize
        )
    }

    private func aspectFitBottomAnchoredRect(for imageSize: CGSize, inside box: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return box }
        let scale = min(box.width / imageSize.width, box.height / imageSize.height)
        let width = round(imageSize.width * scale)
        let height = round(imageSize.height * scale)
        let x = round(box.midX - width * 0.5)
        let y = box.minY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func aspectFitTopAnchoredRect(for imageSize: CGSize, inside box: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return box }
        let scale = min(box.width / imageSize.width, box.height / imageSize.height)
        let width = round(imageSize.width * scale)
        let height = round(imageSize.height * scale)
        let x = round(box.midX - width * 0.5)
        let y = box.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func makeFallbackBadgeImage() -> CGImage? {
        let size = 64
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        let inset = CGRect(x: 10, y: 10, width: 44, height: 44)
        ctx.setFillColor(CGColor(red: 0.94, green: 0.84, blue: 0.42, alpha: 0.92))
        ctx.fillEllipse(in: inset)
        ctx.setStrokeColor(CGColor(red: 0.16, green: 0.13, blue: 0.12, alpha: 1.0))
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: inset)
        return ctx.makeImage()
    }

    // MARK: - Tracking Areas & Hover

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .activeAlways,
            .inVisibleRect
        ]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        self.trackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverPositionChanged?(NSEvent.mouseLocation)
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onHoverPositionChanged?(NSEvent.mouseLocation)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        cancelHoverTracking()
    }

    // MARK: - Mouse Click & Drag (NO Single-Click Action, Safe Standard Mouse Events)

    private static func isTrackpadGestureDragEnabled() -> Bool {
        let suites = [
            "com.apple.AppleMultitouchTrackpad",
            "com.apple.driver.AppleBluetoothMultitouch.trackpad"
        ]
        let keys = ["TrackpadThreeFingerDrag", "Dragging", "DragLock"]
        for suite in suites {
            guard let defaults = UserDefaults(suiteName: suite) else { continue }
            for key in keys where defaults.bool(forKey: key) {
                return true
            }
        }
        return false
    }

    public override func mouseDown(with event: NSEvent) {
        cancelHoverTracking()
        isDraggingSession = false
        velocityTracker.reset()
        autoReleasedCurrentDrag = false
        mouseDownScreenPoint = NSEvent.mouseLocation

        let bottomCenter = currentWindowBottomCenter()
        dragOffsetFromBottomCenter = CGPoint(
            x: mouseDownScreenPoint.x - bottomCenter.x,
            y: mouseDownScreenPoint.y - bottomCenter.y
        )
        lastDragTarget = bottomCenter
        velocityTracker.record(point: bottomCenter, time: CACurrentMediaTime())
        // Intentionally do nothing on single mouseDown.
    }

    public override func mouseDragged(with event: NSEvent) {
        if autoReleasedCurrentDrag {
            return
        }

        let current = NSEvent.mouseLocation
        let now = CACurrentMediaTime()
        let distance = hypot(
            current.x - mouseDownScreenPoint.x,
            current.y - mouseDownScreenPoint.y
        )

        let target = CGPoint(
            x: current.x - dragOffsetFromBottomCenter.x,
            y: current.y - dragOffsetFromBottomCenter.y
        )

        if !isDraggingSession && distance > Self.dragThreshold {
            isDraggingSession = true
            let startTarget = CGPoint(
                x: mouseDownScreenPoint.x - dragOffsetFromBottomCenter.x,
                y: mouseDownScreenPoint.y - dragOffsetFromBottomCenter.y
            )
            let startTime: CFTimeInterval
            if velocityTracker.lastMotionTime > 0 && (now - velocityTracker.lastMotionTime) <= 0.10 {
                startTime = min(velocityTracker.lastMotionTime, now - 0.004)
            } else {
                startTime = now - 0.016
            }
            velocityTracker.reset()
            velocityTracker.record(point: startTarget, time: startTime)
            velocityTracker.record(point: target, time: now)
            lastDragTarget = target
            onDragStarted?()
            onDragMoved?(target)
            return
        }

        if isDraggingSession {
            velocityTracker.record(point: target, time: now)
            lastDragTarget = target
            onDragMoved?(target)
        }
    }

    public func pollAutoReleaseThrowIfNeeded(now: CFTimeInterval = CACurrentMediaTime()) {
        guard isDraggingSession,
              !autoReleasedCurrentDrag,
              Self.isTrackpadGestureDragEnabled(),
              velocityTracker.lastMotionTime > 0 else {
            return
        }
        let silence = now - velocityTracker.lastMotionTime
        if silence >= 0.125 && velocityTracker.isFastAbruptFlick() {
            let vel = velocityTracker.computeReleaseVelocity(
                releaseTime: velocityTracker.lastMotionTime,
                pauseTolerance: 0.30
            )
            isDraggingSession = false
            autoReleasedCurrentDrag = true
            velocityTracker.reset()
            onDragEnded?(lastDragTarget, vel)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if autoReleasedCurrentDrag {
            autoReleasedCurrentDrag = false
            velocityTracker.reset()
            return
        }

        if isDraggingSession {
            isDraggingSession = false
            let current = NSEvent.mouseLocation
            let now = CACurrentMediaTime()
            let target = CGPoint(
                x: current.x - dragOffsetFromBottomCenter.x,
                y: current.y - dragOffsetFromBottomCenter.y
            )
            let pauseTolerance: TimeInterval = Self.isTrackpadGestureDragEnabled() ? 1.25 : 0.22
            let releaseVelocity = velocityTracker.computeReleaseVelocity(
                releaseTime: now,
                pauseTolerance: pauseTolerance
            )
            velocityTracker.reset()
            onDragEnded?(target, releaseVelocity)
            return
        }

        velocityTracker.reset()

        if event.clickCount == 2 {
            onDoubleClicked?()
            return
        }

        // Strict guardrail: clickCount == 1 with no drag does NOTHING and never steals focus.
    }

    private func currentWindowBottomCenter() -> CGPoint {
        let halfPadding = PetWindow.padding(for: characterSize) * 0.5
        guard let winFrame = window?.frame else {
            return CGPoint(x: bounds.midX, y: bounds.minY + halfPadding)
        }
        return CGPoint(
            x: winFrame.midX,
            y: winFrame.minY + halfPadding
        )
    }

    // MARK: - NSDraggingDestination (Drop-to-Clipboard, Zero History, UTType Classified)

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAcceptDrag(sender.draggingPasteboard) else { return [] }
        setDragHovering(true)
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAcceptDrag(sender.draggingPasteboard) ? .copy : []
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        setDragHovering(false)
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        setDragHovering(false)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDragHovering(false)

        let pasteboard = sender.draggingPasteboard
        let bypassRemote = NSEvent.modifierFlags.contains(.option)
        guard let payload = copyPasteboardPayloadToGeneralClipboard(pasteboard, bypassRemote: bypassRemote) else {
            return false
        }

        if let onDropPayloadReceived {
            onDropPayloadReceived(payload)
        } else {
            onContentDroppedToClipboard?(payload.kind)
        }
        return true
    }

    private func setDragHovering(_ hovering: Bool) {
        isDragHoveringContent = hovering
        syncDropHighlightLayers()
        onDragHoverChanged?(hovering)
    }

    private func canAcceptDrag(_ pasteboard: NSPasteboard) -> Bool {
        let supported: [NSPasteboard.PasteboardType] = [.fileURL, .tiff, .png, .URL, .string]
        return pasteboard.availableType(from: supported) != nil
    }

    private func copyPasteboardPayloadToGeneralClipboard(_ source: NSPasteboard, bypassRemote: Bool) -> DropPayload? {
        // 1. File URL drops (images -> TIFF+PNG pixel data -> .image; pdf -> .pdf; audio -> .audio; other -> .file)
        let fileURLs = (source.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        if let firstFileURL = fileURLs.first {
            let ext = firstFileURL.pathExtension.lowercased()
            if isImageFileURL(firstFileURL), let loadedImage = NSImage(contentsOf: firstFileURL) {
                if writeImageToGeneralPasteboard(loadedImage) {
                    return DropPayload(
                        kind: .image,
                        fileURL: firstFileURL,
                        filename: firstFileURL.lastPathComponent,
                        bypassRemoteActions: bypassRemote
                    )
                }
            }
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            if general.writeObjects(fileURLs.map { $0 as NSURL }) {
                let kind: DropContentKind
                if ext == "pdf" {
                    kind = .pdf
                } else if isAudioFileURL(firstFileURL) {
                    kind = .audio
                } else {
                    kind = .file
                }
                return DropPayload(
                    kind: kind,
                    fileURL: firstFileURL,
                    filename: firstFileURL.lastPathComponent,
                    bypassRemoteActions: bypassRemote
                )
            }
            return nil
        }

        // 2. Direct raw image data dragged from browser / image apps
        let rawPNG = source.data(forType: .png)
        let rawTIFF = source.data(forType: .tiff)
        if let imageData = rawPNG ?? rawTIFF, let image = NSImage(data: imageData) {
            if writeImageToGeneralPasteboard(image, rawTIFF: rawTIFF, rawPNG: rawPNG) {
                let uploadPNG = rawPNG ?? encodePNG(from: image, tiffData: rawTIFF)
                return DropPayload(
                    kind: .image,
                    imageData: uploadPNG ?? imageData,
                    filename: "screenshot.png",
                    bypassRemoteActions: bypassRemote
                )
            }
        } else if rawPNG != nil || rawTIFF != nil {
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            var types: [NSPasteboard.PasteboardType] = []
            if rawTIFF != nil { types.append(.tiff) }
            if rawPNG != nil { types.append(.png) }
            general.declareTypes(types, owner: nil)
            if let rawTIFF { general.setData(rawTIFF, forType: .tiff) }
            if let rawPNG { general.setData(rawPNG, forType: .png) }
            return DropPayload(
                kind: .image,
                imageData: rawPNG ?? rawTIFF,
                filename: rawPNG != nil ? "screenshot.png" : "screenshot.tiff",
                bypassRemoteActions: bypassRemote
            )
        }

        // 3. Web / non-file URLs
        let urls = (source.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        if let url = urls.first {
            let textValue = source.string(forType: .string) ?? url.absoluteString
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            general.declareTypes([.URL, .string], owner: nil)
            general.setString(url.absoluteString, forType: .URL)
            general.setString(textValue, forType: .string)
            return DropPayload(
                kind: .url,
                urlString: url.absoluteString,
                text: textValue,
                bypassRemoteActions: bypassRemote
            )
        }
        if let urlString = source.string(forType: .URL), !urlString.isEmpty {
            let textValue = source.string(forType: .string) ?? urlString
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            general.declareTypes([.URL, .string], owner: nil)
            general.setString(urlString, forType: .URL)
            general.setString(textValue, forType: .string)
            return DropPayload(
                kind: .url,
                urlString: urlString,
                text: textValue,
                bypassRemoteActions: bypassRemote
            )
        }

        // 4. Plain text (classify http/https links as .url, otherwise .text)
        if let text = source.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isWebURL: Bool = {
                guard let parsed = URL(string: trimmed),
                      let scheme = parsed.scheme?.lowercased(),
                      (scheme == "http" || scheme == "https"),
                      parsed.host != nil else {
                    return false
                }
                return true
            }()

            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            if isWebURL {
                general.declareTypes([.URL, .string], owner: nil)
                general.setString(trimmed, forType: .URL)
                _ = general.setString(text, forType: .string)
                return DropPayload(
                    kind: .url,
                    urlString: trimmed,
                    text: text,
                    bypassRemoteActions: bypassRemote
                )
            } else {
                general.declareTypes([.string], owner: nil)
                if general.setString(text, forType: .string) {
                    return DropPayload(
                        kind: .text,
                        text: text,
                        bypassRemoteActions: bypassRemote
                    )
                }
                return nil
            }
        }

        // 5. Generic pasteboard fallback if any supported type data exists
        if let firstType = source.types?.first, let data = source.data(forType: firstType) {
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            general.declareTypes([firstType], owner: nil)
            if general.setData(data, forType: firstType) {
                return DropPayload(
                    kind: .generic,
                    bypassRemoteActions: bypassRemote
                )
            }
        }

        return nil
    }

    private func isImageFileURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if Self.imageExtensions.contains(ext) {
            return true
        }
        if let utType = UTType(filenameExtension: ext), utType.conforms(to: .image) {
            return true
        }
        return false
    }

    private func isAudioFileURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if Self.audioExtensions.contains(ext) {
            return true
        }
        if let utType = UTType(filenameExtension: ext), utType.conforms(to: .audio) {
            return true
        }
        return false
    }

    private func writeImageToGeneralPasteboard(
        _ image: NSImage,
        rawTIFF: Data? = nil,
        rawPNG: Data? = nil
    ) -> Bool {
        let tiffData = rawTIFF ?? image.tiffRepresentation
        let pngData = rawPNG ?? encodePNG(from: image, tiffData: tiffData)

        var types: [NSPasteboard.PasteboardType] = []
        if tiffData != nil { types.append(.tiff) }
        if pngData != nil { types.append(.png) }
        guard !types.isEmpty else { return false }

        onBeforePasteboardWrite?()
        let general = NSPasteboard.general
        general.clearContents()
        general.declareTypes(types, owner: nil)
        if let tiffData {
            general.setData(tiffData, forType: .tiff)
        }
        if let pngData {
            general.setData(pngData, forType: .png)
        }
        return true
    }

    private func encodePNG(from image: NSImage, tiffData: Data?) -> Data? {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           let data = rep.representation(using: .png, properties: [:]) {
            return data
        }
        if let tiffData,
           let rep = NSBitmapImageRep(data: tiffData),
           let data = rep.representation(using: .png, properties: [:]) {
            return data
        }
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            return rep.representation(using: .png, properties: [:])
        }
        return nil
    }
}
