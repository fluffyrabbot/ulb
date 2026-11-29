import Foundation
import Testing
@testable import LikeButtonCore

/// A set of reactions: what it holds of a store's reactions, and its code.
@Suite struct ReactionSetTests {
    private func entries(_ identifiers: ReactionID...) throws -> [ReactionRegistry.Entry] {
        try identifiers.map { try #require(ReactionRegistry.entry(identifiedBy: $0)) }
    }

    @Test func theStandardSetIsTheStandardReactionsInOrder() {
        #expect(ReactionSet.standard.entries.map(\.reaction) == Reaction.standard)
        #expect(ReactionSet.standard.customCount == 0)
    }

    @Test func aSetHoldsEachEntryOnceAndNoFewerThanNoneOfAPersonsOwn() throws {
        let set = ReactionSet(entries: try entries("heart", "bait", "heart", "meh", "bait"), customCount: -3)
        #expect(set.entries.map(\.id) == ["heart", "bait", "meh"])
        #expect(set.customCount == 0)
    }

    @Test func aNewStoresSetIsTheStandardSet() throws {
        let temporary = try TemporaryStore()
        #expect(ReactionSet(of: temporary.store.reactions()) == .standard)
    }

    @Test func aStoresSetCountsWhatAPersonMadeOrRenamedWithoutNamingIt() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        try store.addReaction(emoji: "🦓", title: "Zebra", icon: ReactionIcon(name: "paw", tint: .gray))
        var love = try #require(store.reactions().first { $0.id == "heart" })
        love.title = "Someone"
        try store.updateReaction(love)
        try store.record(.likeOnX, givenTo: ExternalReaction.Subject(address: URL(string: "https://example.com/1")!, key: "1"))
        try store.reorderReactions(["laugh", "thumbs-up"])

        let set = ReactionSet(of: store.reactions())
        #expect(set.entries.map(\.id) == ["laugh", "thumbs-up", "star", "bookmark"])
        // The renamed reaction and the one made by hand; the record of likes on X is neither.
        #expect(set.customCount == 2)
        #expect(set.code == "1.2.5.1.3.4")
        #expect(!set.code.contains("Someone"))
    }

    @Test func aCodeIsTheVersionTheCountOfAPersonsOwnAndTheEntriesNumbers() throws {
        #expect(ReactionSet.standard.code == "1.0.1.2.3.4.5")
        #expect(ReactionSet(entries: try entries("f-this", "thumbs-up", "bait"), customCount: 2).code == "1.2.11.1.24")
        #expect(ReactionSet(entries: []).code == "1.0")
    }

    @Test func everySetIsReadBackFromItsCode() throws {
        let sets = [
            ReactionSet.standard,
            ReactionSet(entries: []),
            ReactionSet(entries: [], customCount: 7),
            ReactionSet(entries: ReactionRegistry.entries, customCount: 3),
            ReactionSet(entries: ReactionRegistry.entries.reversed()),
            ReactionSet(entries: try entries("f-this", "thumbs-up", "bait"), customCount: 2),
        ]
        for set in sets {
            #expect(ReactionSet(code: set.code) == set, "\(set.code)")
            #expect(set.code.count <= ReactionSet.maximumCodeLength, "\(set.code)")
        }
    }

    @Test func aNumberNoEntryHasIsLeftOutAndOneWrittenAgainCountsOnce() throws {
        // 999 is a number a later version might give out.
        let set = try #require(ReactionSet(code: "1.0.2.999.24.2.0.1"))
        #expect(set.entries.map(\.id) == ["heart", "bait", "thumbs-up"])
        #expect(set.code == "1.0.2.24.1")
        // Zeros before a number change nothing.
        #expect(ReactionSet(code: "01.00.002") == ReactionSet(code: "1.0.2"))
    }

    @Test func textThatIsNoCodeOrIsOfAnotherVersionIsNotRead() {
        let texts = [
            "", "1", ".", "1.", ".0", "1..2", "1.0.", "1.0.x", "1.0.-1", "1.0.+1", " 1.0.1", "1.0.1 ", "1.0.1\n",
            "1,0,1", "1.0.1.5e1", "1.0.0x1", "１.0.1", "1.0.١",
            "2.0.1", "0.0.1",
            "1.0.1234567890",
            "1.0" + String(repeating: ".1", count: 600),
        ]
        for text in texts {
            #expect(ReactionSet(code: text) == nil, "\(text.debugDescription)")
        }
        // The longest number read, and a code of the greatest length.
        #expect(ReactionSet(code: "1.123456789.1")?.customCount == 123_456_789)
        let longest = "1.0" + String(repeating: ".1", count: (ReactionSet.maximumCodeLength - 3) / 2)
        #expect(ReactionSet(code: longest)?.entries.map(\.id) == ["thumbs-up"])
    }

    @Test func discordSummaryIncludesRegistryEntriesCustomCountAndOptionalPreviewAddress() throws {
        let singleCustom = ReactionSet(entries: try entries("thumbs-up", "heart"), customCount: 1)
        let withoutPage = singleCustom.discordSummary(pageAddress: nil)
        #expect(withoutPage.contains("**Universal Like Button — Reaction Set**"))
        #expect(withoutPage.contains("👍 Like · ❤️ Love · + 1 custom reaction"))
        #expect(!withoutPage.contains("Preview & import:"))

        let page = try #require(URL(string: "https://example.com/ulb/"))
        let pluralCustom = ReactionSet(entries: try entries("thumbs-up", "star"), customCount: 3)
        let withPage = pluralCustom.discordSummary(pageAddress: page)
        #expect(withPage.contains("👍 Like · ⭐️ Favorite · + 3 custom reactions"))
        #expect(withPage.contains("Preview & import: https://example.com/ulb/#set=\(pluralCustom.code)"))

        let noCustom = ReactionSet(entries: try entries("thumbs-up"))
        #expect(!noCustom.discordSummary(pageAddress: nil).contains("custom reaction"))
    }
}
