import AppKit
import CoreGraphics
import MacAndChibiCore

// MARK: - ComicBubbleView

/// Crisp comic speech bubble with a directional pointer tail that automatically
/// flips between bottom (above character) and top (below character).
@MainActor
public final class ComicBubbleView: NSView {
    public enum TailPlacement: Equatable {
        case bottom
        case top
    }

    public var text: String = "" {
        didSet {
            if text != oldValue {
                needsDisplay = true
            }
        }
    }

    public var tailPlacement: TailPlacement = .bottom {
        didSet {
            if tailPlacement != oldValue {
                needsDisplay = true
            }
        }
    }

    public var tailTargetX: CGFloat = 30 {
        didSet {
            if abs(tailTargetX - oldValue) > 0.5 {
                needsDisplay = true
            }
        }
    }

    private static let tailHeight: CGFloat = 8
    private static let tailHalfWidth: CGFloat = 6
    private static let cornerRadius: CGFloat = 9
    private static let horizontalPadding: CGFloat = 12
    private static let verticalPadding: CGFloat = 7
    private static let maxTextWidth: CGFloat = 172

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    public override var isOpaque: Bool { false }

    public func preferredSize(for text: String) -> CGSize {
        let attr = Self.attributedText(for: text)
        let measured = attr.boundingRect(
            with: NSSize(width: Self.maxTextWidth, height: 140),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let bodyW = max(46, ceil(measured.width) + Self.horizontalPadding * 2)
        let bodyH = max(28, ceil(measured.height) + Self.verticalPadding * 2)
        return CGSize(width: bodyW + 4, height: bodyH + Self.tailHeight + 4)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !text.isEmpty, let context = NSGraphicsContext.current else { return }

        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.shouldAntialias = true

        let strokeInset: CGFloat = 2.0
        let bodyRect: CGRect
        switch tailPlacement {
        case .bottom:
            bodyRect = CGRect(
                x: strokeInset,
                y: Self.tailHeight + strokeInset,
                width: bounds.width - strokeInset * 2,
                height: bounds.height - Self.tailHeight - strokeInset * 2
            )
        case .top:
            bodyRect = CGRect(
                x: strokeInset,
                y: strokeInset,
                width: bounds.width - strokeInset * 2,
                height: bounds.height - Self.tailHeight - strokeInset * 2
            )
        }

        guard bodyRect.width > 20, bodyRect.height > 16 else { return }

        let path = makeBubblePath(bodyRect: bodyRect, tailPlacement: tailPlacement)

        // Subtle crisp drop shadow so white bubbles remain readable over light wallpapers.
        context.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 4.5
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        context.restoreGraphicsState()

        // Crisp dark comic border
        NSColor(calibratedRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0).setStroke()
        path.lineWidth = 1.8
        path.lineJoinStyle = .round
        path.stroke()

        // Draw comic text centered inside bodyRect
        let attr = Self.attributedText(for: text)
        let textBounds = attr.boundingRect(
            with: NSSize(width: bodyRect.width - Self.horizontalPadding * 1.6, height: bodyRect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textRect = CGRect(
            x: bodyRect.minX + (bodyRect.width - textBounds.width) * 0.5,
            y: bodyRect.minY + (bodyRect.height - textBounds.height) * 0.5,
            width: ceil(textBounds.width),
            height: ceil(textBounds.height)
        )
        attr.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    private func makeBubblePath(bodyRect: CGRect, tailPlacement: TailPlacement) -> NSBezierPath {
        let r = min(Self.cornerRadius, min(bodyRect.width, bodyRect.height) * 0.35)
        let minTipX = bodyRect.minX + r + Self.tailHalfWidth + 2
        let maxTipX = bodyRect.maxX - r - Self.tailHalfWidth - 2
        let tipX: CGFloat
        if minTipX <= maxTipX {
            tipX = min(max(tailTargetX, minTipX), maxTipX)
        } else {
            tipX = bodyRect.midX
        }
        let leftBaseX = tipX - Self.tailHalfWidth
        let rightBaseX = tipX + Self.tailHalfWidth

        let path = NSBezierPath()

        // Start at bottom-left after corner radius, tracing counter-clockwise
        path.move(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY))

        if tailPlacement == .bottom {
            path.line(to: CGPoint(x: leftBaseX, y: bodyRect.minY))
            path.line(to: CGPoint(x: tipX, y: bodyRect.minY - Self.tailHeight))
            path.line(to: CGPoint(x: rightBaseX, y: bodyRect.minY))
        }

        path.line(to: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY))
        path.appendArc(
            withCenter: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY + r),
            radius: r,
            startAngle: 270,
            endAngle: 0
        )

        path.line(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - r))
        path.appendArc(
            withCenter: CGPoint(x: bodyRect.maxX - r, y: bodyRect.maxY - r),
            radius: r,
            startAngle: 0,
            endAngle: 90
        )

        if tailPlacement == .top {
            path.line(to: CGPoint(x: rightBaseX, y: bodyRect.maxY))
            path.line(to: CGPoint(x: tipX, y: bodyRect.maxY + Self.tailHeight))
            path.line(to: CGPoint(x: leftBaseX, y: bodyRect.maxY))
        }

        path.line(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY))
        path.appendArc(
            withCenter: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY - r),
            radius: r,
            startAngle: 90,
            endAngle: 180
        )

        path.line(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + r))
        path.appendArc(
            withCenter: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY + r),
            radius: r,
            startAngle: 180,
            endAngle: 270
        )

        path.close()
        return path
    }

    private static func attributedText(for text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        let font = NSFont.systemFont(ofSize: 12.5, weight: .bold)
        let color = NSColor(calibratedRed: 0.12, green: 0.08, blue: 0.06, alpha: 1.0)

        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }
}

// MARK: - Effect Particle Model

private struct EffectParticle {
    var kind: ParticleKind
    var position: CGPoint
    var velocity: CGVector
    var age: TimeInterval
    var lifetime: TimeInterval
    var baseSize: CGFloat
    var phase: CGFloat
    var glyph: String
}

// MARK: - EffectsCanvasView

@MainActor
private final class EffectsCanvasView: NSView {
    var rubberArmStart: CGPoint?
    var rubberArmEnd: CGPoint?
    var characterSize: CGFloat = 68
    var particles: [EffectParticle] = []

    private var spawnAccumulator: TimeInterval = 0
    private var lastEffectsDirtyRect: CGRect = .null

    private static let skinColor = NSColor(calibratedRed: 0.957, green: 0.745, blue: 0.588, alpha: 1.0)
    private static let outlineColor = NSColor(calibratedRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0)
    private static let goldSparkleColor = NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.30, alpha: 1.0)
    private static let sweatBlueColor = NSColor(calibratedRed: 0.48, green: 0.84, blue: 0.96, alpha: 0.95)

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

    func stepAndInvalidate(
        dt: TimeInterval,
        particleKind: ParticleKind,
        characterLocalBottomCenter: CGPoint,
        characterSize: CGFloat,
        rubberArmLocalStart: CGPoint?,
        rubberArmLocalEnd: CGPoint?,
        isHidden: Bool
    ) {
        self.characterSize = characterSize
        self.rubberArmStart = isHidden ? nil : rubberArmLocalStart
        self.rubberArmEnd = isHidden ? nil : rubberArmLocalEnd

        if isHidden {
            particles.removeAll(keepingCapacity: true)
            spawnAccumulator = 0
        } else {
            updateParticles(
                dt: dt,
                kind: particleKind,
                anchor: characterLocalBottomCenter,
                size: characterSize
            )
        }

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

    private func updateParticles(
        dt: TimeInterval,
        kind: ParticleKind,
        anchor: CGPoint,
        size: CGFloat
    ) {
        // Advance & prune existing particles
        for idx in particles.indices.reversed() {
            particles[idx].age += dt
            if particles[idx].age >= particles[idx].lifetime {
                particles.remove(at: idx)
                continue
            }
            var p = particles[idx]
            if p.kind == .sweat {
                p.velocity.dy -= 130 * dt
            } else if p.kind == .musicNotes {
                p.velocity.dx = sin(CGFloat(p.age) * 5.0 + p.phase) * 22
            } else if p.kind == .clouds {
                let angle = p.phase + CGFloat(p.age) * 1.8
                p.position = CGPoint(
                    x: anchor.x + cos(angle) * size * 0.56,
                    y: anchor.y + size * 0.55 + sin(angle * 2) * size * 0.14
                )
                particles[idx] = p
                continue
            }
            p.position.x += p.velocity.dx * dt
            p.position.y += p.velocity.dy * dt
            particles[idx] = p
        }

        guard kind != .none, particles.count < 24 else {
            spawnAccumulator = 0
            return
        }

        let spawnInterval: TimeInterval
        switch kind {
        case .none:
            return
        case .steam:
            spawnInterval = 0.16
        case .zzz:
            spawnInterval = 0.55
        case .sparkles:
            spawnInterval = 0.18
        case .musicNotes:
            spawnInterval = 0.42
        case .sweat:
            spawnInterval = 0.36
        case .questionMark:
            spawnInterval = 0.70
        case .clouds:
            spawnInterval = 0.25
        }

        spawnAccumulator += dt
        if spawnAccumulator >= spawnInterval {
            spawnAccumulator = 0
            particles.append(makeParticle(kind: kind, anchor: anchor, size: size))
        }
    }

    private func makeParticle(kind: ParticleKind, anchor: CGPoint, size: CGFloat) -> EffectParticle {
        let jitterX = CGFloat.random(in: -size * 0.36 ... size * 0.36)
        switch kind {
        case .steam:
            return EffectParticle(
                kind: .steam,
                position: CGPoint(x: anchor.x + jitterX, y: anchor.y + size * 0.65),
                velocity: CGVector(dx: CGFloat.random(in: -12...12), dy: CGFloat.random(in: 38...62)),
                age: 0,
                lifetime: Double.random(in: 0.75...1.15),
                baseSize: max(6, size * 0.14),
                phase: CGFloat.random(in: 0...6.28),
                glyph: ""
            )
        case .zzz:
            return EffectParticle(
                kind: .zzz,
                position: CGPoint(x: anchor.x + size * 0.25, y: anchor.y + size * 0.85),
                velocity: CGVector(dx: CGFloat.random(in: 10...18), dy: CGFloat.random(in: 24...36)),
                age: 0,
                lifetime: 1.45,
                baseSize: max(11, size * 0.20),
                phase: 0,
                glyph: Bool.random() ? "Z" : "z"
            )
        case .sparkles:
            let angle = CGFloat.random(in: 0...(CGFloat.pi * 2))
            let radius = CGFloat.random(in: size * 0.32 ... size * 0.72)
            return EffectParticle(
                kind: .sparkles,
                position: CGPoint(
                    x: anchor.x + cos(angle) * radius,
                    y: anchor.y + size * 0.5 + sin(angle) * radius * 0.8
                ),
                velocity: CGVector(dx: cos(angle) * 8, dy: CGFloat.random(in: 8...22)),
                age: 0,
                lifetime: Double.random(in: 0.65...1.05),
                baseSize: max(8, size * 0.16),
                phase: CGFloat.random(in: 0...6.28),
                glyph: ""
            )
        case .musicNotes:
            return EffectParticle(
                kind: .musicNotes,
                position: CGPoint(x: anchor.x + jitterX, y: anchor.y + size * 0.88),
                velocity: CGVector(dx: 0, dy: CGFloat.random(in: 28...42)),
                age: 0,
                lifetime: 1.35,
                baseSize: max(12, size * 0.22),
                phase: CGFloat.random(in: 0...6.28),
                glyph: Bool.random() ? "♪" : "♫"
            )
        case .sweat:
            let side: CGFloat = Bool.random() ? 1 : -1
            return EffectParticle(
                kind: .sweat,
                position: CGPoint(x: anchor.x + side * size * 0.34, y: anchor.y + size * 0.82),
                velocity: CGVector(dx: side * CGFloat.random(in: 16...30), dy: 24),
                age: 0,
                lifetime: 0.78,
                baseSize: max(7, size * 0.13),
                phase: 0,
                glyph: ""
            )
        case .questionMark:
            return EffectParticle(
                kind: .questionMark,
                position: CGPoint(x: anchor.x + size * 0.18, y: anchor.y + size * 1.02),
                velocity: CGVector(dx: CGFloat.random(in: -4...6), dy: 18),
                age: 0,
                lifetime: 1.10,
                baseSize: max(14, size * 0.24),
                phase: 0,
                glyph: "?"
            )
        case .clouds:
            let phase = CGFloat.random(in: 0...(CGFloat.pi * 2))
            return EffectParticle(
                kind: .clouds,
                position: CGPoint(
                    x: anchor.x + cos(phase) * size * 0.56,
                    y: anchor.y + size * 0.55
                ),
                velocity: .zero,
                age: 0,
                lifetime: 1.25,
                baseSize: max(9, size * 0.18),
                phase: phase,
                glyph: ""
            )
        case .none:
            return EffectParticle(
                kind: .none,
                position: anchor,
                velocity: .zero,
                age: 0,
                lifetime: 0.1,
                baseSize: 1,
                phase: 0,
                glyph: ""
            )
        }
    }

    private func computeActiveEffectsBounds() -> CGRect {
        var rect = CGRect.null
        if let start = rubberArmStart, let end = rubberArmEnd {
            let pad = max(22, characterSize * 0.35)
            let armRect = CGRect(
                x: min(start.x, end.x) - pad,
                y: min(start.y, end.y) - pad,
                width: abs(end.x - start.x) + pad * 2,
                height: abs(end.y - start.y) + pad * 2
            )
            rect = rect.union(armRect)
        }
        for p in particles {
            let pad = p.baseSize * 1.8
            let pr = CGRect(
                x: p.position.x - pad,
                y: p.position.y - pad,
                width: pad * 2,
                height: pad * 2
            )
            rect = rect.union(pr)
        }
        return rect.isNull ? .null : rect.intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current else { return }

        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.shouldAntialias = true

        if let start = rubberArmStart, let end = rubberArmEnd {
            drawRubberArm(from: start, to: end)
        }

        for particle in particles {
            drawParticle(particle)
        }
    }

    private func drawRubberArm(from start: CGPoint, to end: CGPoint) {
        let armThickness = max(6.0, characterSize * 0.115)
        let outlineWidth = max(2.0, characterSize * 0.036)

        // Subtle curved arc for lively elastic feel
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
        let sag = min(14.0, length * 0.06)
        let control = CGPoint(x: mid.x, y: mid.y - sag)

        let armPath = NSBezierPath()
        armPath.move(to: start)
        armPath.curve(to: end, controlPoint1: control, controlPoint2: control)
        armPath.lineCapStyle = .round
        armPath.lineJoinStyle = .round

        Self.outlineColor.setStroke()
        armPath.lineWidth = armThickness + outlineWidth * 2
        armPath.stroke()

        Self.skinColor.setStroke()
        armPath.lineWidth = armThickness
        armPath.stroke()

        // Rounded Gomu Gomu fist tip
        let fistRadius = armThickness * 0.88
        let fistRect = CGRect(
            x: end.x - fistRadius,
            y: end.y - fistRadius,
            width: fistRadius * 2,
            height: fistRadius * 2
        )
        let fistPath = NSBezierPath(ovalIn: fistRect)
        Self.skinColor.setFill()
        fistPath.fill()
        Self.outlineColor.setStroke()
        fistPath.lineWidth = outlineWidth
        fistPath.stroke()
    }

    private func drawParticle(_ p: EffectParticle) {
        let progress = CGFloat(min(max(p.age / max(p.lifetime, 0.01), 0), 1))
        let alpha: CGFloat
        if progress < 0.15 {
            alpha = progress / 0.15
        } else {
            alpha = max(0, 1.0 - (progress - 0.15) / 0.85)
        }

        switch p.kind {
        case .steam:
            let radius = p.baseSize * (0.65 + progress * 0.7)
            let rect = CGRect(
                x: p.position.x - radius,
                y: p.position.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            let puff = NSBezierPath(ovalIn: rect)
            NSColor.white.withAlphaComponent(0.86 * alpha).setFill()
            puff.fill()
            NSColor(calibratedWhite: 0.72, alpha: 0.55 * alpha).setStroke()
            puff.lineWidth = 1.1
            puff.stroke()

        case .sparkles:
            let pulse = 0.6 + 0.55 * abs(sin(CGFloat(p.age) * 9.0 + p.phase))
            let r = p.baseSize * pulse
            let star = makeFourPointStarPath(center: p.position, outerRadius: r, innerRadius: r * 0.28)
            Self.goldSparkleColor.withAlphaComponent(alpha).setFill()
            star.fill()
            Self.outlineColor.withAlphaComponent(0.85 * alpha).setStroke()
            star.lineWidth = 1.1
            star.stroke()

        case .sweat:
            let r = p.baseSize
            let drop = makeSweatDropPath(center: p.position, radius: r)
            Self.sweatBlueColor.withAlphaComponent(alpha).setFill()
            drop.fill()
            Self.outlineColor.withAlphaComponent(0.85 * alpha).setStroke()
            drop.lineWidth = 1.1
            drop.stroke()

        case .clouds:
            let r = p.baseSize * (0.75 + 0.25 * sin(progress * .pi))
            let rect = CGRect(x: p.position.x - r, y: p.position.y - r * 0.7, width: r * 2, height: r * 1.4)
            let cloud = NSBezierPath(roundedRect: rect, xRadius: r * 0.7, yRadius: r * 0.7)
            NSColor.white.withAlphaComponent(0.92 * alpha).setFill()
            cloud.fill()
            Self.outlineColor.withAlphaComponent(0.65 * alpha).setStroke()
            cloud.lineWidth = 1.1
            cloud.stroke()

        case .zzz:
            let scale = 0.85 + progress * 0.35
            drawOutlinedGlyph(
                p.glyph,
                at: p.position,
                fontSize: p.baseSize * scale,
                fillColor: NSColor(calibratedRed: 0.94, green: 0.97, blue: 1.0, alpha: alpha),
                strokeAlpha: alpha
            )

        case .musicNotes:
            drawOutlinedGlyph(
                p.glyph,
                at: p.position,
                fontSize: p.baseSize,
                fillColor: NSColor(calibratedRed: 1.0, green: 0.94, blue: 0.68, alpha: alpha),
                strokeAlpha: alpha
            )

        case .questionMark:
            let popScale = progress < 0.2 ? (0.7 + (progress / 0.2) * 0.45) : 1.05
            drawOutlinedGlyph(
                p.glyph,
                at: p.position,
                fontSize: p.baseSize * popScale,
                fillColor: NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.48, alpha: alpha),
                strokeAlpha: alpha
            )

        case .none:
            break
        }
    }

    private func makeFourPointStarPath(center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        for i in 0..<8 {
            let angle = CGFloat(i) * (.pi / 4.0)
            let r = (i % 2 == 0) ? outerRadius : innerRadius
            let pt = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.line(to: pt)
            }
        }
        path.close()
        return path
    }

    private func makeSweatDropPath(center: CGPoint, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let top = CGPoint(x: center.x, y: center.y + radius * 1.25)
        let left = CGPoint(x: center.x - radius * 0.72, y: center.y - radius * 0.2)
        let right = CGPoint(x: center.x + radius * 0.72, y: center.y - radius * 0.2)
        let bottom = CGPoint(x: center.x, y: center.y - radius * 0.85)
        path.move(to: top)
        path.curve(to: bottom, controlPoint1: right, controlPoint2: CGPoint(x: right.x, y: bottom.y))
        path.curve(to: top, controlPoint1: CGPoint(x: left.x, y: bottom.y), controlPoint2: left)
        path.close()
        return path
    }

    private func drawOutlinedGlyph(
        _ glyph: String,
        at center: CGPoint,
        fontSize: CGFloat,
        fillColor: NSColor,
        strokeAlpha: CGFloat
    ) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fillColor,
            .strokeColor: Self.outlineColor.withAlphaComponent(strokeAlpha),
            .strokeWidth: -4.0
        ]
        let str = NSAttributedString(string: glyph, attributes: attrs)
        let size = str.size()
        let pt = CGPoint(x: center.x - size.width * 0.5, y: center.y - size.height * 0.5)
        str.draw(at: pt)
    }
}

// MARK: - EffectsOverlayWindow

/// Full-screen, always-click-through overlay panel rendering the Gomu Gomu rubber arm,
/// ambient particles, and smartly positioned ComicBubbleView.
@MainActor
public final class EffectsOverlayWindow: NSPanel {
    public let bubbleView: ComicBubbleView
    private let effectsCanvas: EffectsCanvasView

    private var displayedBubbleText: String?
    private var isBubbleShown: Bool = false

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

    public func update(
        dt: TimeInterval,
        screen: ScreenGeometry,
        characterBottomCenter: CGPoint,
        characterSize: CGFloat,
        rubberArmStart: CGPoint?,
        rubberArmEnd: CGPoint?,
        particle: ParticleKind,
        bubbleText: String?,
        isHidden: Bool
    ) {
        // Keep click-through strictly enforced at all times.
        if !ignoresMouseEvents {
            ignoresMouseEvents = true
        }

        let targetFrame = screen.frame.size == .zero
            ? (NSScreen.main?.frame ?? frame)
            : screen.frame

        if abs(frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(frame.origin.y - targetFrame.origin.y) > 0.5
            || abs(frame.size.width - targetFrame.size.width) > 0.5
            || abs(frame.size.height - targetFrame.size.height) > 0.5
        {
            setFrame(targetFrame, display: false)
            effectsCanvas.frame = NSRect(origin: .zero, size: targetFrame.size)
        }

        let origin = targetFrame.origin
        let localCharacterPos = CGPoint(
            x: characterBottomCenter.x - origin.x,
            y: characterBottomCenter.y - origin.y
        )
        let localArmStart = rubberArmStart.map {
            CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)
        }
        let localArmEnd = rubberArmEnd.map {
            CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)
        }

        effectsCanvas.stepAndInvalidate(
            dt: dt,
            particleKind: particle,
            characterLocalBottomCenter: localCharacterPos,
            characterSize: characterSize,
            rubberArmLocalStart: localArmStart,
            rubberArmLocalEnd: localArmEnd,
            isHidden: isHidden
        )

        updateBubble(
            bubbleText: bubbleText,
            isHidden: isHidden,
            screen: screen,
            windowFrame: targetFrame,
            characterBottomCenter: characterBottomCenter,
            characterSize: characterSize
        )
    }

    private func updateBubble(
        bubbleText: String?,
        isHidden: Bool,
        screen: ScreenGeometry,
        windowFrame: NSRect,
        characterBottomCenter: CGPoint,
        characterSize: CGFloat
    ) {
        let trimmed = bubbleText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveText = (isHidden || trimmed == nil || trimmed!.isEmpty) ? nil : trimmed

        guard let text = effectiveText else {
            if isBubbleShown {
                isBubbleShown = false
                displayedBubbleText = nil
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    bubbleView.animator().alphaValue = 0.0
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isBubbleShown else { return }
                        self.bubbleView.isHidden = true
                    }
                }
            }
            return
        }

        let bubbleSize = bubbleView.preferredSize(for: text)
        let topQuarterThreshold = windowFrame.minY + windowFrame.height * 0.75
        let spriteTopY = characterBottomCenter.y + characterSize
        let wouldClipMenuBar = spriteTopY + bubbleSize.height + 10 > windowFrame.maxY - screen.menuBarHeight
        let shouldFlipBelow = (characterBottomCenter.y >= topQuarterThreshold) || wouldClipMenuBar

        let tailPlacement: ComicBubbleView.TailPlacement = shouldFlipBelow ? .top : .bottom
        let rawBubbleY = shouldFlipBelow
            ? (characterBottomCenter.y - 6 - bubbleSize.height)
            : (spriteTopY + 6)

        let minBubbleY = windowFrame.minY + 8
        let maxBubbleY = max(minBubbleY, windowFrame.maxY - screen.menuBarHeight - bubbleSize.height - 6)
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
