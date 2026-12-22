import CoreGraphics
import Foundation
import MacAndChibiCore

/// Luffy-exclusive CoreGraphics effect renderer for his cel-shaded elastic stretching rubber arm
/// and compact chibi fist. Lives exclusively inside `Sources/Characters/Luffy/`.
@MainActor
public final class LuffyRubberArmRenderer: CharacterEffectRenderer {
    private static let skinColor = CGColor(srgbRed: 0.957, green: 0.745, blue: 0.588, alpha: 1.0)
    private static let sheenColor = CGColor(srgbRed: 1.0, green: 0.87, blue: 0.74, alpha: 0.45)
    private static let fistSheenColor = CGColor(srgbRed: 1.0, green: 0.87, blue: 0.74, alpha: 0.42)
    private static let outlineColor = CGColor(srgbRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0)
    private static let creaseColor = CGColor(srgbRed: 0.176, green: 0.110, blue: 0.078, alpha: 0.72)

    public init() {}

    public func dirtyBounds(for state: CharacterEffectState) -> CGRect {
        guard let endpoints = resolvedEndpoints(for: state) else {
            return .null
        }
        let start = endpoints.start
        let end = endpoints.end
        let length = endpoints.length
        let bowAmp = min(3.0, length * 0.015)
        let sag = min(4.0, length * 0.018)
        let fistBoost: CGFloat = (state.kind == .cleanupBurst) ? 1.18 : 1.0
        let fistPad = max(3.6, state.characterSize * 0.056) * fistBoost * 2.4
        let pad = max(20.0, state.characterSize * 0.34) + bowAmp + sag + fistPad

        return CGRect(
            x: min(start.x, end.x) - pad,
            y: min(start.y, end.y) - pad,
            width: abs(end.x - start.x) + pad * 2,
            height: abs(end.y - start.y) + pad * 2
        )
    }

    public func render(in context: CGContext, state: CharacterEffectState) {
        guard let endpoints = resolvedEndpoints(for: state) else {
            return
        }

        let start = endpoints.start
        let end = endpoints.end
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = endpoints.length

        let baseHalfWidth = max(2.2, state.characterSize * 0.036)
        let outlineWidth = max(1.2, state.characterSize * 0.020)

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        // Clean taut elastic curve with gentle subtle bow and natural gravity sag.
        let bow = min(3.0, length * 0.015) * sin(CGFloat(state.animationTime) * 10.0)
        let sag = min(4.0, length * 0.018)

        let c1 = CGPoint(
            x: start.x + dx * 0.33 + nx * bow,
            y: start.y + dy * 0.33 + ny * bow - sag * 0.5
        )
        let c2 = CGPoint(
            x: start.x + dx * 0.67 + nx * (bow * 0.65),
            y: start.y + dy * 0.67 + ny * (bow * 0.65) - sag * 0.6
        )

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
            let pt = Self.cubicBezierPoint(t: t, p0: start, p1: c1, p2: c2, p3: end)
            let tan = Self.cubicBezierTangent(t: t, p0: start, p1: c1, p2: c2, p3: end)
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

        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(true)

        // Closed tapered arm ribbon polygon
        let armPath = CGMutablePath()
        armPath.move(to: leftPoints[0])
        for i in 1...steps {
            armPath.addLine(to: leftPoints[i])
        }
        for i in (0...steps).reversed() {
            armPath.addLine(to: rightPoints[i])
        }
        armPath.closeSubpath()

        // Dark comic ink outline
        context.addPath(armPath)
        context.setStrokeColor(Self.outlineColor)
        context.setLineWidth(outlineWidth * 1.9)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.strokePath()

        // Cel-shaded skin fill
        context.addPath(armPath)
        context.setFillColor(Self.skinColor)
        context.fillPath()

        // Warm elastic top sheen highlight
        let sheenPath = CGMutablePath()
        sheenPath.move(to: highlightPoints[0])
        for i in 1...steps {
            sheenPath.addLine(to: highlightPoints[i])
        }
        context.addPath(sheenPath)
        context.setStrokeColor(Self.sheenColor)
        context.setLineWidth(max(1.0, baseHalfWidth * 0.42))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()

        // Compact chibi fist oriented along arrival tangent
        let fistScale: CGFloat = (state.kind == .cleanupBurst) ? 1.18 : 1.0
        drawExpressiveFist(
            in: context,
            at: end,
            direction: endTangent,
            characterSize: state.characterSize * fistScale,
            outlineWidth: outlineWidth
        )
    }

    // MARK: - Private Geometry & Fist Rendering

    private func resolvedEndpoints(for state: CharacterEffectState) -> (start: CGPoint, end: CGPoint, length: CGFloat)? {
        let clampedProgress = min(max(state.progress, 0.0), 1.0)
        guard clampedProgress > 0.01 else { return nil }

        let start = state.startPoint
        let targetEnd = state.endPoint
        let end = CGPoint(
            x: start.x + (targetEnd.x - start.x) * clampedProgress,
            y: start.y + (targetEnd.y - start.y) * clampedProgress
        )

        let minVisibleLength = max(16.0, state.characterSize * 0.44)
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length.isFinite, length >= minVisibleLength else {
            return nil
        }

        return (start: start, end: end, length: length)
    }

    private func drawExpressiveFist(
        in context: CGContext,
        at center: CGPoint,
        direction: CGPoint,
        characterSize: CGFloat,
        outlineWidth: CGFloat
    ) {
        let fistRadius = max(3.6, characterSize * 0.056)
        let angle = atan2(direction.y, direction.x)

        context.saveGState()
        defer { context.restoreGState() }

        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: angle)

        let fistRect = CGRect(
            x: -fistRadius * 0.62,
            y: -fistRadius * 0.75,
            width: fistRadius * 1.45,
            height: fistRadius * 1.50
        )
        let cornerW = min(fistRadius * 0.64, fistRect.width * 0.5)
        let cornerH = min(fistRadius * 0.68, fistRect.height * 0.5)
        let fistPath = CGPath(
            roundedRect: fistRect,
            cornerWidth: cornerW,
            cornerHeight: cornerH,
            transform: nil
        )

        // Base skin fill
        context.addPath(fistPath)
        context.setFillColor(Self.skinColor)
        context.fillPath()

        // Warm knuckle sheen oval
        let sheenRect = CGRect(
            x: -fistRadius * 0.30,
            y: fistRadius * 0.05,
            width: fistRadius * 0.75,
            height: fistRadius * 0.46
        )
        context.setFillColor(Self.fistSheenColor)
        context.fillEllipse(in: sheenRect)

        // Crisp dark comic outline
        context.addPath(fistPath)
        context.setStrokeColor(Self.outlineColor)
        context.setLineWidth(outlineWidth)
        context.setLineJoin(.round)
        context.strokePath()

        // Two minimal chibi finger creases
        let creasePath = CGMutablePath()
        creasePath.move(to: CGPoint(x: -fistRadius * 0.04, y: -fistRadius * 0.28))
        creasePath.addLine(to: CGPoint(x: fistRadius * 0.34, y: -fistRadius * 0.28))
        creasePath.move(to: CGPoint(x: -fistRadius * 0.04, y: fistRadius * 0.22))
        creasePath.addLine(to: CGPoint(x: fistRadius * 0.34, y: fistRadius * 0.22))

        context.addPath(creasePath)
        context.setStrokeColor(Self.creaseColor)
        context.setLineWidth(max(0.9, outlineWidth * 0.55))
        context.setLineCap(.round)
        context.strokePath()
    }

    private static func cubicBezierPoint(
        t: CGFloat,
        p0: CGPoint,
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint
    ) -> CGPoint {
        let u = 1.0 - t
        let uu = u * u
        let uuu = uu * u
        let tt = t * t
        let ttt = tt * t
        return CGPoint(
            x: uuu * p0.x + 3.0 * uu * t * p1.x + 3.0 * u * tt * p2.x + ttt * p3.x,
            y: uuu * p0.y + 3.0 * uu * t * p1.y + 3.0 * u * tt * p2.y + ttt * p3.y
        )
    }

    private static func cubicBezierTangent(
        t: CGFloat,
        p0: CGPoint,
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint
    ) -> CGPoint {
        let u = 1.0 - t
        return CGPoint(
            x: 3.0 * u * u * (p1.x - p0.x) + 6.0 * u * t * (p2.x - p1.x) + 3.0 * t * t * (p3.x - p2.x),
            y: 3.0 * u * u * (p1.y - p0.y) + 6.0 * u * t * (p2.y - p1.y) + 3.0 * t * t * (p3.y - p2.y)
        )
    }
}
