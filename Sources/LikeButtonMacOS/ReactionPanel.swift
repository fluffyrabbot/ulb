import AppKit
import LikeButtonCore

/// The floating window that carries the reaction button over every application.
///
/// It never takes focus from the application underneath, joins all Spaces and
/// stays visible beside full-screen windows.
final class ReactionPanel: NSPanel {
    let dropView: ReactionDropView

    init(reactions: [Reaction]) {
        dropView = ReactionDropView(reactions: reactions)
        let size = ReactionDropView.expandedSize(reactionCount: reactions.count)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        contentView = dropView
        placeAtDefaultPosition()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func placeAtDefaultPosition() {
        guard let visibleFrame = NSScreen.main?.visibleFrame else { return }
        let margin: CGFloat = 24
        setFrameOrigin(
            NSPoint(
                x: visibleFrame.maxX - frame.width - margin,
                y: visibleFrame.minY + margin * 4
            )
        )
    }
}
