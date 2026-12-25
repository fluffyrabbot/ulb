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

    @Test func inspectorAndHistoryWireDirectlyToCoreCoverageTypes() async throws {
        #expect(ItemInspectorView.coverageNoticeText(for: EnrichmentCoverage(pagesTotal: 10, pagesInspected: 10)) == nil)
        #expect(
            ItemInspectorView.coverageNoticeText(for: EnrichmentCoverage(pagesTotal: 80, pagesInspected: 40, truncatedByPageLimit: true))
                == "Indexed first 40 of 80 pages — later pages weren’t searched."
        )
        #expect(
            ItemInspectorView.coverageNoticeText(for: EnrichmentCoverage(truncatedByPageLimit: true))
                == "Indexed up to the page limit — later pages weren’t searched."
        )

        #expect(HistoryContent.searchCoverageNote(for: .complete) == nil)
        #expect(
            HistoryContent.searchCoverageNote(for: SearchCoverageSummary(cloudOnlyItemCount: 1, truncatedPDFItemCount: 2, isIndexingInProgress: true))
                == "Search may be incomplete — 1 cloud-only item isn’t downloaded locally, 2 PDFs were only partially indexed, and indexing is still in progress."
        )

        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let reaction = try #require(temporary.store.reactions().first)
        let saved = try temporary.store.save(Capture(content: .text("pdf")), reaction: reaction, method: .drop)
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let expectedCoverage = EnrichmentCoverage(pagesTotal: 120, pagesInspected: 50, truncatedByPageLimit: true)
        let reader = CoverageStubReader(coverageByID: [saved.id: expectedCoverage])
        let capabilities = ProCapabilities(enrichment: reader)
        let session = StoreSession(store: temporary.store, indexing: capabilities.indexing)
        let catalog = ReactionCatalog(session: session, settings: temporary.settings, contextPacks: capabilities.contextPacks)
        let snapshot = StoreSnapshot(reactions: [reaction], groups: [], items: [saved])
        let history = History(
            session: session,
            catalog: catalog,
            preferences: preferences,
            settings: temporary.settings,
            snapshot: snapshot,
            features: ProFeatures(capabilities: capabilities)
        )
        await history.waitUntilShown()
        let detail = await history.loadEnrichment(for: saved.id)
        #expect(detail.coverage == expectedCoverage)
    }
}

private struct CoverageStubReader: EnrichmentReading {
    let coverageByID: [ItemID: EnrichmentCoverage]

    func ocrText(for itemID: ItemID) -> String? { nil }
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
    func coverage(for itemID: ItemID) -> EnrichmentCoverage? { coverageByID[itemID] }
}
