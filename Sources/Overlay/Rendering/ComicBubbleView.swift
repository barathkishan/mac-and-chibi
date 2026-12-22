import AppKit
import CoreGraphics
import MacAndChibiCore

/// Crisp comic speech bubble with a directional pointer tail that automatically
/// flips between bottom (above character) and top (below character), and adapts
/// cleanly to macOS Light and Dark Mode (or explicit user override).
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

    public var themeMode: BubbleThemeMode = .auto {
        didSet {
            if themeMode != oldValue {
                needsDisplay = true
            }
        }
    }

    /// True when the bubble currently renders using the Dark Mode comic palette.
    public var isEffectivelyDark: Bool {
        switch themeMode {
        case .light:
            return false
        case .dark:
            return true
        case .auto:
            let appearance = NSApp?.effectiveAppearance ?? effectiveAppearance
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    private var scaledTailHeight: CGFloat { round(7.0 * scaleFactor) }
    private var scaledTailHalfWidth: CGFloat { round(5.5 * scaleFactor) }
    private var scaledCornerRadius: CGFloat { round(8.5 * scaleFactor) }
    private var scaledHorizontalPadding: CGFloat { round(10.0 * scaleFactor) }
    private var scaledVerticalPadding: CGFloat { round(5.5 * scaleFactor) }
    private var scaledMaxTextWidth: CGFloat { round(176.0 * scaleFactor) }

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

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if themeMode == .auto {
            needsDisplay = true
        }
    }

    public func preferredSize(for text: String) -> CGSize {
        let attr = attributedText(for: text, darkMode: isEffectivelyDark)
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

        let dark = isEffectivelyDark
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

        let fillColor: NSColor
        let borderColor: NSColor
        let shadowColor: NSColor
        if dark {
            fillColor = NSColor(calibratedRed: 0.118, green: 0.122, blue: 0.141, alpha: 0.94)
            borderColor = NSColor(calibratedRed: 0.902, green: 0.875, blue: 0.839, alpha: 1.0)
            shadowColor = NSColor.black.withAlphaComponent(0.45)
        } else {
            fillColor = NSColor.white
            borderColor = NSColor(calibratedRed: 0.176, green: 0.110, blue: 0.078, alpha: 1.0)
            shadowColor = NSColor.black.withAlphaComponent(0.22)
        }

        context.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = shadowColor
        shadow.shadowBlurRadius = (dark ? 5.5 : 4.0) * scaleFactor
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        fillColor.setFill()
        path.fill()
        context.restoreGraphicsState()

        borderColor.setStroke()
        path.lineWidth = max(1.35, 1.75 * scaleFactor)
        path.lineJoinStyle = .round
        path.stroke()

        let attr = attributedText(for: text, darkMode: dark)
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

    private func attributedText(for text: String, darkMode: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        let fontSize = round(11.2 * scaleFactor * 10.0) / 10.0
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let color = darkMode
            ? NSColor(calibratedRed: 0.961, green: 0.953, blue: 0.937, alpha: 1.0)
            : NSColor(calibratedRed: 0.12, green: 0.08, blue: 0.06, alpha: 1.0)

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
