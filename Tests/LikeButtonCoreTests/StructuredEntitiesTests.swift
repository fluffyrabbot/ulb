// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StructuredEntitiesTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func entityKindActionURLsAndFilterMatching() {
        #expect(EntityKind.url.actionURL(normalizedValue: "https://swift.org", displayValue: "https://swift.org")?.absoluteString == "https://swift.org")
        #expect(EntityKind.url.actionURL(normalizedValue: "javascript:alert(1)", displayValue: "javascript:alert(1)") == nil)
        #expect(EntityKind.githubRepo.actionURL(normalizedValue: "apple/swift", displayValue: "apple/swift")?.absoluteString == "https://github.com/apple/swift")
        #expect(EntityKind.arxivID.actionURL(normalizedValue: "2305.10601", displayValue: "2305.10601")?.absoluteString == "https://arxiv.org/abs/2305.10601")
        #expect(EntityKind.doi.actionURL(normalizedValue: "10.1145/12345", displayValue: "10.1145/12345")?.absoluteString == "https://doi.org/10.1145/12345")
        #expect(EntityKind.handle.actionURL(normalizedValue: "@alice", displayValue: "@alice") == nil)
        #expect(EntityKind.isbn.actionURL(normalizedValue: "9780306406157", displayValue: "978-0-306-40615-7") == nil)
        #expect(EntityKind.programmingLanguage.actionURL(normalizedValue: "swift", displayValue: "Swift") == nil)

        let repoEntity = ExtractedEntity(kind: .githubRepo, value: "Apple/Swift")
        #expect(repoEntity.normalizedValue == "apple/swift")
        #expect(EntityFilter(kind: .githubRepo).matches(repoEntity))
        #expect(!EntityFilter(kind: .doi).matches(repoEntity))
        #expect(EntityFilter(kind: .githubRepo, value: "swift").matches(repoEntity))
        #expect(EntityFilter(value: "APPLE/SWIFT").matches(repoEntity))
        #expect(!EntityFilter(kind: .githubRepo, value: "rust").matches(repoEntity))
    }

    @Test func priceHistoryTracksDeltaBoundsAndCanonicalKeyAcrossMoves() throws {
        let temporary = try TemporaryStore()
        let url = try #require(URL(string: "https://shop.example.com/item/desk?utm_source=test#gallery"))
        let saved = try temporary.store.save(
            Capture(
                content: .link(url),
                title: "Standing Desk",
                product: ProductSnapshot(price: "$499.00", currency: "USD", brand: "OakCo")
            ),
            reaction: like, method: .browserExtension, date: start
        )
        let keyBeforeMove = ProductPriceHistory.canonicalKey(for: saved)
        let moved = try temporary.store.move(saved, to: love.id)
        let keyAfterMove = ProductPriceHistory.canonicalKey(for: moved)
        #expect(keyBeforeMove == keyAfterMove)
        #expect(ProductPriceHistory.productURL(for: moved) == url)

        let obs1 = PriceObservation(observedAt: start.addingTimeInterval(3600), price: "$499.00", currency: "USD")
        let obs2 = PriceObservation(observedAt: start.addingTimeInterval(7200), price: "$429.00", currency: "USD", availability: "In Stock")
        let obs3 = PriceObservation(observedAt: start.addingTimeInterval(10_800), price: "$449.00", currency: "USD", availability: "In Stock")

        let history = ProductPriceHistory(itemKey: keyBeforeMove, observations: [obs3, obs1, obs2])
        #expect(history.latestObservation == obs3)
        #expect(history.lowestPriceAmount == Decimal(429))
        #expect(history.highestPriceAmount == Decimal(499))
        #expect(history.priceDelta(from: saved.provenance.product?.priceAmount) == Decimal(-50))
    }

    @Test func wishlistFolderTotalsIsolateCurrenciesAndApplyRefreshedPrices() throws {
        let temporary = try TemporaryStore()
        let desk = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.com/desk"))),
                title: "Desk",
                product: ProductSnapshot(price: "$300.00", currency: "USD")
            ),
            reaction: like, method: .browserExtension, date: start
        )
        let lamp = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.com/lamp"))),
                title: "Lamp",
                product: ProductSnapshot(price: "$50.00", currency: "USD")
            ),
            reaction: like, method: .browserExtension, date: start.addingTimeInterval(10)
        )
        let kettleEUR = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.eu/kettle"))),
                title: "Kettle",
                product: ProductSnapshot(price: "€120,00", currency: "EUR")
            ),
            reaction: like, method: .browserExtension, date: start.addingTimeInterval(20)
        )
        let cameraLove = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.jp/camera"))),
                title: "Camera",
                product: ProductSnapshot(price: "¥85,000", currency: "JPY")
            ),
            reaction: love, method: .browserExtension, date: start.addingTimeInterval(30)
        )

        let reactionsByID = [like.id: like, love.id: love]
        // Desk dropped from $300 -> $250 in latest refreshed observation.
        let latestByID: [ItemID: PriceObservation] = [
            desk.id: PriceObservation(observedAt: start.addingTimeInterval(600), price: "$250.00", currency: "USD"),
        ]

        let totals = WishlistFolderTotal.totals(
            for: [desk, lamp, kettleEUR, cameraLove],
            reactionsByID: reactionsByID,
            latestObservationsByID: latestByID
        )
        #expect(totals.count == 3)

        let likeEUR = try #require(totals.first { $0.reactionID == like.id && $0.currency == "EUR" })
        #expect(likeEUR.itemCount == 1)
        #expect(likeEUR.totalAmount == Decimal(120))
        #expect(likeEUR.formattedTotal.hasPrefix("€"))

        let likeUSD = try #require(totals.first { $0.reactionID == like.id && $0.currency == "USD" })
        #expect(likeUSD.itemCount == 2)
        #expect(likeUSD.totalAmount == Decimal(300)) // $250 refreshed + $50 saved
        #expect(likeUSD.formattedTotal.hasPrefix("$"))

        let loveJPY = try #require(totals.first { $0.reactionID == love.id && $0.currency == "JPY" })
        #expect(loveJPY.itemCount == 1)
        #expect(loveJPY.totalAmount == Decimal(85_000))
        #expect(loveJPY.formattedTotal.hasPrefix("¥"))
    }

    @Test func queryServiceFiltersByEntityAndSavedSmartSearchRoundTripsEntityFilter() throws {
        struct StubEntities: EntityProviding {
            let isAvailable = true
            let entitiesByID: [ItemID: [ExtractedEntity]]
            func entitySummary(for itemID: ItemID) -> ItemEntitySummary {
                ItemEntitySummary(entities: entitiesByID[itemID] ?? [])
            }
            func matchingItemIDs(for filter: EntityFilter) -> Set<ItemID> {
                Set(entitiesByID.compactMap { id, list in
                    list.contains(where: { filter.matches($0) }) ? id : nil
                })
            }
        }

        let temporary = try TemporaryStore()
        let swiftItem = try temporary.store.save(
            Capture(content: .text("Notes on apple/swift compiler"), title: "Swift Compiler"),
            reaction: like, method: .clipboard, date: start
        )
        let rustItem = try temporary.store.save(
            Capture(content: .text("Notes on rust-lang/rust compiler"), title: "Rust Compiler"),
            reaction: like, method: .clipboard, date: start.addingTimeInterval(10)
        )

        let entities = StubEntities(entitiesByID: [
            swiftItem.id: [
                ExtractedEntity(kind: .githubRepo, value: "apple/swift"),
                ExtractedEntity(kind: .programmingLanguage, value: "Swift"),
            ],
            rustItem.id: [
                ExtractedEntity(kind: .githubRepo, value: "rust-lang/rust"),
                ExtractedEntity(kind: .programmingLanguage, value: "Rust"),
            ],
        ])

        let service = QueryService(store: temporary.store, entities: entities)
        let snapshot = temporary.store.snapshot()

        let byRepo = service.execute(
            ItemQuery(entityFilter: EntityFilter(kind: .githubRepo, value: "apple/swift")),
            in: snapshot
        )
        #expect(byRepo.matches.map(\.item.id) == [swiftItem.id])

        let byLanguage = service.execute(
            ItemQuery(words: ["compiler"], entityFilter: EntityFilter(kind: .programmingLanguage, value: "rust")),
            in: snapshot
        )
        #expect(byLanguage.matches.map(\.item.id) == [rustItem.id])

        // SavedSmartSearch encodes/decodes entityFilter and preserves backwards compatibility for legacy JSON.
        let saved = SavedSmartSearch(
            name: "Swift Repos",
            entityFilter: EntityFilter(kind: .githubRepo, value: "apple/swift")
        )
        let encoded = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(SavedSmartSearch.self, from: encoded)
        #expect(decoded.entityFilter == EntityFilter(kind: .githubRepo, value: "apple/swift"))
        #expect(decoded.makeItemQuery().entityFilter == EntityFilter(kind: .githubRepo, value: "apple/swift"))

        let legacyJSON = #"{"name":"Legacy","productsOnly":false,"ranking":"newestFirst"}"#
        let legacyDecoded = try JSONDecoder().decode(SavedSmartSearch.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.name == "Legacy")
        #expect(legacyDecoded.entityFilter == nil)
    }
}
