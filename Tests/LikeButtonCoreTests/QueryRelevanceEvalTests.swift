import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct QueryRelevanceEvalTests {
    private static let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private struct EvalSemanticScorer: SemanticScoring {
        var isAvailable = true
        let scores: @Sendable (String, Int) -> [SemanticScore]

        func semanticScores(for query: String, limit: Int) -> [SemanticScore] {
            scores(query, limit)
        }
    }

    private struct EvalEnrichmentReader: EnrichmentReading {
        let ocrByID: [Item.ID: String]
        let linkByID: [Item.ID: String]

        func ocrText(for itemID: Item.ID) -> String? {
            ocrByID[itemID]
        }

        func linkText(for itemID: Item.ID) -> String? {
            linkByID[itemID]
        }

        func matchingItemIDs(forWords words: [String]) -> Set<Item.ID> {
            matchingItemIDs(forWords: words, stage: .ocr)
        }

        func matchingItemIDs(forWords words: [String], stage: IndexedTextStage) -> Set<Item.ID> {
            let folded = words.map { SearchTextFolding.fold($0) }.filter { !$0.isEmpty }
            guard !folded.isEmpty else { return [] }
            let source: [ItemID: String] = switch stage {
            case .ocr: ocrByID
            case .linkMarkdown: linkByID
            case .transcript: [:]
            }
            return Set(source.compactMap { itemID, text in
                let foldedText = SearchTextFolding.fold(text)
                return folded.allSatisfy({ foldedText.contains($0) }) ? itemID : nil
            })
        }
    }

    private struct EvalCase {
        let name: String
        let words: [String]
        let expectedTopID: Item.ID
    }

    private struct EvalMetrics {
        let queryCount: Int
        let top1Hits: Int
        let mrrAt5: Double
        let recallAt5: Double

        var top1Accuracy: Double {
            guard queryCount > 0 else { return 0 }
            return Double(top1Hits) / Double(queryCount)
        }
    }

    private struct GoldenCorpus {
        let temporary: TemporaryStore
        let snapshot: StoreSnapshot
        let service: QueryService
        let cases: [EvalCase]
        let itemCount: Int
    }

    private func buildGoldenCorpus() throws -> GoldenCorpus {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let star = Reaction.standard[2]
        let safari = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        var ocrByID: [Item.ID: String] = [:]
        var linkByID: [Item.ID: String] = [:]

        func minute(_ offset: Int) -> Date {
            baseDate.addingTimeInterval(Double(offset) * 60)
        }

        // 10 older high-relevance target items (minutes 0...9)
        let target1 = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://swift.org/documentation/concurrency")!),
                title: "Swift Concurrency Handbook",
                pageTitle: "Swift Concurrency Handbook"
            ),
            reaction: star, method: .browserExtension, application: safari, date: minute(0)
        )
        linkByID[target1.id] = "A structured guide to swift concurrency, actors, and task groups."

        let target2 = try temporary.store.save(
            Capture(
                content: .image(Self.pngHeader, typeIdentifier: "public.png"),
                title: "Acme Invoice Receipt"
            ),
            reaction: like, method: .drop, date: minute(1)
        )
        ocrByID[target2.id] = "Acme Invoice Receipt #4021 — Paid in full $120.00"

        let target3 = try temporary.store.save(
            Capture(
                content: .text("Detailed checklist for sqlite wal checkpoint tuning and busy timeout behavior."),
                title: "SQLite WAL Checkpoint Guide"
            ),
            reaction: love, method: .clipboard, date: minute(2)
        )

        let target4 = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://design.example.org/spec")!),
                title: "Color & Spacing Reference",
                pageTitle: "Design System Tokens Specification"
            ),
            reaction: star, method: .browserExtension, application: safari, date: minute(3)
        )
        linkByID[target4.id] = "Canonical specification for design system tokens across platforms."

        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ulb-eval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }
        let checklistFileURL = scratchDir.appendingPathComponent("kubernetes-ingress-tls-checklist.md")
        try "Verify ingress controller certificates and TLS rotation.".write(
            to: checklistFileURL, atomically: true, encoding: .utf8
        )
        let target5 = try temporary.store.save(
            Capture(content: .file(checklistFileURL)),
            reaction: love, method: .drop, date: minute(4)
        )

        let target6 = try temporary.store.save(
            Capture(
                content: .image(Self.pngHeader, typeIdentifier: "public.png"),
                title: "Quarterly Budget Review Q3"
            ),
            reaction: like, method: .drop, date: minute(5)
        )
        ocrByID[target6.id] = "Slide 1: Quarterly Budget Review — Department Allocations"

        let target7 = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://pg.example.org/postgres-vacuum-freeze")!),
                title: "Postgres Vacuum Freeze Tuning"
            ),
            reaction: star, method: .browserExtension, application: safari, date: minute(6)
        )
        linkByID[target7.id] = "Preventing transaction ID wraparound with postgres vacuum freeze settings."

        let target8 = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://rust.example.org/articles/async-guide")!),
                title: "Deep Dive Article",
                pageTitle: "Rust Async Lifetimes Deep Dive"
            ),
            reaction: love, method: .browserExtension, application: safari, date: minute(7)
        )
        linkByID[target8.id] = "Explaining rust async lifetimes, pinning, and future state machines."

        let target9 = try temporary.store.save(
            Capture(
                content: .text("Step-by-step walkthrough of the oauth pkce flow for native desktop clients."),
                title: "OAuth PKCE Flow"
            ),
            reaction: like, method: .clipboard, date: minute(8)
        )

        let target10 = try temporary.store.save(
            Capture(
                content: .image(Self.pngHeader, typeIdentifier: "public.png"),
                title: "Metal Shader Pipeline Architecture"
            ),
            reaction: star, method: .drop, date: minute(9)
        )
        ocrByID[target10.id] = "Metal Shader Pipeline Architecture: vertex, rasterizer, fragment stages."

        // 20 newer incidental/distractor items (minutes 10...29)
        let boilerplate = String(repeating: "General meeting notes and miscellaneous operational context. ", count: 12)

        // Distractors for query 1: swift concurrency
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)We had a swift kickoff today. Later we discussed database concurrency limits in passing."),
                title: "Weekly Sync Notes"
            ),
            reaction: like, method: .clipboard, date: minute(10)
        )
        let d1b = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://blog.example.com/2026/roundup")!),
                title: "Monthly Engineering Roundup"
            ),
            reaction: like, method: .browserExtension, application: safari, date: minute(11)
        )
        linkByID[d1b.id] = "\(boilerplate)A brief mention of swift tooling early on, and a separate paragraph on concurrency bugs."

        // Distractors for query 2: invoice receipt
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Submit each invoice by Friday. Attach any travel receipt to the portal."),
                title: "Expense Policy Update"
            ),
            reaction: like, method: .clipboard, date: minute(12)
        )
        let d2b = try temporary.store.save(
            Capture(content: .image(Self.pngHeader, typeIdentifier: "public.png"), title: "Dashboard Screenshot"),
            reaction: love, method: .drop, date: minute(13)
        )
        ocrByID[d2b.id] = "Sidebar: Home, Billing, Invoice Archive. Footer: click here for receipt history."

        // Distractors for query 3: sqlite wal checkpoint
        let d3a = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://news.example.com/db-digest")!),
                title: "Database Digest"
            ),
            reaction: like, method: .browserExtension, application: safari, date: minute(14)
        )
        linkByID[d3a.id] = "\(boilerplate)Mentions sqlite on mobile, wal storage engines in general, and an unrelated checkpoint feature."
        _ = try temporary.store.save(
            Capture(
                content: .text(String(repeating: "sqlite logs and wal metrics and checkpoint counters ", count: 15)),
                title: "Raw Telemetry Dump"
            ),
            reaction: like, method: .clipboard, date: minute(15)
        )

        // Distractors for query 4: design system tokens
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Updated the API design, restarted the staging system, and rotated auth tokens."),
                title: "Release Changelog"
            ),
            reaction: love, method: .clipboard, date: minute(16)
        )
        let d4b = try temporary.store.save(
            Capture(content: .image(Self.pngHeader, typeIdentifier: "public.png"), title: "Whiteboard Photo"),
            reaction: like, method: .drop, date: minute(17)
        )
        ocrByID[d4b.id] = "Top: Design review. Middle: System status. Bottom: API tokens expire daily."

        // Distractors for query 5: kubernetes ingress tls
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Cluster kubernetes upgrade finished. Checked ingress logs and renewed tls certs."),
                title: "Ops Shift Handoff"
            ),
            reaction: like, method: .clipboard, date: minute(18)
        )
        let d5b = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://cloud.example.com/weekly")!),
                title: "Cloud Infrastructure Newsletter"
            ),
            reaction: star, method: .browserExtension, application: safari, date: minute(19)
        )
        linkByID[d5b.id] = "\(boilerplate)Topics include kubernetes release notes, edge ingress proxies, and tls 1.3 adoption."

        // Distractors for query 6: quarterly budget review
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Remember the quarterly all-hands. Please review your team budget sheet."),
                title: "Manager Email Draft"
            ),
            reaction: like, method: .clipboard, date: minute(20)
        )
        let d6b = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://finance.example.com/memo")!),
                title: "Operations Memo"
            ),
            reaction: love, method: .browserExtension, application: safari, date: minute(21)
        )
        linkByID[d6b.id] = "\(boilerplate)A quarterly reminder to check software budget lines before the annual review."

        // Distractors for query 7: postgres vacuum freeze
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Investigated postgres latency. Ran manual vacuum after code freeze."),
                title: "Incident Timeline"
            ),
            reaction: like, method: .clipboard, date: minute(22)
        )
        let d7b = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://ops.example.com/notes")!),
                title: "Maintenance Window Log"
            ),
            reaction: like, method: .browserExtension, application: safari, date: minute(23)
        )
        linkByID[d7b.id] = "\(boilerplate)Upgraded postgres nodes; scheduled vacuum jobs before the holiday freeze."

        // Distractors for query 8: rust async lifetimes
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Reading list: rust book chapter 4, async IO patterns, and cache lifetimes."),
                title: "Weekend Reading List"
            ),
            reaction: star, method: .clipboard, date: minute(24)
        )
        let d8b = try temporary.store.save(
            Capture(content: .image(Self.pngHeader, typeIdentifier: "public.png"), title: "Conference Schedule"),
            reaction: like, method: .drop, date: minute(25)
        )
        ocrByID[d8b.id] = "10:00 Rust tooling. 11:00 Async networking. 14:00 Object lifetimes in browsers."

        // Distractors for query 9: oauth pkce flow
        let d9a = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://sec.example.com/briefing")!),
                title: "Security Briefing"
            ),
            reaction: love, method: .browserExtension, application: safari, date: minute(26)
        )
        linkByID[d9a.id] = "\(boilerplate)Covers oauth token rotation, pkce recommendations, and user onboarding flow."
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Audit noted oauth scopes, optional pkce enforcement, and checkout flow latency."),
                title: "Security Audit Scratchpad"
            ),
            reaction: like, method: .clipboard, date: minute(27)
        )

        // Distractors for query 10: metal shader pipeline
        _ = try temporary.store.save(
            Capture(
                content: .text("\(boilerplate)Tested metal bindings, debugged a shader crash, and sped up the build pipeline."),
                title: "Graphics Scratchpad"
            ),
            reaction: like, method: .clipboard, date: minute(28)
        )
        let d10b = try temporary.store.save(
            Capture(
                content: .link(URL(string: "https://dev.example.com/graphics-news")!),
                title: "Graphics Weekly"
            ),
            reaction: star, method: .browserExtension, application: safari, date: minute(29)
        )
        linkByID[d10b.id] = "\(boilerplate)News roundup: metal driver updates, new shader editors, and CI pipeline tips."

        let snapshot = temporary.store.snapshot()
        let enrichment = EvalEnrichmentReader(ocrByID: ocrByID, linkByID: linkByID)
        let service = QueryService(store: temporary.store, enrichment: enrichment)

        let cases: [EvalCase] = [
            EvalCase(name: "swift-concurrency", words: ["swift", "concurrency"], expectedTopID: target1.id),
            EvalCase(name: "invoice-receipt", words: ["invoice", "receipt"], expectedTopID: target2.id),
            EvalCase(name: "sqlite-wal-checkpoint", words: ["sqlite", "wal", "checkpoint"], expectedTopID: target3.id),
            EvalCase(name: "design-system-tokens", words: ["design", "system", "tokens"], expectedTopID: target4.id),
            EvalCase(name: "kubernetes-ingress-tls", words: ["kubernetes", "ingress", "tls"], expectedTopID: target5.id),
            EvalCase(name: "quarterly-budget-review", words: ["quarterly", "budget", "review"], expectedTopID: target6.id),
            EvalCase(name: "postgres-vacuum-freeze", words: ["postgres", "vacuum", "freeze"], expectedTopID: target7.id),
            EvalCase(name: "rust-async-lifetimes", words: ["rust", "async", "lifetimes"], expectedTopID: target8.id),
            EvalCase(name: "oauth-pkce-flow", words: ["oauth", "pkce", "flow"], expectedTopID: target9.id),
            EvalCase(name: "metal-shader-pipeline", words: ["metal", "shader", "pipeline"], expectedTopID: target10.id),
        ]

        return GoldenCorpus(
            temporary: temporary,
            snapshot: snapshot,
            service: service,
            cases: cases,
            itemCount: snapshot.items.count
        )
    }

    private func evaluate(
        _ cases: [EvalCase], using service: QueryService, in snapshot: StoreSnapshot, ranking: QueryRanking
    ) -> EvalMetrics {
        var top1Hits = 0
        var recalled = 0
        var reciprocalRankSum = 0.0

        for evalCase in cases {
            let result = service.execute(
                ItemQuery(words: evalCase.words),
                in: snapshot,
                ranking: ranking
            )
            let rankedIDs = result.matches.map(\.item.id)
            if rankedIDs.first == evalCase.expectedTopID {
                top1Hits += 1
            }
            if let index = rankedIDs.prefix(5).firstIndex(of: evalCase.expectedTopID) {
                recalled += 1
                reciprocalRankSum += 1.0 / Double(index + 1)
            }
        }

        return EvalMetrics(
            queryCount: cases.count,
            top1Hits: top1Hits,
            mrrAt5: reciprocalRankSum / Double(cases.count),
            recallAt5: Double(recalled) / Double(cases.count)
        )
    }

    @Test func goldenEvalBeforeVsAfterRelevanceRanking() throws {
        let corpus = try buildGoldenCorpus()
        #expect(corpus.itemCount == 30)
        #expect(corpus.cases.count == 10)

        let baseline = evaluate(corpus.cases, using: corpus.service, in: corpus.snapshot, ranking: .newestFirst)
        let relevance = evaluate(corpus.cases, using: corpus.service, in: corpus.snapshot, ranking: .relevance)

        print(
            String(
                format: "EVAL BEFORE (.newestFirst): Top-1 = %d/%d (%.1f%%), MRR@5 = %.4f",
                baseline.top1Hits,
                baseline.queryCount,
                baseline.top1Accuracy * 100,
                baseline.mrrAt5
            )
        )
        print(
            String(
                format: "EVAL AFTER  (.relevance):   Top-1 = %d/%d (%.1f%%), MRR@5 = %.4f",
                relevance.top1Hits,
                relevance.queryCount,
                relevance.top1Accuracy * 100,
                relevance.mrrAt5
            )
        )

        #expect(baseline.top1Accuracy < 0.5)
        #expect(relevance.top1Accuracy == 1.0)
        #expect(relevance.mrrAt5 == 1.0)
        #expect(relevance.top1Accuracy > baseline.top1Accuracy)
        #expect(relevance.mrrAt5 > baseline.mrrAt5)
    }

    @Test func newestFirstRemainsDefaultAndUnchanged() throws {
        let corpus = try buildGoldenCorpus()
        for evalCase in corpus.cases {
            let defaultResult = corpus.service.execute(ItemQuery(words: evalCase.words), in: corpus.snapshot)
            let explicitNewest = corpus.service.execute(
                ItemQuery(words: evalCase.words),
                in: corpus.snapshot,
                ranking: .newestFirst
            )
            #expect(defaultResult == explicitNewest)
            #expect(defaultResult.matches.allSatisfy { $0.relevanceScore == nil })

            let dates = defaultResult.matches.map(\.item.captureDate)
            #expect(dates == dates.sorted(by: >))
        }
    }

    @Test func relevanceTieBreakingOrdersByCaptureDateThenItemID() throws {
        let like = Reaction.standard[0]
        let olderDate = Date(timeIntervalSince1970: 1_800_000_000)
        let newerDate = olderDate.addingTimeInterval(300)

        let older = Item(
            id: ItemID("like/note-a.txt"),
            reactionIdentifier: like.id,
            payload: .text("identical alpha beta note"),
            provenance: Provenance(method: .clipboard, title: "Shared Title"),
            captureDate: olderDate
        )
        let newerLowerID = Item(
            id: ItemID("like/note-b.txt"),
            reactionIdentifier: like.id,
            payload: .text("identical alpha beta note"),
            provenance: Provenance(method: .clipboard, title: "Shared Title"),
            captureDate: newerDate
        )
        let newerHigherID = Item(
            id: ItemID("like/note-c.txt"),
            reactionIdentifier: like.id,
            payload: .text("identical alpha beta note"),
            provenance: Provenance(method: .clipboard, title: "Shared Title"),
            captureDate: newerDate
        )

        let service = QueryService()
        let result = service.execute(
            ItemQuery(words: ["alpha", "beta"]),
            among: [older, newerLowerID, newerHigherID],
            externalReactionIDs: [],
            ranking: .relevance
        )

        #expect(result.matches.count == 3)
        let scores = result.matches.compactMap(\.relevanceScore)
        #expect(scores.count == 3)
        #expect(scores[0] == scores[1])
        #expect(scores[1] == scores[2])
        #expect(result.matches.map(\.item.id) == [newerHigherID.id, newerLowerID.id, older.id])
    }

    @Test func relevancePaginationAppliesAfterSorting() throws {
        let corpus = try buildGoldenCorpus()
        let query = ItemQuery(words: ["sqlite", "wal", "checkpoint"])

        let full = corpus.service.execute(query, in: corpus.snapshot, ranking: .relevance)
        #expect(full.totalCount == 3)
        #expect(full.matches.count == 3)

        let page1 = corpus.service.execute(query, in: corpus.snapshot, offset: 0, limit: 1, ranking: .relevance)
        let page2 = corpus.service.execute(query, in: corpus.snapshot, offset: 1, limit: 2, ranking: .relevance)

        #expect(page1.totalCount == 3)
        #expect(page2.totalCount == 3)
        #expect(page1.matches == Array(full.matches.prefix(1)))
        #expect(page2.matches == Array(full.matches.dropFirst(1)))
    }

    @Test func relevanceScoresOCRAndLinkMarkdownAndCapsBoilerplate() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let olderExactOCR = try temporary.store.save(
            Capture(content: .image(Self.pngHeader, typeIdentifier: "public.png"), title: "Scan 1"),
            reaction: like, method: .drop, date: baseDate
        )
        let newerScatteredOCR = try temporary.store.save(
            Capture(content: .image(Self.pngHeader, typeIdentifier: "public.png"), title: "Scan 2"),
            reaction: like, method: .drop, date: baseDate.addingTimeInterval(60)
        )
        let olderExactLink = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.org/a")!), title: "Link 1"),
            reaction: like, method: .browserExtension, date: baseDate.addingTimeInterval(120)
        )
        let newerScatteredLink = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.org/b")!), title: "Link 2"),
            reaction: like, method: .browserExtension, date: baseDate.addingTimeInterval(180)
        )
        let olderConciseTitle = try temporary.store.save(
            Capture(content: .text("Short note"), title: "Vector Index"),
            reaction: like, method: .clipboard, date: baseDate.addingTimeInterval(240)
        )
        let newerStuffedBody = try temporary.store.save(
            Capture(
                content: .text(String(repeating: "vector something index ", count: 30)),
                title: "Scratchpad"
            ),
            reaction: like, method: .clipboard, date: baseDate.addingTimeInterval(300)
        )

        let enrichment = EvalEnrichmentReader(
            ocrByID: [
                olderExactOCR.id: "Exact phrase: thermal printer calibration succeeded.",
                newerScatteredOCR.id: "Thermal sensor ok. Office printer idle. Skip calibration step.",
            ],
            linkByID: [
                olderExactLink.id: "Guide covering zero copy deserialization in detail.",
                newerScatteredLink.id: "Zero downtime deploys, copy paste helpers, and JSON deserialization.",
            ]
        )
        let service = QueryService(store: temporary.store, enrichment: enrichment)
        let snapshot = temporary.store.snapshot()

        let ocrResult = service.execute(
            ItemQuery(words: ["thermal", "printer", "calibration"]),
            in: snapshot,
            ranking: .relevance
        )
        #expect(ocrResult.matches.map(\.item.id) == [olderExactOCR.id, newerScatteredOCR.id])
        #expect((ocrResult.matches[0].relevanceScore ?? 0) > (ocrResult.matches[1].relevanceScore ?? 0))

        let linkResult = service.execute(
            ItemQuery(words: ["zero", "copy", "deserialization"]),
            in: snapshot,
            ranking: .relevance
        )
        #expect(linkResult.matches.map(\.item.id) == [olderExactLink.id, newerScatteredLink.id])
        #expect((linkResult.matches[0].relevanceScore ?? 0) > (linkResult.matches[1].relevanceScore ?? 0))

        let boilerplateResult = service.execute(
            ItemQuery(words: ["vector", "index"]),
            in: snapshot,
            ranking: .relevance
        )
        #expect(boilerplateResult.matches.map(\.item.id) == [olderConciseTitle.id, newerStuffedBody.id])
        #expect((boilerplateResult.matches[0].relevanceScore ?? 0) > (boilerplateResult.matches[1].relevanceScore ?? 0))
    }

    @Test func emptyWordsWithRelevanceRankingKeepsNewestFirstAndNilScores() throws {
        let corpus = try buildGoldenCorpus()
        let newest = corpus.service.execute(ItemQuery(), in: corpus.snapshot, ranking: .newestFirst)
        let relevance = corpus.service.execute(ItemQuery(), in: corpus.snapshot, ranking: .relevance)
        #expect(relevance == newest)
        #expect(relevance.matches.allSatisfy { $0.relevanceScore == nil })
    }

    @Test func hybridSearchImprovesConceptualRetrieval() {
        let reaction = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func note(_ name: String, body: String, title: String? = nil) -> Item {
            Item(
                id: ItemID("like/\(name).txt"), reactionIdentifier: reaction.id,
                payload: .text(body), provenance: Provenance(method: .clipboard, title: title), captureDate: date
            )
        }
        let missed = note("coast", body: "How shorelines retreat during storms")
        let lowRanked = note("restoration", body: "The mycology guide discusses habitat restoration")
        let distractor = note("checklist", body: "Books to buy", title: "Mycology Guide")
        let snapshot = StoreSnapshot(reactions: [reaction], groups: [], items: [missed, lowRanked, distractor])
        let cases = [
            EvalCase(name: "synonym", words: ["coastal", "erosion"], expectedTopID: missed.id),
            EvalCase(name: "low lexical rank", words: ["mycology", "guide"], expectedTopID: lowRanked.id),
        ]
        let lexical = QueryService()
        let hybrid = QueryService(semantic: EvalSemanticScorer { query, limit in
            #expect(limit == QueryService.semanticCandidateLimit)
            switch query {
            case "coastal erosion": return [.init(itemID: missed.id, similarity: 0.9)]
            case "mycology guide": return [.init(itemID: lowRanked.id, similarity: 0.9)]
            default: return []
            }
        })

        let baseline = evaluate(cases, using: lexical, in: snapshot, ranking: .relevance)
        let fused = evaluate(cases, using: hybrid, in: snapshot, ranking: .relevance)
        #expect(baseline.top1Accuracy == 0)
        #expect(baseline.mrrAt5 == 0.25)
        #expect(baseline.recallAt5 == 0.5)
        #expect(fused.top1Accuracy == 1)
        #expect(fused.mrrAt5 == 1)
        #expect(fused.recallAt5 == 1)

        let result = hybrid.execute(ItemQuery(words: ["mycology", "guide"]), in: snapshot, ranking: .relevance)
        #expect(result.matches.first?.item.id == lowRanked.id)
        #expect(result.matches.first?.matchedFields == [.semantic, .textBody])
        #expect(result.matches.first?.relevanceScore == 1.0 / 62.0 + 1.0 / 61.0)
        #expect(result.matches.last?.relevanceScore == 1.0 / 61.0)
    }

    @Test func semanticCandidatesMustPassEveryNonWordFilter() {
        let reaction = Reaction.standard[0]
        let other = Reaction.standard[1]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let candidate = Item(
            id: ItemID("like/jacket.webloc"), reactionIdentifier: reaction.id,
            payload: .link(URL(string: "https://shop.example/jacket")!),
            provenance: Provenance(
                method: .browserExtension, application: SourceApplication(identifier: nil, name: "Safari"),
                product: ProductSnapshot(brand: "Example")
            ),
            captureDate: date
        )
        let noProduct = Item(
            id: ItemID("like/coat.webloc"), reactionIdentifier: reaction.id,
            payload: .link(URL(string: "https://shop.example/coat")!),
            provenance: Provenance(method: .browserExtension, application: candidate.provenance.application),
            captureDate: date
        )
        let snapshot = StoreSnapshot(reactions: [reaction, other], groups: [], items: [candidate, noProduct])
        let service = QueryService(semantic: EvalSemanticScorer { _, _ in
            [.init(itemID: candidate.id, similarity: 0.9), .init(itemID: noProduct.id, similarity: 0.95)]
        })
        let words = ["winter", "clothing"]
        let allowed = service.execute(
            ItemQuery(
                words: words, reactionIdentifier: reaction.id, kind: .links, site: "www.shop.example",
                sourceApplication: "SAFARI", earliestDate: date, dateLimit: date.addingTimeInterval(1), productsOnly: true
            ),
            in: snapshot, ranking: .relevance
        )
        #expect(allowed.totalCount == 1)
        #expect(allowed.matches.first?.item.id == candidate.id)
        #expect(allowed.matches.first?.matchedFields == [.semantic])
        #expect(allowed.matches.first?.relevanceScore == 1.0 / 61.0)
        let rejected = [
            ItemQuery(words: words, reactionIdentifier: other.id),
            ItemQuery(words: words, reactionIdentifiers: [other.id]),
            ItemQuery(words: words, excludedReactions: [reaction.id]),
            ItemQuery(words: words, kind: .images),
            ItemQuery(words: words, site: "other.example"),
            ItemQuery(words: words, excludedSites: ["www.shop.example"]),
            ItemQuery(words: words, sourceApplication: "Other"),
            ItemQuery(words: words, earliestDate: date.addingTimeInterval(1)),
            ItemQuery(words: words, dateLimit: date),
        ]
        for query in rejected {
            #expect(service.execute(query, in: snapshot, ranking: .relevance) == QueryResult(totalCount: 0, matches: []))
        }
    }

    @Test func hybridRanksDeduplicatedValidScoresAndPaginatesAfterFusion() {
        let reaction = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let items = ["a", "b", "lexical", "invalid"].map { name in
            Item(
                id: ItemID("like/\(name).txt"), reactionIdentifier: reaction.id,
                payload: .text(name == "lexical" ? "Orchid" : "Unrelated"),
                provenance: Provenance(method: .clipboard), captureDate: date
            )
        }
        let snapshot = StoreSnapshot(reactions: [reaction], groups: [], items: items)
        let service = QueryService(semantic: EvalSemanticScorer { query, _ in
            #expect(query == "Orchid")
            return [
                .init(itemID: items[1].id, similarity: 0.8),
                .init(itemID: items[0].id, similarity: 0.8),
                .init(itemID: items[0].id, similarity: 0.7),
                .init(itemID: items[3].id, similarity: .infinity),
                .init(itemID: items[3].id, similarity: .nan),
                .init(itemID: items[3].id, similarity: 0),
                .init(itemID: items[3].id, similarity: -1),
                .init(itemID: ItemID("like/missing.txt"), similarity: 1),
            ]
        })
        let query = ItemQuery(words: ["Orchid", ""])
        let full = service.execute(query, in: snapshot, ranking: .relevance)
        #expect(full.matches.map(\.item.id) == [items[0].id, items[2].id, items[1].id])
        #expect(full.matches.compactMap(\.relevanceScore) == [1.0 / 61.0, 1.0 / 61.0, 1.0 / 62.0])
        let page = service.execute(query, in: snapshot, offset: 1, limit: 1, ranking: .relevance)
        #expect(page == QueryResult(totalCount: 3, matches: Array(full.matches.dropFirst().prefix(1))))
        let countOnly = service.execute(query, in: snapshot, limit: 0, ranking: .relevance)
        #expect(countOnly == QueryResult(totalCount: 3, matches: []))

        let windowed = QueryService(semantic: EvalSemanticScorer { rawQuery, limit in
            #expect(rawQuery == "Orchid")
            #expect(limit == QueryService.semanticCandidateLimit)
            return []
        })
        _ = windowed.execute(ItemQuery(words: ["  Orchid  ", " \t"]), in: snapshot, offset: 101, limit: 2, ranking: .relevance)
    }

    @Test func noOpSemanticScorerPreservesLexicalResultsAndScores() throws {
        let corpus = try buildGoldenCorpus()
        let unavailable = QueryService(store: corpus.temporary.store, enrichment: corpus.service.enrichment, semantic: EvalSemanticScorer(
            isAvailable: false, scores: { _, _ in Issue.record("An unavailable scorer was queried"); return [] }
        ))
        let noOp = QueryService(
            store: corpus.temporary.store, enrichment: corpus.service.enrichment, semantic: NoOpSemanticScorer()
        )
        let available = QueryService(store: corpus.temporary.store, enrichment: corpus.service.enrichment, semantic: EvalSemanticScorer {
            _, _ in Issue.record("Newest-first search queried the scorer"); return []
        })
        for evalCase in corpus.cases {
            let query = ItemQuery(words: evalCase.words)
            let expected = corpus.service.execute(query, in: corpus.snapshot, offset: 1, limit: 2, ranking: .relevance)
            #expect(noOp.execute(query, in: corpus.snapshot, offset: 1, limit: 2, ranking: .relevance) == expected)
            #expect(unavailable.execute(query, in: corpus.snapshot, offset: 1, limit: 2, ranking: .relevance) == expected)
            #expect(available.execute(query, in: corpus.snapshot) == corpus.service.execute(query, in: corpus.snapshot))
        }
    }
}
