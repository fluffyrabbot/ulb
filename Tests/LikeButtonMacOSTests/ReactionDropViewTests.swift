import AppKit
import Testing
import LikeButtonCore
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
        #expect(view.confirmedIndex == 2)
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
}
