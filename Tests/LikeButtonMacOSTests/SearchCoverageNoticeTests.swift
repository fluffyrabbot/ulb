// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct SearchCoverageNoticeTests {
    @Test func searchCoverageNoteStaysSilentWhenSearchIsComplete() {
        #expect(HistoryContent.searchCoverageNote(cloudOnlyItemCount: 0, truncatedPDFItemCount: 0, isIndexing: false) == nil)
    }

    @Test func searchCoverageNoteReportsSingleAndCombinedGapsCalmly() {
        #expect(
            HistoryContent.searchCoverageNote(cloudOnlyItemCount: 1, truncatedPDFItemCount: 0, isIndexing: false)
                == "Search may be incomplete — 1 cloud-only item isn’t downloaded locally."
        )
        #expect(
            HistoryContent.searchCoverageNote(cloudOnlyItemCount: 3, truncatedPDFItemCount: 0, isIndexing: false)
                == "Search may be incomplete — 3 cloud-only items aren’t downloaded locally."
        )
        #expect(
            HistoryContent.searchCoverageNote(cloudOnlyItemCount: 0, truncatedPDFItemCount: 2, isIndexing: false)
                == "Search may be incomplete — 2 PDFs were only partially indexed."
        )
        #expect(
            HistoryContent.searchCoverageNote(cloudOnlyItemCount: 2, truncatedPDFItemCount: 1, isIndexing: true)
                == "Search may be incomplete — 2 cloud-only items aren’t downloaded locally, 1 PDF was only partially indexed, and indexing is still in progress."
        )
    }

    @Test func historyContentsReportsCloudOnlyItemCountFromSnapshot() throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let reaction = try #require(temporary.store.reactions().first)
        let saved = try temporary.store.save(Capture(content: .text("hello")), reaction: reaction, method: .drop)
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let contents = HistoryContents(store: temporary.store, catalog: catalog)
        #expect(contents.cloudOnlyItemCount == 0)

        let snapshot = StoreSnapshot(
            reactions: [reaction],
            groups: [],
            items: [saved],
            datalessItems: [saved.id]
        )
        let index = HistoryIndex(items: [saved], externalReactionIDs: [])
        contents.apply(snapshot, index: index)
        #expect(contents.cloudOnlyItemCount == 1)

        contents.applying(removedIDs: [saved.id], addedItems: [])
        #expect(contents.cloudOnlyItemCount == 0)
    }
}
