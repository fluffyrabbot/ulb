import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@Suite struct HistoryComponentsTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(
        id: ItemID,
        reaction: ReactionID = "like",
        payload: Item.Payload = .text("note"),
        provenance: Provenance = Provenance(method: .drop),
        date: Date? = nil
    ) -> Item {
        Item(id: id, reactionIdentifier: reaction, payload: payload, provenance: provenance, captureDate: date ?? start)
    }

    @Test func historyIndexPrecomputesListedItemsCountsSitesAndSearchText() {
        let externalProvenance = Provenance(
            method: .externalReaction,
            externalReaction: ExternalReaction.likeOnX.rawValue,
            pageURL: URL(string: "https://www.b.example/post/1"),
            pageTitle: "Post One"
        )
        let filedRecord = item(
            id: "x-like/post-1.webloc",
            reaction: "x-like",
            payload: .link(URL(string: "https://b.example/post/1")!),
            provenance: externalProvenance,
            date: start
        )
        let filedCopy = item(
            id: "heart/post-1.webloc",
            reaction: "heart",
            payload: .link(URL(string: "https://b.example/post/1")!),
            provenance: externalProvenance,
            date: start
        )
        let unfiledRecord = item(
            id: "x-like/post-2.webloc",
            reaction: "x-like",
            payload: .link(URL(string: "https://a.example/post/2")!),
            provenance: Provenance(method: .externalReaction, externalReaction: ExternalReaction.likeOnX.rawValue),
            date: start.addingTimeInterval(-60)
        )
        let videoItem = item(
            id: "star/clip.mp4",
            reaction: "star",
            payload: .file(fileName: "clip.mp4"),
            provenance: Provenance(method: .browserExtension, pageURL: URL(string: "https://a.example/clip")),
            date: start.addingTimeInterval(-120)
        )
        let pdfItem = item(
            id: "star/report.pdf",
            reaction: "star",
            payload: .file(fileName: "report.pdf"),
            provenance: Provenance(method: .drop, title: "Quarterly Report"),
            date: start.addingTimeInterval(-180)
        )

        let items = [filedRecord, filedCopy, unfiledRecord, videoItem, pdfItem]
        let group = ReactionGroup(id: "g-likes", members: ["x-like", "heart"])
        let index = HistoryIndex(items: items, externalReactionIDs: ["x-like"])

        // `listedItems` drops filed external records already copied to a non-external reaction.
        #expect(index.listedItems == [filedCopy, unfiledRecord, videoItem, pdfItem])
        #expect(index.countsByReaction == ["x-like": 2, "heart": 1, "star": 2])
        #expect(index.countsByKind == [.links: 2, .videos: 1, .files: 1])
        #expect(index.siteCounts == ["a.example": 2, "b.example": 1])
        #expect(index.sites == [
            HistorySite(name: "a.example", itemCount: 2),
            HistorySite(name: "b.example", itemCount: 1),
        ])
        #expect(index.count(in: .all, groups: [group]) == 4)
        #expect(index.count(in: .reaction("x-like"), groups: [group]) == 2)
        // The record and its filed copy are of one post: one cell in a group that holds both.
        #expect(index.count(in: .group("g-likes"), groups: [group]) == 2)
        #expect(index.count(in: .kind(.videos), groups: [group]) == 1)
        #expect(index.count(in: .site("a.example"), groups: [group]) == 2)

        #expect(index.items(in: .all, groups: [group]) == index.listedItems)
        #expect(index.items(in: .reaction("x-like"), groups: [group]) == [filedRecord, unfiledRecord])
        #expect(index.items(in: .group("g-likes"), groups: [group]) == [filedRecord, filedCopy, unfiledRecord])
        #expect(index.items(in: .kind(.videos), groups: [group]) == [videoItem])
        #expect(index.items(in: .site("a.example"), groups: [group]) == [unfiledRecord, videoItem])
        #expect(index.searchableTextByID[pdfItem.id]?.contains("Quarterly Report") == true)
    }

    @Test func historySelectionHandlesNavigationExtensionAndCleanup() {
        let order: [Item.ID] = ["a", "b", "c", "d", "e"]
        var selection = HistorySelection()

        selection.select("b", in: order)
        #expect(selection.selectedIDs == ["b"])

        selection.select("d", in: order, extending: true)
        #expect(selection.selectedIDs == ["b", "c", "d"])

        selection.select("b", in: order, toggling: true)
        #expect(selection.selectedIDs == ["c", "d"])

        // Extending movement continues from the previous anchor ("b") when moving from "d" -> "e".
        selection.select("b", in: order)
        selection.move(by: 2, in: order, extending: true)
        #expect(selection.selectedIDs == ["b", "c", "d"])

        let indexByID = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        selection.select("c", in: order)
        selection.moveVertically(1, columns: 3, ranges: [0..<3, 3..<5], order: order, indexByID: indexByID)
        #expect(selection.selectedIDs == ["e"])

        selection.selectNeighbour(of: ["b", "c"], in: order, remaining: Set(["a", "d", "e"]))
        #expect(selection.selectedIDs == ["d"])

        selection.selectAll(in: order)
        let selectedAny = selection.selectShown(among: ["e", "b", "missing"], in: order)
        #expect(selectedAny)
        #expect(selection.selectedIDs == ["b", "e"])

        selection.retain { $0 == "b" }
        #expect(selection.selectedIDs == ["b"])
    }

    @Test func historyUndoStackTracksUndoRedoAndFormatsTitles() {
        var stack = HistoryUndoStack()
        let titles: [ReactionID: String] = ["like": "Like", "star": "Star"]
        let titleLookup: (ReactionID) -> String? = { titles[$0] }
        let a = item(id: "like/a.txt", reaction: "like")
        let b = item(id: "star/b.txt", reaction: "star")

        #expect(stack.undoTitle(reactionTitle: titleLookup) == nil)

        stack.record(.moves([HistoryUndoStack.Move(item: a, previousReactionIdentifier: "star")]))
        #expect(stack.undoTitle(reactionTitle: titleLookup) == "Undo Move to Like")

        stack.record(.moves([
            HistoryUndoStack.Move(item: a, previousReactionIdentifier: "heart"),
            HistoryUndoStack.Move(item: b, previousReactionIdentifier: "heart"),
        ]))
        #expect(stack.undoTitle(reactionTitle: titleLookup) == "Undo Move of 2 Items")

        stack.record(.removals([
            HistoryUndoStack.Removal(item: a, trashed: URL(fileURLWithPath: "/tmp/a.txt")),
            HistoryUndoStack.Removal(item: b, trashed: URL(fileURLWithPath: "/tmp/b.txt")),
        ]))
        #expect(stack.undoTitle(reactionTitle: titleLookup) == "Undo Move of 2 Items to Trash")

        stack.record(.restorations([a]))
        #expect(stack.undoTitle(reactionTitle: titleLookup) == "Undo Put Back")

        stack.record(.copies([a]))
        #expect(stack.undoTitle(reactionTitle: titleLookup) == "Undo Copy to Like")

        stack.record(.several([
            .moves([HistoryUndoStack.Move(item: a, previousReactionIdentifier: "heart")]),
            .copies([item(id: "like/c.txt", reaction: "like")]),
        ]))
        #expect(stack.undoTitle(reactionTitle: titleLookup) == "Undo Move of 2 Items to Like")

        let popped = stack.popUndo()
        #expect(popped != nil)
        if let popped { stack.pushRedo(popped) }
        #expect(stack.redoableChanges.count == 1)

        // Recording a new change clears the redo stack.
        stack.record(.restorations([a]))
        #expect(stack.redoableChanges.isEmpty)
        stack.clear()
        #expect(stack.undoableChanges.isEmpty && stack.redoableChanges.isEmpty)
    }
}
