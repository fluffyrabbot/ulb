import AppKit
import LikeButtonCore

/// Draws the reaction button and, while expanded, one cell per reaction.
///
/// Collapsed, only the first reaction is drawn. Content dragged over the button
/// expands it; dropping on a cell saves the content under that reaction. A click on
/// a cell is reported to the click handler, which decides what it does. Dragging the
/// button moves it.
final class ReactionDropView: NSView {
    static let cellSize: CGFloat = 52

    /// The view keeps this size in both states so the panel never resizes mid-drag.
    static func expandedSize(reactionCount: Int) -> NSSize {
        NSSize(width: cellSize * CGFloat(max(reactionCount, 1)), height: cellSize)
    }

    /// The operation offered to a drag source: never a move, which would let the
    /// source delete its original.
    static func dragOperation(for sourceMask: NSDragOperation) -> NSDragOperation {
        for operation in [NSDragOperation.copy, .link, .generic] where sourceMask.contains(operation) {
            return operation
        }
        return []
    }

    /// The reactions, one cell each. Changing them redraws the button; the panel changes its size.
    var reactions: [Reaction] {
        didSet {
            if reactions != oldValue { needsDisplay = true }
            if let confirmed = confirmedIndex, confirmed >= reactions.count { confirmedIndex = nil }
            if let highlighted = highlightedIndex, highlighted >= reactions.count { highlightedIndex = nil }
        }
    }
    /// What each reaction's cell shows. Set it again to redraw in another style.
    var face: (Reaction) -> ReactionFace = { reaction in
        reaction.emoji.map(ReactionFace.emoji) ?? .icon(reaction.icon)
    } {
        didSet { needsDisplay = true }
    }

    /// Saves the dragged pasteboard under a reaction; returns whether anything was accepted.
    var dropHandler: (NSPasteboard, Reaction, SourceApplication?) -> Bool = { _, _, _ in false }
    /// Called with the reaction whose cell was clicked.
    var clickHandler: (Reaction) -> Void = { _ in }

    private(set) var isExpanded = false { didSet { stateDidChange(from: oldValue) } }
    private(set) var highlightedIndex: Int? { didSet { if highlightedIndex != oldValue { needsDisplay = true } } }
    private(set) var confirmedIndex: Int? { didSet { needsDisplay = true } }

    private var dragSourceApplication: SourceApplication?
    private var collapseTask: Task<Void, Never>?
    private var mouseDownLocation: NSPoint?
    private var isMovingWindow = false

    init(reactions: [Reaction]) {
        self.reactions = reactions
        super.init(frame: NSRect(origin: .zero, size: Self.expandedSize(reactionCount: reactions.count)))
        registerForDraggedTypes(PasteboardReader.acceptedTypes)
        toolTip = "Drop content on a reaction to save it."
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReactionDropView is created in code")
    }

    // MARK: Geometry

    func cellRect(at index: Int) -> NSRect {
        NSRect(x: Self.cellSize * CGFloat(index), y: 0, width: Self.cellSize, height: Self.cellSize)
    }

    /// The index of the visible reaction cell containing a point in view coordinates.
    func reactionIndex(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        guard !reactions.isEmpty else { return nil }
        let index = min(Int(point.x / Self.cellSize), reactions.count - 1)
        return isExpanded || index == 0 ? index : nil
    }

    private var drawnRect: NSRect { isExpanded ? bounds : cellRect(at: 0) }

    // MARK: State

    func expand() {
        collapseTask?.cancel()
        isExpanded = true
    }

    func collapse(after delay: Duration = .zero) {
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            self.highlightedIndex = nil
            self.confirmedIndex = nil
            self.isExpanded = false
        }
    }

    /// Marks a reaction as just used, then collapses.
    func showConfirmation(for reaction: Reaction) {
        guard let index = reactions.firstIndex(where: { $0.id == reaction.id }) else { return }
        expand()
        highlightedIndex = nil
        confirmedIndex = index
        collapse(after: .milliseconds(700))
    }

    private func stateDidChange(from wasExpanded: Bool) {
        guard isExpanded != wasExpanded else { return }
        needsDisplay = true
        updateTrackingAreas()
        displayIfNeeded()
        window?.invalidateShadow()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let body = NSBezierPath(
            roundedRect: drawnRect.insetBy(dx: 1, dy: 1),
            xRadius: Self.cellSize / 2,
            yRadius: Self.cellSize / 2
        )
        NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
        body.fill()
        NSColor.separatorColor.setStroke()
        body.lineWidth = 1
        body.stroke()

        for (index, reaction) in reactions.enumerated() where isExpanded || index == 0 {
            let cell = cellRect(at: index)
            if index == confirmedIndex {
                NSColor.systemGreen.withAlphaComponent(0.45).setFill()
                NSBezierPath(ovalIn: cell.insetBy(dx: 5, dy: 5)).fill()
            } else if index == highlightedIndex {
                NSColor.controlAccentColor.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: cell.insetBy(dx: 5, dy: 5)).fill()
            }
            let isEmphasized = index == highlightedIndex || index == confirmedIndex
            let side: CGFloat = isEmphasized ? 34 : 28
            let image = ReactionArtwork.image(of: face(reaction), side: side)
            image.draw(in: NSRect(x: cell.midX - side / 2, y: cell.midY - side / 2, width: side, height: side))
        }
    }

    // MARK: Drag destination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragSourceApplication = Self.frontmostOtherApplication()
        expand()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        highlightedIndex = reactionIndex(at: convert(sender.draggingLocation, from: nil))
        guard highlightedIndex != nil else { return [] }
        return Self.dragOperation(for: sender.draggingSourceOperationMask)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        highlightedIndex = nil
        collapse(after: .milliseconds(400))
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let index = reactionIndex(at: convert(sender.draggingLocation, from: nil)) else {
            collapse()
            return false
        }
        let reaction = reactions[index]
        guard dropHandler(sender.draggingPasteboard, reaction, dragSourceApplication) else {
            collapse()
            return false
        }
        showConfirmation(for: reaction)
        return true
    }

    /// The application the drag most likely started in. The panel never activates,
    /// so the frontmost application is still the one the person was working in.
    private static func frontmostOtherApplication() -> SourceApplication? {
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return SourceApplication(identifier: application.bundleIdentifier, name: application.localizedName)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(rect: drawnRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        )
    }

    override func mouseEntered(with event: NSEvent) {
        expand()
    }

    override func mouseExited(with event: NSEvent) {
        collapse(after: .milliseconds(400))
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
        isMovingWindow = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isMovingWindow, let start = mouseDownLocation else { return }
        let distance = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
        if distance > 3 {
            isMovingWindow = true
            window?.performDrag(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownLocation = nil }
        guard !isMovingWindow, mouseDownLocation != nil,
              let index = reactionIndex(at: convert(event.locationInWindow, from: nil))
        else { return }
        clickHandler(reactions[index])
    }
}
