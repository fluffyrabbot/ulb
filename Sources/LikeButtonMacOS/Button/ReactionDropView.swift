// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import QuartzCore

/// Draws the reaction button and, while expanded, one cell per reaction.
///
/// Collapsed, only the first reaction is drawn. Content dragged over the button
/// expands it; dropping on a cell saves the content under that reaction. A click on
/// a cell is reported to the click handler, which decides what it does. Dragging the
/// button moves it. The cells after the first lie in a row to its right or left, or in
/// a column below or above it, as the panel finds room (see `openingDirection`).
final class ReactionDropView: NSView {
    static let cellSize: CGFloat = 52
    /// How long the pointer rests on the collapsed button before it opens, so that a
    /// pointer on its way elsewhere opens nothing. A drag opens it at once.
    static let hoverDelay: Duration = .milliseconds(200)
    /// How long the button takes to open or to close.
    static let expansionDuration: TimeInterval = 0.18

    /// The view keeps this size in both states so the panel never resizes mid-drag.
    static func expandedSize(reactionCount: Int, orientation: Orientation = .horizontal) -> NSSize {
        let length = cellSize * CGFloat(max(reactionCount, 1))
        switch orientation {
        case .horizontal: return NSSize(width: length, height: cellSize)
        case .vertical: return NSSize(width: cellSize, height: length)
        }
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
            if reactions != oldValue {
                rebuildCells()
                postAccessibilityLayoutChanged()
            }
            if let confirmed = confirmedIndex, confirmed >= reactions.count { confirmedIndex = nil }
            if let highlighted = highlightedIndex, highlighted >= reactions.count { highlightedIndex = nil }
        }
    }
    private struct CellArtwork {
        let image: NSImage
        let emphasizedImage: NSImage
        let destination: DiscordWebhookDestination?
    }

    private var cells: [CellArtwork] = []

    func setAppearance(faces: [ReactionID: ReactionFace], destinations: [ReactionID: DiscordWebhookDestination]) {
        rebuildCells(faces: faces, destinations: destinations)
    }

    func outboundDestinationName(_ reaction: Reaction) -> String? {
        displayedDestination(for: reaction)?.name
    }

    func displayedDestination(for reaction: Reaction) -> DiscordWebhookDestination? {
        guard let index = reactions.firstIndex(where: { $0.id == reaction.id }) else { return nil }
        return cells[index].destination
    }

    private func rebuildCells(faces: [ReactionID: ReactionFace] = [:], destinations: [ReactionID: DiscordWebhookDestination] = [:]) {
        cells = reactions.map { reaction in
            let face = faces[reaction.id] ?? reaction.emoji.map(ReactionFace.emoji) ?? .icon(reaction.icon)
            return CellArtwork(
                image: ReactionArtwork.image(of: face, side: 28),
                emphasizedImage: ReactionArtwork.image(of: face, side: 34),
                destination: destinations[reaction.id]
            )
        }
        needsDisplay = true
    }

    /// Number of items carried by the active drag pasteboard, shown in the hover label for
    /// outbound-bound reactions so the user confirms item count before releasing.
    private(set) var draggingItemCount = 0

    /// The way the cells after the first lie from it, so that a button near the edge
    /// of a screen opens toward the screen's interior. Opening leftward the first cell
    /// is the rightmost, opening upward the lowest; collapsed it alone is drawn either
    /// way. The panel makes the view as long as its orientation needs.
    var openingDirection = OpeningDirection.rightward {
        didSet {
            guard openingDirection != oldValue else { return }
            needsDisplay = true
            updateTrackingAreas()
            postAccessibilityLayoutChanged()
        }
    }

    /// Called when the button has collapsed, which is when the panel may turn it to
    /// open the other way without anything being seen to move.
    var didCollapse: () -> Void = {}

    /// Called when a drag comes over another cell or leaves the cells, for the panel
    /// to name the reaction it is over.
    var highlightDidChange: () -> Void = {}

    /// Takes the dragged pasteboard to be saved under a reaction; returns whether anything
    /// was accepted. Whoever stores the content marks the reaction once it is stored
    /// (see `showConfirmation(for:)`): a drop accepted is not yet a drop saved.
    var dropHandler: (NSPasteboard, Reaction, SourceApplication?) -> Bool = { _, _, _ in false }
    /// Called with the reaction whose cell was clicked.
    var clickHandler: (Reaction) -> Void = { _ in }

    private(set) var isExpanded = false { didSet { stateDidChange(from: oldValue) } }
    /// Whether the button is collapsed, with nothing of the other cells drawn.
    var isCollapsed: Bool { !isExpanded && drawnExpansion == 0 }
    /// How far open the button is drawn, from 0, collapsed, to 1, with every cell.
    /// It follows `isExpanded`: over a moment where the button is seen, at once elsewhere.
    private(set) var drawnExpansion: CGFloat = 0
    /// Whether the button is drawn opening and closing over a moment. Nil leaves it
    /// to whether the button is on a screen and the person has not asked for less motion.
    var animatesExpansion: Bool?
    private(set) var highlightedIndex: Int? {
        didSet {
            guard highlightedIndex != oldValue else { return }
            needsDisplay = true
            highlightDidChange()
        }
    }
    private(set) var confirmedIndex: Int? { didSet { needsDisplay = true } }

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: ReactionDropView?

        init(owner: ReactionDropView) {
            self.owner = owner
        }

        @objc func tick(_ link: CADisplayLink) {
            owner?.stepExpansionAnimation()
        }
    }

    private var dragSourceApplication: SourceApplication?
    private nonisolated(unsafe) var collapseTask: Task<Void, Never>?
    private nonisolated(unsafe) var hoverTask: Task<Void, Never>?
    private nonisolated(unsafe) var expansionTask: Task<Void, Never>?
    private nonisolated(unsafe) var expansionDisplayLink: CADisplayLink?
    private var expansionStart: CGFloat = 0
    private var expansionTarget: CGFloat = 0
    private var expansionDuration: TimeInterval = 0
    private var expansionBegan: ContinuousClock.Instant?
    private var mouseDownLocation: NSPoint?
    /// Whether the person is dragging the button to another place.
    private(set) var isMovingWindow = false

    init(reactions: [Reaction]) {
        self.reactions = reactions
        super.init(frame: NSRect(origin: .zero, size: Self.expandedSize(reactionCount: reactions.count)))
        rebuildCells()
        registerForDraggedTypes(PasteboardReader.acceptedTypes)
        toolTip = String(localized: "Drop content on a reaction to save it.", bundle: .module)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReactionDropView is created in code")
    }

    deinit {
        collapseTask?.cancel()
        hoverTask?.cancel()
        expansionTask?.cancel()
        expansionDisplayLink?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            collapseTask?.cancel()
            hoverTask?.cancel()
            stopExpansionAnimation()
        }
    }

    // MARK: Geometry

    /// Whether the cells are counted from the far end of the view: the first cell is
    /// the rightmost of a row opening leftward and the highest of a column opening
    /// downward, as the view's coordinates rise upward.
    private var countsFromFarEnd: Bool { openingDirection == .leftward || openingDirection == .downward }

    func cellRect(at index: Int) -> NSRect {
        let place = CGFloat(countsFromFarEnd ? max(reactions.count, 1) - 1 - index : index)
        switch openingDirection.orientation {
        case .horizontal: return NSRect(x: Self.cellSize * place, y: 0, width: Self.cellSize, height: Self.cellSize)
        case .vertical: return NSRect(x: 0, y: Self.cellSize * place, width: Self.cellSize, height: Self.cellSize)
        }
    }

    /// The index of the visible reaction cell containing a point in view coordinates.
    func reactionIndex(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        guard !reactions.isEmpty else { return nil }
        let along = openingDirection.orientation == .horizontal ? point.x : point.y
        let place = min(Int(along / Self.cellSize), reactions.count - 1)
        let index = countsFromFarEnd ? reactions.count - 1 - place : place
        return isExpanded || index == 0 ? index : nil
    }

    /// The part of the view the button takes up once it has finished opening or closing.
    private var occupiedRect: NSRect { isExpanded ? bounds : cellRect(at: 0) }

    /// The button's body as it is drawn now: growing from the first cell to every cell.
    private var bodyRect: NSRect {
        let first = cellRect(at: 0)
        let minX = first.minX + (bounds.minX - first.minX) * drawnExpansion
        let maxX = first.maxX + (bounds.maxX - first.maxX) * drawnExpansion
        let minY = first.minY + (bounds.minY - first.minY) * drawnExpansion
        let maxY = first.maxY + (bounds.maxY - first.maxY) * drawnExpansion
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: State

    func expand() {
        collapseTask?.cancel()
        hoverTask?.cancel()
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

    private func stopExpansionAnimation() {
        expansionDisplayLink?.invalidate()
        expansionDisplayLink = nil
        expansionTask?.cancel()
        expansionTask = nil
    }

    private func stateDidChange(from wasExpanded: Bool) {
        guard isExpanded != wasExpanded else { return }
        updateTrackingAreas()
        postAccessibilityLayoutChanged()
        stopExpansionAnimation()
        let target: CGFloat = isExpanded ? 1 : 0
        let isSeen = window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animatesExpansion ?? isSeen else { return draw(expansion: target) }
        // From wherever it is drawn now, so that a button turned back half way does not jump.
        expansionStart = drawnExpansion
        expansionTarget = target
        expansionDuration = Self.expansionDuration * abs(target - expansionStart)
        expansionBegan = ContinuousClock.now
        if window != nil {
            let proxy = DisplayLinkProxy(owner: self)
            let link = displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
            link.add(to: .main, forMode: .common)
            expansionDisplayLink = link
        } else {
            expansionTask = Task { [weak self] in
                while let self, !Task.isCancelled {
                    if self.stepExpansionAnimation() { return }
                    try? await Task.sleep(for: .milliseconds(8))
                }
            }
        }
    }

    @discardableResult
    private func stepExpansionAnimation() -> Bool {
        guard let began = expansionBegan else {
            stopExpansionAnimation()
            return true
        }
        let elapsed = ContinuousClock.now - began
        let fraction = expansionDuration > 0 ? min(1, elapsed / .seconds(expansionDuration)) : 1
        // Fast at first and settling, as a thing let go of does.
        draw(expansion: expansionStart + (expansionTarget - expansionStart) * (1 - pow(1 - fraction, 3)))
        if fraction >= 1 {
            stopExpansionAnimation()
            return true
        }
        return false
    }

    /// Draws the button open as far as given, and says so when that is collapsed.
    private func draw(expansion: CGFloat) {
        drawnExpansion = expansion
        needsDisplay = true
        displayIfNeeded()
        window?.invalidateShadow()
        if isCollapsed { didCollapse() }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let body = FloatingPillStyle.drawPill(in: bodyRect, inset: 1, cornerRadius: Self.cellSize / 2)

        // The cells after the first come into view as the body reaches them.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        body.addClip()
        for (index, artwork) in cells.enumerated() where index == 0 || drawnExpansion > 0 {
            let cell = cellRect(at: index)
            let opacity = index == 0 ? 1 : drawnExpansion
            if index == confirmedIndex {
                NSColor.systemGreen.withAlphaComponent(0.3 * opacity).setFill()
                NSBezierPath(ovalIn: cell.insetBy(dx: 5, dy: 5)).fill()
            } else if index == highlightedIndex {
                NSColor.controlAccentColor.withAlphaComponent(0.35 * opacity).setFill()
                NSBezierPath(ovalIn: cell.insetBy(dx: 5, dy: 5)).fill()
            }
            let isEmphasized = index == highlightedIndex || index == confirmedIndex
            let side: CGFloat = isEmphasized ? 34 : 28
            let image = isEmphasized ? artwork.emphasizedImage : artwork.image
            image.draw(
                in: NSRect(x: cell.midX - side / 2, y: cell.midY - side / 2, width: side, height: side),
                from: .zero, operation: .sourceOver, fraction: opacity
            )
            if artwork.destination != nil {
                Self.drawOutboundBadge(in: cell, opacity: opacity)
            }
            if index == confirmedIndex { Self.drawConfirmationMark(in: cell) }
        }
    }

    /// The side of the outbound drop-chute badge drawn at the upper right of a bound cell.
    static let outboundBadgeSide: CGFloat = 15

    private static let outboundBadgeGlyph: NSImage? = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }()

    /// Draws a paperplane badge on the accent color at the upper right of a bound cell so it
    /// remains distinct from the lower-right green confirmation mark in every layout.
    private static func drawOutboundBadge(in cell: NSRect, opacity: CGFloat) {
        let side = outboundBadgeSide
        let mark = NSRect(x: cell.maxX - side - 5, y: cell.maxY - side - 5, width: side, height: side)
        NSColor.windowBackgroundColor.withAlphaComponent(opacity).setFill()
        NSBezierPath(ovalIn: mark.insetBy(dx: -1.5, dy: -1.5)).fill()
        NSColor.controlAccentColor.withAlphaComponent(opacity).setFill()
        NSBezierPath(ovalIn: mark).fill()
        guard let glyph = outboundBadgeGlyph else { return }
        let size = glyph.size
        glyph.draw(
            in: NSRect(x: mark.midX - size.width / 2, y: mark.midY - size.height / 2, width: size.width, height: size.height),
            from: .zero,
            operation: .sourceOver,
            fraction: opacity
        )
    }

    /// The side of the mark that says a reaction has just been used.
    static let confirmationMarkSide: CGFloat = 18

    private static let confirmationCheckGlyph: NSImage? = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }()

    /// Draws a check mark on green at the lower right of a cell: the content was
    /// saved, under the reaction in that cell.
    private static func drawConfirmationMark(in cell: NSRect) {
        let side = confirmationMarkSide
        let mark = NSRect(x: cell.maxX - side - 5, y: cell.minY + 5, width: side, height: side)
        // A rim in the body's colour sets the mark apart from the face behind it.
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(ovalIn: mark.insetBy(dx: -1.5, dy: -1.5)).fill()
        NSColor.systemGreen.setFill()
        NSBezierPath(ovalIn: mark).fill()
        guard let check = confirmationCheckGlyph else { return }
        let size = check.size
        check.draw(in: NSRect(x: mark.midX - size.width / 2, y: mark.midY - size.height / 2, width: size.width, height: size.height))
    }

    // MARK: Drag destination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragSourceApplication = Self.frontmostOtherApplication()
        draggingItemCount = max(1, sender.draggingPasteboard.pasteboardItems?.count ?? 1)
        expand()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingItemCount = max(1, sender.draggingPasteboard.pasteboardItems?.count ?? 1)
        highlightedIndex = reactionIndex(at: convert(sender.draggingLocation, from: nil))
        guard highlightedIndex != nil else { return [] }
        return Self.dragOperation(for: sender.draggingSourceOperationMask)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        draggingItemCount = 0
        highlightedIndex = nil
        collapse(after: .milliseconds(400))
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { draggingItemCount = 0 }
        guard let index = reactionIndex(at: convert(sender.draggingLocation, from: nil)) else {
            collapse()
            return false
        }
        let reaction = reactions[index]
        // A mark still shown is of an earlier save, and says nothing of this one.
        confirmedIndex = nil
        guard dropHandler(sender.draggingPasteboard, reaction, dragSourceApplication) else {
            collapse()
            return false
        }
        // The reaction is marked by whoever stores the content, once it is stored (see
        // `showConfirmation(for:)`): at once for most content, later for a file the drag
        // promises, and never for a save that fails. Until then the button closes as
        // it does when a drag leaves it.
        if confirmedIndex == nil {
            highlightedIndex = nil
            collapse(after: .milliseconds(400))
        }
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
            NSTrackingArea(rect: occupiedRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        )
    }

    override func mouseEntered(with event: NSEvent) {
        // Back over a button still open, the pointer keeps it open.
        guard !isExpanded else { return expand() }
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: Self.hoverDelay)
            guard !Task.isCancelled, let self else { return }
            self.expand()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverTask?.cancel()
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
        defer {
            mouseDownLocation = nil
            isMovingWindow = false
        }
        guard !isMovingWindow, mouseDownLocation != nil,
              let index = reactionIndex(at: convert(event.locationInWindow, from: nil))
        else { return }
        clickHandler(reactions[index])
    }

    // MARK: Accessibility

    private func postAccessibilityLayoutChanged() {
        guard window != nil else { return }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? { "Universal Like Button" }

    override func accessibilityChildren() -> [Any]? {
        guard !reactions.isEmpty else { return [] }
        let visibleIndices = isExpanded ? Array(reactions.indices) : [0]
        return visibleIndices.map { index in
            let reaction = reactions[index]
            let element = ReactionCellAccessibilityElement { [weak self] in
                self?.clickHandler(reaction)
            }
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            element.setAccessibilityTitle(reaction.title)
            if let destinationName = outboundDestinationName(reaction) {
                element.setAccessibilityLabel(String(localized: "\(reaction.title), sends to \(destinationName)", bundle: .module))
            } else {
                element.setAccessibilityLabel(reaction.title)
            }
            element.setAccessibilityHelp(String(localized: "Drag content here to save under \(reaction.title), or press to activate.", bundle: .module))
            let rect = cellRect(at: index)
            let screenRect = window.map { $0.convertToScreen(convert(rect, to: nil)) } ?? rect
            element.setAccessibilityFrame(screenRect)
            return element
        }
    }
}

private final class ReactionCellAccessibilityElement: NSAccessibilityElement {
    private let pressAction: () -> Void

    init(pressAction: @escaping () -> Void) {
        self.pressAction = pressAction
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        pressAction()
        return true
    }
}
