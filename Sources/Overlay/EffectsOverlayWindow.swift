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

    public var scaleFactor: CGFloat = 1.0 {
        didSet {
            let clamped = min(max(scaleFactor, 0.72), 1.32)
            if scaleFactor != clamped {
                scaleFactor = clamped
            }
            if abs(scaleFactor - oldValue) > 0.01 {
                needsDisplay = true
            }
        }
    }

    private var scaledTailHeight: CGFloat { round(7.0 * scaleFactor) }
    private var scaledTailHalfWidth: CGFloat { round(5.5 * scaleFactor) }
    private var scaledCornerRadius: CGFloat { round(8.5 * scaleFactor) }
    private var scaledHorizontalPadding: CGFloat { round(10.0 * scaleFactor) }
    private var scaledVerticalPadding: CGFloat { round(5.5 * scaleFactor) }
    private var scaledMaxTextWidth: CGFloat { round(160.0 * scaleFactor) }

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
        let attr = attributedText(for: text)
        let measured = attr.boundingRect(
            with: NSSize(width: scaledMaxTextWidth, height: 140),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let bodyW = max(round(40 * scaleFactor), ceil(measured.width) + scaledHorizontalPadding * 2)
        let bodyH = max(round(24 * scaleFactor), ceil(measured.height) + scaledVerticalPadding * 2)
        return CGSize(width: bodyW + 4, height: bodyH + scaledTailHeight + 4)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !text.isEmpty, let context = NSGraphicsContext.current else { return }

        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.shouldAntialias = true

        let strokeInset: CGFloat = 2.0
        let tailH = scaledTailHeight
        let bodyRect: CGRect
        switch tailPlacement {
        case .bottom:
            bodyRect = CGRect(
                x: strokeInset,
                y: tailH + strokeInset,
                width: bounds.width - strokeInset * 2,
                height: bounds.height - tailH - strokeInset * 2
            )
        case .top:
            bodyRect = CGRect(
                x: strokeInset,
                y: strokeInset,
                width: bounds.width - strokeInset * 2,
                height: bounds.height - tailH - strokeInset * 2
            )
        }

        guard bodyRect.width > 18, bodyRect.height > 14 else { return }

        let path = makeBubblePath(bodyRect: bodyRect, tailPlacement: tailPlacement)

        // Subtle crisp drop shadow so white bubbles remain readable over light wallpapers.
        context.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 4.0 * scaleFactor
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        context.restoreGraphicsState()

        // Crisp dark comic border
        NSColor(calibratedRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0).setStroke()
        path.lineWidth = max(1.35, 1.75 * scaleFactor)
        path.lineJoinStyle = .round
        path.stroke()

        // Draw comic text centered inside bodyRect
        let attr = attributedText(for: text)
        let textBounds = attr.boundingRect(
            with: NSSize(width: max(20, bodyRect.width - scaledHorizontalPadding * 1.4), height: bodyRect.height),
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
        let r = min(scaledCornerRadius, min(bodyRect.width, bodyRect.height) * 0.35)
        let tailH = scaledTailHeight
        let tailHalfW = scaledTailHalfWidth
        let minTipX = bodyRect.minX + r + tailHalfW + 2
        let maxTipX = bodyRect.maxX - r - tailHalfW - 2
        let tipX: CGFloat
        if minTipX <= maxTipX {
            tipX = min(max(tailTargetX, minTipX), maxTipX)
        } else {
            tipX = bodyRect.midX
        }
        let leftBaseX = tipX - tailHalfW
        let rightBaseX = tipX + tailHalfW

        let path = NSBezierPath()

        // Start at bottom-left after corner radius, tracing counter-clockwise
        path.move(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY))

        if tailPlacement == .bottom {
            path.line(to: CGPoint(x: leftBaseX, y: bodyRect.minY))
            path.line(to: CGPoint(x: tipX, y: bodyRect.minY - tailH))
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
            path.line(to: CGPoint(x: tipX, y: bodyRect.maxY + tailH))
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

    private func attributedText(for text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        let fontSize = round(11.2 * scaleFactor * 10.0) / 10.0
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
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
    var traversalStyle: TraversalStyle = .rubberSlingshot
    var particles: [EffectParticle] = []

    private var characterBottomCenter: CGPoint = .zero
    private var localShadowY: CGFloat?
    private var isEffectsHidden: Bool = false

    private var animationTime: TimeInterval = 0
    private var spawnAccumulator: TimeInterval = 0
    private var lastEffectsDirtyRect: CGRect = .null
    private var previousParticleKind: ParticleKind = .none
    private var previousAnchorX: CGFloat?
    private var lastImpactBurstNonce: UInt64 = 0

    // Drag-hover anticipation & drop-completed shockwave state
    private var isDragHoveringContent: Bool = false
    private var dragHoverAnchor: CGPoint = .zero
    private var wasDragHoveringContent: Bool = false
    private var isClipboardCaughtActive: Bool = false
    private var lastClipboardIntentElapsed: TimeInterval = 0
    private var isDropShockwaveActive: Bool = false
    private var dropShockwaveAge: TimeInterval = 0
    private var dropShockwaveCenter: CGPoint = .zero
    private var dropShockwaveMaxRadius: CGFloat = 68

    // Incoming phone parcel arc state
    private var isParcelActive: Bool = false
    private var parcelElapsed: TimeInterval = 0
    private var lastCallerIntentElapsed: TimeInterval = 0
    private var hasParcelBurst: Bool = false
    private var parcelStartPoint: CGPoint = .zero
    private var parcelEndPoint: CGPoint = .zero

    private static let parcelArcDuration: TimeInterval = 0.45
    private static let dropShockwaveDuration: TimeInterval = 0.55

    private static let skinColor = NSColor(calibratedRed: 0.957, green: 0.745, blue: 0.588, alpha: 1.0)
    private static let outlineColor = NSColor(calibratedRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0)
    private static let goldSparkleColor = NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.30, alpha: 1.0)
    private static let sweatBlueColor = NSColor(calibratedRed: 0.48, green: 0.84, blue: 0.96, alpha: 0.95)
    private static let dustColor = NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.91, alpha: 1.0)
    private static let impactGoldColor = NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.42, alpha: 1.0)
    private static let boopPopColor = NSColor(calibratedRed: 1.0, green: 0.76, blue: 0.28, alpha: 1.0)
    private static let parcelCyanColor = NSColor(calibratedRed: 0.30, green: 0.92, blue: 1.0, alpha: 1.0)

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
        isHidden: Bool,
        triggersIncomingParcelArc: Bool,
        intentElapsed: TimeInterval,
        isDragHoveringContent: Bool,
        isClipboardCaughtSignal: Bool,
        impactBurstNonce: UInt64 = 0,
        localImpactPoint: CGPoint? = nil,
        localShadowY: CGFloat? = nil,
        traversalStyle: TraversalStyle = .rubberSlingshot
    ) {
        self.animationTime += max(0, dt)
        self.characterSize = characterSize
        self.characterBottomCenter = characterLocalBottomCenter
        self.localShadowY = isHidden ? nil : localShadowY
        self.isEffectsHidden = isHidden
        self.traversalStyle = traversalStyle
        self.rubberArmStart = isHidden ? nil : rubberArmLocalStart
        self.rubberArmEnd = isHidden ? nil : rubberArmLocalEnd

        if isHidden {
            particles.removeAll(keepingCapacity: true)
            spawnAccumulator = 0
            previousParticleKind = .none
            previousAnchorX = nil
            lastImpactBurstNonce = impactBurstNonce
            isParcelActive = false
            parcelElapsed = 0
            lastCallerIntentElapsed = 0
            hasParcelBurst = false
            self.isDragHoveringContent = false
            wasDragHoveringContent = false
            isClipboardCaughtActive = false
            lastClipboardIntentElapsed = 0
            isDropShockwaveActive = false
            dropShockwaveAge = 0
        } else {
            self.isDragHoveringContent = isDragHoveringContent
            self.dragHoverAnchor = characterLocalBottomCenter

            if impactBurstNonce != lastImpactBurstNonce {
                lastImpactBurstNonce = impactBurstNonce
                if let pt = localImpactPoint {
                    spawnImpactBurst(at: pt, size: characterSize)
                }
            }

            updateDropShockwave(
                dt: dt,
                isDragHoveringContent: isDragHoveringContent,
                isClipboardCaughtSignal: isClipboardCaughtSignal,
                particleKind: particleKind,
                intentElapsed: intentElapsed,
                characterLocalBottomCenter: characterLocalBottomCenter,
                characterSize: characterSize
            )
            updateIncomingParcelArc(
                dt: dt,
                active: triggersIncomingParcelArc,
                intentElapsed: intentElapsed,
                characterLocalBottomCenter: characterLocalBottomCenter,
                characterSize: characterSize
            )
            updateParticles(
                dt: dt,
                kind: particleKind,
                anchor: characterLocalBottomCenter,
                rubberArmEnd: rubberArmLocalEnd,
                size: characterSize
            )
            previousAnchorX = characterLocalBottomCenter.x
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

    private func updateDropShockwave(
        dt: TimeInterval,
        isDragHoveringContent: Bool,
        isClipboardCaughtSignal: Bool,
        particleKind: ParticleKind,
        intentElapsed: TimeInterval,
        characterLocalBottomCenter: CGPoint,
        characterSize: CGFloat
    ) {
        let dropReleasedIntoCatch = wasDragHoveringContent
            && !isDragHoveringContent
            && (particleKind == .sparkles || isClipboardCaughtSignal)
        let restartedClipboardIntent = isClipboardCaughtSignal
            && (!isClipboardCaughtActive || (intentElapsed > 0 && intentElapsed + 0.05 < lastClipboardIntentElapsed))

        if dropReleasedIntoCatch || restartedClipboardIntent {
            let center = CGPoint(
                x: characterLocalBottomCenter.x,
                y: characterLocalBottomCenter.y + characterSize * 0.5
            )
            isDropShockwaveActive = true
            dropShockwaveAge = 0
            dropShockwaveCenter = center
            dropShockwaveMaxRadius = max(56, characterSize * 1.18)
            spawnClipboardCatchBurst(at: center, size: characterSize)
        } else if isDropShockwaveActive {
            dropShockwaveAge += max(0, dt)
            if dropShockwaveAge >= Self.dropShockwaveDuration {
                isDropShockwaveActive = false
            }
        }

        wasDragHoveringContent = isDragHoveringContent
        isClipboardCaughtActive = isClipboardCaughtSignal
        lastClipboardIntentElapsed = intentElapsed
    }

    private func spawnClipboardCatchBurst(at center: CGPoint, size: CGFloat) {
        let count = 14
        for i in 0..<count {
            let angle = (CGFloat(i) / CGFloat(count)) * (.pi * 2) + CGFloat.random(in: -0.14...0.14)
            let speed = CGFloat.random(in: 62...114)
            particles.append(
                EffectParticle(
                    kind: .sparkles,
                    position: center,
                    velocity: CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed),
                    age: 0,
                    lifetime: Double.random(in: 0.45...0.68),
                    baseSize: max(8.5, size * 0.18),
                    phase: CGFloat.random(in: 0...6.28),
                    glyph: ""
                )
            )
        }
    }

    private func updateIncomingParcelArc(
        dt: TimeInterval,
        active: Bool,
        intentElapsed: TimeInterval,
        characterLocalBottomCenter: CGPoint,
        characterSize: CGFloat
    ) {
        guard active else {
            isParcelActive = false
            parcelElapsed = 0
            lastCallerIntentElapsed = 0
            hasParcelBurst = false
            return
        }

        parcelStartPoint = CGPoint(x: bounds.width - 90, y: bounds.height - 90)
        parcelEndPoint = CGPoint(x: characterLocalBottomCenter.x, y: characterLocalBottomCenter.y + characterSize * 0.9)

        if !isParcelActive || (intentElapsed > 0 && intentElapsed + 0.05 < lastCallerIntentElapsed) {
            isParcelActive = true
            hasParcelBurst = false
            parcelElapsed = intentElapsed > 0 ? intentElapsed : 0
        } else if intentElapsed > 0 && intentElapsed > lastCallerIntentElapsed {
            parcelElapsed = intentElapsed
        } else {
            parcelElapsed += max(0, dt)
        }
        lastCallerIntentElapsed = intentElapsed

        if parcelElapsed >= Self.parcelArcDuration && !hasParcelBurst {
            hasParcelBurst = true
            spawnParcelCatchBurst(at: parcelEndPoint, size: characterSize)
        }
    }

    private func spawnImpactBurst(at center: CGPoint, size: CGFloat) {
        let count = 6
        for i in 0..<count {
            let angle = (CGFloat(i) / CGFloat(count)) * (.pi * 2) + CGFloat.random(in: -0.22...0.22)
            let speed = CGFloat.random(in: 60...115)
            particles.append(
                EffectParticle(
                    kind: .impactBurst,
                    position: center,
                    velocity: CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed),
                    age: 0,
                    lifetime: Double.random(in: 0.24...0.36),
                    baseSize: max(9, size * 0.18),
                    phase: CGFloat.random(in: 0...6.28),
                    glyph: ""
                )
            )
        }
    }

    private func spawnParcelCatchBurst(at center: CGPoint, size: CGFloat) {
        let count = 12
        for i in 0..<count {
            let angle = (CGFloat(i) / CGFloat(count)) * (.pi * 2) + CGFloat.random(in: -0.18...0.18)
            let speed = CGFloat.random(in: 52...96)
            particles.append(
                EffectParticle(
                    kind: .sparkles,
                    position: center,
                    velocity: CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed),
                    age: 0,
                    lifetime: Double.random(in: 0.48...0.72),
                    baseSize: max(8, size * 0.17),
                    phase: CGFloat.random(in: 0...6.28),
                    glyph: ""
                )
            )
        }
    }

    private func updateParticles(
        dt: TimeInterval,
        kind: ParticleKind,
        anchor: CGPoint,
        rubberArmEnd: CGPoint?,
        size: CGFloat
    ) {
        if kind != previousParticleKind {
            spawnAccumulator = 0
            // Immediate pop when entering discrete burst/boop effects
            if kind == .boopPop || kind == .impactBurst {
                spawnAccumulator = 1.0
            }
            previousParticleKind = kind
        }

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
            } else if p.kind == .dustPuff {
                let drag = max(0, 1.0 - CGFloat(dt) * 4.0)
                p.velocity.dx *= drag
                p.phase += CGFloat(dt) * 5.0
            } else if p.kind == .impactBurst || p.kind == .boopPop {
                let drag = max(0, 1.0 - CGFloat(dt) * 4.5)
                p.velocity.dx *= drag
                p.velocity.dy *= drag
                p.phase += CGFloat(dt) * 3.5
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

        guard kind != .none, particles.count < 28 else {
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
        case .dustPuff:
            spawnInterval = 0.09
        case .impactBurst:
            spawnInterval = 0.22
        case .boopPop:
            spawnInterval = 0.24
        }

        spawnAccumulator += dt
        if spawnAccumulator >= spawnInterval {
            spawnAccumulator = 0
            particles.append(makeParticle(kind: kind, anchor: anchor, rubberArmEnd: rubberArmEnd, size: size))
        }
    }

    private func makeParticle(
        kind: ParticleKind,
        anchor: CGPoint,
        rubberArmEnd: CGPoint?,
        size: CGFloat
    ) -> EffectParticle {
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
        case .dustPuff:
            let kickDir: CGFloat
            if let prevX = previousAnchorX, abs(anchor.x - prevX) > 0.35 {
                kickDir = (anchor.x - prevX) > 0 ? -1 : 1
            } else {
                kickDir = Bool.random() ? 1 : -1
            }
            return EffectParticle(
                kind: .dustPuff,
                position: CGPoint(
                    x: anchor.x + kickDir * CGFloat.random(in: size * 0.10 ... size * 0.24),
                    y: anchor.y + size * CGFloat.random(in: 0.02...0.10)
                ),
                velocity: CGVector(
                    dx: kickDir * CGFloat.random(in: 34...62),
                    dy: CGFloat.random(in: 8...20)
                ),
                age: 0,
                lifetime: Double.random(in: 0.20...0.32),
                baseSize: max(4.5, size * 0.095),
                phase: CGFloat.random(in: 0...6.28),
                glyph: ""
            )
        case .impactBurst:
            let angle = CGFloat.random(in: 0...(CGFloat.pi * 2))
            let offset = size * 0.24
            return EffectParticle(
                kind: .impactBurst,
                position: CGPoint(
                    x: anchor.x + cos(angle) * offset,
                    y: anchor.y + size * 0.42 + sin(angle) * offset * 0.7
                ),
                velocity: CGVector(dx: cos(angle) * 28, dy: sin(angle) * 28),
                age: 0,
                lifetime: Double.random(in: 0.34...0.48),
                baseSize: max(12, size * 0.24),
                phase: CGFloat.random(in: 0...6.28),
                glyph: ""
            )
        case .boopPop:
            let target = rubberArmEnd ?? CGPoint(x: anchor.x, y: anchor.y + size * 0.65)
            return EffectParticle(
                kind: .boopPop,
                position: CGPoint(
                    x: target.x + CGFloat.random(in: -4...4),
                    y: target.y + CGFloat.random(in: -4...4)
                ),
                velocity: CGVector(dx: CGFloat.random(in: -10...10), dy: CGFloat.random(in: 4...14)),
                age: 0,
                lifetime: 0.38,
                baseSize: max(13, size * 0.24),
                phase: CGFloat.random(in: 0...6.28),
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
        if let shadow = groundShadowGeometry() {
            rect = rect.union(shadow.outer.insetBy(dx: -2, dy: -2))
        }
        if let start = rubberArmStart, let end = rubberArmEnd {
            let length = hypot(end.x - start.x, end.y - start.y)
            let whipAmp = min(6.0, max(2.0, length * 0.02))
            let pad = max(20, characterSize * 0.34) + whipAmp
            let armRect = CGRect(
                x: min(start.x, end.x) - pad,
                y: min(start.y, end.y) - pad,
                width: abs(end.x - start.x) + pad * 2,
                height: abs(end.y - start.y) + pad * 2
            )
            rect = rect.union(armRect)
        }
        if isParcelActive && parcelElapsed <= Self.parcelArcDuration + 0.05 {
            let control = parcelControlPoint(from: parcelStartPoint, to: parcelEndPoint)
            let minX = min(parcelStartPoint.x, min(parcelEndPoint.x, control.x)) - 34
            let maxX = max(parcelStartPoint.x, max(parcelEndPoint.x, control.x)) + 34
            let minY = min(parcelStartPoint.y, min(parcelEndPoint.y, control.y)) - 34
            let maxY = max(parcelStartPoint.y, max(parcelEndPoint.y, control.y)) + 34
            rect = rect.union(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }
        if isDragHoveringContent {
            let center = CGPoint(x: dragHoverAnchor.x, y: dragHoverAnchor.y + characterSize * 0.5)
            let pad = max(44, characterSize * 0.95)
            let hoverRect = CGRect(x: center.x - pad, y: center.y - pad, width: pad * 2, height: pad * 2)
            rect = rect.union(hoverRect)
        }
        if isDropShockwaveActive {
            let pad = dropShockwaveMaxRadius + 10
            let shockwaveRect = CGRect(
                x: dropShockwaveCenter.x - pad,
                y: dropShockwaveCenter.y - pad,
                width: pad * 2,
                height: pad * 2
            )
            rect = rect.union(shockwaveRect)
        }
        for p in particles {
            let pad = p.baseSize * 2.1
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

        if let shadow = groundShadowGeometry() {
            drawGroundShadow(shadow)
        }

        if isDragHoveringContent {
            drawDragHoverAnticipation(anchor: dragHoverAnchor, size: characterSize)
        }

        if isDropShockwaveActive {
            drawDropShockwave()
        }

        if let start = rubberArmStart, let end = rubberArmEnd {
            switch traversalStyle {
            case .rubberSlingshot:
                drawRubberArm(from: start, to: end)
            case .dashJump:
                drawDashJumpStreak(from: start, to: end)
            case .floatGlide:
                drawFloatGlideRibbons(from: start, to: end)
            }
        }

        if isParcelActive && parcelElapsed <= Self.parcelArcDuration {
            let progress = CGFloat(min(max(parcelElapsed / Self.parcelArcDuration, 0), 1))
            drawIncomingParcel(from: parcelStartPoint, to: parcelEndPoint, progress: progress)
        }

        for particle in particles {
            drawParticle(particle)
        }
    }

    private func drawDragHoverAnticipation(anchor: CGPoint, size: CGFloat) {
        let center = CGPoint(x: anchor.x, y: anchor.y + size * 0.5)
        let pulse = 0.5 + 0.5 * sin(CGFloat(animationTime) * 6.5)
        let ringRadius = size * (0.58 + 0.08 * pulse)
        let ringRect = CGRect(
            x: center.x - ringRadius,
            y: center.y - ringRadius,
            width: ringRadius * 2,
            height: ringRadius * 2
        )

        // Magnetic cyan outer aura
        let auraPath = NSBezierPath(ovalIn: ringRect)
        Self.parcelCyanColor.withAlphaComponent(0.28 + 0.18 * pulse).setStroke()
        auraPath.lineWidth = 5.5
        auraPath.stroke()

        // Rotating dashed golden-cyan anticipation ring
        let dashedPath = NSBezierPath(ovalIn: ringRect)
        let pattern: [CGFloat] = [8, 6]
        dashedPath.setLineDash(pattern, count: 2, phase: CGFloat(animationTime) * 28.0)
        dashedPath.lineCapStyle = .round
        Self.goldSparkleColor.withAlphaComponent(0.92).setStroke()
        dashedPath.lineWidth = 2.4
        dashedPath.stroke()

        // Floating corner sparkles around sprite bounds
        let cornerAngles: [CGFloat] = [.pi * 0.25, .pi * 0.75, .pi * 1.25, .pi * 1.75]
        let orbitRadius = size * (0.64 + 0.05 * pulse)
        for (idx, baseAngle) in cornerAngles.enumerated() {
            let phase = CGFloat(idx) * 1.57
            let bob = sin(CGFloat(animationTime) * 4.5 + phase) * 3.0
            let pos = CGPoint(
                x: center.x + cos(baseAngle) * orbitRadius,
                y: center.y + sin(baseAngle) * orbitRadius + bob
            )
            let starRadius = max(5.5, size * (0.105 + 0.03 * abs(sin(CGFloat(animationTime) * 5.5 + phase))))
            let star = makeStarPath(center: pos, points: 4, outerRadius: starRadius, innerRadius: starRadius * 0.30, rotation: 0)
            let fillColor = (idx % 2 == 0) ? Self.goldSparkleColor : Self.parcelCyanColor
            fillColor.withAlphaComponent(0.95).setFill()
            star.fill()
            Self.outlineColor.withAlphaComponent(0.85).setStroke()
            star.lineWidth = 1.1
            star.stroke()
        }
    }

    private func drawDropShockwave() {
        let t = CGFloat(min(max(dropShockwaveAge / Self.dropShockwaveDuration, 0), 1))
        let eased = 1.0 - pow(1.0 - t, 3)
        let startRadius = max(16, characterSize * 0.30)
        let radius = startRadius + (dropShockwaveMaxRadius - startRadius) * eased
        let alpha = max(0, 1.0 - t)

        let ringRect = CGRect(
            x: dropShockwaveCenter.x - radius,
            y: dropShockwaveCenter.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        let ring = NSBezierPath(ovalIn: ringRect)
        Self.outlineColor.withAlphaComponent(0.82 * alpha).setStroke()
        ring.lineWidth = max(2.2, 5.2 * (1.0 - t * 0.6))
        ring.stroke()

        Self.impactGoldColor.withAlphaComponent(0.95 * alpha).setStroke()
        ring.lineWidth = max(1.6, 3.8 * (1.0 - t * 0.65))
        ring.stroke()

        let innerRadius = radius * 0.78
        let innerRect = CGRect(
            x: dropShockwaveCenter.x - innerRadius,
            y: dropShockwaveCenter.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        )
        let innerRing = NSBezierPath(ovalIn: innerRect)
        NSColor.white.withAlphaComponent(0.72 * alpha).setStroke()
        innerRing.lineWidth = 1.5
        innerRing.stroke()
    }

    private func groundShadowGeometry() -> (outer: CGRect, inner: CGRect, heightFactor: CGFloat)? {
        guard !isEffectsHidden, let shadowY = localShadowY else { return nil }
        let heightAbove = max(0, characterBottomCenter.y - shadowY)
        let heightFactor = max(0.0, 1.0 - heightAbove / 130.0)
        guard heightFactor > 0.02 else { return nil }

        let width = characterSize * (0.18 + 0.34 * heightFactor)
        let height = max(3.5, width * 0.22)
        let centerX = characterBottomCenter.x
        let centerY = shadowY - 1.5

        let outer = CGRect(
            x: centerX - width * 0.5,
            y: centerY - height * 0.5,
            width: width,
            height: height
        )
        let innerWidth = width * 0.58
        let innerHeight = max(2.0, height * 0.55)
        let inner = CGRect(
            x: centerX - innerWidth * 0.5,
            y: centerY - innerHeight * 0.5,
            width: innerWidth,
            height: innerHeight
        )
        return (outer: outer, inner: inner, heightFactor: heightFactor)
    }

    private func drawGroundShadow(_ shadow: (outer: CGRect, inner: CGRect, heightFactor: CGFloat)) {
        guard let context = NSGraphicsContext.current else { return }
        let centerColor = NSColor.black.withAlphaComponent(0.16 * shadow.heightFactor)
        let edgeColor = NSColor.black.withAlphaComponent(0.0)
        guard let gradient = NSGradient(starting: centerColor, ending: edgeColor) else { return }

        context.saveGraphicsState()
        NSBezierPath(ovalIn: shadow.outer).addClip()
        gradient.draw(
            fromCenter: CGPoint(x: shadow.outer.midX, y: shadow.outer.midY),
            radius: 0,
            toCenter: CGPoint(x: shadow.outer.midX, y: shadow.outer.midY),
            radius: max(shadow.outer.width, shadow.outer.height) * 0.52,
            options: []
        )
        context.restoreGraphicsState()
    }

    private func drawDashJumpStreak(from start: CGPoint, to end: CGPoint) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        let outerColor = NSColor(calibratedRed: 0.12, green: 0.85, blue: 0.64, alpha: 0.82)
        let coreColor = NSColor(calibratedRed: 0.94, green: 0.99, blue: 1.0, alpha: 0.94)

        func taperedRibbonPath(from p0: CGPoint, to p1: CGPoint, startHalfWidth: CGFloat, endHalfWidth: CGFloat) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: CGPoint(x: p0.x + nx * startHalfWidth, y: p0.y + ny * startHalfWidth))
            path.line(to: CGPoint(x: p1.x + nx * endHalfWidth, y: p1.y + ny * endHalfWidth))
            path.line(to: CGPoint(x: p1.x - nx * endHalfWidth, y: p1.y - ny * endHalfWidth))
            path.line(to: CGPoint(x: p0.x - nx * startHalfWidth, y: p0.y - ny * startHalfWidth))
            path.close()
            return path
        }

        // Outer emerald-teal flash-step wedge tapering from start to end
        let outerHalfW = max(5.2, characterSize * 0.105)
        let outerPath = taperedRibbonPath(from: start, to: end, startHalfWidth: outerHalfW, endHalfWidth: 0.8)
        outerColor.setFill()
        outerPath.fill()

        // Secondary flanking anime speed lines
        for side: CGFloat in [-1, 1] {
            let lateral = side * max(7.0, characterSize * 0.15)
            let p0 = CGPoint(x: start.x + dx * 0.12 + nx * lateral, y: start.y + dy * 0.12 + ny * lateral)
            let p1 = CGPoint(x: start.x + dx * 0.88 + nx * (lateral * 0.35), y: start.y + dy * 0.88 + ny * (lateral * 0.35))
            let linePath = NSBezierPath()
            linePath.move(to: p0)
            linePath.line(to: p1)
            linePath.lineCapStyle = .round
            outerColor.withAlphaComponent(0.62).setStroke()
            linePath.lineWidth = max(1.3, characterSize * 0.025)
            linePath.stroke()
        }

        // Silver-white inner streak core
        let coreHalfW = max(2.2, characterSize * 0.045)
        let corePath = taperedRibbonPath(from: start, to: end, startHalfWidth: coreHalfW, endHalfWidth: 0.35)
        coreColor.setFill()
        corePath.fill()

        // Crisp flash-step glint at the arrival tip
        let starRadius = max(5.5, characterSize * 0.095)
        let glint = makeStarPath(
            center: end,
            points: 4,
            outerRadius: starRadius,
            innerRadius: starRadius * 0.24,
            rotation: atan2(uy, ux)
        )
        coreColor.setFill()
        glint.fill()
        outerColor.withAlphaComponent(0.90).setStroke()
        glint.lineWidth = 1.0
        glint.stroke()
    }

    private func drawFloatGlideRibbons(from start: CGPoint, to end: CGPoint) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        let waveAmp = min(14.0, max(4.0, length * 0.065))
        let phaseBase = CGFloat(animationTime) * 5.2

        let ribbonSpecs: [(offset: CGFloat, phase: CGFloat, width: CGFloat, color: NSColor, tMin: CGFloat, tMax: CGFloat)] = [
            (
                offset: 0,
                phase: phaseBase,
                width: max(2.4, characterSize * 0.052),
                color: NSColor(calibratedRed: 0.44, green: 0.90, blue: 1.0, alpha: 0.56),
                tMin: 0.0,
                tMax: 1.0
            ),
            (
                offset: max(3.5, characterSize * 0.065),
                phase: phaseBase + .pi * 0.65,
                width: max(1.4, characterSize * 0.028),
                color: NSColor(calibratedRed: 0.92, green: 0.99, blue: 1.0, alpha: 0.80),
                tMin: 0.04,
                tMax: 0.96
            ),
            (
                offset: -max(4.5, characterSize * 0.080),
                phase: phaseBase + .pi * 1.30,
                width: max(1.6, characterSize * 0.032),
                color: NSColor(calibratedRed: 0.58, green: 0.94, blue: 1.0, alpha: 0.42),
                tMin: 0.08,
                tMax: 0.92
            )
        ]

        for spec in ribbonSpecs {
            let p0 = CGPoint(
                x: start.x + dx * spec.tMin + nx * spec.offset,
                y: start.y + dy * spec.tMin + ny * spec.offset
            )
            let p3 = CGPoint(
                x: start.x + dx * spec.tMax + nx * spec.offset,
                y: start.y + dy * spec.tMax + ny * spec.offset
            )
            let w1 = sin(spec.phase) * waveAmp
            let w2 = -sin(spec.phase + 1.1) * waveAmp * 0.85
            let c1 = CGPoint(
                x: p0.x + (p3.x - p0.x) * 0.33 + nx * w1,
                y: p0.y + (p3.y - p0.y) * 0.33 + ny * w1
            )
            let c2 = CGPoint(
                x: p0.x + (p3.x - p0.x) * 0.67 + nx * w2,
                y: p0.y + (p3.y - p0.y) * 0.67 + ny * w2
            )

            let path = NSBezierPath()
            path.move(to: p0)
            path.curve(to: p3, controlPoint1: c1, controlPoint2: c2)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            spec.color.setStroke()
            path.lineWidth = spec.width
            path.stroke()
        }
    }

    private func drawRubberArm(from start: CGPoint, to end: CGPoint) {
        let minVisibleLength = max(16.0, characterSize * 0.44)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= minVisibleLength else { return }

        let baseHalfWidth = max(2.2, characterSize * 0.036)
        let outlineWidth = max(1.2, characterSize * 0.020)

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        // Clean taut elastic line with gentle subtle bow (no jittery zigzag)
        let bow = min(3.0, length * 0.015) * sin(CGFloat(animationTime) * 10.0)
        let sag = min(4.0, length * 0.018)

        let c1 = CGPoint(
            x: start.x + dx * 0.33 + nx * bow,
            y: start.y + dy * 0.33 + ny * bow - sag * 0.5
        )
        let c2 = CGPoint(
            x: start.x + dx * 0.67 + nx * (bow * 0.65),
            y: start.y + dy * 0.67 + ny * (bow * 0.65) - sag * 0.6
        )

        // Build closed tapered ribbon polygon along the cubic Bezier
        let steps = 16
        var leftPoints: [CGPoint] = []
        var rightPoints: [CGPoint] = []
        var highlightPoints: [CGPoint] = []
        leftPoints.reserveCapacity(steps + 1)
        rightPoints.reserveCapacity(steps + 1)
        highlightPoints.reserveCapacity(steps + 1)

        var endTangent = CGPoint(x: ux, y: uy)

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let pt = cubicBezierPoint(t: t, p0: start, p1: c1, p2: c2, p3: end)
            let tan = cubicBezierTangent(t: t, p0: start, p1: c1, p2: c2, p3: end)
            let tanLen = hypot(tan.x, tan.y)
            let tx = tanLen > 0.001 ? tan.x / tanLen : ux
            let ty = tanLen > 0.001 ? tan.y / tanLen : uy
            if i == steps {
                endTangent = CGPoint(x: tx, y: ty)
            }
            let px = -ty
            let py = tx

            let stretchFactor = 1.0 - min(0.24, length / 950.0) * sin(t * .pi)
            let wristTaper = 1.0 - 0.36 * pow(t, 1.35)
            let hw = baseHalfWidth * stretchFactor * wristTaper

            leftPoints.append(CGPoint(x: pt.x + px * hw, y: pt.y + py * hw))
            rightPoints.append(CGPoint(x: pt.x - px * hw, y: pt.y - py * hw))
            highlightPoints.append(CGPoint(x: pt.x + px * (hw * 0.35), y: pt.y + py * (hw * 0.35)))
        }

        let armRibbon = NSBezierPath()
        armRibbon.move(to: leftPoints[0])
        for i in 1...steps {
            armRibbon.line(to: leftPoints[i])
        }
        for i in (0...steps).reversed() {
            armRibbon.line(to: rightPoints[i])
        }
        armRibbon.close()
        armRibbon.lineJoinStyle = .round
        armRibbon.lineCapStyle = .round

        // Clean comic ink outline + warm cel-shaded fill + subtle top sheen
        Self.outlineColor.setStroke()
        armRibbon.lineWidth = outlineWidth * 1.9
        armRibbon.stroke()

        Self.skinColor.setFill()
        armRibbon.fill()

        let sheen = NSBezierPath()
        sheen.move(to: highlightPoints[0])
        for i in 1...steps {
            sheen.line(to: highlightPoints[i])
        }
        sheen.lineCapStyle = .round
        sheen.lineJoinStyle = .round
        NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.74, alpha: 0.45).setStroke()
        sheen.lineWidth = max(1.0, baseHalfWidth * 0.42)
        sheen.stroke()

        // Compact chibi fist oriented along arrival tangent
        drawExpressiveFist(at: end, direction: endTangent, outlineWidth: outlineWidth)
    }

    private func drawExpressiveFist(at center: CGPoint, direction: CGPoint, outlineWidth: CGFloat) {
        let fistRadius = max(3.6, characterSize * 0.056)
        let angle = atan2(direction.y, direction.x)

        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }

        let transform = NSAffineTransform()
        transform.translateX(by: center.x, yBy: center.y)
        transform.rotate(byRadians: angle)
        transform.concat()

        let fistRect = CGRect(
            x: -fistRadius * 0.62,
            y: -fistRadius * 0.75,
            width: fistRadius * 1.45,
            height: fistRadius * 1.50
        )
        let fistPath = NSBezierPath(roundedRect: fistRect, xRadius: fistRadius * 0.64, yRadius: fistRadius * 0.68)
        Self.skinColor.setFill()
        fistPath.fill()

        // Subtle warm knuckle sheen
        let sheenRect = CGRect(
            x: -fistRadius * 0.30,
            y: fistRadius * 0.05,
            width: fistRadius * 0.75,
            height: fistRadius * 0.46
        )
        let sheenPath = NSBezierPath(ovalIn: sheenRect)
        NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.74, alpha: 0.42).setFill()
        sheenPath.fill()

        Self.outlineColor.setStroke()
        fistPath.lineWidth = outlineWidth
        fistPath.stroke()

        // Two minimal finger creases for crisp chibi look
        let creasePath = NSBezierPath()
        creasePath.move(to: CGPoint(x: -fistRadius * 0.04, y: -fistRadius * 0.28))
        creasePath.line(to: CGPoint(x: fistRadius * 0.34, y: -fistRadius * 0.28))
        creasePath.move(to: CGPoint(x: -fistRadius * 0.04, y: fistRadius * 0.22))
        creasePath.line(to: CGPoint(x: fistRadius * 0.34, y: fistRadius * 0.22))
        creasePath.lineCapStyle = .round
        Self.outlineColor.withAlphaComponent(0.72).setStroke()
        creasePath.lineWidth = max(0.9, outlineWidth * 0.55)
        creasePath.stroke()
    }

    private func parcelControlPoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dist = hypot(end.x - start.x, end.y - start.y)
        let arcLift = min(145, max(56, dist * 0.24))
        let midY = max(start.y, end.y) + arcLift
        let clampedY = min(midY, max(start.y, bounds.height - 20))
        return CGPoint(x: (start.x + end.x) * 0.5, y: clampedY)
    }

    private func drawIncomingParcel(from start: CGPoint, to end: CGPoint, progress: CGFloat) {
        let control = parcelControlPoint(from: start, to: end)

        // Glowing golden-cyan streak trail
        let trailSteps = 6
        for i in (1...trailSteps).reversed() {
            let lag = CGFloat(i) * 0.036
            let sampleT = max(0, progress - lag)
            let pt = quadBezierPoint(t: sampleT, p0: start, p1: control, p2: end)
            let fade = 1.0 - CGFloat(i) / CGFloat(trailSteps + 1)
            let radius = (2.8 + 3.2 * fade)
            let trailRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            let trailColor = (i % 2 == 0)
                ? Self.parcelCyanColor.withAlphaComponent(0.55 * fade)
                : Self.goldSparkleColor.withAlphaComponent(0.60 * fade)
            trailColor.setFill()
            NSBezierPath(roundedRect: trailRect, xRadius: 2, yRadius: 2).fill()
        }

        let pos = quadBezierPoint(t: progress, p0: start, p1: control, p2: end)
        let boxSize: CGFloat = max(14, characterSize * 0.24)

        // Outer golden-cyan glow aura
        let glowRadius = boxSize * 0.95
        let glowRect = CGRect(
            x: pos.x - glowRadius,
            y: pos.y - glowRadius,
            width: glowRadius * 2,
            height: glowRadius * 2
        )
        Self.parcelCyanColor.withAlphaComponent(0.32).setFill()
        NSBezierPath(ovalIn: glowRect).fill()

        // Pixel parcel crate
        let boxRect = CGRect(
            x: pos.x - boxSize * 0.5,
            y: pos.y - boxSize * 0.5,
            width: boxSize,
            height: boxSize
        )
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 2.5, yRadius: 2.5)
        Self.parcelCyanColor.setFill()
        boxPath.fill()

        // Golden ribbon cross
        let ribbonW = max(2.2, boxSize * 0.22)
        Self.goldSparkleColor.setFill()
        NSBezierPath(rect: CGRect(x: pos.x - ribbonW * 0.5, y: boxRect.minY + 1, width: ribbonW, height: boxSize - 2)).fill()
        NSBezierPath(rect: CGRect(x: boxRect.minX + 1, y: pos.y - ribbonW * 0.5, width: boxSize - 2, height: ribbonW)).fill()

        Self.outlineColor.setStroke()
        boxPath.lineWidth = 1.6
        boxPath.stroke()
    }

    private func cubicBezierPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint) -> CGPoint {
        let u = 1 - t
        let uu = u * u
        let tt = t * t
        let uuu = uu * u
        let ttt = tt * t
        return CGPoint(
            x: uuu * p0.x + 3 * uu * t * p1.x + 3 * u * tt * p2.x + ttt * p3.x,
            y: uuu * p0.y + 3 * uu * t * p1.y + 3 * u * tt * p2.y + ttt * p3.y
        )
    }

    private func cubicBezierTangent(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint) -> CGPoint {
        let u = 1 - t
        let dx = 3 * u * u * (p1.x - p0.x) + 6 * u * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x)
        let dy = 3 * u * u * (p1.y - p0.y) + 6 * u * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
        return CGPoint(x: dx, y: dy)
    }

    private func quadBezierPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
            y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y
        )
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
            let star = makeStarPath(center: p.position, points: 4, outerRadius: r, innerRadius: r * 0.28, rotation: 0)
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

        case .dustPuff:
            let dustAlpha = pow(alpha, 1.35)
            let r = p.baseSize * (0.65 + progress * 0.45)
            let dx = cos(p.phase) * r * 0.36
            let dy = sin(p.phase) * r * 0.24
            let lobeA = NSBezierPath(ovalIn: CGRect(x: p.position.x - r * 0.68 + dx, y: p.position.y - r * 0.58 + dy, width: r * 1.36, height: r * 1.16))
            let lobeB = NSBezierPath(ovalIn: CGRect(x: p.position.x - r * 0.48 - dx, y: p.position.y - r * 0.44 - dy, width: r * 0.96, height: r * 0.88))
            Self.dustColor.withAlphaComponent(0.82 * dustAlpha).setFill()
            lobeA.fill()
            lobeB.fill()
            NSColor(calibratedWhite: 0.68, alpha: 0.42 * dustAlpha).setStroke()
            lobeA.lineWidth = 0.9
            lobeA.stroke()

        case .impactBurst:
            let burstScale = progress < 0.28 ? (0.45 + (progress / 0.28) * 0.75) : (1.2 - (progress - 0.28) * 0.35)
            let outerR = p.baseSize * max(0.3, burstScale)
            let star = makeStarPath(center: p.position, points: 9, outerRadius: outerR, innerRadius: outerR * 0.42, rotation: p.phase)
            Self.impactGoldColor.withAlphaComponent(0.95 * alpha).setFill()
            star.fill()
            Self.outlineColor.withAlphaComponent(0.90 * alpha).setStroke()
            star.lineWidth = 1.3
            star.stroke()

        case .boopPop:
            let popScale = progress < 0.24 ? (0.5 + (progress / 0.24) * 0.75) : (1.25 - (progress - 0.24) * 0.35)
            let outerR = p.baseSize * max(0.35, popScale)
            let flash = makeStarPath(center: p.position, points: 6, outerRadius: outerR, innerRadius: outerR * 0.45, rotation: p.phase)
            Self.boopPopColor.withAlphaComponent(0.95 * alpha).setFill()
            flash.fill()
            Self.outlineColor.withAlphaComponent(0.92 * alpha).setStroke()
            flash.lineWidth = 1.3
            flash.stroke()

            let coreR = outerR * 0.36
            let core = NSBezierPath(ovalIn: CGRect(x: p.position.x - coreR, y: p.position.y - coreR, width: coreR * 2, height: coreR * 2))
            NSColor.white.withAlphaComponent(0.95 * alpha).setFill()
            core.fill()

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

    private func makeStarPath(
        center: CGPoint,
        points: Int,
        outerRadius: CGFloat,
        innerRadius: CGFloat,
        rotation: CGFloat
    ) -> NSBezierPath {
        let path = NSBezierPath()
        let vertexCount = max(3, points) * 2
        for i in 0..<vertexCount {
            let angle = rotation + CGFloat(i) * (.pi / CGFloat(points))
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

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Keep exact 1:1 screen coordinates without menu-bar clamping so bubbles & arms align snugly.
        frameRect
    }

    public func update(
        dt: TimeInterval,
        screen: ScreenGeometry,
        characterBottomCenter: CGPoint,
        characterSize: CGFloat,
        rubberArmStart: CGPoint?,
        rubberArmEnd: CGPoint?,
        particle: ParticleKind,
        bubbleText: String?,
        isHidden: Bool,
        triggersIncomingParcelArc: Bool = false,
        intentElapsed: TimeInterval = 0,
        isDragHoveringContent: Bool = false,
        visualTopRatio: CGFloat = 0.86,
        visualBottomRatio: CGFloat = 0.0,
        impactBurstNonce: UInt64 = 0,
        impactBurstPoint: CGPoint? = nil,
        shadowSurfaceY: CGFloat? = nil,
        traversalStyle: TraversalStyle = .rubberSlingshot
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
            effectsCanvas.frame = NSRect(origin: .zero, size: frame.size)
        }

        let actualFrame = self.frame
        let origin = actualFrame.origin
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
        let localImpactPoint = impactBurstPoint.map {
            CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)
        }
        let localShadowY = shadowSurfaceY.map { $0 - origin.y }

        let normalizedBubble = bubbleText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let autoParcel = (particle == .sparkles) && normalizedBubble.contains("phone")
        let effectiveParcelArc = triggersIncomingParcelArc || autoParcel
        let isClipboardBubble = normalizedBubble.contains("got it")
            || normalizedBubble.contains("copied")
            || normalizedBubble.contains("caught it")
            || normalizedBubble.contains("clipboard")
        let isClipboardCaughtSignal = !isHidden && !effectiveParcelArc && particle == .sparkles && isClipboardBubble

        effectsCanvas.stepAndInvalidate(
            dt: dt,
            particleKind: particle,
            characterLocalBottomCenter: localCharacterPos,
            characterSize: characterSize,
            rubberArmLocalStart: localArmStart,
            rubberArmLocalEnd: localArmEnd,
            isHidden: isHidden,
            triggersIncomingParcelArc: effectiveParcelArc,
            intentElapsed: intentElapsed,
            isDragHoveringContent: !isHidden && isDragHoveringContent,
            isClipboardCaughtSignal: isClipboardCaughtSignal,
            impactBurstNonce: impactBurstNonce,
            localImpactPoint: localImpactPoint,
            localShadowY: localShadowY,
            traversalStyle: traversalStyle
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

        let targetScale = min(max(characterSize / 84.0, 0.72), 1.32)
        bubbleView.scaleFactor = targetScale

        let bubbleSize = bubbleView.preferredSize(for: text)
        let clampedTopRatio = min(max(visualTopRatio, 0.35), 1.0)
        let clampedBottomRatio = min(max(visualBottomRatio, 0.0), 0.75)
        let visualTopY = characterBottomCenter.y + characterSize * clampedTopRatio
        let visualBottomY = characterBottomCenter.y + characterSize * clampedBottomRatio
        let snugGap = max(2.0, round(characterSize * 0.04))

        let topQuarterThreshold = windowFrame.minY + windowFrame.height * 0.75
        let wouldClipMenuBar = visualTopY + bubbleSize.height + snugGap + 4 > windowFrame.maxY - screen.menuBarHeight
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
        let maxBubbleY = max(minBubbleY, windowFrame.maxY - screen.menuBarHeight - bubbleSize.height - 4)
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
