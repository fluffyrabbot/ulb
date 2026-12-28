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
        for command in ["export", "serve-mcp", "share-storage", "search", "status", "verify", "doctor"] {
            #expect(StoreCommand.isNamed(in: ["like-button-host", command]))
        }
        // Removed and private-build commands are none of the program's own.
        for command in ["inspect", "replicate", "related", "ocr", "transcript", "entities", "health", "digest", "rules", "export-markdown"] {
            #expect(!StoreCommand.isNamed(in: ["like-button-host", command]))
            #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", command, "--store", "/tmp/custom-vault"]) == nil)
        }

        let extracted = StoreCommand.explicitStoreDirectory(in: [
            "like-button-host", "search", "swift", "--semantic", "--color", "#2563EB", "--scene", "ocean",
            "--aspect", "landscape", "--min-width", "1920", "--site", "example.com", "--store", "/tmp/custom-vault", "--limit", "5",
        ])
        #expect(extracted == URL(fileURLWithPath: "/tmp/custom-vault", isDirectory: true))
        #expect(
            StoreCommand.explicitStoreDirectory(in: ["like-button-host", "status", "--detailed", "--store", "/tmp/custom-vault"])
                == URL(fileURLWithPath: "/tmp/custom-vault", isDirectory: true)
        )

        // Ignores `--store` when it appears as the value of another flag, after `--`, missing value, or duplicated.
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "search", "--site", "--store", "needle"]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "search", "--scene", "--store", "needle"]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "search", "--", "--store", "/tmp/nope"]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "status", "--store"]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "status", "--store", ""]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: ["like-button-host", "status", "--store", "/tmp/a", "--store", "/tmp/b"]) == nil)
    }

    @Test func storeOptionRejectsMissingEmptyAndDuplicateValuesAcrossSubcommands() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory.path(percentEncoded: false)
        let manifest = temporary.directory.appending(path: "manifest.json").path(percentEncoded: false)
        let subcommands: [[String]] = [
            ["status"],
            ["status", "--detailed"],
            ["doctor"],
            ["share-storage"],
            ["export"],
            ["verify", manifest],
            ["serve-mcp"],
            ["search", "needle"],
        ]
        for subcommand in subcommands {
            let cases: [[String]] = [
                subcommand + ["--store"],
                subcommand + ["--store", ""],
                subcommand + ["--store", root, "--store", root],
            ]
            for args in cases {
                let result = try runCommand(["like-button-host"] + args, defaultStore: temporary.store.rootDirectory)
                #expect(result.status == 64, "Expected exit 64 for \(args), got \(result.status)")
            }
        }
    }

    @Test func additionalCommandIsNamedDescribedGivenItsStoreAndRun() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        try store.save(Capture(content: .text("Kept words"), title: "Note"), reaction: Reaction.standard[0], method: .clipboard)
        let elsewhere = temporary.directory.appending(path: "not-there", directoryHint: .isDirectory)

        let count = AdditionalStoreCommand(
            name: "count",
            valueTakingOptions: ["--label"],
            usage: { "  \($0) count [--label <word>] [--store <folder>]\n    Writes how many items the store holds." },
            run: { invocation in
                var label = "items"
                var override: URL?
                var index = 0
                while index < invocation.options.count {
                    switch invocation.options[index] {
                    case "--label" where index + 1 < invocation.options.count:
                        label = invocation.options[index + 1]
                    case AdditionalStoreCommand.storeOption where index + 1 < invocation.options.count:
                        override = URL(fileURLWithPath: invocation.options[index + 1], isDirectory: true)
                    default:
                        invocation.writeUsageError("Unknown option '\(invocation.options[index])'.")
                        return 64
                    }
                    index += 2
                }
                guard let opened = invocation.openReadyStore(at: override) else { return 1 }
                do {
                    try invocation.write("\(invocation.programName) \(label)\n")
                    try invocation.writeJSONLine(["count": try opened.items().count])
                    return 0
                } catch {
                    invocation.writeError("Count output failed: \(error.localizedDescription)")
                    return 1
                }
            }
        )
        let arguments = ["like-button-host", "count"]

        // Without the addition the word names nothing, and nothing runs.
        #expect(!StoreCommand.isNamed(in: arguments))
        #expect(try runCommand(arguments, capabilities: .openSource, defaultStore: store.rootDirectory).status == 64)

        #expect(StoreCommand.isNamed(in: arguments, additionalCommands: [count]))
        #expect(HeadlessCommand.isRequested(in: arguments, additionalCommands: [count]))
        let usage = StoreCommand.usage(programName: "like-button-host", additionalCommands: [count])
        #expect(usage.hasPrefix(StoreCommand.usage(programName: "like-button-host")))
        #expect(usage.hasSuffix("  like-button-host count [--label <word>] [--store <folder>]\n    Writes how many items the store holds."))

        // The store the application uses, where the words name none.
        let ran = try runCommand(arguments + ["--label", "kept"], additionalCommands: [count], defaultStore: store.rootDirectory)
        #expect(ran.status == 0)
        #expect(ran.stdout == "like-button-host kept\n{\"count\":1}\n")

        // `--store` is read among an added command's words as among the program's own:
        // not where it is the value of one of the command's options.
        let named = arguments + ["--label", "kept", "--store", elsewhere.path(percentEncoded: false)]
        #expect(StoreCommand.explicitStoreDirectory(in: named, additionalCommands: [count])?.standardizedFileURL == elsewhere.standardizedFileURL)
        #expect(StoreCommand.explicitStoreDirectory(in: arguments + ["--label", "--store", "kept"], additionalCommands: [count]) == nil)
        #expect(StoreCommand.explicitStoreDirectory(in: named) == nil)

        // A store that is not there is said to be so, and the command does not go on.
        let missing = try runCommand(named, additionalCommands: [count], defaultStore: store.rootDirectory)
        #expect(missing.status == 1)
        #expect(missing.stdout.isEmpty)
        #expect(missing.stderr.contains("is not there."))

        // What is wrong with the words is said before the whole usage.
        let wrong = try runCommand(arguments + ["--loud"], additionalCommands: [count], defaultStore: store.rootDirectory)
        #expect(wrong.status == 64)
        #expect(wrong.stderr == "Unknown option '--loud'.\nUsage:\n\(usage)\n")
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
        #expect(v1Denied.stderr.contains("active Pro license"))
        #expect(!v1Denied.stderr.contains("Pro v2"))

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

    @Test func searchEntityFiltersEnforceV2Gate() throws {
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

        // Open-source / v1 builds reject --entity-kind/--entity cleanly.
        let gatedSearch = try runCommand(
            ["like-button-host", "search", "--entity-kind", "github_repo", "--store", store.rootDirectory.path(percentEncoded: false)],
            capabilities: .openSource,
            defaultStore: store.rootDirectory
        )
        #expect(gatedSearch.status == 1)
        #expect(gatedSearch.stderr.contains("active Pro license"))
        #expect(!gatedSearch.stderr.contains("Pro v2"))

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
    }


    private func runCommand(
        _ arguments: [String],
        capabilities: ProCapabilities = .openSource,
        additionalCommands: [AdditionalStoreCommand] = [],
        defaultStore: URL
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let status = StoreCommand.run(
            arguments: arguments,
            capabilities: capabilities,
            additionalCommands: additionalCommands,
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
