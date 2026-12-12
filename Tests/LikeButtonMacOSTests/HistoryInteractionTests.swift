import AppKit
import Observation
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

@MainActor
@Suite struct HistoryInteractionTests {
    @Test(.timeLimit(.minutes(2)))
    func submittingAndClearingBypassTheDelayAndOlderDraftsCannotWin() async throws {
        let temporary = try TemporaryStore()
        let reaction = try #require(temporary.store.reactions().first)
        let first = try temporary.store.save(Capture(content: .text("Orchard notes")), reaction: reaction, method: .drop)
        let second = try temporary.store.save(Capture(content: .text("Harbor views")), reaction: reaction, method: .drop)
        let history = History(store: temporary.store, catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings))
        await history.waitUntilShown()
        history.editSearch("Orchard")
        history.editSearch("Harbor")
        #expect(history.searchText.isEmpty)
        history.submitSearch()
        #expect(history.searchText == "Harbor")
        await history.waitForQuery()
        #expect(history.visibleItemIDs == [second.id])
        history.editSearch("Orchard")
        history.editSearch("")
        #expect(history.searchText.isEmpty)
        await history.waitForQuery()
        #expect(Set(history.visibleItemIDs) == [first.id, second.id])

        // Wait for the first committed edit. A busy main actor can delay both
        // the debounce and a timer polling it, even after the timer expires.
        let commits = AsyncStream<Void> { continuation in
            withObservationTracking { _ = history.searchText } onChange: {
                continuation.yield()
                continuation.finish()
            }
        }
        history.editSearch("wrong")
        history.editSearch("Orchard")
        var iterator = commits.makeAsyncIterator()
        let committed: Void? = await iterator.next()
        try #require(committed != nil)
        #expect(history.searchDraft == "Orchard")
        #expect(history.searchText == "Orchard")
        await history.waitForQuery()
        #expect(history.visibleItemIDs == [first.id])
        history.editSearch("wrong")
        history.searchText = "Harbor"
        try await Task.sleep(for: .milliseconds(120))
        await history.waitForQuery()
        #expect(history.searchDraft == "Harbor")
        #expect(history.visibleItemIDs == [second.id])
    }

    @Test func anUncommittedDraftNeverFiltersAnotherArchive() async throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }
        let reaction = try #require(second.store.reactions().first)
        let item = try second.store.save(Capture(content: .text("New archive")), reaction: reaction, method: .drop)
        let parts = ApplicationParts(storeDirectory: first.store.rootDirectory, settings: first.settings, preferences: preferences)
        defer { parts.stop() }
        let history = parts.history
        await history.waitUntilShown()
        history.editSearch("left behind")
        #expect(history.searchText.isEmpty)
        parts.switchStore(to: second.store.rootDirectory)
        #expect(history.searchDraft.isEmpty)
        try await Task.sleep(for: .milliseconds(120))
        await history.waitUntilShown()
        #expect(history.searchText.isEmpty)
        #expect(history.visibleItemIDs == [item.id])
    }

    @Test func aBrowserSaveDuringSearchAppearsOnceAndDoesNotDisplaceTheSelection() async throws {
        let temporary = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }
        let reaction = try #require(temporary.store.reactions().first)
        let original = try temporary.store.save(Capture(content: .text("Harbor example")), reaction: reaction, method: .drop)
        let parts = ApplicationParts(storeDirectory: temporary.store.rootDirectory, settings: temporary.settings, preferences: preferences)
        defer { parts.stop() }
        let history = parts.history
        await history.waitUntilShown()
        history.select(original.id)
        history.isInspecting = true
        history.editSearch("not a match")
        history.submitSearch()
        let added = try parts.store.save(Capture(content: .text("Harbor arrival")), reaction: reaction, method: .browserExtension)
        let announcement = NativeMessagingHost.Announcement(
            reactionIdentifier: reaction.id,
            storePath: NativeMessagingHost.storePath(of: parts.store.rootDirectory)
        )
        parts.itemsDidChangeElsewhere(announcement)
        history.editSearch("Harbor")
        parts.itemsDidChangeElsewhere(announcement)
        history.submitSearch()
        await history.waitUntilShown()
        #expect(history.visibleItemIDs.count == 2)
        #expect(Set(history.visibleItemIDs) == [original.id, added.id])
        #expect(history.selection == [original.id])

        for layout in [HistoryLayout.list, .grid] {
            let previous = history.displayedLayout
            history.layout = layout
            #expect(history.displayedLayout == previous)
            history.grouping = .site
            await history.waitForQuery()
            #expect(history.displayedLayout == layout)
            #expect(history.displayedGrouping == .site)
            #expect(history.visibleGroups.isEmpty == (layout == .list))
            #expect(history.selectedItems.map(\.id) == [original.id])
            #expect(history.isInspecting)
        }
        history.beginReview()
        #expect(history.reviewedItem?.id == original.id)
        history.endReview()
        #expect(history.selection == [original.id])
    }
}
