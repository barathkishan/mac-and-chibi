import Foundation
import CoreGraphics

/// Semantic effect kind delegated to a character pack's custom renderer.
public enum CharacterEffectKind: String, Sendable, Equatable {
    case tether
    case flourish
    case cleanupBurst
    case cursorInteract
}

/// Screen-local visual geometry passed to a `CharacterEffectRenderer`.
public struct CharacterEffectState: Sendable, Equatable {
    public var kind: CharacterEffectKind
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var characterBottomCenter: CGPoint
    public var characterSize: CGFloat
    public var facingRight: Bool
    public var animationTime: TimeInterval
    public var progress: CGFloat

    public init(
        kind: CharacterEffectKind,
        startPoint: CGPoint,
        endPoint: CGPoint,
        characterBottomCenter: CGPoint,
        characterSize: CGFloat,
        facingRight: Bool,
        animationTime: TimeInterval,
        progress: CGFloat = 1.0
    ) {
        self.kind = kind
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.characterBottomCenter = characterBottomCenter
        self.characterSize = characterSize
        self.facingRight = facingRight
        self.animationTime = animationTime
        self.progress = progress
    }
}

/// Optional character-owned renderer for bespoke abilities (such as stretching limbs or custom trails).
/// Implementations live exclusively inside each character's folder under `Sources/Characters/<Name>/`.
@MainActor
public protocol CharacterEffectRenderer: AnyObject {
    /// Conservative local bounding rectangle covering all pixels drawn by `render(in:state:)`.
    func dirtyBounds(for state: CharacterEffectState) -> CGRect
    /// Renders the character-specific effect into the active CoreGraphics context.
    func render(in context: CGContext, state: CharacterEffectState)
}
