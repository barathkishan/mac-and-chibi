import AppKit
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

/// Crisp pixel-art companion canvas handling strict interaction rules (hover,
/// double-click, drag — ignoring single clicks) and instant Drop-to-Clipboard.
@MainActor
public final class PetCanvasView: NSView {
    // MARK: - Visual State

    public var image: NSImage? {
        didSet {
            if image !== oldValue {
                needsDisplay = true
            }
        }
    }

    public var facingRight: Bool = true {
        didSet {
            if facingRight != oldValue {
                needsDisplay = true
            }
        }
    }

    public var characterSize: CGFloat = 68 {
        didSet {
            if characterSize != oldValue {
                needsDisplay = true
            }
        }
    }

    public var scaleX: CGFloat = 1.0 {
        didSet {
            if abs(scaleX - oldValue) > 0.0005 {
                needsDisplay = true
            }
        }
    }

    public var scaleY: CGFloat = 1.0 {
        didSet {
            if abs(scaleY - oldValue) > 0.0005 {
                needsDisplay = true
            }
        }
    }

    public var rotationRadians: CGFloat = 0.0 {
        didSet {
            if abs(rotationRadians - oldValue) > 0.0005 {
                needsDisplay = true
            }
        }
    }

    public var verticalOffset: CGFloat = 0.0 {
        didSet {
            if abs(verticalOffset - oldValue) > 0.05 {
                needsDisplay = true
            }
        }
    }

    public var isTopAnchored: Bool = false {
        didSet {
            if isTopAnchored != oldValue {
                needsDisplay = true
            }
        }
    }

    public private(set) var isDragHoveringContent: Bool = false

    // MARK: - Callbacks

    public var onHoverLingered: (() -> Void)?
    public var onHoverPositionChanged: ((CGPoint) -> Void)?
    public var onDoubleClicked: (() -> Void)?
    public var onDragStarted: (() -> Void)?
    public var onDragMoved: ((CGPoint) -> Void)?
    public var onDragEnded: ((CGPoint, CGVector) -> Void)?
    public var onDragHoverChanged: ((Bool) -> Void)?
    public var onBeforePasteboardWrite: (() -> Void)?
    public var onContentDroppedToClipboard: (() -> Void)?

    // MARK: - Interaction Tracking

    private var trackingArea: NSTrackingArea?
    private var mouseDownScreenPoint: CGPoint = .zero
    private var dragOffsetFromBottomCenter: CGPoint = .zero
    private var isDraggingSession: Bool = false
    private var lastDragTarget: CGPoint = .zero
    private var velocityTracker = ThrowVelocityTracker()
    private var maxDragStage: Int = 0
    private var maxDragPressure: Float = 0
    private var autoReleasedCurrentDrag: Bool = false

    private static let dragThreshold: CGFloat = 4.0
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "tif"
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
        wantsLayer = true
        layer?.magnificationFilter = .nearest
        layer?.minificationFilter = .nearest
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes([.fileURL, .tiff, .png, .string, .URL])
    }

    public override var isOpaque: Bool { false }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // Allow immediate dragging / double-clicking without requiring an activation click.
        true
    }

    public func cancelHoverTracking() {
        // Global 60 FPS hover dwell tracking is handled by PetOverlayController.
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }

        let spriteOriginX = round((bounds.width - characterSize) * 0.5)
        let spriteOriginY = round((bounds.height - characterSize) * 0.5)
        let spriteBounds = CGRect(
            x: spriteOriginX,
            y: spriteOriginY,
            width: characterSize,
            height: characterSize
        )

        if isDragHoveringContent {
            drawDropHighlight(around: spriteBounds, in: context)
        }

        context.imageInterpolation = .none
        context.shouldAntialias = false

        if let image {
            let drawRect = isTopAnchored
                ? aspectFitTopAnchoredRect(for: image.size, inside: spriteBounds)
                : aspectFitBottomAnchoredRect(for: image.size, inside: spriteBounds)
            let isMidAirRotation = abs(rotationRadians) > 0.18
            let pivot: CGPoint
            if isMidAirRotation {
                pivot = CGPoint(x: drawRect.midX, y: drawRect.midY)
            } else if isTopAnchored {
                pivot = CGPoint(x: drawRect.midX, y: drawRect.maxY)
            } else {
                pivot = CGPoint(x: drawRect.midX, y: drawRect.minY)
            }
            let flipX: CGFloat = facingRight ? 1.0 : -1.0

            let transform = NSAffineTransform()
            transform.translateX(by: pivot.x, yBy: pivot.y + verticalOffset)
            if abs(rotationRadians) > 0.0005 {
                transform.rotate(byRadians: rotationRadians)
            }
            transform.scaleX(by: scaleX * flipX, yBy: scaleY)
            transform.translateX(by: -pivot.x, yBy: -pivot.y)
            transform.concat()

            image.draw(
                in: drawRect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.none.rawValue]
            )
        } else {
            drawFallbackBadge(in: spriteBounds)
        }
    }

    private func aspectFitBottomAnchoredRect(for imageSize: NSSize, inside box: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return box }
        let scale = min(box.width / imageSize.width, box.height / imageSize.height)
        let width = round(imageSize.width * scale)
        let height = round(imageSize.height * scale)
        let x = round(box.midX - width * 0.5)
        let y = box.minY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func aspectFitTopAnchoredRect(for imageSize: NSSize, inside box: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return box }
        let scale = min(box.width / imageSize.width, box.height / imageSize.height)
        let width = round(imageSize.width * scale)
        let height = round(imageSize.height * scale)
        let x = round(box.midX - width * 0.5)
        let y = box.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func drawDropHighlight(around spriteRect: CGRect, in context: NSGraphicsContext) {
        context.saveGraphicsState()
        context.shouldAntialias = true

        let outerRect = spriteRect.insetBy(dx: -4, dy: -4)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: 14, yRadius: 14)
        NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.28, alpha: 0.25).setStroke()
        outerPath.lineWidth = 4.5
        outerPath.stroke()

        let innerRect = spriteRect.insetBy(dx: -2, dy: -2)
        let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: 12, yRadius: 12)
        NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.36, alpha: 0.85).setStroke()
        innerPath.lineWidth = 1.8
        innerPath.stroke()

        context.restoreGraphicsState()
    }

    private func drawFallbackBadge(in rect: CGRect) {
        let inset = rect.insetBy(dx: rect.width * 0.14, dy: rect.height * 0.14)
        let hat = NSBezierPath(ovalIn: inset)
        NSColor(calibratedRed: 0.96, green: 0.80, blue: 0.34, alpha: 0.92).setFill()
        hat.fill()
        NSColor(calibratedRed: 0.18, green: 0.11, blue: 0.08, alpha: 1.0).setStroke()
        hat.lineWidth = 2
        hat.stroke()

        let band = CGRect(
            x: inset.minX + 3,
            y: inset.midY - inset.height * 0.08,
            width: inset.width - 6,
            height: inset.height * 0.16
        )
        NSColor(calibratedRed: 0.82, green: 0.18, blue: 0.18, alpha: 0.95).setFill()
        NSBezierPath(rect: band).fill()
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

    // MARK: - Mouse Click & Drag (NO Single-Click Action)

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
        maxDragStage = event.stage
        maxDragPressure = event.pressure
        autoReleasedCurrentDrag = false
        mouseDownScreenPoint = NSEvent.mouseLocation

        let bottomCenter = currentWindowBottomCenter()
        dragOffsetFromBottomCenter = CGPoint(
            x: mouseDownScreenPoint.x - bottomCenter.x,
            y: mouseDownScreenPoint.y - bottomCenter.y
        )
        lastDragTarget = bottomCenter
        velocityTracker.record(point: bottomCenter, time: CACurrentMediaTime())
        // Intentionally do nothing on single mouseDown!
    }

    public override func mouseDragged(with event: NSEvent) {
        if autoReleasedCurrentDrag {
            return
        }

        maxDragStage = max(maxDragStage, event.stage)
        maxDragPressure = max(maxDragPressure, event.pressure)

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
              maxDragStage == 0,
              velocityTracker.lastMotionTime > 0 else {
            return
        }

        let silence = now - velocityTracker.lastMotionTime
        if silence >= 0.070 && velocityTracker.isAbruptFlickRelease() {
            let vel = velocityTracker.computeReleaseVelocity(
                releaseTime: velocityTracker.lastMotionTime,
                pauseTolerance: 0.25
            )
            isDraggingSession = false
            autoReleasedCurrentDrag = true
            velocityTracker.reset()
            onDragEnded?(lastDragTarget, vel)
        } else if silence >= 0.28 && maxDragPressure <= 0.001 {
            isDraggingSession = false
            autoReleasedCurrentDrag = true
            velocityTracker.reset()
            onDragEnded?(lastDragTarget, .zero)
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
            let pauseTolerance: TimeInterval = (Self.isTrackpadGestureDragEnabled() && maxDragStage == 0) ? 1.25 : 0.22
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

    // MARK: - NSDraggingDestination (Drop-to-Clipboard, Zero History)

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
        guard copyPasteboardPayloadToGeneralClipboard(pasteboard) else {
            return false
        }

        onContentDroppedToClipboard?()
        return true
    }

    private func setDragHovering(_ hovering: Bool) {
        isDragHoveringContent = hovering
        needsDisplay = true
        onDragHoverChanged?(hovering)
    }

    private func canAcceptDrag(_ pasteboard: NSPasteboard) -> Bool {
        let supported: [NSPasteboard.PasteboardType] = [.fileURL, .tiff, .png, .URL, .string]
        return pasteboard.availableType(from: supported) != nil
    }

    private func copyPasteboardPayloadToGeneralClipboard(_ source: NSPasteboard) -> Bool {
        // 1. File URL drops (images -> TIFF+PNG pixel data; other files -> file URL)
        let fileURLs = (source.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        if let firstFileURL = fileURLs.first {
            if isImageFileURL(firstFileURL), let loadedImage = NSImage(contentsOf: firstFileURL) {
                if writeImageToGeneralPasteboard(loadedImage) {
                    return true
                }
            }
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            return general.writeObjects(fileURLs.map { $0 as NSURL })
        }

        // 2. Direct raw image data dragged from browser / image apps
        let rawPNG = source.data(forType: .png)
        let rawTIFF = source.data(forType: .tiff)
        if let imageData = rawPNG ?? rawTIFF, let image = NSImage(data: imageData) {
            if writeImageToGeneralPasteboard(image, rawTIFF: rawTIFF, rawPNG: rawPNG) {
                return true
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
            return true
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
            return true
        }
        if let urlString = source.string(forType: .URL), !urlString.isEmpty {
            let textValue = source.string(forType: .string) ?? urlString
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            general.declareTypes([.URL, .string], owner: nil)
            general.setString(urlString, forType: .URL)
            general.setString(textValue, forType: .string)
            return true
        }

        // 4. Plain text drops
        if let text = source.string(forType: .string) {
            onBeforePasteboardWrite?()
            let general = NSPasteboard.general
            general.clearContents()
            general.declareTypes([.string], owner: nil)
            return general.setString(text, forType: .string)
        }

        return false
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
