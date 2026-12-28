import Foundation
import Testing
import LikeButtonCore

@Suite struct ProCapabilitiesTests {
    @Test func semanticCapabilityDefaultsAndCustomInjection() {
        struct AvailableScorer: SemanticScoring {
            let isAvailable = true
        }

        let itemID = ItemID("like/sample.txt")
        for scorer in [NoOpSemanticScorer(), ProCapabilities.openSource.semantic] as [any SemanticScoring] {
            #expect(!scorer.isAvailable)
            #expect(scorer.semanticScores(for: "sample", limit: 10).isEmpty)
            #expect(scorer.relatedItems(to: itemID, limit: 10).isEmpty)
            #expect(scorer.nearDuplicateClusters(maximumDistance: 6).isEmpty)
        }
        let custom = ProCapabilities(semantic: AvailableScorer())
        #expect(custom.semantic.isAvailable)
        #expect(custom.semantic.semanticScores(for: "sample", limit: 10).isEmpty)
        #expect(RelatedItemReason.allCases.map(\.rawValue) == ["semantic", "visual", "near_duplicate"])
        #expect(MatchField.semantic.rawValue == "semantic")
    }

    @Test func fileAvailabilityPublicAPIWorksOnRegularFilesAndCloudPlaceholders() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "FileAvailabilityPublicTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let file = tempDir.appending(path: "note.txt")
        try Data("hello".utf8).write(to: file)

        #expect(!FileAvailability.hasDatalessFlag(file))
        #expect(!FileAvailability.isDataless(file))
        #expect(!FileAvailability.isUbiquitous(file))
        #expect(!FileAvailability.hasCloudPlaceholder(for: file))
        FileAvailability.requestDownloadIfUbiquitous(file)

        let placeholder = FileAvailability.cloudPlaceholderURL(for: file)
        #expect(placeholder.lastPathComponent == ".note.txt.icloud")
        try Data("placeholder".utf8).write(to: placeholder)
        #expect(FileAvailability.hasCloudPlaceholder(for: file))
    }

    @Test func ed25519PublicKeyValidationRejectsPlaceholdersAndInvalidLengths() {
        let valid32 = Data(repeating: 0xAB, count: 32).base64EncodedString()
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64(valid32) == valid32)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64("  \(valid32)\n") == valid32)

        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64(nil) == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64("") == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64("   \t\n") == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64("$(ULB_PUBLIC_KEY)") == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64("abc$(FOO)def") == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64("not-valid-base64!") == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64(Data(repeating: 1, count: 31).base64EncodedString()) == nil)
        #expect(Ed25519PublicKeyValidation.validPublicKeyBase64(Data(repeating: 1, count: 33).base64EncodedString()) == nil)
    }

    @Test func proCapabilitiesAndContextKeepSourceCompatibilityAndProvideNoOpDefaults() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "ProContextTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let storeDir = tempDir.appending(path: "store", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let twoArgContext = ProContext(supportDirectory: tempDir, storeDirectory: { storeDir })
        #expect(!twoArgContext.isLinkIndexingEnabled())

        let threeArgContext = ProContext(
            supportDirectory: tempDir,
            storeDirectory: { storeDir },
            isLinkIndexingEnabled: { true }
        )
        #expect(threeArgContext.isLinkIndexingEnabled())

        let legacyCapabilities = ProCapabilities(
            enrichment: NoOpEnrichmentReader(),
            indexing: NoOpStoreIndexer(),
            license: NoOpLicenseProvider()
        )
        #expect(!legacyCapabilities.markdownExport.isAvailable)
        #expect(!legacyCapabilities.semantic.isAvailable)

        let openSource = ProCapabilities.openSource
        let sampleID = ItemID(rawValue: "❤️ Love/sample.webloc")
        #expect(openSource.enrichment.ocrText(for: sampleID) == nil)
        #expect(openSource.enrichment.linkText(for: sampleID) == nil)
        #expect(openSource.enrichment.matchingItemIDs(forWords: ["swift"], stage: .ocr).isEmpty)
        #expect(openSource.enrichment.matchingItemIDs(forWords: ["swift"], stage: .linkMarkdown).isEmpty)
        let bulk = openSource.enrichment.bulkTexts(for: [sampleID])
        #expect(bulk[sampleID]?.ocrText == nil)
        #expect(bulk[sampleID]?.linkText == nil)

        #expect(!openSource.license.isConfigured)
        #expect(openSource.license.status == .openSource)
        #expect(throws: ProCapabilityError.unconfigured) {
            try openSource.license.preview(key: "test")
        }
        #expect(throws: ProCapabilityError.unconfigured) {
            try openSource.license.activate(key: "test")
        }
        try openSource.license.deactivate()
        let licenseToken = openSource.license.addStatusObserver { _ in }
        openSource.license.removeStatusObserver(licenseToken)

        await openSource.indexing.refreshPolicy()
        #expect(await openSource.indexing.currentStatus == .idle)
        let indexToken = openSource.indexing.addStatusObserver { _ in }
        openSource.indexing.removeStatusObserver(indexToken)

        let store = ItemStore(rootDirectory: storeDir)
        let snapshot = StoreSnapshot(reactions: [], groups: [], items: [])
        #expect(throws: ProCapabilityError.unconfigured) {
            try openSource.markdownExport.exportVault(
                snapshot: snapshot,
                store: store,
                enrichment: openSource.enrichment,
                semantic: openSource.semantic,
                to: tempDir,
                options: MarkdownExportOptions(mediaMode: .none)
            )
        }
        #expect(IndexedTextStage.ocr.rawValue == "ocr")
        #expect(IndexedTextStage.linkMarkdown.rawValue == "link_markdown")
        #expect(MatchField.linkText.rawValue == "linkText")

        let report = MarkdownExportReport(writtenCount: 3, mediaCopiedCount: 1, destinationDirectory: tempDir)
        #expect(report.writtenCount == 3)
        #expect(report.mediaCopiedCount == 1)

        #expect(!openSource.contextPacks.isAvailable)
        #expect(openSource.contextPacks.contextPacks().isEmpty)
        #expect(openSource.contextPacks.contextPack(named: "eng") == nil)
        #expect(openSource.contextPacks.contextPack(id: UUID()) == nil)
        #expect(throws: ProCapabilityError.unconfigured) {
            try openSource.contextPacks.saveContextPacks([])
        }
        #expect(openSource.contextPacks.warmServerConfiguration() == .disabled)
        #expect(openSource.contextPacks.verifyBearerToken("tok") == nil)
        #expect(openSource.contextPacks.namedVaults().isEmpty)
        openSource.contextPacks.recordAuditEntry(MCPAuditEntry(
            transport: "stdio",
            packName: nil,
            method: "tools/call",
            target: "items",
            storePath: storeDir.path
        ))
    }

    @Test func searchCoverageContractDefaultsAndAggregation() {
        struct StubEnrichment: EnrichmentReading {
            let coverages: [ItemID: EnrichmentCoverage]
            let indexStatus: StoreIndexStatus?
            func ocrText(for itemID: ItemID) -> String? { nil }
            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
            func coverage(for itemID: ItemID) -> EnrichmentCoverage? { coverages[itemID] }
        }

        let id1 = ItemID("like/a.pdf")
        let id2 = ItemID("like/b.pdf")
        let id3 = ItemID("like/outside.pdf")
        let item1 = Item(
            id: id1,
            reactionIdentifier: Reaction.standard[0].id,
            payload: .file(fileName: "a.pdf"),
            provenance: Provenance(method: nil),
            captureDate: Date()
        )
        let item2 = Item(
            id: id2,
            reactionIdentifier: Reaction.standard[0].id,
            payload: .file(fileName: "b.pdf"),
            provenance: Provenance(method: nil),
            captureDate: Date()
        )
        let snapshot = StoreSnapshot(
            reactions: [Reaction.standard[0]],
            groups: [],
            items: [item1, item2],
            datalessItems: [id1, id3]
        )

        #expect(!SearchCoverageSummary.complete.hasGaps)
        #expect(NoOpEnrichmentReader().coverage(for: id1) == nil)
        #expect(NoOpEnrichmentReader().coverageByItemID(for: [id1]).isEmpty)
        #expect(NoOpEnrichmentReader().indexStatus == nil)
        #expect(StoreIndexStatus.idle.truncatedPDFItemCount == 0)

        let completeCoverage = EnrichmentCoverage(pagesTotal: 4, pagesInspected: 4)
        let partialCoverage = EnrichmentCoverage(pagesTotal: 10, pagesInspected: 5)
        let cappedCoverage = EnrichmentCoverage(pagesTotal: nil, pagesInspected: 20, truncatedByPageLimit: true)
        #expect(!completeCoverage.isTruncated)
        #expect(partialCoverage.isTruncated)
        #expect(cappedCoverage.isTruncated)

        let enrichment = StubEnrichment(
            coverages: [id1: completeCoverage, id2: partialCoverage, id3: cappedCoverage],
            indexStatus: StoreIndexStatus(isIndexing: true, pendingOCRCount: 2, pendingLinkCount: 1, truncatedPDFItemCount: 3)
        )
        let scoped = SearchCoverageSummary.make(snapshot: snapshot, enrichment: enrichment, indexStatus: nil)
        #expect(scoped.cloudOnlyItemCount == 1)
        #expect(scoped.truncatedPDFItemCount == 1)
        #expect(scoped.unindexedItemCount == 0)
        #expect(!scoped.isIndexingInProgress)
        #expect(scoped.hasGaps)

        let unscoped = SearchCoverageSummary.make(snapshot: snapshot, enrichment: enrichment, indexStatus: enrichment.indexStatus)
        #expect(unscoped.cloudOnlyItemCount == 1)
        #expect(unscoped.truncatedPDFItemCount == 3)
        #expect(unscoped.unindexedItemCount == 3)
        #expect(unscoped.isIndexingInProgress)
        #expect(unscoped.hasGaps)
    }
}
