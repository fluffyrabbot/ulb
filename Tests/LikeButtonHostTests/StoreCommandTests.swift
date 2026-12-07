import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost

@Suite struct StoreCommandTests {
    @Test func shareStorageMakesDuplicatesShareAndSaysWhatItDid() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let clip = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var saved: [Item] = []
        for (number, reaction) in Reaction.standard.prefix(2).enumerated() {
            let folder = temporary.directory.appending(path: "source-\(number)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "clip.mp4")
            try clip.write(to: file)
            saved.append(try store.save(Capture(content: .file(file)), reaction: reaction, method: .drop, date: date))
        }
        #expect(StoreCommand.isNamed(in: ["like-button-host", "share-storage"]))

        let rootDirectory = store.rootDirectory
        let errorOutput = Pipe()
        let status = StoreCommand.run(
            arguments: ["like-button-host", "share-storage", "--store", rootDirectory.path(percentEncoded: false)],
            storeDirectory: { (rootDirectory, false) },
            input: Pipe().fileHandleForReading,
            output: Pipe().fileHandleForWriting,
            errorOutput: errorOutput.fileHandleForWriting
        )
        try errorOutput.fileHandleForWriting.close()
        let said = String(decoding: try errorOutput.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)

        #expect(try saved.map { try Data(contentsOf: store.fileURL(of: $0)) } == [clip, clip])
        #if canImport(Darwin)
        #expect(status == 0)
        #expect(said.hasPrefix("1 file in "))
        #expect(said.contains("\(clip.count) bytes are no longer kept twice."))
        #else
        // A file system that cannot share storage is said to be one, and nothing is changed.
        #expect(status == 0 ? said.hasPrefix("1 file in ") : said.contains("cannot share storage"))
        #endif
    }

    @Test func explicitStoreDirectoryExtractsStoreFlagAcrossMultiOptionInvocations() {
        for command in ["search", "related", "ocr", "transcript", "export-markdown"] {
            #expect(StoreCommand.isNamed(in: ["like-button-host", command]))
        }

        let extracted = StoreCommand.explicitStoreDirectory(in: [
            "like-button-host", "search", "swift", "--semantic", "--color", "#2563EB", "--scene", "ocean",
            "--aspect", "landscape", "--min-width", "1920", "--site", "example.com", "--store", "/tmp/custom-vault", "--limit", "5",
        ])
        #expect(extracted == URL(fileURLWithPath: "/tmp/custom-vault", isDirectory: true))

        // Ignores `--store` when it appears as the value of another flag or after `--`.
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "search", "--site", "--store", "needle"]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "search", "--scene", "--store", "needle"]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "search", "--", "--store", "/tmp/nope"]) == nil)
    }

    @Test func searchCommandSupportsVisualFilterFlagsAndEnforcesV2Gating() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let wideBlue = try store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, 1]), typeIdentifier: "public.png"), title: "Blue Bridge"),
            reaction: like, method: .drop, date: date
        )
        let tallRed = try store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47, 2]), typeIdentifier: "public.png"), title: "Red Poster"),
            reaction: like, method: .drop, date: date.addingTimeInterval(30)
        )

        let metadata: [ItemID: VisualMetadata] = [
            wideBlue.id: VisualMetadata(
                pixelWidth: 2560, pixelHeight: 1440,
                dominantColors: [try #require(ColorSwatch.fromHex("#2563EB", coverage: 0.75))],
                sceneLabels: ["bridge", "architecture"]
            ),
            tallRed.id: VisualMetadata(
                pixelWidth: 900, pixelHeight: 1600,
                dominantColors: [try #require(ColorSwatch.fromHex("#DC2626", coverage: 0.8))],
                sceneLabels: ["poster"]
            ),
        ]

        // v1 Pro key (semantic available, visual intelligence NOT unlocked) must reject visual flags cleanly.
        let v1Capabilities = ProCapabilities(
            semantic: StubCLISemanticScorer(
                isAvailable: true,
                isVisualIntelligenceAvailable: false,
                visualMetadataByID: metadata
            )
        )
        let v1Denied = try runCommand(
            ["like-button-host", "search", "--color", "#2563EB", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v1Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(v1Denied.status == 1)
        #expect(v1Denied.stderr.contains("Pro v2"))

        // v2 Pro key filters accurately by color, scene, aspect ratio, and pixel dimensions without requiring --semantic.
        let v2Capabilities = ProCapabilities(
            semantic: StubCLISemanticScorer(
                isAvailable: true,
                isVisualIntelligenceAvailable: true,
                visualMetadataByID: metadata
            )
        )
        let filtered = try runCommand(
            [
                "like-button-host", "search",
                "--color", "#3B82F6",
                "--scene", "architecture",
                "--aspect", "landscape",
                "--min-width", "1920",
                "--min-height", "1080",
                "--store", store.rootDirectory.path(percentEncoded: false),
            ],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(filtered.status == 0)
        let lines = filtered.stdout.split(separator: "\n").map(String.init)
        #expect(lines.count == 1)
        let hit = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(hit["id"] as? String == wideBlue.id.rawValue)

        // Malformed visual flag values exit with usage code 64.
        let badColor = try runCommand(
            ["like-button-host", "search", "--color", "blue", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(badColor.status == 64)

        let badAspect = try runCommand(
            ["like-button-host", "search", "--aspect", "panoramic", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(badAspect.status == 64)

        let badWidth = try runCommand(
            ["like-button-host", "search", "--min-width", "0", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(badWidth.status == 64)
    }

    @Test func transcriptCommandSupportsPlainTimestampsAndV2Gating() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let ytItem = try store.save(
            Capture(
                content: .link(try #require(URL(string: "https://www.youtube.com/watch?v=abcdefghijk"))),
                title: "Architecture Deep Dive"
            ),
            reaction: like, method: .browserExtension, date: date
        )
        let cues = [
            TranscriptCue(startSeconds: 0, text: "Introduction", source: .youtubeChapter),
            TranscriptCue(startSeconds: 75, endSeconds: 84, text: "SQLite WAL snapshots stay lock-free.", source: .youtubeCaption),
        ]

        // v1 / open-source builds must reject transcript command cleanly.
        let v1Capabilities = ProCapabilities(
            enrichment: StubCLIEnrichmentReader(
                isMediaTranscriptionAvailable: false,
                transcriptByID: [ytItem.id: "SQLite WAL snapshots"],
                cuesByID: [ytItem.id: cues]
            )
        )
        let denied = try runCommand(
            ["like-button-host", "transcript", ytItem.id.rawValue, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v1Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(denied.status == 1)
        #expect(denied.stderr.contains("Pro v2"))

        // v2 build outputs plain text and timestamped cues accurately.
        let v2Capabilities = ProCapabilities(
            enrichment: StubCLIEnrichmentReader(
                isMediaTranscriptionAvailable: true,
                transcriptByID: [ytItem.id: "[01:15] SQLite WAL snapshots stay lock-free."],
                cuesByID: [ytItem.id: cues]
            )
        )
        let plain = try runCommand(
            ["like-button-host", "transcript", ytItem.id.rawValue, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(plain.status == 0)
        #expect(plain.stdout.contains("SQLite WAL snapshots stay lock-free."))

        let timestamped = try runCommand(
            ["like-button-host", "transcript", ytItem.id.rawValue, "--timestamps", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(timestamped.status == 0)
        #expect(timestamped.stdout.contains("[00:00] [Chapter] Introduction"))
        #expect(timestamped.stdout.contains("[01:15] [Caption] SQLite WAL snapshots stay lock-free."))
    }

    @Test func searchCommandSupportsLexicalEnrichmentFiltersMarkdownAndProSemanticGating() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let productItem = try store.save(
            Capture(
                content: .link(URL(string: "https://shop.example.com/item/42")!),
                sourceURL: URL(string: "https://shop.example.com/item/42")!,
                title: "Mechanical Keyboard",
                product: ProductSnapshot(price: "$49.00", currency: "USD", brand: "KeyWorks")
            ),
            reaction: love,
            method: .browserExtension,
            date: baseDate
        )
        let imageItem = try store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png"), title: "Architecture Diagram"),
            reaction: like,
            method: .drop,
            date: baseDate.addingTimeInterval(60)
        )
        let docLink = try store.save(
            Capture(
                content: .link(URL(string: "https://docs.example.com/spec")!),
                sourceURL: URL(string: "https://docs.example.com/spec")!,
                title: "Durable Spec"
            ),
            reaction: like,
            method: .browserExtension,
            date: baseDate.addingTimeInterval(90)
        )
        let snapshotItem = try store.saveOfflineSnapshot(
            markdown: "# Durable Spec\n\nOffline copy body",
            for: docLink,
            date: baseDate.addingTimeInterval(120)
        )

        let enrichment = StubCLIEnrichmentReader(ocrByID: [imageItem.id: "Distributed consensus state machine"])
        let semantic = StubCLISemanticScorer(
            isAvailable: true,
            scoresByQuery: ["raft protocol": [SemanticScore(itemID: imageItem.id, similarity: 0.91)]]
        )
        let proCapabilities = ProCapabilities(enrichment: enrichment, semantic: semantic)

        // 1. OCR-backed lexical JSONL search.
        let ocrResult = try runCommand(
            ["like-button-host", "search", "consensus", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(ocrResult.status == 0)
        let ocrLines = ocrResult.stdout.split(separator: "\n").map(String.init)
        #expect(ocrLines.count == 1)
        let ocrJSON = try #require(try JSONSerialization.jsonObject(with: Data(ocrLines[0].utf8)) as? [String: Any])
        #expect(ocrJSON["id"] as? String == imageItem.id.rawValue)
        #expect((ocrJSON["matchedFields"] as? [String])?.contains("ocr") == true)
        #expect((ocrJSON["snippet"] as? String)?.contains("consensus") == true)

        // 2. Structured product & max-price filter.
        let underBudget = try runCommand(
            ["like-button-host", "search", "--products", "--max-price", "60", "--reaction", "Love", "--markdown", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(underBudget.status == 0)
        #expect(underBudget.stdout.contains("Mechanical Keyboard"))
        #expect(underBudget.stdout.contains("https://shop.example.com/item/42"))

        let overBudget = try runCommand(
            ["like-button-host", "search", "--products", "--max-price", "20", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(overBudget.status == 0)
        #expect(overBudget.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // 3. Offline snapshots filter.
        let snapshotsResult = try runCommand(
            ["like-button-host", "search", "--snapshots", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(snapshotsResult.status == 0)
        #expect(snapshotsResult.stdout.contains(snapshotItem.id.rawValue))
        #expect(!snapshotsResult.stdout.contains(productItem.id.rawValue))

        // 4. Semantic search gates when unavailable, succeeds when Pro semantic is active.
        let gatedSemantic = try runCommand(
            ["like-button-host", "search", "raft", "protocol", "--semantic", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gatedSemantic.status == 1)
        #expect(gatedSemantic.stderr.contains("Pro license"))

        let semanticOK = try runCommand(
            ["like-button-host", "search", "raft", "protocol", "--semantic", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(semanticOK.status == 0)
        #expect(semanticOK.stdout.contains(imageItem.id.rawValue))
        #expect(semanticOK.stdout.contains("relevanceScore"))

        let emptySemantic = try runCommand(
            ["like-button-host", "search", "--semantic", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(emptySemantic.status == 64)
    }

    @Test func relatedAndOCRCommandsResolveByItemIDAndUUIDAndGateUnlicensed() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let source = try store.save(
            Capture(content: .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png"), title: "Source Shot"),
            reaction: like,
            method: .drop,
            date: date
        )
        let neighbor = try store.save(
            Capture(content: .text("Companion notes"), title: "Companion"),
            reaction: like,
            method: .clipboard,
            date: date.addingTimeInterval(30)
        )
        let sourceUUID = try #require(store.itemUUID(of: source))

        let proCapabilities = ProCapabilities(
            enrichment: StubCLIEnrichmentReader(ocrByID: [source.id: "Recognized Vision text"]),
            semantic: StubCLISemanticScorer(
                isAvailable: true,
                relatedByID: [source.id: [RelatedItemMatch(itemID: neighbor.id, score: 0.88, reason: .semantic)]]
            )
        )

        // Related fails when semantic capability is unavailable.
        let gatedRelated = try runCommand(
            ["like-button-host", "related", source.id.rawValue, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gatedRelated.status == 1)

        // Related resolves by stable ulb_uuid and emits JSONL and Markdown.
        let relatedJSONL = try runCommand(
            ["like-button-host", "related", sourceUUID.uuidString, "--limit", "5", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(relatedJSONL.status == 0)
        let relatedObj = try #require(try JSONSerialization.jsonObject(with: Data(relatedJSONL.stdout.trimmingCharacters(in: .whitespacesAndNewlines).utf8)) as? [String: Any])
        #expect(relatedObj["id"] as? String == neighbor.id.rawValue)
        #expect(relatedObj["reason"] as? String == "semantic")

        let relatedMD = try runCommand(
            ["like-button-host", "related", source.id.rawValue, "--markdown", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(relatedMD.status == 0)
        #expect(relatedMD.stdout.contains("Companion"))
        #expect(relatedMD.stdout.contains("0.880"))

        // OCR resolves by item ID and UUID, and errors cleanly when absent.
        let ocrOK = try runCommand(
            ["like-button-host", "ocr", sourceUUID.uuidString, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(ocrOK.status == 0)
        #expect(ocrOK.stdout == "Recognized Vision text\n")

        let ocrMissing = try runCommand(
            ["like-button-host", "ocr", neighbor.id.rawValue, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(ocrMissing.status == 1)
        #expect(ocrMissing.stderr.contains("No OCR text"))
    }

    @Test func exportMarkdownCommandForwardsOptionsSupportsJSONAndRejectsInsideStore() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        _ = try store.save(Capture(content: .text("Export body")), reaction: like, method: .clipboard)

        let destination = temporary.directory.appending(path: "VaultOut", directoryHint: .isDirectory)

        // Fails cleanly when markdown export capability is unavailable.
        let gated = try runCommand(
            ["like-button-host", "export-markdown", destination.path(percentEncoded: false), "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gated.status == 1)
        #expect(gated.stderr.contains("Pro license"))

        let spy = SpyCLIMarkdownExporter()
        let proCapabilities = ProCapabilities(markdownExport: spy)

        // Rejects exporting inside the store root directory.
        let insideStore = store.rootDirectory.appending(path: "NestedVault", directoryHint: .isDirectory)
        let insideResult = try runCommand(
            ["like-button-host", "export-markdown", insideStore.path(percentEncoded: false), "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(insideResult.status == 1)
        #expect(spy.lastOptions == nil)

        // Forwards all flags and emits JSON report when `--json` is passed.
        let ok = try runCommand(
            [
                "like-button-host", "export-markdown", destination.path(percentEncoded: false),
                "--copy-media", "--reaction-subfolders", "--no-related", "--no-incremental",
                "--template", "{{date}} {{slug}}", "--since", "2026-01-01", "--json",
                "--store", store.rootDirectory.path(percentEncoded: false),
            ],
            capabilities: proCapabilities,
            defaultStore: store.rootDirectory
        )
        #expect(ok.status == 0)
        let captured = try #require(spy.lastOptions)
        #expect(captured.mediaMode == .copy)
        #expect(captured.preserveReactionSubfolders == true)
        #expect(captured.includeRelatedWikilinks == false)
        #expect(captured.incrementalManagedBlocks == false)
        #expect(captured.fileNameTemplate == "{{date}} {{slug}}")
        #expect(captured.since != nil)

        let decodedReport = try JSONDecoder().decode(MarkdownExportReport.self, from: Data(ok.stdout.utf8))
        #expect(decodedReport.writtenCount == 1)
        #expect(decodedReport.updatedCount == 2)
        #expect(decodedReport.skippedCount == 3)
        #expect(decodedReport.mediaClonedCount == 4)
    }

    @Test func searchEntityFiltersAndEntitiesCommandEnforceV2GateAndReturnJSON() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        let paper = try store.save(
            Capture(content: .text("See https://github.com/apple/swift and arXiv:2305.10601"), title: "Compiler Paper"),
            reaction: like, method: .clipboard
        )
        let other = try store.save(
            Capture(content: .text("Grocery list"), title: "Groceries"),
            reaction: like, method: .clipboard
        )
        let paperUUID = try #require(store.itemUUID(of: paper))

        // Open-source / v1 builds reject --entity-kind/--entity and `entities` cleanly.
        let gatedSearch = try runCommand(
            ["like-button-host", "search", "--entity-kind", "github_repo", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gatedSearch.status == 1)
        #expect(gatedSearch.stderr.contains("Pro v2"))

        let gatedEntities = try runCommand(
            ["like-button-host", "entities", paper.id.rawValue, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gatedEntities.status == 1)
        #expect(gatedEntities.stderr.contains("Pro v2"))

        // Invalid --entity-kind returns usage exit 64.
        let badKind = try runCommand(
            ["like-button-host", "search", "--entity-kind", "bogus_kind", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(badKind.status == 64)

        let summary = ItemEntitySummary(
            entities: [
                ExtractedEntity(kind: .githubRepo, value: "apple/swift"),
                ExtractedEntity(kind: .arxivID, value: "2305.10601"),
            ],
            bibliography: PDFBibliography(
                title: "Swift Concurrency",
                authors: ["Jane Doe"],
                abstract: "Structured concurrency design.",
                doi: "10.1145/12345",
                pageCount: 12
            )
        )
        let v2Capabilities = ProCapabilities(
            entities: StubCLIEntityProvider(isAvailable: true, summaryByID: [paper.id: summary])
        )

        let filtered = try runCommand(
            [
                "like-button-host", "search", "--entity-kind", "github_repo", "--entity", "apple/swift",
                "--store", store.rootDirectory.path(percentEncoded: false),
            ],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(filtered.status == 0)
        let lines = filtered.stdout.split(separator: "\n")
        #expect(lines.count == 1)
        #expect(filtered.stdout.contains(paper.id.rawValue))
        #expect(!filtered.stdout.contains(other.id.rawValue))

        // `entities` resolves by stable UUID and emits structured ItemEntitySummary JSON.
        let entityResult = try runCommand(
            ["like-button-host", "entities", paperUUID.uuidString, "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(entityResult.status == 0)
        let decoded = try JSONDecoder().decode(ItemEntitySummary.self, from: Data(entityResult.stdout.utf8))
        #expect(decoded == summary)
    }

    @Test func healthCommandEnforcesV2GateAndOutputsStructuredOverviewJSON() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        _ = try store.save(
            Capture(content: .link(try #require(URL(string: "https://example.com/article"))), title: "Article"),
            reaction: like, method: .browserExtension
        )

        let gated = try runCommand(
            ["like-button-host", "health", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gated.status == 1)
        #expect(gated.stderr.contains("Pro v2"))

        let badUsage = try runCommand(
            ["like-button-host", "health", "--bogus"],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(badUsage.status == 64)

        let v2Caps = ProCapabilities(archiveHealth: StubCLIArchiveHealthAuditor())
        let ok = try runCommand(
            ["like-button-host", "health", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: v2Caps,
            defaultStore: store.rootDirectory
        )
        #expect(ok.status == 0)
        let decoded = try JSONDecoder().decode(ArchiveHealthOverview.self, from: Data(ok.stdout.utf8))
        #expect(decoded.storage.totalItems == 1)
        #expect(decoded.cachedLinkHealth.first?.state == .dying)
    }

    @Test func digestAndRulesCommandsEnforceV2GateAndSupportDryRunApplyUndo() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let item = try store.save(
            Capture(content: .link(try #require(URL(string: "https://github.com/apple/swift"))), title: "Swift Repo"),
            reaction: like, method: .browserExtension, date: Date().addingTimeInterval(-3600)
        )

        // Open-source / v1 builds reject both digest and rules cleanly.
        let lockedDigest = try runCommand(
            ["like-button-host", "digest"],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(lockedDigest.status == 1)
        #expect(lockedDigest.stderr.contains("Pro v2"))

        let lockedRules = try runCommand(
            ["like-button-host", "rules"],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(lockedRules.status == 1)
        #expect(lockedRules.stderr.contains("Pro v2"))

        // Explicit --store extraction works across new value-taking options (--period, --undo).
        #expect(StoreCommand.explicitStoreDirectory(
            in: ["like-button-host", "digest", "--period", "monthly", "--store", store.rootDirectory.path(percentEncoded: false)]
        )?.standardizedFileURL == store.rootDirectory.standardizedFileURL)
        #expect(StoreCommand.explicitStoreDirectory(
            in: ["like-button-host", "rules", "--undo", UUID().uuidString, "--store", store.rootDirectory.path(percentEncoded: false)]
        )?.standardizedFileURL == store.rootDirectory.standardizedFileURL)

        let stub = StubCLISmartAutomator(targetReactionID: love.id, matchedItemID: item.id, sourceReactionID: like.id)
        let capabilities = ProCapabilities(automation: stub)

        // Digest outputs Markdown by default and structured JSON with --json.
        let mdDigest = try runCommand(
            ["like-button-host", "digest", "--period", "monthly"],
            capabilities: capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(mdDigest.status == 0)
        #expect(mdDigest.stdout.contains("# Monthly Archive Digest"))

        let jsonDigest = try runCommand(
            ["like-button-host", "digest", "--period", "weekly", "--json"],
            capabilities: capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(jsonDigest.status == 0)
        let decodedDigest = try JSONDecoder().decode(ArchiveDigestReport.self, from: Data(jsonDigest.stdout.utf8))
        #expect(decodedDigest.period == .weekly)
        #expect(decodedDigest.totalItems == 1)

        // Rules defaults to mandatory dry-run preview without executing mutations.
        let dryRun = try runCommand(
            ["like-button-host", "rules", "--json"],
            capabilities: capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(dryRun.status == 0)
        let decodedPreview = try JSONDecoder().decode(FilingRulePreview.self, from: Data(dryRun.stdout.utf8))
        #expect(decodedPreview.moveCount == 1)
        #expect(stub.appliedCount == 0)

        // --apply executes and emits a durable journal ID; --undo rolls it back cleanly.
        let applyRun = try runCommand(
            ["like-button-host", "rules", "--apply", "--json"],
            capabilities: capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(applyRun.status == 0)
        let execution = try JSONDecoder().decode(FilingRuleExecutionReport.self, from: Data(applyRun.stdout.utf8))
        let journalID = try #require(execution.journalEntryID)
        #expect(execution.movedCount == 1)
        #expect(stub.appliedCount == 1)

        let undoRun = try runCommand(
            ["like-button-host", "rules", "--undo", journalID.uuidString, "--json"],
            capabilities: capabilities,
            defaultStore: store.rootDirectory
        )
        #expect(undoRun.status == 0)
        let undoReport = try JSONDecoder().decode(FilingRuleUndoReport.self, from: Data(undoRun.stdout.utf8))
        #expect(undoReport.journalEntryID == journalID)
        #expect(undoReport.movedBackCount == 1)
    }

    private func runCommand(
        _ arguments: [String],
        capabilities: ProCapabilities,
        defaultStore: URL
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let status = StoreCommand.run(
            arguments: arguments,
            capabilities: capabilities,
            storeDirectory: { (defaultStore, false) },
            input: Pipe().fileHandleForReading,
            output: stdoutPipe.fileHandleForWriting,
            errorOutput: stderrPipe.fileHandleForWriting
        )
        try stdoutPipe.fileHandleForWriting.close()
        try stderrPipe.fileHandleForWriting.close()
        let stdout = String(decoding: try stdoutPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        let stderr = String(decoding: try stderrPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        return (status, stdout, stderr)
    }
}

private struct StubCLIEnrichmentReader: EnrichmentReading {
    var isMediaTranscriptionAvailable = false
    var ocrByID: [ItemID: String] = [:]
    var linkByID: [ItemID: String] = [:]
    var transcriptByID: [ItemID: String] = [:]
    var cuesByID: [ItemID: [TranscriptCue]] = [:]

    func ocrText(for itemID: ItemID) -> String? { ocrByID[itemID] }
    func linkText(for itemID: ItemID) -> String? { linkByID[itemID] }
    func transcriptText(for itemID: ItemID) -> String? { isMediaTranscriptionAvailable ? transcriptByID[itemID] : nil }
    func transcriptCues(for itemID: ItemID) -> [TranscriptCue] { isMediaTranscriptionAvailable ? (cuesByID[itemID] ?? []) : [] }

    func matchingItemIDs(forWords words: [String]) -> Set<ItemID> {
        matchingItemIDs(forWords: words, stage: .ocr)
    }

    func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<ItemID> {
        let source: [ItemID: String]
        switch stage {
        case .ocr: source = ocrByID
        case .linkMarkdown: source = linkByID
        case .transcript:
            guard isMediaTranscriptionAvailable else { return [] }
            source = transcriptByID
        }
        let foldedWords = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
        guard !foldedWords.isEmpty else { return [] }
        return Set(source.compactMap { id, text in
            let folded = SearchTextFolding.fold(text)
            return foldedWords.allSatisfy { folded.contains($0) } ? id : nil
        })
    }
}

private struct StubCLISemanticScorer: SemanticScoring {
    var isAvailable: Bool
    var isVisualIntelligenceAvailable: Bool = false
    var scoresByQuery: [String: [SemanticScore]] = [:]
    var relatedByID: [ItemID: [RelatedItemMatch]] = [:]
    var visualMetadataByID: [ItemID: VisualMetadata] = [:]

    func semanticScores(for query: String, limit: Int) -> [SemanticScore] {
        Array((scoresByQuery[query] ?? []).prefix(limit))
    }

    func relatedItems(to itemID: ItemID, limit: Int) -> [RelatedItemMatch] {
        Array((relatedByID[itemID] ?? []).prefix(limit))
    }

    func visualMetadata(for itemID: ItemID) -> VisualMetadata? {
        guard isVisualIntelligenceAvailable else { return nil }
        return visualMetadataByID[itemID]
    }

    func matchingVisualItemIDs(for filter: VisualFilter) -> Set<ItemID> {
        guard isVisualIntelligenceAvailable, !filter.isEmpty else { return [] }
        return Set(visualMetadataByID.compactMap { id, metadata in
            filter.matches(metadata) ? id : nil
        })
    }
}

private struct StubCLIArchiveHealthAuditor: ArchiveHealthAuditing {
    let isAvailable = true
    func overview(for snapshot: StoreSnapshot, in store: ItemStore) -> ArchiveHealthOverview {
        let storage = store.storageHygieneReport(snapshot: snapshot)
        let provenance = store.auditImageProvenance(snapshot: snapshot)
        let dyingRecord = snapshot.items.first.map {
            LinkHealthRecord(
                itemID: $0.id,
                url: URL(string: "https://example.com/article")!,
                state: .dying,
                httpStatusCode: 404
            )
        }
        return ArchiveHealthOverview(
            storage: storage,
            provenance: provenance,
            cachedLinkHealth: dyingRecord.map { [$0] } ?? []
        )
    }
}

private struct StubCLIEntityProvider: EntityProviding {
    var isAvailable: Bool
    var summaryByID: [ItemID: ItemEntitySummary] = [:]

    func entitySummary(for itemID: ItemID) -> ItemEntitySummary {
        guard isAvailable else { return .empty }
        return summaryByID[itemID] ?? .empty
    }

    func matchingItemIDs(for filter: EntityFilter) -> Set<ItemID> {
        guard isAvailable, !filter.isEmpty else { return [] }
        return Set(summaryByID.compactMap { id, summary in
            summary.entities.contains(where: { filter.matches($0) }) ? id : nil
        })
    }
}

private final class SpyCLIMarkdownExporter: MarkdownExporting, @unchecked Sendable {
    private let lock = NSLock()
    let isAvailable = true
    private(set) var lastOptions: MarkdownExportOptions?

    func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String? { nil }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        to destinationDirectory: URL,
        copyMedia: Bool
    ) throws -> MarkdownExportReport {
        MarkdownExportReport(writtenCount: snapshot.items.count, mediaCopiedCount: 0, destinationDirectory: destinationDirectory)
    }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        to destinationDirectory: URL,
        options: MarkdownExportOptions
    ) throws -> MarkdownExportReport {
        lock.withLock { lastOptions = options }
        return MarkdownExportReport(
            writtenCount: snapshot.items.count,
            updatedCount: 2,
            skippedCount: 3,
            mediaCopiedCount: 1,
            mediaClonedCount: 4,
            destinationDirectory: destinationDirectory
        )
    }
}

private final class StubCLISmartAutomator: SmartAutomating, @unchecked Sendable {
    let isAvailable = true
    let targetReactionID: ReactionID
    let matchedItemID: ItemID
    let sourceReactionID: ReactionID
    private let lock = NSLock()
    private var _appliedCount = 0

    var appliedCount: Int { lock.withLock { _appliedCount } }

    init(targetReactionID: ReactionID, matchedItemID: ItemID, sourceReactionID: ReactionID) {
        self.targetReactionID = targetReactionID
        self.matchedItemID = matchedItemID
        self.sourceReactionID = sourceReactionID
    }

    func filingRules() -> [FilingRule] {
        [
            FilingRule(
                name: "Move GitHub",
                condition: FilingRuleCondition(siteContains: "github.com"),
                action: .move,
                targetReactionID: targetReactionID
            )
        ]
    }

    func previewFilingRules(
        _ rules: [FilingRule],
        snapshot: StoreSnapshot,
        in store: ItemStore,
        enrichment: any EnrichmentReading,
        entities: any EntityProviding
    ) throws -> FilingRulePreview {
        FilingRulePreview(
            storePath: store.rootDirectory.path(percentEncoded: false),
            isUbiquitousStore: false,
            storageCopyNotice: "Local APFS clones supported.",
            actions: [
                FilingRulePlannedAction(
                    ruleID: rules.first?.id ?? UUID(),
                    ruleName: "Move GitHub",
                    itemID: matchedItemID,
                    itemTitle: "Swift Repo",
                    sourceReactionID: sourceReactionID,
                    targetReactionID: targetReactionID,
                    action: .move
                )
            ]
        )
    }

    func applyFilingRulePreview(_ preview: FilingRulePreview, in store: ItemStore) throws -> FilingRuleExecutionReport {
        lock.withLock { _appliedCount += 1 }
        return FilingRuleExecutionReport(journalEntryID: UUID(), movedCount: preview.moveCount)
    }

    func undoFilingRuleJournalEntry(id: UUID, in store: ItemStore) throws -> FilingRuleUndoReport {
        FilingRuleUndoReport(journalEntryID: id, movedBackCount: 1)
    }

    func generateDigest(
        period: DigestPeriod,
        snapshot: StoreSnapshot,
        enrichment: any EnrichmentReading,
        now: Date
    ) throws -> ArchiveDigestReport {
        ArchiveDigestGenerator.generate(period: period, snapshot: snapshot, enrichment: enrichment, now: now)
    }
}
