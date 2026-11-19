import AppKit
import LikeButtonCore

/// Draws the reaction button and, while expanded, one cell per reaction.
final class ReactionDropView: NSView {
    static let cellSize: CGFloat = 52

    static func expandedSize(reactionCount: Int) -> NSSize {
        NSSize(width: cellSize * CGFloat(max(reactionCount, 1)), height: cellSize)
    }

    let reactions: [Reaction]

    init(reactions: [Reaction]) {
        self.reactions = reactions
        super.init(frame: NSRect(origin: .zero, size: Self.expandedSize(reactionCount: reactions.count)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReactionDropView is created in code")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.95).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}
