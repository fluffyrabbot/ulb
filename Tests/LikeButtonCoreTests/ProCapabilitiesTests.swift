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
                to: tempDir,
                copyMedia: false
            )
        }
        #expect(IndexedTextStage.ocr.rawValue == "ocr")
        #expect(IndexedTextStage.linkMarkdown.rawValue == "link_markdown")
        #expect(MatchField.linkText.rawValue == "linkText")

        let report = MarkdownExportReport(writtenCount: 3, mediaCopiedCount: 1, destinationDirectory: tempDir)
        #expect(report.writtenCount == 3)
        #expect(report.mediaCopiedCount == 1)
    }
}
