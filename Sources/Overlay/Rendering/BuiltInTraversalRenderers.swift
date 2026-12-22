import CoreGraphics
import Foundation
import MacAndChibiCore

/// Built-in declarative CoreGraphics traversal trail renderers for generic
/// `CharacterPack` bundles that do not supply a bespoke `CharacterEffectRenderer`.
@MainActor
public enum BuiltInTraversalRenderers {
    public static func dirtyBounds(for state: CharacterEffectState, style: TraversalStyle) -> CGRect {
        let start = state.startPoint
        let end = state.endPoint
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 2 else { return .null }

        let pad: CGFloat
        switch style {
        case .dashJump:
            pad = max(20, state.characterSize * 0.34)
        case .floatGlide:
            pad = max(24, state.characterSize * 0.38) + min(14.0, max(4.0, length * 0.065))
        case .elasticTether:
            pad = max(18, state.characterSize * 0.28)
        }

        return CGRect(
            x: min(start.x, end.x) - pad,
            y: min(start.y, end.y) - pad,
            width: abs(end.x - start.x) + pad * 2,
            height: abs(end.y - start.y) + pad * 2
        )
    }

    public static func render(in context: CGContext, state: CharacterEffectState, style: TraversalStyle) {
        switch style {
        case .dashJump:
            drawDashJumpStreak(in: context, state: state)
        case .floatGlide:
            drawFloatGlideRibbons(in: context, state: state)
        case .elasticTether:
            // Generic fallback line if an external pack declares elasticTether without a custom renderer.
            drawGenericEnergyLine(in: context, state: state)
        }
    }

    private static func drawDashJumpStreak(in context: CGContext, state: CharacterEffectState) {
        let start = state.startPoint
        let end = state.endPoint
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux
        let size = state.characterSize

        let outerColor = CGColor(srgbRed: 0.12, green: 0.85, blue: 0.64, alpha: 0.82)
        let streakLineColor = CGColor(srgbRed: 0.12, green: 0.85, blue: 0.64, alpha: 0.62)
        let coreColor = CGColor(srgbRed: 0.94, green: 0.99, blue: 1.0, alpha: 0.94)

        func taperedRibbon(startHalfW: CGFloat, endHalfW: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: start.x + nx * startHalfW, y: start.y + ny * startHalfW))
            path.addLine(to: CGPoint(x: end.x + nx * endHalfW, y: end.y + ny * endHalfW))
            path.addLine(to: CGPoint(x: end.x - nx * endHalfW, y: end.y - ny * endHalfW))
            path.addLine(to: CGPoint(x: start.x - nx * startHalfW, y: start.y - ny * startHalfW))
            path.closeSubpath()
            return path
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(true)

        let outerHalfW = max(5.2, size * 0.105)
        context.addPath(taperedRibbon(startHalfW: outerHalfW, endHalfW: 0.8))
        context.setFillColor(outerColor)
        context.fillPath()

        for side: CGFloat in [-1, 1] {
            let lateral = side * max(7.0, size * 0.15)
            let p0 = CGPoint(x: start.x + dx * 0.12 + nx * lateral, y: start.y + dy * 0.12 + ny * lateral)
            let p1 = CGPoint(x: start.x + dx * 0.88 + nx * (lateral * 0.35), y: start.y + dy * 0.88 + ny * (lateral * 0.35))
            context.move(to: p0)
            context.addLine(to: p1)
            context.setStrokeColor(streakLineColor)
            context.setLineWidth(max(1.3, size * 0.025))
            context.setLineCap(.round)
            context.strokePath()
        }

        let coreHalfW = max(2.2, size * 0.045)
        context.addPath(taperedRibbon(startHalfW: coreHalfW, endHalfW: 0.35))
        context.setFillColor(coreColor)
        context.fillPath()

        let starRadius = max(5.5, size * 0.095)
        let glint = makeStarCGPath(
            center: end,
            points: 4,
            outerRadius: starRadius,
            innerRadius: starRadius * 0.24,
            rotation: atan2(uy, ux)
        )
        context.addPath(glint)
        context.setFillColor(coreColor)
        context.fillPath()

        context.addPath(glint)
        context.setStrokeColor(outerColor)
        context.setLineWidth(1.0)
        context.strokePath()
    }

    private static func drawFloatGlideRibbons(in context: CGContext, state: CharacterEffectState) {
        let start = state.startPoint
        let end = state.endPoint
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux
        let size = state.characterSize

        let waveAmp = min(14.0, max(4.0, length * 0.065))
        let phaseBase = CGFloat(state.animationTime) * 5.2

        let specs: [(offset: CGFloat, phase: CGFloat, width: CGFloat, color: CGColor, tMin: CGFloat, tMax: CGFloat)] = [
            (0, phaseBase, max(2.4, size * 0.052), CGColor(srgbRed: 0.44, green: 0.90, blue: 1.0, alpha: 0.56), 0.0, 1.0),
            (max(3.5, size * 0.065), phaseBase + .pi * 0.65, max(1.4, size * 0.028), CGColor(srgbRed: 0.92, green: 0.99, blue: 1.0, alpha: 0.80), 0.04, 0.96),
            (-max(4.5, size * 0.080), phaseBase + .pi * 1.30, max(1.6, size * 0.032), CGColor(srgbRed: 0.58, green: 0.94, blue: 1.0, alpha: 0.42), 0.08, 0.92)
        ]

        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        for spec in specs {
            let p0 = CGPoint(x: start.x + dx * spec.tMin + nx * spec.offset, y: start.y + dy * spec.tMin + ny * spec.offset)
            let p3 = CGPoint(x: start.x + dx * spec.tMax + nx * spec.offset, y: start.y + dy * spec.tMax + ny * spec.offset)
            let w1 = sin(spec.phase) * waveAmp
            let w2 = -sin(spec.phase + 1.1) * waveAmp * 0.85
            let c1 = CGPoint(x: p0.x + (p3.x - p0.x) * 0.33 + nx * w1, y: p0.y + (p3.y - p0.y) * 0.33 + ny * w1)
            let c2 = CGPoint(x: p0.x + (p3.x - p0.x) * 0.67 + nx * w2, y: p0.y + (p3.y - p0.y) * 0.67 + ny * w2)

            context.move(to: p0)
            context.addCurve(to: p3, control1: c1, control2: c2)
            context.setStrokeColor(spec.color)
            context.setLineWidth(spec.width)
            context.strokePath()
        }
    }

    private static func drawGenericEnergyLine(in context: CGContext, state: CharacterEffectState) {
        let start = state.startPoint
        let end = state.endPoint
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 4 else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.move(to: start)
        context.addLine(to: end)
        context.setStrokeColor(CGColor(srgbRed: 1.0, green: 0.86, blue: 0.34, alpha: 0.82))
        context.setLineWidth(max(2.0, state.characterSize * 0.04))
        context.strokePath()
    }

    private static func makeStarCGPath(
        center: CGPoint,
        points: Int,
        outerRadius: CGFloat,
        innerRadius: CGFloat,
        rotation: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        let count = max(3, points) * 2
        for i in 0..<count {
            let angle = rotation + CGFloat(i) * (.pi / CGFloat(points))
            let r = (i % 2 == 0) ? outerRadius : innerRadius
            let pt = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }
}
