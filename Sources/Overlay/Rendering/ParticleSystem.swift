import AppKit
import CoreGraphics
import MacAndChibiCore

/// Character-agnostic ambient particle, drop shockwave, drag-hover aura,
/// and incoming remote parcel arc simulation + renderer.
@MainActor
public final class ParticleSystem {
    private struct Particle {
        var kind: ParticleKind
        var position: CGPoint
        var velocity: CGVector
        var age: TimeInterval
        var lifetime: TimeInterval
        var baseSize: CGFloat
        var phase: CGFloat
        var glyph: String
    }

    private var particles: [Particle] = []
    private var animationTime: TimeInterval = 0
    private var spawnAccumulator: TimeInterval = 0
    private var previousParticleKind: ParticleKind = .none
    private var previousAnchorX: CGFloat?
    private var lastImpactBurstNonce: UInt64 = 0

    // Drag-hover anticipation & drop-completed shockwave state
    private var isDragHoveringContent: Bool = false
    private var dragHoverAnchor: CGPoint = .zero
    private var wasDragHoveringContent: Bool = false
    private var isClipboardShockwaveSignalActive: Bool = false
    private var lastClipboardIntentElapsed: TimeInterval = 0
    private var isDropShockwaveActive: Bool = false
    private var dropShockwaveAge: TimeInterval = 0
    private var dropShockwaveCenter: CGPoint = .zero
    private var dropShockwaveMaxRadius: CGFloat = 68

    // Incoming remote clipboard parcel arc state
    private var isParcelActive: Bool = false
    private var parcelElapsed: TimeInterval = 0
    private var lastParcelIntentElapsed: TimeInterval = 0
    private var hasParcelBurst: Bool = false
    private var parcelStartPoint: CGPoint = .zero
    private var parcelEndPoint: CGPoint = .zero

    private var characterSize: CGFloat = 68

    private static let parcelArcDuration: TimeInterval = 0.45
    private static let dropShockwaveDuration: TimeInterval = 0.55

    private static let outlineColor = NSColor(calibratedRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0)
    private static let goldSparkleColor = NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.30, alpha: 1.0)
    private static let sweatBlueColor = NSColor(calibratedRed: 0.48, green: 0.84, blue: 0.96, alpha: 0.95)
    private static let dustColor = NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.91, alpha: 1.0)
    private static let impactGoldColor = NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.42, alpha: 1.0)
    private static let actionPopColor = NSColor(calibratedRed: 1.0, green: 0.76, blue: 0.28, alpha: 1.0)
    private static let parcelCyanColor = NSColor(calibratedRed: 0.30, green: 0.92, blue: 1.0, alpha: 1.0)

    public init() {}

    /// True whenever at least one visual particle, aura, shockwave, or parcel arc needs rendering.
    public var isActive: Bool {
        !particles.isEmpty
            || isDragHoveringContent
            || isDropShockwaveActive
            || (isParcelActive && parcelElapsed <= Self.parcelArcDuration + 0.05)
    }

    public func reset(impactBurstNonce: UInt64 = 0) {
        particles.removeAll(keepingCapacity: true)
        spawnAccumulator = 0
        previousParticleKind = .none
        previousAnchorX = nil
        lastImpactBurstNonce = impactBurstNonce
        isParcelActive = false
        parcelElapsed = 0
        lastParcelIntentElapsed = 0
        hasParcelBurst = false
        isDragHoveringContent = false
        wasDragHoveringContent = false
        isClipboardShockwaveSignalActive = false
        lastClipboardIntentElapsed = 0
        isDropShockwaveActive = false
        dropShockwaveAge = 0
    }

    public func step(
        dt: TimeInterval,
        particleKind: ParticleKind,
        effectCue: EffectCue,
        characterLocalBottomCenter: CGPoint,
        characterSize: CGFloat,
        actionEndPoint: CGPoint?,
        canvasSize: CGSize,
        isHidden: Bool,
        intentElapsed: TimeInterval,
        isDragHoveringContent: Bool,
        impactBurstNonce: UInt64,
        localImpactPoint: CGPoint?
    ) {
        self.animationTime += max(0, dt)
        self.characterSize = characterSize

        guard !isHidden else {
            reset(impactBurstNonce: impactBurstNonce)
            return
        }

        self.isDragHoveringContent = isDragHoveringContent
        self.dragHoverAnchor = characterLocalBottomCenter

        if impactBurstNonce != lastImpactBurstNonce {
            lastImpactBurstNonce = impactBurstNonce
            if let pt = localImpactPoint {
                spawnImpactBurst(at: pt, size: characterSize)
            }
        }

        let isParcelCue = (effectCue == .incomingParcel)
        let isShockwaveCue = (effectCue == .clipboardShockwave)

        updateDropShockwave(
            dt: dt,
            isDragHoveringContent: isDragHoveringContent,
            isShockwaveCue: isShockwaveCue,
            particleKind: particleKind,
            intentElapsed: intentElapsed,
            characterLocalBottomCenter: characterLocalBottomCenter,
            characterSize: characterSize
        )

        updateIncomingParcelArc(
            dt: dt,
            active: isParcelCue,
            intentElapsed: intentElapsed,
            characterLocalBottomCenter: characterLocalBottomCenter,
            characterSize: characterSize,
            canvasSize: canvasSize
        )

        updateParticles(
            dt: dt,
            kind: particleKind,
            anchor: characterLocalBottomCenter,
            actionEndPoint: actionEndPoint,
            size: characterSize
        )

        previousAnchorX = characterLocalBottomCenter.x
    }

    public func activeBounds(in bounds: CGRect) -> CGRect {
        var rect = CGRect.null

        if isParcelActive && parcelElapsed <= Self.parcelArcDuration + 0.05 {
            let control = parcelControlPoint(from: parcelStartPoint, to: parcelEndPoint, boundsHeight: bounds.height)
            let minX = min(parcelStartPoint.x, min(parcelEndPoint.x, control.x)) - 34
            let maxX = max(parcelStartPoint.x, max(parcelEndPoint.x, control.x)) + 34
            let minY = min(parcelStartPoint.y, min(parcelEndPoint.y, control.y)) - 34
            let maxY = max(parcelStartPoint.y, max(parcelEndPoint.y, control.y)) + 34
            rect = rect.union(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }

        if isDragHoveringContent {
            let center = CGPoint(x: dragHoverAnchor.x, y: dragHoverAnchor.y + characterSize * 0.5)
            let pad = max(44, characterSize * 0.95)
            rect = rect.union(CGRect(x: center.x - pad, y: center.y - pad, width: pad * 2, height: pad * 2))
        }

        if isDropShockwaveActive {
            let pad = dropShockwaveMaxRadius + 10
            rect = rect.union(CGRect(
                x: dropShockwaveCenter.x - pad,
                y: dropShockwaveCenter.y - pad,
                width: pad * 2,
                height: pad * 2
            ))
        }

        for p in particles {
            let pad = p.baseSize * 2.1
            rect = rect.union(CGRect(
                x: p.position.x - pad,
                y: p.position.y - pad,
                width: pad * 2,
                height: pad * 2
            ))
        }

        return rect.isNull ? .null : rect.intersection(bounds)
    }

    public func draw(in bounds: CGRect) {
        if isDragHoveringContent {
            drawDragHoverAnticipation(anchor: dragHoverAnchor, size: characterSize)
        }

        if isDropShockwaveActive {
            drawDropShockwave()
        }

        if isParcelActive && parcelElapsed <= Self.parcelArcDuration {
            let progress = CGFloat(min(max(parcelElapsed / Self.parcelArcDuration, 0), 1))
            drawIncomingParcel(
                from: parcelStartPoint,
                to: parcelEndPoint,
                progress: progress,
                boundsHeight: bounds.height
            )
        }

        for particle in particles {
            drawParticle(particle)
        }
    }

    // MARK: - Simulation Helpers

    private func updateDropShockwave(
        dt: TimeInterval,
        isDragHoveringContent: Bool,
        isShockwaveCue: Bool,
        particleKind: ParticleKind,
        intentElapsed: TimeInterval,
        characterLocalBottomCenter: CGPoint,
        characterSize: CGFloat
    ) {
        let dropReleasedIntoCatch = wasDragHoveringContent
            && !isDragHoveringContent
            && (particleKind == .sparkles || isShockwaveCue)
        let restartedClipboardIntent = isShockwaveCue
            && (!isClipboardShockwaveSignalActive || (intentElapsed > 0 && intentElapsed + 0.05 < lastClipboardIntentElapsed))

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
        isClipboardShockwaveSignalActive = isShockwaveCue
        lastClipboardIntentElapsed = intentElapsed
    }

    private func spawnClipboardCatchBurst(at center: CGPoint, size: CGFloat) {
        let count = 14
        for i in 0..<count {
            let angle = (CGFloat(i) / CGFloat(count)) * (.pi * 2) + CGFloat.random(in: -0.14...0.14)
            let speed = CGFloat.random(in: 62...114)
            particles.append(
                Particle(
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
        characterSize: CGFloat,
        canvasSize: CGSize
    ) {
        guard active else {
            isParcelActive = false
            parcelElapsed = 0
            lastParcelIntentElapsed = 0
            hasParcelBurst = false
            return
        }

        parcelStartPoint = CGPoint(x: max(40, canvasSize.width - 90), y: max(40, canvasSize.height - 90))
        parcelEndPoint = CGPoint(x: characterLocalBottomCenter.x, y: characterLocalBottomCenter.y + characterSize * 0.9)

        if !isParcelActive || (intentElapsed > 0 && intentElapsed + 0.05 < lastParcelIntentElapsed) {
            isParcelActive = true
            hasParcelBurst = false
            parcelElapsed = intentElapsed > 0 ? intentElapsed : 0
        } else if intentElapsed > 0 && intentElapsed > lastParcelIntentElapsed {
            parcelElapsed = intentElapsed
        } else {
            parcelElapsed += max(0, dt)
        }
        lastParcelIntentElapsed = intentElapsed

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
                Particle(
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
                Particle(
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
        actionEndPoint: CGPoint?,
        size: CGFloat
    ) {
        if kind != previousParticleKind {
            spawnAccumulator = 0
            if kind == .actionPop || kind == .impactBurst {
                spawnAccumulator = 1.0
            }
            previousParticleKind = kind
        }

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
            } else if p.kind == .impactBurst || p.kind == .actionPop {
                let drag = max(0, 1.0 - CGFloat(dt) * 4.5)
                p.velocity.dx *= drag
                p.velocity.dy *= drag
                p.phase += CGFloat(dt) * 3.5
            } else if p.kind == .auraClouds {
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
        case .none: return
        case .steam: spawnInterval = 0.16
        case .zzz: spawnInterval = 0.55
        case .sparkles: spawnInterval = 0.18
        case .musicNotes: spawnInterval = 0.42
        case .sweat: spawnInterval = 0.36
        case .questionMark: spawnInterval = 0.70
        case .auraClouds: spawnInterval = 0.25
        case .dustPuff: spawnInterval = 0.09
        case .impactBurst: spawnInterval = 0.22
        case .actionPop: spawnInterval = 0.24
        }

        spawnAccumulator += dt
        if spawnAccumulator >= spawnInterval {
            spawnAccumulator = 0
            particles.append(makeParticle(kind: kind, anchor: anchor, actionEndPoint: actionEndPoint, size: size))
        }
    }

    private func makeParticle(
        kind: ParticleKind,
        anchor: CGPoint,
        actionEndPoint: CGPoint?,
        size: CGFloat
    ) -> Particle {
        let jitterX = CGFloat.random(in: -size * 0.36 ... size * 0.36)
        switch kind {
        case .steam:
            return Particle(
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
            return Particle(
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
            return Particle(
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
            return Particle(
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
            return Particle(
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
            return Particle(
                kind: .questionMark,
                position: CGPoint(x: anchor.x + size * 0.18, y: anchor.y + size * 1.02),
                velocity: CGVector(dx: CGFloat.random(in: -4...6), dy: 18),
                age: 0,
                lifetime: 1.10,
                baseSize: max(14, size * 0.24),
                phase: 0,
                glyph: "?"
            )
        case .auraClouds:
            let phase = CGFloat.random(in: 0...(CGFloat.pi * 2))
            return Particle(
                kind: .auraClouds,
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
            return Particle(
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
            return Particle(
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
        case .actionPop:
            let target = actionEndPoint ?? CGPoint(x: anchor.x, y: anchor.y + size * 0.65)
            return Particle(
                kind: .actionPop,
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
            return Particle(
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

    // MARK: - Drawing Helpers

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

        let auraPath = NSBezierPath(ovalIn: ringRect)
        Self.parcelCyanColor.withAlphaComponent(0.28 + 0.18 * pulse).setStroke()
        auraPath.lineWidth = 5.5
        auraPath.stroke()

        let dashedPath = NSBezierPath(ovalIn: ringRect)
        let pattern: [CGFloat] = [8, 6]
        dashedPath.setLineDash(pattern, count: 2, phase: CGFloat(animationTime) * 28.0)
        dashedPath.lineCapStyle = .round
        Self.goldSparkleColor.withAlphaComponent(0.92).setStroke()
        dashedPath.lineWidth = 2.4
        dashedPath.stroke()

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

    private func parcelControlPoint(from start: CGPoint, to end: CGPoint, boundsHeight: CGFloat) -> CGPoint {
        let dist = hypot(end.x - start.x, end.y - start.y)
        let arcLift = min(145, max(56, dist * 0.24))
        let midY = max(start.y, end.y) + arcLift
        let clampedY = min(midY, max(start.y, boundsHeight - 20))
        return CGPoint(x: (start.x + end.x) * 0.5, y: clampedY)
    }

    private func drawIncomingParcel(from start: CGPoint, to end: CGPoint, progress: CGFloat, boundsHeight: CGFloat) {
        let control = parcelControlPoint(from: start, to: end, boundsHeight: boundsHeight)

        let trailSteps = 6
        for i in (1...trailSteps).reversed() {
            let lag = CGFloat(i) * 0.036
            let sampleT = max(0, progress - lag)
            let pt = quadBezierPoint(t: sampleT, p0: start, p1: control, p2: end)
            let fade = 1.0 - CGFloat(i) / CGFloat(trailSteps + 1)
            let radius = 2.8 + 3.2 * fade
            let trailRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            let trailColor = (i % 2 == 0)
                ? Self.parcelCyanColor.withAlphaComponent(0.55 * fade)
                : Self.goldSparkleColor.withAlphaComponent(0.60 * fade)
            trailColor.setFill()
            NSBezierPath(roundedRect: trailRect, xRadius: 2, yRadius: 2).fill()
        }

        let pos = quadBezierPoint(t: progress, p0: start, p1: control, p2: end)
        let boxSize: CGFloat = max(14, characterSize * 0.24)

        let glowRadius = boxSize * 0.95
        Self.parcelCyanColor.withAlphaComponent(0.32).setFill()
        NSBezierPath(ovalIn: CGRect(x: pos.x - glowRadius, y: pos.y - glowRadius, width: glowRadius * 2, height: glowRadius * 2)).fill()

        let boxRect = CGRect(x: pos.x - boxSize * 0.5, y: pos.y - boxSize * 0.5, width: boxSize, height: boxSize)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 2.5, yRadius: 2.5)
        Self.parcelCyanColor.setFill()
        boxPath.fill()

        let ribbonW = max(2.2, boxSize * 0.22)
        Self.goldSparkleColor.setFill()
        NSBezierPath(rect: CGRect(x: pos.x - ribbonW * 0.5, y: boxRect.minY + 1, width: ribbonW, height: boxSize - 2)).fill()
        NSBezierPath(rect: CGRect(x: boxRect.minX + 1, y: pos.y - ribbonW * 0.5, width: boxSize - 2, height: ribbonW)).fill()

        Self.outlineColor.setStroke()
        boxPath.lineWidth = 1.6
        boxPath.stroke()
    }

    private func quadBezierPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
            y: u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y
        )
    }

    private func drawParticle(_ p: Particle) {
        let progress = CGFloat(min(max(p.age / max(p.lifetime, 0.01), 0), 1))
        let alpha: CGFloat = progress < 0.15
            ? (progress / 0.15)
            : max(0, 1.0 - (progress - 0.15) / 0.85)

        switch p.kind {
        case .steam:
            let radius = p.baseSize * (0.65 + progress * 0.7)
            let puff = NSBezierPath(ovalIn: CGRect(x: p.position.x - radius, y: p.position.y - radius, width: radius * 2, height: radius * 2))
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
            let drop = makeSweatDropPath(center: p.position, radius: p.baseSize)
            Self.sweatBlueColor.withAlphaComponent(alpha).setFill()
            drop.fill()
            Self.outlineColor.withAlphaComponent(0.85 * alpha).setStroke()
            drop.lineWidth = 1.1
            drop.stroke()

        case .auraClouds:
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

        case .actionPop:
            let popScale = progress < 0.24 ? (0.5 + (progress / 0.24) * 0.75) : (1.25 - (progress - 0.24) * 0.35)
            let outerR = p.baseSize * max(0.35, popScale)
            let flash = makeStarPath(center: p.position, points: 6, outerRadius: outerR, innerRadius: outerR * 0.45, rotation: p.phase)
            Self.actionPopColor.withAlphaComponent(0.95 * alpha).setFill()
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
