// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct Wave4CorePolicyAndParityTests {
    private struct CanonicalizerFixture: Decodable {
        struct CanonicalizeCase: Decodable {
            let name: String
            let input: String
            let stripFragment: Bool
            let expected: String
        }
        struct CheckoutCase: Decodable {
            let url: String
            let expected: Bool
        }
        let canonicalize: [CanonicalizeCase]
        let checkout: [CheckoutCase]
    }

    @Test func swiftProductURLCanonicalizerMatchesSharedSwiftJSFixtureCorpus() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = repoRoot.appending(path: "BrowserExtensionTests/fixtures/product-url-canonicalizer-cases.json")
        let data = try Data(contentsOf: fixtureURL)
        let fixture = try JSONDecoder().decode(CanonicalizerFixture.self, from: data)

        #expect(!fixture.canonicalize.isEmpty)
        for entry in fixture.canonicalize {
            let inputURL = try #require(URL(string: entry.input))
            let actual = ProductURLCanonicalizer.canonicalize(inputURL, stripFragment: entry.stripFragment).absoluteString
            #expect(actual == entry.expected, "Mismatch for '\(entry.name)'")
        }

        for entry in fixture.checkout {
            let url = try #require(URL(string: entry.url))
            #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(url) == entry.expected, "Checkout mismatch for \(entry.url)")
        }
    }

    @Test func togglingAllowUnscopedLocalMCPPreservesLibraryContentGenerationWhileScopeChangesBumpIt() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let externalDir = temporary.directory.appending(path: "SharedLibrary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let attached = try bindingStore.attachLibrary(
            directory: externalDir,
            to: temporary.store.identity,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)],
            allowUnscopedLocalMCP: false
        )
        defer { RootIOExecutor.shared.retire(bindingID: attached.bindingID) }
        #expect(attached.generation == 1)

        // Toggling operational `allowUnscopedLocalMCP` MUST NOT bump generation (so existing Context Pack consent stays valid).
        let toggledOn = try bindingStore.updateLibrary(
            bindingID: attached.bindingID,
            allowUnscopedLocalMCP: true
        )
        #expect(toggledOn.allowUnscopedLocalMCP)
        #expect(toggledOn.generation == 1)

        let toggledOff = try bindingStore.updateLibrary(
            bindingID: attached.bindingID,
            allowUnscopedLocalMCP: false
        )
        #expect(!toggledOff.allowUnscopedLocalMCP)
        #expect(toggledOff.generation == 1)

        // Structural changes (`maxDepth` or `projections`) MUST still bump generation to force re-consent!
        let depthChanged = try bindingStore.updateLibrary(
            bindingID: attached.bindingID,
            maxDepth: 2
        )
        #expect(depthChanged.generation == 2)

        let projectionChanged = try bindingStore.updateLibrary(
            bindingID: attached.bindingID,
            projections: [LibraryProjection(scope: .entireTree, reactionID: love.id)]
        )
        #expect(projectionChanged.generation == 3)
    }

    @Test func mcpContextPackDecodableRejectsCorruptNamesLimitsAndZeroGenerationConsents() throws {
        let storeID = StoreID(UUID())
        let validPack = MCPContextPack(
            name: "  Engineering Research  ",
            title: "Engineering",
            allowedReactionIDs: [Reaction.standard[0].id],
            allowedSites: ["HTTPS://GitHub.com/foo", "github.com"],
            defaultMaxChars: 12_000,
            storeID: storeID
        )
        let encoded = try JSONEncoder().encode(validPack)
        let decoded = try JSONDecoder().decode(MCPContextPack.self, from: encoded)
        #expect(decoded.name == "engineering-research")
        #expect(decoded.allowedSites == ["github.com"])
        #expect(decoded.defaultMaxChars == 12_000)

        let baseObj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])

        // 1. Blank name -> rejected
        var blankNameObj = baseObj
        blankNameObj["name"] = "   "
        let blankNameData = try JSONSerialization.data(withJSONObject: blankNameObj)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(MCPContextPack.self, from: blankNameData)
        }

        // 2. Out-of-range defaultMaxChars -> rejected
        var badLimitObj = baseObj
        badLimitObj["defaultMaxChars"] = 10
        let badLimitData = try JSONSerialization.data(withJSONObject: badLimitObj)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(MCPContextPack.self, from: badLimitData)
        }

        // 3. Zero bindingGeneration in allowedMountedRoots -> rejected
        var zeroGenObj = baseObj
        zeroGenObj["allowedMountedRoots"] = [[
            "storeID": storeID.rawValue.uuidString,
            "reactionID": Reaction.standard[0].id.rawValue,
            "bindingID": RootBindingID.generate().rawValue,
            "bindingGeneration": 0,
        ]]
        let zeroGenData = try JSONSerialization.data(withJSONObject: zeroGenObj)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(MCPContextPack.self, from: zeroGenData)
        }
    }

    @Test func queryServiceSemanticScoringTotalsRemainPaginationIndependent() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        var savedIDs: [ItemID] = []
        for idx in 0..<25 {
            let item = try temporary.store.save(
                Capture(content: .text("Note number \(idx)"), title: "Note \(idx)"),
                reaction: like,
                method: .clipboard,
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx * 60))
            )
            savedIDs.append(item.id)
        }

        struct CountingScorer: SemanticScoring {
            let ids: [ItemID]
            let isAvailable = true
            func semanticScores(for query: String, limit: Int) -> [SemanticScore] {
                ids.prefix(limit).enumerated().map { idx, id in
                    SemanticScore(itemID: id, similarity: 0.99 - Double(idx) * 0.01)
                }
            }
        }

        let snapshot = temporary.store.snapshot()
        let service = QueryService(store: temporary.store, semantic: CountingScorer(ids: savedIDs))
        let query = ItemQuery(words: ["architecture"])

        let page1 = service.execute(query, in: snapshot, offset: 0, limit: 5, ranking: .relevance)
        let page2 = service.execute(query, in: snapshot, offset: 5, limit: 5, ranking: .relevance)
        let full = service.execute(query, in: snapshot, offset: 0, limit: nil, ranking: .relevance)

        #expect(page1.totalCount == 25)
        #expect(page2.totalCount == 25)
        #expect(full.totalCount == 25)
        #expect(page1.matches.count == 5)
        #expect(page2.matches.count == 5)
        #expect(Set(page1.matches.map(\.item.id)).isDisjoint(with: Set(page2.matches.map(\.item.id))))
        #expect(page1.matches.map(\.item.id) + page2.matches.map(\.item.id) == Array(full.matches.prefix(10).map(\.item.id)))
    }
}
