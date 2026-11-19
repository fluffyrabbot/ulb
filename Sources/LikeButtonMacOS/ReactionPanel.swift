import AppKit
import LikeButtonCore

/// The floating window that carries the reaction button over every application.
///
/// It never takes focus from the application underneath, joins all Spaces and
/// stays visible beside full-screen windows. Given preferences, it starts where the
/// person last left it and records where it is moved.
final class ReactionPanel: NSPanel {
    let dropView: ReactionDropView
    private let preferences: Preferences?
    private var moveObserver: (any NSObjectProtocol)?

    /// Whether a button with this origin can be reached on the given screens: at least
    /// half of its first cell, all that is drawn while collapsed, lies on one of them.
    /// A position saved on a screen that is no longer connected fails this.
    static func isReachable(origin: NSPoint, screenFrames: [NSRect]) -> Bool {
        let side = ReactionDropView.cellSize
        let firstCell = NSRect(x: origin.x, y: origin.y, width: side, height: side)
        return screenFrames.contains { frame in
            let visible = frame.intersection(firstCell)
            return visible.width >= side / 2 && visible.height >= side / 2
        }
    }

    /// - Parameters:
    ///   - preferences: where the position is kept; nil for a panel that keeps none.
    ///   - screenFrames: the screens' frames, to judge a saved position against.
    init(
        reactions: [Reaction],
        preferences: Preferences? = nil,
        screenFrames: [NSRect] = NSScreen.screens.map(\.frame)
    ) {
        dropView = ReactionDropView(reactions: reactions)
        self.preferences = preferences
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
        if let saved = preferences?.buttonOrigin, Self.isReachable(origin: saved, screenFrames: screenFrames) {
            setFrameOrigin(saved)
        } else {
            placeAtDefaultPosition()
        }
        // Observed only now, so the placement above is not recorded as the person's own.
        if preferences != nil {
            moveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification, object: self, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.preferences?.buttonOrigin = self.frame.origin
                }
            }
        }
    }

    /// Shows other reactions, keeping the button's left edge where it is.
    func show(_ reactions: [Reaction]) {
        dropView.reactions = reactions
        let size = ReactionDropView.expandedSize(reactionCount: reactions.count)
        guard size != frame.size else { return }
        setFrame(NSRect(origin: frame.origin, size: size), display: true)
        dropView.frame = NSRect(origin: .zero, size: size)
        dropView.updateTrackingAreas()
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
