import AppKit

/// Tightly sized, borderless non-activating panel hosting the companion sprite.
/// Only covers `characterSize + 16pt` around the character so desktop & app clicks
/// outside the sprite pass straight through without interference.
@MainActor
public final class PetWindow: NSPanel {
    public static let spritePadding: CGFloat = 16

    public init(contentView: NSView, initialSize: CGFloat = 68) {
        let side = initialSize + Self.spritePadding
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
        self.contentView = contentView
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    /// Repositions the panel tightly around the character's bottom-center screen coordinate.
    public func updateLayout(
        bottomCenter: CGPoint,
        characterSize: CGFloat,
        opacity: CGFloat,
        isHidden: Bool
    ) {
        let side = round(characterSize + Self.spritePadding)
        let halfPadding = Self.spritePadding * 0.5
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
}
