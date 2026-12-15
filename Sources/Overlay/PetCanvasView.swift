import AppKit
import UniformTypeIdentifiers
import MacAndChibiCore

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

    public private(set) var isDragHoveringContent: Bool = false

    // MARK: - Callbacks

    public var onHoverLingered: (() -> Void)?
    public var onHoverPositionChanged: ((CGPoint) -> Void)?
    public var onDoubleClicked: (() -> Void)?
    public var onDragStarted: (() -> Void)?
    public var onDragMoved: ((CGPoint) -> Void)?
    public var onDragEnded: ((CGPoint) -> Void)?
    public var onBeforePasteboardWrite: (() -> Void)?
    public var onContentDroppedToClipboard: (() -> Void)?

    // MARK: - Interaction Tracking

    private var trackingArea: NSTrackingArea?
    private var hoverTimer: Timer?
    private var hasTriggeredHoverForVisit: Bool = false
    private var mouseDownScreenPoint: CGPoint = .zero
    private var dragOffsetFromBottomCenter: CGPoint = .zero
    private var isDraggingSession: Bool = false

    private static let hoverDwellDuration: TimeInterval = 1.8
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
        hoverTimer?.invalidate()
        hoverTimer = nil
        hasTriggeredHoverForVisit = false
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
            let drawRect = aspectFitBottomAnchoredRect(for: image.size, inside: spriteBounds)
            if !facingRight {
                let transform = NSAffineTransform()
                transform.translateX(by: drawRect.midX * 2, yBy: 0)
                transform.scaleX(by: -1, yBy: 1)
                transform.concat()
            }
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
        scheduleHoverTimerIfNeeded()
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onHoverPositionChanged?(NSEvent.mouseLocation)
        scheduleHoverTimerIfNeeded()
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        cancelHoverTracking()
    }

    private func scheduleHoverTimerIfNeeded() {
        guard !isDraggingSession, !hasTriggeredHoverForVisit, hoverTimer == nil else { return }
        let timer = Timer(
            timeInterval: Self.hoverDwellDuration,
            target: self,
            selector: #selector(handleHoverTimerFired),
            userInfo: nil,
            repeats: false
        )
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    @objc private func handleHoverTimerFired() {
        hoverTimer = nil
        guard !isDraggingSession else { return }
        hasTriggeredHoverForVisit = true
        onHoverLingered?()
    }

    // MARK: - Mouse Click & Drag (NO Single-Click Action)

    public override func mouseDown(with event: NSEvent) {
        cancelHoverTracking()
        isDraggingSession = false
        mouseDownScreenPoint = NSEvent.mouseLocation

        let bottomCenter = currentWindowBottomCenter()
        dragOffsetFromBottomCenter = CGPoint(
            x: mouseDownScreenPoint.x - bottomCenter.x,
            y: mouseDownScreenPoint.y - bottomCenter.y
        )
        // Intentionally do nothing on single mouseDown!
    }

    public override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        let distance = hypot(
            current.x - mouseDownScreenPoint.x,
            current.y - mouseDownScreenPoint.y
        )

        if !isDraggingSession && distance > Self.dragThreshold {
            isDraggingSession = true
            onDragStarted?()
        }

        if isDraggingSession {
            let target = CGPoint(
                x: current.x - dragOffsetFromBottomCenter.x,
                y: current.y - dragOffsetFromBottomCenter.y
            )
            onDragMoved?(target)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if isDraggingSession {
            isDraggingSession = false
            let current = NSEvent.mouseLocation
            let target = CGPoint(
                x: current.x - dragOffsetFromBottomCenter.x,
                y: current.y - dragOffsetFromBottomCenter.y
            )
            onDragEnded?(target)
            return
        }

        if event.clickCount == 2 {
            onDoubleClicked?()
            return
        }

        // Strict guardrail: clickCount == 1 with no drag does NOTHING and never steals focus.
    }

    private func currentWindowBottomCenter() -> CGPoint {
        guard let winFrame = window?.frame else {
            return CGPoint(x: bounds.midX, y: bounds.minY + PetWindow.spritePadding * 0.5)
        }
        return CGPoint(
            x: winFrame.midX,
            y: winFrame.minY + PetWindow.spritePadding * 0.5
        )
    }

    // MARK: - NSDraggingDestination (Drop-to-Clipboard, Zero History)

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAcceptDrag(sender.draggingPasteboard) else { return [] }
        isDragHoveringContent = true
        needsDisplay = true
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAcceptDrag(sender.draggingPasteboard) ? .copy : []
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHoveringContent = false
        needsDisplay = true
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragHoveringContent = false
        needsDisplay = true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHoveringContent = false
        needsDisplay = true

        let pasteboard = sender.draggingPasteboard
        guard copyPasteboardPayloadToGeneralClipboard(pasteboard) else {
            return false
        }

        onContentDroppedToClipboard?()
        return true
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
