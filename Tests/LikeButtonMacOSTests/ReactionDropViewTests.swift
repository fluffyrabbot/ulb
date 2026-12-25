import AppKit
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

@MainActor
@Suite struct ReactionDropViewTests {
    private let reactions = Reaction.standard

    /// A point inside the cell at an index. The view is not in a window, so window
    /// and view coordinates coincide.
    private func center(ofCell index: Int) -> NSPoint {
        NSPoint(x: ReactionDropView.cellSize * (CGFloat(index) + 0.5), y: ReactionDropView.cellSize / 2)
    }

    @Test func expandedSizeHoldsOneCellPerReaction() {
        let size = ReactionDropView.expandedSize(reactionCount: 5)
        #expect(size.width == ReactionDropView.cellSize * 5)
        #expect(size.height == ReactionDropView.cellSize)
        #expect(ReactionDropView.expandedSize(reactionCount: 5, orientation: .vertical) == NSSize(width: size.height, height: size.width))
    }

    @Test func dragOperationIsNeverMove() {
        #expect(ReactionDropView.dragOperation(for: [.copy, .move]) == .copy)
        #expect(ReactionDropView.dragOperation(for: [.link, .generic]) == .link)
        #expect(ReactionDropView.dragOperation(for: .generic) == .generic)
        #expect(ReactionDropView.dragOperation(for: .move) == [])
        #expect(ReactionDropView.dragOperation(for: []) == [])
    }

    @Test func onlyTheFirstCellRespondsWhileCollapsed() {
        let view = ReactionDropView(reactions: reactions)
        #expect(view.reactionIndex(at: center(ofCell: 0)) == 0)
        #expect(view.reactionIndex(at: center(ofCell: 2)) == nil)
        view.expand()
        #expect(view.reactionIndex(at: center(ofCell: 2)) == 2)
        #expect(view.reactionIndex(at: NSPoint(x: -1, y: 10)) == nil)
    }

    private func mouseEvent(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func click(_ view: ReactionDropView, at location: NSPoint) throws {
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: location))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: location))
    }

    @Test func aClickReportsTheReactionUnderItOnceAndDoesNothingElse() throws {
        let view = ReactionDropView(reactions: reactions)
        var clicked: [Reaction] = []
        view.clickHandler = { clicked.append($0) }
        view.expand()

        try click(view, at: center(ofCell: 3))
        #expect(clicked == [reactions[3]])
        // The view itself marks nothing: what a click does is the handler's choice.
        #expect(view.confirmedIndex == nil)
    }

    @Test func aClickWhileCollapsedReachesOnlyTheFirstCell() throws {
        let view = ReactionDropView(reactions: reactions)
        var clicked: [Reaction] = []
        view.clickHandler = { clicked.append($0) }

        try click(view, at: center(ofCell: 3))
        #expect(clicked.isEmpty)
        try click(view, at: center(ofCell: 0))
        #expect(clicked == [reactions[0]])
    }

    @Test func aDragOfMoreThanThreePointsIsNotAClick() throws {
        let view = ReactionDropView(reactions: reactions)
        var clicked: [Reaction] = []
        view.clickHandler = { clicked.append($0) }
        view.expand()
        let start = center(ofCell: 1)

        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: start))
        view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: start.x + 4, y: start.y)))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: start.x + 4, y: start.y)))
        #expect(clicked.isEmpty)

        // A pointer that wanders less than that still clicks.
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: start))
        view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: NSPoint(x: start.x + 2, y: start.y)))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: NSPoint(x: start.x + 2, y: start.y)))
        #expect(clicked == [reactions[1]])
    }

    @Test func aMouseUpWithoutAMouseDownIsNotAClick() throws {
        let view = ReactionDropView(reactions: reactions)
        var clicked: [Reaction] = []
        view.clickHandler = { clicked.append($0) }
        view.expand()
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: center(ofCell: 1)))
        #expect(clicked.isEmpty)
    }

    private func pointerEvent(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(
            with: type, location: center(ofCell: 0), modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
    }

    @Test func aPointerThatRestsOnTheButtonOpensItAndOneThatPassesOverDoesNot() async throws {
        let view = ReactionDropView(reactions: reactions)
        view.mouseEntered(with: try pointerEvent(.mouseEntered))
        #expect(!view.isExpanded, "not at once")
        // Other tests share the main thread, so the moment is waited out, not timed.
        for _ in 0..<200 where !view.isExpanded { try await Task.sleep(for: .milliseconds(50)) }
        #expect(view.isExpanded)

        let passed = ReactionDropView(reactions: reactions)
        passed.mouseEntered(with: try pointerEvent(.mouseEntered))
        passed.mouseExited(with: try pointerEvent(.mouseExited))
        try await Task.sleep(for: ReactionDropView.hoverDelay + .milliseconds(150))
        #expect(!passed.isExpanded)

        // A click on the collapsed button does not wait for it to open.
        var clicked: [Reaction] = []
        passed.clickHandler = { clicked.append($0) }
        passed.mouseEntered(with: try pointerEvent(.mouseEntered))
        try click(passed, at: center(ofCell: 0))
        #expect(clicked == [reactions[0]])
    }

    @Test func theButtonOpensAndClosesOverAMomentAndIsCollapsedOnlyWhenNothingMoreIsDrawn() async throws {
        let view = ReactionDropView(reactions: reactions)
        view.animatesExpansion = true
        var collapses = 0
        view.didCollapse = { collapses += 1 }

        view.expand()
        #expect(view.isExpanded, "it answers as open at once")
        #expect(view.reactionIndex(at: center(ofCell: 3)) == 3)
        #expect(view.drawnExpansion < 1, "and is drawn open over a moment")
        // Other tests share the main thread, so the moment is waited out, not timed.
        for _ in 0..<400 where view.drawnExpansion < 1 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(view.drawnExpansion == 1)

        view.collapse()
        for _ in 0..<400 where view.isExpanded { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!view.isCollapsed || collapses == 1, "it is not collapsed while it is still drawn closing")
        for _ in 0..<400 where !view.isCollapsed { try await Task.sleep(for: .milliseconds(25)) }
        #expect(view.drawnExpansion == 0)
        #expect(collapses == 1)

        // Opened again before it has closed, it never says it collapsed.
        view.expand()
        for _ in 0..<400 where view.drawnExpansion < 1 { try await Task.sleep(for: .milliseconds(25)) }
        view.collapse()
        for _ in 0..<400 where view.isExpanded { try await Task.sleep(for: .milliseconds(25)) }
        view.expand()
        for _ in 0..<400 where view.drawnExpansion < 1 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(collapses == 1 || view.drawnExpansion == 1)
        #expect(!view.isCollapsed)
    }

    @Test func withoutAScreenTheButtonIsDrawnOpenAtOnce() {
        let view = ReactionDropView(reactions: reactions)
        view.expand()
        #expect(view.drawnExpansion == 1)
    }

    @Test func enteringDragExpandsAndHighlightsTheCellUnderIt() {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(pasteboard: pasteboard, location: center(ofCell: 0), mask: [.copy, .move])

        #expect(view.draggingEntered(drag) == .copy)
        #expect(view.isExpanded)
        #expect(view.highlightedIndex == 0)

        drag.draggingLocation = center(ofCell: 3)
        #expect(view.draggingUpdated(drag) == .copy)
        #expect(view.highlightedIndex == 3)

        view.draggingExited(drag)
        #expect(view.highlightedIndex == nil)
    }

    @Test func dragFromMoveOnlySourceIsRefused() {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(pasteboard: pasteboard, location: center(ofCell: 0), mask: .move)
        #expect(view.draggingEntered(drag) == [])
    }

    @Test func dropHandsThePasteboardAndTheReactionUnderItToTheHandler() {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        var received: [(String?, Reaction)] = []
        view.dropHandler = { pasteboard, reaction, _ in
            received.append((pasteboard.string(forType: .string), reaction))
            return true
        }
        let drag = DragStub(pasteboard: pasteboard, location: center(ofCell: 0))
        _ = view.draggingEntered(drag)
        drag.draggingLocation = center(ofCell: 2)

        #expect(view.performDragOperation(drag))
        #expect(received.count == 1)
        #expect(received.first?.0 == "hello")
        #expect(received.first?.1 == reactions[2])
        // A drop accepted is not yet a drop saved: nothing is marked, and nothing named.
        #expect(view.confirmedIndex == nil)
        #expect(view.highlightedIndex == nil)
    }

    @Test func aDropIsMarkedWhenWhoeverStoresItSaysItIsStored() {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        view.dropHandler = { [unowned view] _, reaction, _ in
            view.showConfirmation(for: reaction)
            return true
        }
        let drag = DragStub(pasteboard: pasteboard, location: center(ofCell: 2))
        _ = view.draggingEntered(drag)

        #expect(view.performDragOperation(drag))
        #expect(view.isExpanded && view.confirmedIndex == 2)
    }

    @Test func aMarkStillShownSaysNothingOfTheNextDrop() {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        view.showConfirmation(for: reactions[1])
        // A drop whose save fails: accepted, and never said to be stored.
        view.dropHandler = { _, _, _ in true }
        let drag = DragStub(pasteboard: pasteboard, location: center(ofCell: 1))
        _ = view.draggingEntered(drag)

        #expect(view.performDragOperation(drag))
        #expect(view.confirmedIndex == nil)
    }

    @Test func dropIsRefusedWhenTheHandlerAcceptsNothing() {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.html, Data("<b>bold</b>".utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(pasteboard: pasteboard, location: center(ofCell: 0))
        _ = view.draggingEntered(drag)
        #expect(!view.performDragOperation(drag))
        #expect(view.confirmedIndex == nil)
    }

    @Test func accessibilityExposesVisibleReactionButtonsAndActivatesThem() throws {
        let view = ReactionDropView(reactions: reactions)
        #expect(!view.isAccessibilityElement())
        #expect(view.accessibilityRole() == .group)

        var pressed: [Reaction] = []
        view.clickHandler = { pressed.append($0) }

        // Collapsed: only the first reaction button is exposed.
        let collapsed = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(collapsed.count == 1)
        #expect(collapsed[0].accessibilityRole() == .button)
        #expect(collapsed[0].accessibilityTitle() == reactions[0].title)
        #expect(collapsed[0].accessibilityLabel() == reactions[0].title)
        #expect((collapsed[0].accessibilityParent() as AnyObject?) === view)
        #expect(collapsed[0].accessibilityPerformPress())
        #expect(pressed == [reactions[0]])

        // Expanded: every reaction is exposed as a distinct button with screen coordinates.
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: view.frame.width, height: view.frame.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.expand()

        let expanded = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(expanded.count == reactions.count)
        for (index, element) in expanded.enumerated() {
            #expect(element.accessibilityRole() == .button)
            #expect(element.accessibilityTitle() == reactions[index].title)
            let expectedScreenFrame = window.convertToScreen(view.convert(view.cellRect(at: index), to: nil))
            #expect(element.accessibilityFrame() == expectedScreenFrame)
        }
        #expect(expanded[2].accessibilityPerformPress())
        #expect(pressed == [reactions[0], reactions[2]])

        // Outbound destination names are included in the accessible label.
        let destination = DiscordWebhookDestination(name: "Design Inspo")
        view.setAppearance(faces: [:], destinations: [reactions[1].id: destination])
        let withDestination = try #require(view.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(withDestination[1].accessibilityLabel() == "\(reactions[1].title), sends to Design Inspo")
    }
}
