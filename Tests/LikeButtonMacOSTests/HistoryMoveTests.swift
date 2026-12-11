import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// Moving items to another reaction from the history's window, as a drag onto the
/// sidebar and the keyboard reach it: through the window's own views.
@MainActor
@Suite struct HistoryMoveTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A store of three notes under the first reaction, and its history.
    private func historyOfNotes() throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        for index in 0..<3 {
            try temporary.store.save(
                Capture(content: .text("note \(index)")), reaction: reactions[0], method: .clipboard,
                date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        return (temporary, History(store: temporary.store))
    }

    @Test func partialMoveRecordsUndoForTheItemThatReachedItsDestination() async throws {
        let (temporary, history) = try historyOfNotes()
        await history.waitUntilShown()
        let first = history.visibleItems[0]
        let missing = history.visibleItems[1]
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: missing))

        await #expect(throws: StoreError.self) {
            try await history.move([first, missing], to: reactions[1].id)
        }
        let moved = try #require(history.items.first { $0.payload == first.payload })
        #expect(moved.reactionIdentifier == reactions[1].id)
        #expect(history.undoableChanges == [.moves([.init(item: moved, previousReactionIdentifier: reactions[0].id)])])

        try await history.undo()
        #expect(history.items.first { $0.payload == first.payload }?.reactionIdentifier == reactions[0].id)
        #expect(FileManager.default.fileExists(atPath: temporary.store.fileURL(of: first).path))
        #expect(!FileManager.default.fileExists(atPath: temporary.store.fileURL(of: moved).path))
    }

    /// That store and history in the history's window, laid out but never shown.
    private func historyInAWindow() async throws -> (TemporaryStore, History, HistoryWindow) {
        let (temporary, history) = try historyOfNotes()
        let window = HistoryWindow(history: history)
        window.setContentSize(NSSize(width: 760, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (temporary, history, window)
    }

    /// The sidebar's drop destinations, from the top: one for each reaction's row.
    private func dropDestinations(in window: NSWindow) throws -> [NSView] {
        var destinations: [NSView] = []
        func collect(_ view: NSView) {
            if view.registeredDraggedTypes.contains(NSPasteboard.PasteboardType("public.data")) {
                destinations.append(view)
            }
            view.subviews.forEach(collect)
        }
        collect(try #require(window.contentView))
        return destinations.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// Drops data of the given type on a view, as a drag session does. Returns whether it was taken.
    private func drop(_ data: Data, ofType type: String, on view: NSView, in window: NSWindow) async throws -> Bool {
        let pasteboard = temporaryPasteboard([(NSPasteboard.PasteboardType(type), data)])
        defer { pasteboard.releaseGlobally() }
        let frame = view.convert(view.bounds, to: nil)
        let drag = DragStub(pasteboard: pasteboard, location: NSPoint(x: frame.midX, y: frame.midY), window: window)
        let destination: any NSDraggingDestination = view
        _ = destination.draggingEntered?(drag)
        _ = destination.draggingUpdated?(drag)
        let taken = destination.performDragOperation?(drag) ?? false
        // The data is read, and the move made, after the drop returns.
        try await Task.sleep(for: .milliseconds(300))
        return taken
    }

    private func reactionIdentifiers(of history: History) -> [ReactionID] {
        history.visibleItems.map(\.reactionIdentifier)
    }

    /// What a drag gives another application comes first and is unchanged; what it
    /// gives the history's sidebar follows.
    @Test func aCellsDragCarriesItsContentThenWhichItemsAreDragged() async throws {
        let temporary = try TemporaryStore()
        let document = temporary.directory.appending(path: "data.json")
        try Data("{}".utf8).write(to: document)
        try temporary.store.save(Capture(content: .file(document)), reaction: reactions[0], method: .drop, date: start)
        try temporary.store.save(Capture(content: .link(URL(string: "https://example.com")!)), reaction: reactions[0], method: .drop, date: start)
        try temporary.store.save(Capture(content: .text("words")), reaction: reactions[0], method: .drop, date: start)
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        history.selectAll()

        let type = History.draggedItemsType.identifier
        for item in history.items {
            let provider = ItemCell(item: item, history: history, isSelected: true, onClick: {}).dragProvider
            let types = provider.registeredTypeIdentifiers
            #expect(types.count >= 2 && types.last == type && types.firstIndex(of: type) == types.count - 1, "\(types)")
            let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                    continuation.resume(with: data.map(Result.success) ?? .failure(error ?? CocoaError(.fileReadUnknown)))
                }
            }
            // The whole selection, even when the dragged item is itself a JSON file.
            #expect(history.items(inDraggedItemsData: data) == history.items)
        }
    }

    @Test func everyReactionsRowTakesADropAcrossItsWidth() async throws {
        let (temporary, _, window) = try await historyInAWindow()
        let frames = try dropDestinations(in: window).map { $0.convert($0.bounds, to: nil) }
        #expect(frames.count == reactions.count)
        // The row with a count is as wide as the others: the count is part of what takes the drop.
        #expect(Set(frames.map(\.width)).count == 1)
        #expect(frames.allSatisfy { $0.height >= 22 })
        #expect(try temporary.store.items().count == 3)
    }

    @Test func itemsDroppedOnAReactionInTheSidebarMoveToIt() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        let items = history.visibleItems
        history.select(items[0].id)
        history.select(items[1].id, toggling: true)
        let destinations = try dropDestinations(in: window)

        // A drag that started on a selected item carries the selection.
        let dragged = history.draggedItemsData(startingAt: items[1])
        #expect(try await drop(dragged, ofType: History.draggedItemsType.identifier, on: destinations[3], in: window))
        await history.waitForUserMutation()
        #expect(reactionIdentifiers(of: history) == [reactions[3].id, reactions[3].id, reactions[0].id])
        #expect(try temporary.store.items() == history.items)
        #expect(history.selectedItems.map(\.payload) == [.text("note 2"), .text("note 1")])

        // Data that names none of the history's items moves nothing, and a drag of
        // anything else, such as text from another application, is not taken.
        #expect(try await drop(Data(#"["elsewhere/item.txt"]"#.utf8), ofType: History.draggedItemsType.identifier, on: destinations[1], in: window))
        await history.waitForUserMutation()
        #expect(try await !drop(Data("note 0".utf8), ofType: "public.utf8-plain-text", on: destinations[1], in: window))
        #expect(try await !drop(Data("[]".utf8), ofType: "public.json", on: destinations[1], in: window))
        #expect(reactionIdentifiers(of: history) == [reactions[3].id, reactions[3].id, reactions[0].id])
    }

    @Test func aNumberKeyMovesTheSelectionAndCommandZTakesItBack() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        history.select(history.visibleItems[1].id)

        try pressKey("3", in: window)
        await history.waitForUserMutation()
        #expect(reactionIdentifiers(of: history) == [reactions[0].id, reactions[2].id, reactions[0].id])
        #expect(history.selectedItems.map(\.payload) == [.text("note 1")])
        // A number with no reaction in that place, and one typed with Control, do nothing.
        try pressKey("9", in: window)
        try pressKey("2", modifiers: .control, in: window)
        await history.waitForUserMutation()
        #expect(reactionIdentifiers(of: history) == [reactions[0].id, reactions[2].id, reactions[0].id])

        try pressKey("z", modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(reactionIdentifiers(of: history) == [reactions[0].id, reactions[0].id, reactions[0].id])
        try pressKey("Z", modifiers: [.command, .shift], in: window)
        await history.waitForUserMutation()
        #expect(reactionIdentifiers(of: history) == [reactions[0].id, reactions[2].id, reactions[0].id])
        #expect(try temporary.store.items() == history.items)
    }

    @Test func commandDeleteMovesTheSelectionToTheTrashDeleteAloneDoesNotAndCommandZPutsItBack() async throws {
        let (temporary, history, window) = try await historyInAWindow()
        await history.waitUntilShown()
        history.select(history.visibleItems[1].id)
        try pressKey(.delete, in: window)
        await history.waitForUserMutation()
        #expect(history.visibleItems.count == 3)
        try pressKey(.delete, modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(history.visibleItems.map(\.payload) == [.text("note 2"), .text("note 0")])
        #expect(history.selectedItems.map(\.payload) == [.text("note 0")])
        #expect(try temporary.store.items() == history.items)
        // Command-Z puts it back where it was, selected.
        try pressKey("z", modifiers: .command, in: window)
        await history.waitForUserMutation()
        #expect(history.visibleItems.map(\.payload) == [.text("note 2"), .text("note 1"), .text("note 0")])
        #expect(history.selectedItems.map(\.payload) == [.text("note 1")])
        try pressKey("Z", modifiers: [.command, .shift], in: window)
        await history.waitForUserMutation()
        #expect(history.visibleItems.map(\.payload) == [.text("note 2"), .text("note 0")])
        #expect(try temporary.store.items() == history.items)
    }

    /// A view's drawing, written to `LIKE_BUTTON_RENDER_DIRECTORY` when that is set.
    private func render(_ view: NSView, named name: String) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        return bitmap
    }

    /// Drawn on its own, as the rendering tests draw it: inside the split view the
    /// sidebar is on a translucent material, which a drawing without a screen leaves blank.
    @Test func theReactionADragIsOverIsMarkedUntilTheDragLeaves() async throws {
        let (temporary, history) = try historyOfNotes()
        await history.waitUntilShown()
        let size = NSSize(width: 220, height: 480)
        let hosting = NSHostingView(rootView: HistorySidebar(history: history).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        let view = try dropDestinations(in: window)[2]
        let destination: any NSDraggingDestination = view
        let frame = view.convert(view.bounds, to: nil)
        let before = try render(hosting, named: "history-drop-before")

        let pasteboard = temporaryPasteboard([
            (NSPasteboard.PasteboardType(History.draggedItemsType.identifier), history.draggedItemsData(startingAt: history.visibleItems[0])),
        ])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(pasteboard: pasteboard, location: NSPoint(x: frame.midX, y: frame.midY), window: window)
        _ = destination.draggingEntered?(drag)
        try await Task.sleep(for: .milliseconds(200))
        let over = try render(hosting, named: "history-drop-over")
        destination.draggingExited?(drag)
        try await Task.sleep(for: .milliseconds(200))
        let after = try render(hosting, named: "history-drop-after")

        /// How many pixels differ between two drawings, in the row's band or outside it.
        func difference(_ one: NSBitmapImageRep, _ other: NSBitmapImageRep, inTheRow: Bool) -> Int {
            let scale = CGFloat(one.pixelsHigh) / size.height
            // A bitmap's rows run from the top; the window's points from the bottom.
            let band = Int((size.height - frame.maxY - 6) * scale)..<Int((size.height - frame.minY + 6) * scale)
            var count = 0
            for y in 0..<one.pixelsHigh where band.contains(y) == inTheRow {
                for x in 0..<one.pixelsWide where one.colorAt(x: x, y: y) != other.colorAt(x: x, y: y) { count += 1 }
            }
            return count
        }
        #expect(difference(before, over, inTheRow: true) > 100, "the row under a drag is marked")
        #expect(difference(before, over, inTheRow: false) == 0, "and no other row")
        #expect(difference(before, after, inTheRow: true) == 0, "until the drag has left")
        #expect(try temporary.store.items().count == 3)
    }

    @Test func optimisticMoveRemoveAndUndoPreserveStoreParitySizesAndNotifyReconciliation() async throws {
        let temporary = try TemporaryStore()
        for index in 0..<3 {
            try temporary.store.save(
                Capture(content: .text("note \(index)")), reaction: reactions[0], method: .clipboard,
                date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        let initial = temporary.store.snapshot(preparing: false, digestingContent: true)
        let session = StoreSession(store: temporary.store, indexing: NoOpStoreIndexer())
        let catalog = ReactionCatalog(session: session, settings: temporary.settings, contextPacks: NoOpContextPackProvider())
        let history = History(session: session, catalog: catalog, snapshot: initial, features: ProFeatures(capabilities: .openSource))
        await history.waitUntilShown()
        // Only the readings the history asks for, counted as they are shown.
        session.pauseWatcher()
        @MainActor final class Count { var value = 0 }
        let readings = Count()
        session.start(for: history, catalog: catalog, scan: nil, onLoad: { _ in readings.value += 1 })
        await history.waitUntilShown()
        var reconciliationRequests: Int { readings.value - 1 }

        let target = history.visibleItems[1]
        let originalSize = try #require(history.byteCount(of: target))
        try await history.move([target], to: reactions[2].id)
        await history.waitUntilShown()
        #expect(reconciliationRequests == 1)
        #expect(try temporary.store.items() == history.items)
        let movedItem = try #require(history.items.first { $0.reactionIdentifier == reactions[2].id })
        #expect(history.byteCount(of: movedItem) == originalSize)

        try await history.remove([movedItem])
        await history.waitUntilShown()
        #expect(reconciliationRequests == 2)
        #expect(try temporary.store.items() == history.items)
        #expect(history.items.count == 2)

        try await history.undo()
        await history.waitUntilShown()
        #expect(reconciliationRequests == 3)
        #expect(try temporary.store.items() == history.items)
        let restoredItem = try #require(history.items.first { $0.reactionIdentifier == reactions[2].id })
        #expect(history.byteCount(of: restoredItem) == originalSize)

        try await history.undo()
        await history.waitUntilShown()
        #expect(reconciliationRequests == 4)
        #expect(try temporary.store.items() == history.items)
        #expect(history.items.allSatisfy { $0.reactionIdentifier == reactions[0].id })

        try await history.redo()
        await history.waitUntilShown()
        #expect(reconciliationRequests == 5)
        #expect(try temporary.store.items() == history.items)
    }
}
