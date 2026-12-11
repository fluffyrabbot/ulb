import Foundation
import Testing
@testable import LikeButtonCore

/// Giving a store a set of reactions: what it gains and loses, and what it keeps.
@Suite struct ReactionSetChangeTests {
    private let icon = ReactionIcon(name: "paw", tint: .gray)

    private func set(_ identifiers: ReactionID...) throws -> ReactionSet {
        ReactionSet(entries: try identifiers.map { try #require(ReactionRegistry.entry(identifiedBy: $0)) })
    }

    /// Puts a file in a reaction's folder, so the reaction holds an item.
    private func keepSomething(in identifier: ReactionID, of store: ItemStore) throws {
        let reaction = try #require(store.reactions().first { $0.id == identifier })
        try Data("kept".utf8).write(to: store.folder(of: reaction).appending(path: "note.txt"))
    }

    private func identifiers(_ store: ItemStore) -> [ReactionID] {
        store.reactions().map(\.id)
    }

    // MARK: - A store

    @Test func theStandardSetChangesNothingInANewStore() throws {
        let temporary = try TemporaryStore()
        let change = try temporary.store.apply(.standard)
        #expect(change.isEmpty)
        #expect(change.added.isEmpty && change.removed.isEmpty && change.omitted.isEmpty)
        #expect(change.order == Reaction.standard.map(\.id))
        #expect(temporary.store.reactions() == Reaction.standard)
        #expect(temporary.names(in: temporary.trash).isEmpty)
    }

    @Test func aNewStoreGainsTheSetsReactionsAndLosesTheOthersInTheSetsOrder() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let chosen = try set("dislike", "thumbs-up", "bait")

        let change = try store.apply(chosen)
        #expect(change.added.map(\.id) == ["dislike", "bait"])
        #expect(change.removed.map(\.id) == ["heart", "star", "bookmark", "laugh"])
        #expect(change.omitted.isEmpty)
        #expect(change.order == ["dislike", "thumbs-up", "bait"])
        #expect(!change.isEmpty)

        #expect(store.reactions() == chosen.entries.map(\.reaction))
        #expect(store.reactionOrder() == ["dislike", "thumbs-up", "bait"])
        #expect(temporary.names(in: store.rootDirectory) == [".reaction-order", ItemStore.storeLockFileName, "🎣 Bait", "👍 Like", "👎 Dislike"])
        // Each folder made has its record, so the store needs nothing more done to it.
        #expect(store.reactionsIfPrepared() == chosen.entries.map(\.reaction))
        // What went is in the Trash, not gone.
        #expect(temporary.names(in: temporary.trash) == ["⭐️ Favorite", "❤️ Love", "🔖 Read Later", "😂 Funny"].sorted())
        #expect(ReactionSet(of: store.reactions()) == chosen)

        // Given the same set again, the store is left as it is.
        #expect(try store.apply(chosen).isEmpty)
        #expect(store.reactions() == chosen.entries.map(\.reaction))
    }

    @Test func aReactionThatHoldsAnItemStaysAfterTheSets() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        try keepSomething(in: "star", of: store)

        let change = try store.apply(try set("bait", "heart"))
        #expect(change.removed.map(\.id) == ["thumbs-up", "bookmark", "laugh"])
        #expect(identifiers(store) == ["bait", "heart", "star"])
        #expect(try store.items().map(\.id) == ["⭐️ Favorite/note.txt"])
    }

    @Test func whatAPersonMadeOrRenamedStaysThoughItHoldsNothing() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let zebra = try store.addReaction(emoji: "🦓", title: "Zebra", icon: icon)
        var funny = try #require(store.reactions().first { $0.id == "laugh" })
        funny.title = "Jokes"
        try store.updateReaction(funny)

        let change = try store.apply(try set("meh"))
        #expect(change.added.map(\.id) == ["meh"])
        #expect(change.removed.map(\.id) == ["thumbs-up", "heart", "star", "bookmark"])
        #expect(identifiers(store) == ["meh", "laugh", zebra.id])
        #expect(store.reactions().map(\.title) == ["Meh", "Jokes", "Zebra"])
    }

    @Test func aRenamedReactionStandsForItsEntryAndKeepsItsName() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        var love = try #require(store.reactions().first { $0.id == "heart" })
        love.title = "Adore"
        love.emoji = "💘"
        try store.updateReaction(love)

        let change = try store.apply(try set("star", "heart"))
        #expect(change.added.isEmpty)
        #expect(change.removed.map(\.id) == ["thumbs-up", "bookmark", "laugh"])
        #expect(identifiers(store) == ["star", "heart"])
        #expect(store.reactions().map(\.folderName) == ["⭐️ Favorite", "💘 Adore"])
    }

    @Test func aReactionWithAnEntrysTitleStandsForItWhateverItsIdentifier() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        var zebra = try store.addReaction(emoji: "🦓", title: "Zebra", icon: icon)
        zebra.title = "meh"
        try store.updateReaction(zebra)
        try keepSomething(in: "thumbs-up", of: store)

        let change = try store.apply(try set("meh", "thumbs-up"))
        #expect(change.added.isEmpty)
        #expect(change.omitted.isEmpty)
        #expect(identifiers(store) == [zebra.id, "thumbs-up"])
        #expect(store.reactions().map(\.folderName) == ["🦓 meh", "👍 Like"])
    }

    @Test func theRecordOfAnExternalReactionIsLeftAsItIs() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        try store.record(.likeOnX, givenTo: ExternalReaction.Subject(address: URL(string: "https://example.com/1")!, key: "1"))
        let external = try #require(store.reactions().first { $0.isExternal })
        let itemCount = try store.items().count

        let change = try store.apply(try set("bait"))
        #expect(change.order == ["bait"])
        #expect(store.reactions().filter { !$0.isExternal }.map(\.id) == ["bait"])
        #expect(store.reactions().filter(\.isExternal) == [external])
        #expect(try store.items().count == itemCount)
    }

    @Test func aSetWithNoEntryChangesNothing() throws {
        let temporary = try TemporaryStore()
        let change = try temporary.store.apply(ReactionSet(entries: [], customCount: 4))
        #expect(change.isEmpty)
        #expect(temporary.store.reactions() == Reaction.standard)
    }

    @Test func aStoreNotYetMadeIsMadeReadyAndThenGivenTheSet() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.removeItem(at: temporary.store.rootDirectory)
        try temporary.store.apply(try set("heart", "cursed"))
        #expect(identifiers(temporary.store) == ["heart", "cursed"])
    }

    // MARK: - The change alone

    private func custom(_ title: String) -> Reaction {
        Reaction(id: ReactionID(title.lowercased()), emoji: nil, title: title, icon: icon)
    }

    @Test func theButtonGainsOnlyWhatItHasRoomFor() throws {
        // Nine reactions that all hold something: there is room for none.
        let full = Reaction.standard + ["A", "B", "C", "D"].map(custom)
        let none = ReactionSetChange(applying: try set("meh", "bait"), to: full, itemCount: { _ in 1 })
        #expect(none.added.isEmpty)
        #expect(none.omitted.map(\.id) == ["meh", "bait"])
        #expect(none.isEmpty)
        #expect(none.order == full.map(\.id))

        // Five that stay leave room for four, taken in the set's order.
        let some = ReactionSetChange(
            applying: try set("meh", "dislike", "heart", "awful", "bait", "slop"), to: Reaction.standard, itemCount: { _ in 1 }
        )
        #expect(some.added.map(\.id) == ["meh", "dislike", "awful", "bait"])
        #expect(some.omitted.map(\.id) == ["slop"])
        #expect(some.removed.isEmpty)
        #expect(some.order == ["meh", "dislike", "heart", "awful", "bait", "thumbs-up", "star", "bookmark", "laugh"])
        #expect(some.order.count == Reaction.maximumCount)

        // What goes makes room.
        let emptied = ReactionSetChange(
            applying: try set("meh", "dislike", "awful", "bait", "slop", "ads", "receipts", "red-flag", "cursed", "nice"),
            to: Reaction.standard, itemCount: { _ in 0 }
        )
        #expect(emptied.removed.map(\.id) == Reaction.standard.map(\.id))
        #expect(emptied.added.count == Reaction.maximumCount)
        #expect(emptied.omitted.map(\.id) == ["nice"])
    }

    @Test func onlyAMoveInTheOrderIsAChangeToo() throws {
        let change = ReactionSetChange(
            applying: ReactionSet(entries: ReactionSet.standard.entries.reversed()), to: Reaction.standard, itemCount: { _ in 0 }
        )
        #expect(change.added.isEmpty && change.removed.isEmpty)
        #expect(change.order == Reaction.standard.map(\.id).reversed())
        #expect(!change.isEmpty)
    }

    @Test func anEntryWhoseTitleAnotherReactionKeepsIsOmitted() throws {
        // The reaction recorded as Love is now titled Meh: it stands for Love, and
        // there cannot be a second Meh beside it.
        let love = Reaction(id: "heart", emoji: "❤️", title: "Meh", icon: icon)
        let change = ReactionSetChange(applying: try set("heart", "meh", "bait"), to: [love], itemCount: { _ in 0 })
        #expect(change.added.map(\.id) == ["bait"])
        #expect(change.omitted.map(\.id) == ["meh"])
        #expect(change.order == ["heart", "bait"])

        // Nor beside the record of an external reaction a person gave the title.
        let record = Reaction(id: "liked-on-x", emoji: "🤍", title: "Bait", icon: icon, externalIdentifier: "x-like")
        let beside = ReactionSetChange(applying: try set("bait", "meh"), to: Reaction.standard + [record], itemCount: { _ in 0 })
        #expect(beside.added.map(\.id) == ["meh"])
        #expect(beside.omitted.map(\.id) == ["bait"])
        #expect(beside.order == ["meh"])
    }

    @Test func aButtonIsNeverLeftWithoutAReaction() throws {
        let record = Reaction(id: "liked-on-x", emoji: "🤍", title: "Love", icon: icon, externalIdentifier: "x-like")
        let like = Reaction.standard[0]
        let change = ReactionSetChange(applying: try set("heart"), to: [like, record], itemCount: { _ in 0 })
        #expect(change.isEmpty)
        #expect(change.removed.isEmpty && change.added.isEmpty)
        #expect(change.omitted.map(\.id) == ["heart"])
        #expect(change.order == ["thumbs-up"])
    }
}
