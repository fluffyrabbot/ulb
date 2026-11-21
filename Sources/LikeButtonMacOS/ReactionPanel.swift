import AppKit
import LikeButtonCore

/// The floating window that carries the reaction button over every application.
///
/// It never takes focus from the application underneath, joins all Spaces and
/// stays visible beside full-screen windows. Given preferences, it starts where the
/// person last left it and records where it is moved.
///
/// The window is as wide as the open button. Where the button is, to the person, is
/// where its first cell is, the one drawn while it is collapsed: `buttonOrigin`. The
/// other cells open to the right of it, or to the left where the screen has no room on
/// the right, and the window lies to that side of the first cell.
final class ReactionPanel: NSPanel {
    let dropView: ReactionDropView
    private let nameLabel = ReactionNameLabel()
    private let preferences: Preferences?
    private let screenFrames: () -> [NSRect]
    private var moveObserver: (any NSObjectProtocol)?
    private var screenObserver: (any NSObjectProtocol)?
    /// Whether the panel is moving itself, which is not the person moving the button.
    private var isPlacingButton = false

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

    /// Whether a button with this origin opens to the left: on the screen that holds
    /// most of its first cell, the cells do not all fit to the right of the first but
    /// do to the left. With room on neither side, or on no screen, it opens to the right.
    static func opensLeftward(buttonOrigin: NSPoint, reactionCount: Int, screenFrames: [NSRect]) -> Bool {
        let side = ReactionDropView.cellSize
        let width = side * CGFloat(max(reactionCount, 1))
        let firstCell = NSRect(x: buttonOrigin.x, y: buttonOrigin.y, width: side, height: side)
        let shared = { (frame: NSRect) -> CGFloat in
            let visible = frame.intersection(firstCell)
            return visible.isNull ? 0 : visible.width * visible.height
        }
        guard let screen = screenFrames.max(by: { shared($0) < shared($1) }), shared(screen) > 0 else { return false }
        if firstCell.minX + width <= screen.maxX { return false }
        return firstCell.maxX - width >= screen.minX
    }

    /// Where the button starts when it has never been moved: by the right edge of the
    /// main screen, above its lower corner.
    static func defaultButtonOrigin(mainVisibleFrame: NSRect) -> NSPoint {
        let margin: CGFloat = 24
        return NSPoint(x: mainVisibleFrame.maxX - ReactionDropView.cellSize - margin, y: mainVisibleFrame.minY + margin * 4)
    }

    /// - Parameters:
    ///   - preferences: where the position is kept; nil for a panel that keeps none.
    ///   - screenFrames: the screens' frames, to judge a position against; nil for the
    ///     screens connected at the time.
    ///   - mainVisibleFrame: the part of the main screen a window may use, where a
    ///     button that has never been moved is put.
    init(
        reactions: [Reaction],
        preferences: Preferences? = nil,
        screenFrames: [NSRect]? = nil,
        mainVisibleFrame: NSRect? = NSScreen.main?.visibleFrame
    ) {
        dropView = ReactionDropView(reactions: reactions)
        self.preferences = preferences
        self.screenFrames = { screenFrames ?? NSScreen.screens.map(\.frame) }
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
        if let saved = preferences?.buttonOrigin, Self.isReachable(origin: saved, screenFrames: self.screenFrames()) {
            place(buttonAt: saved)
        } else if let mainVisibleFrame {
            place(buttonAt: Self.defaultButtonOrigin(mainVisibleFrame: mainVisibleFrame))
        }
        // Collapsed, the button can be turned to open the other way unseen.
        dropView.didCollapse = { [weak self] in self?.orientButton() }
        dropView.highlightDidChange = { [weak self] in self?.nameHighlightedReaction() }
        // Observed only now, so the placement above is not recorded as the person's own.
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: self, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowDidMove() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dropView.isCollapsed else { return }
                self.orientButton()
            }
        }
    }

    /// Where the button's first cell is on the screen, whichever way the others open.
    var buttonOrigin: NSPoint {
        NSPoint(x: frame.minX + dropView.cellRect(at: 0).minX, y: frame.minY)
    }

    /// Moves the button as the person does by dragging it: its first cell goes to the
    /// origin, and the place is kept for the next launch.
    func move(buttonTo origin: NSPoint) {
        place(buttonAt: origin)
        preferences?.buttonOrigin = buttonOrigin
    }

    /// Shows other reactions, keeping the button's first cell where it is.
    func show(_ reactions: [Reaction]) {
        let origin = buttonOrigin
        dropView.reactions = reactions
        let size = ReactionDropView.expandedSize(reactionCount: reactions.count)
        if size != frame.size {
            isPlacingButton = true
            setFrame(NSRect(origin: frame.origin, size: size), display: true)
            isPlacingButton = false
            dropView.frame = NSRect(origin: .zero, size: size)
        }
        place(buttonAt: origin)
        dropView.updateTrackingAreas()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The name shown beside the button, of the reaction a drag is over; nil while
    /// none is shown.
    var shownName: String? { nameLabel.parent == nil ? nil : nameLabel.name }

    /// Where the name is shown, in the coordinates of the screens.
    var nameLabelFrame: NSRect { nameLabel.frame }

    /// Shows the name of the reaction a drag is over beside its cell, and no name
    /// when the drag is over none.
    private func nameHighlightedReaction() {
        guard let index = dropView.highlightedIndex, dropView.reactions.indices.contains(index) else {
            if nameLabel.parent != nil {
                removeChildWindow(nameLabel)
                nameLabel.orderOut(nil)
            }
            return
        }
        nameLabel.name = dropView.reactions[index].title
        let cell = dropView.cellRect(at: index).offsetBy(dx: frame.minX, dy: frame.minY)
        // On no screen, which a drag cannot reach, the name simply goes above the cell.
        let screen = screenFrames().first { $0.intersects(cell) } ?? cell.insetBy(dx: -10_000, dy: -10_000)
        nameLabel.setFrameOrigin(ReactionNameLabel.origin(ofLabelSized: nameLabel.frame.size, naming: cell, on: screen))
        // As a child it moves with the button and is in front of it.
        if nameLabel.parent == nil { addChildWindow(nameLabel, ordered: .above) }
    }

    /// Puts the button's first cell at an origin and the window to the side of it the
    /// button opens to there.
    private func place(buttonAt origin: NSPoint) {
        isPlacingButton = true
        defer { isPlacingButton = false }
        dropView.opensLeftward = Self.opensLeftward(
            buttonOrigin: origin, reactionCount: dropView.reactions.count, screenFrames: screenFrames()
        )
        setFrameOrigin(NSPoint(x: origin.x - dropView.cellRect(at: 0).minX, y: origin.y))
    }

    /// Turns the button to open toward the room the screen has where it now is,
    /// leaving its first cell in place.
    private func orientButton() {
        place(buttonAt: buttonOrigin)
    }

    /// Records where the person left the button. While they are still dragging it, or
    /// it is open, it is not turned: the window would jump under the pointer. It is
    /// turned when it next collapses.
    private func windowDidMove() {
        guard !isPlacingButton else { return }
        if dropView.isCollapsed, !dropView.isMovingWindow { orientButton() }
        preferences?.buttonOrigin = buttonOrigin
    }
}
