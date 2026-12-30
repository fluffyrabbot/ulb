// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore

/// The floating window that carries the reaction button over every application.
///
/// It never takes focus from the application underneath, joins all Spaces and
/// stays visible beside full-screen windows. Given preferences, it starts where the
/// person last left it and records where it is moved.
///
/// The window is as large as the open button. Where the button is, to the person, is
/// where its first cell is, the one drawn while it is collapsed: `buttonOrigin`. In a
/// row the other cells open to the right of it, or to the left where the screen has no
/// room on the right; in a column they open below it, or above it where the screen has
/// no room below. The window lies to that side of the first cell.
final class ReactionPanel: NSPanel {
    let dropView: ReactionDropView
    private let nameLabel = ReactionNameLabel()
    private let preferences: Preferences?
    private let screenFrames: () -> [NSRect]
    private nonisolated(unsafe) var moveObserver: (any NSObjectProtocol)?
    private nonisolated(unsafe) var screenObserver: (any NSObjectProtocol)?
    /// Whether the panel is moving itself, which is not the person moving the button.
    private var isPlacingButton = false

    /// Whether the button opens in a row or in a column. Turning it keeps the first
    /// cell where it is.
    var orientation: Orientation {
        didSet {
            guard orientation != oldValue else { return }
            // The window and the cells still lie as the old orientation had them.
            fit(buttonAt: buttonOrigin)
        }
    }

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

    /// The way a button with this origin opens: the usual way of its orientation,
    /// rightward or downward, unless on the screen that holds most of its first cell
    /// the cells do not all fit that way but do the opposite way. With room on neither
    /// side, or on no screen, it opens the usual way.
    static func openingDirection(
        buttonOrigin: NSPoint, reactionCount: Int, orientation: Orientation, screenFrames: [NSRect]
    ) -> OpeningDirection {
        let side = ReactionDropView.cellSize
        let length = side * CGFloat(max(reactionCount, 1))
        let firstCell = NSRect(x: buttonOrigin.x, y: buttonOrigin.y, width: side, height: side)
        let usual = OpeningDirection.usual(for: orientation)
        let opposite = OpeningDirection.opposite(for: orientation)
        let shared = { (frame: NSRect) -> CGFloat in
            let visible = frame.intersection(firstCell)
            return visible.isNull ? 0 : visible.width * visible.height
        }
        guard let screen = screenFrames.max(by: { shared($0) < shared($1) }), shared(screen) > 0 else { return usual }
        switch orientation {
        case .horizontal:
            if firstCell.minX + length <= screen.maxX { return usual }
            return firstCell.maxX - length >= screen.minX ? opposite : usual
        case .vertical:
            if firstCell.maxY - length >= screen.minY { return usual }
            return firstCell.minY + length <= screen.maxY ? opposite : usual
        }
    }

    /// Where the button starts when it has never been moved: by the right edge of the
    /// main screen, above its lower corner.
    static func defaultButtonOrigin(mainVisibleFrame: NSRect) -> NSPoint {
        let margin: CGFloat = 24
        return NSPoint(x: mainVisibleFrame.maxX - ReactionDropView.cellSize - margin, y: mainVisibleFrame.minY + margin * 4)
    }

    /// - Parameters:
    ///   - preferences: where the position is kept, and the orientation read; nil for
    ///     a panel that keeps none.
    ///   - orientation: how the button opens; nil for what the preferences say, or a
    ///     row without them.
    ///   - screenFrames: the screens' frames, to judge a position against; nil for the
    ///     screens connected at the time.
    ///   - mainVisibleFrame: the part of the main screen a window may use, where a
    ///     button that has never been moved is put.
    init(
        reactions: [Reaction],
        preferences: Preferences? = nil,
        orientation: Orientation? = nil,
        screenFrames: [NSRect]? = nil,
        mainVisibleFrame: NSRect? = NSScreen.main?.visibleFrame
    ) {
        dropView = ReactionDropView(reactions: reactions)
        self.preferences = preferences
        let orientation = orientation ?? preferences?.buttonOrientation ?? .horizontal
        self.orientation = orientation
        self.screenFrames = { screenFrames ?? NSScreen.screens.map(\.frame) }
        let size = ReactionDropView.expandedSize(reactionCount: reactions.count, orientation: orientation)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configureFloatingOverlay()
        becomesKeyOnlyIfNeeded = true
        contentView = dropView
        dropView.frame = NSRect(origin: .zero, size: size)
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

    deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// Where the button's first cell is on the screen, whichever way the others open.
    var buttonOrigin: NSPoint {
        let first = dropView.cellRect(at: 0)
        return NSPoint(x: frame.minX + first.minX, y: frame.minY + first.minY)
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
        fit(buttonAt: origin)
    }

    /// Makes the window as large as the open button and puts its first cell at an origin.
    private func fit(buttonAt origin: NSPoint) {
        let size = ReactionDropView.expandedSize(reactionCount: dropView.reactions.count, orientation: orientation)
        if size != frame.size {
            isPlacingButton = true
            setFrame(NSRect(origin: frame.origin, size: size), display: true)
            isPlacingButton = false
            dropView.frame = NSRect(origin: .zero, size: size)
        }
        place(buttonAt: origin)
        dropView.updateTrackingAreas()
        // A name shown goes with its cell, wherever that now lies.
        nameHighlightedReaction()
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
        let reaction = dropView.reactions[index]
        if let destinationName = dropView.outboundDestinationName(reaction) {
            let count = dropView.draggingItemCount
            nameLabel.name = count > 1
                ? String(localized: "\(reaction.title) → \(destinationName) (\(count) items)", bundle: .module)
                : "\(reaction.title) → \(destinationName)"
        } else {
            nameLabel.name = reaction.title
        }
        let cell = dropView.cellRect(at: index).offsetBy(dx: frame.minX, dy: frame.minY)
        // On no screen, which a drag cannot reach, the name simply goes above the cell.
        let screen = screenFrames().first { $0.intersects(cell) } ?? cell.insetBy(dx: -10_000, dy: -10_000)
        nameLabel.setFrameOrigin(ReactionNameLabel.origin(
            ofLabelSized: nameLabel.frame.size, naming: cell, on: screen, orientation: orientation
        ))
        // As a child it moves with the button and is in front of it.
        if nameLabel.parent == nil { addChildWindow(nameLabel, ordered: .above) }
    }

    /// Puts the button's first cell at an origin and the window to the side of it the
    /// button opens to there.
    private func place(buttonAt origin: NSPoint) {
        isPlacingButton = true
        defer { isPlacingButton = false }
        dropView.openingDirection = Self.openingDirection(
            buttonOrigin: origin, reactionCount: dropView.reactions.count, orientation: orientation,
            screenFrames: screenFrames()
        )
        let first = dropView.cellRect(at: 0)
        setFrameOrigin(NSPoint(x: origin.x - first.minX, y: origin.y - first.minY))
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
