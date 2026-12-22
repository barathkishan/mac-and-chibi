import AppKit
import CoreGraphics
import QuartzCore

/// Tightly sized, borderless non-activating panel hosting the companion sprite
/// and a GPU-composited radial contact shadow layer (so grounded shadows never
/// wake the full-screen `EffectsOverlayWindow`).
@MainActor
public final class PetWindow: NSPanel {
    public static let spritePadding: CGFloat = 36

    /// Dynamic padding sized to accommodate squash/stretch and mid-air tumble rotation without clipping.
    public static func padding(for characterSize: CGFloat) -> CGFloat {
        max(spritePadding, round(characterSize * 0.45))
    }

    public let shadowLayer: CALayer = CALayer()

    private var lastShadowFrame: CGRect = .zero
    private var lastShadowOpacity: Float = -1
    private var lastShadowVisible: Bool = false

    private static let radialShadowImage: CGImage? = makeRadialShadowImage()

    public init(contentView: NSView, initialSize: CGFloat = 68) {
        let side = initialSize + Self.padding(for: initialSize)
        let initialRect = NSRect(x: 200, y: 100, width: side, height: side)
        super.init(
            contentRect: initialRect,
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
        self.isMovableByWindowBackground = false
        self.acceptsMouseMovedEvents = true
        self.ignoresMouseEvents = false
        self.animationBehavior = .none

        if contentView.layer == nil {
            contentView.wantsLayer = true
        }
        self.contentView = contentView
        attachShadowLayer(to: contentView)
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    public func setNotchOverlayMode(_ enabled: Bool) {
        let targetLevel = enabled
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
            : .floating
        if level != targetLevel {
            level = targetLevel
        }
    }

    /// Repositions the panel tightly around the character's bottom-center screen coordinate.
    public func updateLayout(
        bottomCenter: CGPoint,
        characterSize: CGFloat,
        opacity: CGFloat,
        isHidden: Bool
    ) {
        if shadowLayer.superlayer == nil, let view = contentView {
            attachShadowLayer(to: view)
        }

        let padding = Self.padding(for: characterSize)
        let side = round(characterSize + padding)
        let halfPadding = padding * 0.5
        let targetFrame = NSRect(
            x: round(bottomCenter.x - side * 0.5),
            y: round(bottomCenter.y - halfPadding),
            width: side,
            height: side
        )

        if abs(frame.origin.x - targetFrame.origin.x) > 0.25
            || abs(frame.origin.y - targetFrame.origin.y) > 0.25
            || abs(frame.size.width - targetFrame.size.width) > 0.25
            || abs(frame.size.height - targetFrame.size.height) > 0.25
        {
            setFrame(targetFrame, display: false)
        }

        let effectiveAlpha = isHidden ? 0.0 : min(max(opacity, 0.0), 1.0)
        if abs(alphaValue - effectiveAlpha) > 0.005 {
            alphaValue = effectiveAlpha
        }

        let shouldIgnoreMouse = isHidden || effectiveAlpha <= 0.01
        if ignoresMouseEvents != shouldIgnoreMouse {
            ignoresMouseEvents = shouldIgnoreMouse
        }
    }

    /// Updates the GPU-composited radial contact shadow underneath the character.
    /// `relativeSurfaceY` is `shadowSurfaceY - characterBottomCenter.y` (`0` when grounded,
    /// negative when airborne above a surface).
    public func updateShadow(
        relativeSurfaceY: CGFloat,
        characterSize: CGFloat,
        visible: Bool
    ) {
        if shadowLayer.superlayer == nil, let view = contentView {
            attachShadowLayer(to: view)
        }

        let padding = Self.padding(for: characterSize)
        let side = round(characterSize + padding)
        let halfPadding = padding * 0.5
        let heightAbove = max(0, -relativeSurfaceY)
        let fadeDistance = max(halfPadding + 18.0, 42.0)
        let heightFactor = max(0.0, 1.0 - heightAbove / fadeDistance)

        let width = characterSize * (0.18 + 0.34 * heightFactor)
        let height = max(3.5, width * 0.22)
        let centerX = side * 0.5
        let centerY = halfPadding + relativeSurfaceY - 1.5
        let targetRect = CGRect(
            x: round((centerX - width * 0.5) * 2.0) * 0.5,
            y: round((centerY - height * 0.5) * 2.0) * 0.5,
            width: round(width * 2.0) * 0.5,
            height: round(height * 2.0) * 0.5
        )
        let shouldShow = visible && heightFactor > 0.02 && (targetRect.minY >= 0.0)
        let targetOpacity: Float = shouldShow ? Float(0.65 * heightFactor) : 0.0

        if !shouldShow {
            guard lastShadowVisible else { return }
            lastShadowVisible = false
            lastShadowOpacity = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowLayer.isHidden = true
            shadowLayer.opacity = 0
            CATransaction.commit()
            return
        }

        let frameChanged = abs(lastShadowFrame.origin.x - targetRect.origin.x) > 0.25
            || abs(lastShadowFrame.origin.y - targetRect.origin.y) > 0.25
            || abs(lastShadowFrame.size.width - targetRect.size.width) > 0.25
            || abs(lastShadowFrame.size.height - targetRect.size.height) > 0.25
        let opacityChanged = abs(lastShadowOpacity - targetOpacity) > 0.01

        guard !lastShadowVisible || frameChanged || opacityChanged else { return }

        lastShadowVisible = true
        lastShadowFrame = targetRect
        lastShadowOpacity = targetOpacity

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.isHidden = false
        shadowLayer.frame = targetRect
        shadowLayer.opacity = targetOpacity
        CATransaction.commit()
    }

    // MARK: - Private Shadow Setup

    private func attachShadowLayer(to view: NSView) {
        shadowLayer.contents = Self.radialShadowImage
        shadowLayer.contentsGravity = .resize
        shadowLayer.magnificationFilter = .linear
        shadowLayer.minificationFilter = .linear
        shadowLayer.isHidden = true
        shadowLayer.opacity = 0
        shadowLayer.zPosition = -10
        shadowLayer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "opacity": NSNull(),
            "hidden": NSNull()
        ]

        if let rootLayer = view.layer, shadowLayer.superlayer !== rootLayer {
            rootLayer.insertSublayer(shadowLayer, at: 0)
        }
    }

    private static func makeRadialShadowImage() -> CGImage? {
        let width = 64
        let height = 32
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.saveGState()
        // Scale vertically so a circular radial gradient renders as a soft elliptical shadow
        ctx.translateBy(x: CGFloat(width) * 0.5, y: CGFloat(height) * 0.5)
        ctx.scaleBy(x: 1.0, y: CGFloat(height) / CGFloat(width))

        let colors = [
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.28),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.14),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.0)
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.55, 1.0]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            let radius = CGFloat(width) * 0.48
            ctx.drawRadialGradient(
                gradient,
                startCenter: .zero,
                startRadius: 0,
                endCenter: .zero,
                endRadius: radius,
                options: []
            )
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }
}
