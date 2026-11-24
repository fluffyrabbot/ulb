import Foundation
import Testing
@testable import LikeButtonCore

/// Groups of the reactions that hold records of external reactions: which are shown
/// together, and that nothing else of the store changes for it.
@Suite struct ReactionGroupsTests {
    /// A store that holds a record of each of the given external reactions.
    private func store(recording externals: [ExternalReaction]) throws -> TemporaryStore {
        let temporary = try TemporaryStore()
        for (number, external) in externals.enumerated() {
            let subject = ExternalReaction.Subject(address: URL(string: "https://example.com/\(number)")!, key: "\(number)")
            try temporary.store.record(external, givenTo: subject)
        }
        return temporary
    }

    private func members(_ store: ItemStore) -> [[ReactionID]] {
        store.reactionGroups().map(\.members)
    }

    @Test func aReactionDroppedOnAnotherMakesAGroupOfTheTwoAndLeavesTheFoldersAlone() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .starOnGitHub])
        let store = temporary.store
        let before = temporary.names(in: store.rootDirectory).filter { !$0.hasPrefix(".") }
        #expect(store.reactionGroups().isEmpty)

        let group = try #require(try store.groupReactions(["bluesky-like"], with: "x-like"))
        // The one dropped on is first.
        #expect(group.members == ["x-like", "bluesky-like"])
        #expect(store.reactionGroups() == [group])
        // Nothing of the store changes but the groups' own file.
        #expect(temporary.names(in: store.rootDirectory).filter { !$0.hasPrefix(".") } == before)
        #expect(store.reactions().filter(\.isExternal).map(\.id).sorted() == ["bluesky-like", "github-star", "x-like"])
        #expect(try store.items().count == 3)
        // Another instance reads the same groups: they are the store's.
        #expect(ItemStore(rootDirectory: store.rootDirectory).reactionGroups() == [group])
    }

    @Test func aReactionDroppedOnAMemberJoinsItsGroupAndLeavesItsOwn() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .likeOnYouTube, .bookmarkOnX, .starOnGitHub])
        let store = temporary.store
        try store.groupReactions(["bluesky-like"], with: "x-like")
        try store.groupReactions(["youtube-like"], with: "bluesky-like")
        #expect(members(store) == [["x-like", "bluesky-like", "youtube-like"]])

        // A second group, and a member of the first moved to it: a reaction is in one group.
        try store.groupReactions(["github-star"], with: "x-bookmark")
        try store.groupReactions(["youtube-like"], with: "github-star")
        #expect(members(store) == [["x-like", "bluesky-like"], ["x-bookmark", "github-star", "youtube-like"]])

        // A whole group dropped on another joins it, and is a group no longer.
        try store.groupReactions(["x-like", "bluesky-like"], with: "x-bookmark")
        #expect(members(store) == [["x-bookmark", "github-star", "youtube-like", "x-like", "bluesky-like"]])
    }

    @Test func aDropThatChangesNothingLeavesTheGroupsAsTheyAre() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .starOnGitHub])
        let store = temporary.store
        // On itself, and with nothing.
        #expect(try store.groupReactions(["x-like"], with: "x-like") == nil)
        #expect(try store.groupReactions([], with: "x-like") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.reactionGroupsFile.path(percentEncoded: false)))

        let group = try #require(try store.groupReactions(["bluesky-like"], with: "x-like"))
        // A member on another member of its own group, either way, and a group on itself.
        #expect(try store.groupReactions(["bluesky-like"], with: "x-like") == group)
        #expect(try store.groupReactions(["x-like"], with: "bluesky-like") == group)
        #expect(try store.groupReactions(group.members, with: "x-like") == group)
        #expect(store.reactionGroups() == [group])
    }

    @Test func onlyReactionsThatHoldRecordsOfExternalReactionsAreGrouped() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky])
        let store = temporary.store
        // A reaction of the button is neither dropped on nor joins a group, nor is one unknown.
        #expect(throws: ItemStore.StoreError.unknownReaction("heart")) { try store.groupReactions(["x-like"], with: "heart") }
        #expect(throws: ItemStore.StoreError.unknownReaction("nothing")) { try store.groupReactions(["x-like"], with: "nothing") }
        #expect(try store.groupReactions(["heart", "nothing"], with: "x-like") == nil)
        #expect(store.reactionGroups().isEmpty)
        #expect(try store.groupReactions(["heart", "bluesky-like"], with: "x-like")?.members == ["x-like", "bluesky-like"])
    }

    @Test func aReactionTakenOutIsShownByItselfAndAGroupOfOneIsNoGroup() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .likeOnYouTube])
        let store = temporary.store
        try store.groupReactions(["bluesky-like", "youtube-like"], with: "x-like")
        try store.removeReactionFromGroup("bluesky-like")
        #expect(members(store) == [["x-like", "youtube-like"]])
        try store.removeReactionFromGroup("x-like")
        #expect(store.reactionGroups().isEmpty)
        #expect(store.recordedReactionGroups().isEmpty)
        // Taking out what is in no group does nothing.
        try store.removeReactionFromGroup("x-like")
        #expect(store.reactions().filter(\.isExternal).count == 3)
    }

    @Test func aGroupPartedLeavesEveryReactionAndItemWhereItWas() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .starOnGitHub])
        let store = temporary.store
        let group = try #require(try store.groupReactions(["bluesky-like", "github-star"], with: "x-like"))
        let items = try store.items().map(\.id).sorted()
        try store.removeReactionGroup(group.id)
        #expect(store.reactionGroups().isEmpty)
        #expect(try store.items().map(\.id).sorted() == items)
        #expect(store.reactions().filter(\.isExternal).count == 3)
        // Parting a group that is not there does nothing.
        try store.removeReactionGroup(group.id)
    }

    @Test func aRecordIsStillWithdrawnFromAReactionInAGroup() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky])
        let store = temporary.store
        try store.groupReactions(["bluesky-like"], with: "x-like")
        let subject = try #require(ExternalReaction.likeOnX.subject(at: URL(string: "https://x.com/NASA/status/77")!))
        try store.record(.likeOnX, givenTo: subject)
        #expect(store.isOnRecord(subject, of: .likeOnX))
        #expect(try store.withdraw(.likeOnX, from: subject) == 1)
        #expect(!store.isOnRecord(subject, of: .likeOnX))
        // And one given again is recorded under its own reaction, in the group still.
        try store.record(.likeOnX, givenTo: subject)
        #expect(try store.items().filter { $0.reactionIdentifier == "x-like" }.count == 2)
        #expect(members(store) == [["x-like", "bluesky-like"]])
    }

    @Test func aGroupWhoseReactionIsGoneIsShownWithoutItAndTakesItBack() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .likeOnYouTube])
        let store = temporary.store
        try store.groupReactions(["bluesky-like", "youtube-like"], with: "x-like")
        try store.removeReaction("youtube-like")
        #expect(members(store) == [["x-like", "bluesky-like"]])
        try store.removeReaction("bluesky-like")
        // One reaction is no group, though the file still lists the others.
        #expect(store.reactionGroups().isEmpty)
        // A like given on Bluesky again makes its reaction again, which is in the group as before.
        try store.record(.likeOnBluesky, givenTo: ExternalReaction.Subject(address: URL(string: "https://example.com/9")!, key: "9"))
        #expect(members(store) == [["x-like", "bluesky-like"]])
    }

    @Test func aGroupsFileThatCannotBeReadIsNoGroupsAndIsWrittenOverByTheNextEdit() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky])
        let store = temporary.store
        try Data("not json".utf8).write(to: store.reactionGroupsFile)
        #expect(store.reactionGroups().isEmpty)
        // What a later version wrote in another form is left unread.
        try Data(#"{"version":2,"groups":[{"id":"group-a","members":["x-like","bluesky-like"]}]}"#.utf8).write(to: store.reactionGroupsFile)
        #expect(store.reactionGroups().isEmpty)
        try Data(#"{"version":1,"groups":[{"id":"group-a","members":["x-like","bluesky-like"]}]}"#.utf8).write(to: store.reactionGroupsFile)
        #expect(store.reactionGroups() == [ReactionGroup(id: "group-a", members: ["x-like", "bluesky-like"])])
        // The file is hidden, so it is no reaction and no item.
        #expect(store.reactions().count == Reaction.standard.count + 2)
    }

    @Test func aGroupIsNamedForWhatItsReactionsShare() throws {
        let temporary = try store(recording: [.likeOnX, .likeOnBluesky, .likeOnYouTube, .bookmarkOnX, .starOnGitHub, .saveOnPinterest])
        let reactions = temporary.store.reactions()
        func title(_ identifiers: ReactionID...) -> String {
            ReactionGroup.title(of: identifiers.compactMap { identifier in reactions.first { $0.id == identifier } })
        }
        // One gesture on several sites, and several gestures on one site.
        #expect(title("x-like", "bluesky-like", "youtube-like") == "Likes")
        #expect(title("x-like", "x-bookmark") == "X")
        // Nothing shared: the first, and the other or how many others.
        #expect(title("x-like", "github-star") == "Liked on X and Starred on GitHub")
        #expect(title("x-like", "github-star", "pinterest-save") == "Liked on X and 2 more")
        #expect(title("github-star") == "Starred on GitHub")
        #expect(title() == "")

        // Under the group's name a reaction is called by what sets it apart there.
        func titles(_ identifiers: ReactionID...) -> [String] {
            let members = identifiers.compactMap { identifier in reactions.first { $0.id == identifier } }
            return members.map { ReactionGroup.title(of: $0, among: members) }
        }
        #expect(titles("x-like", "bluesky-like", "youtube-like") == ["X", "Bluesky", "YouTube"])
        #expect(titles("x-like", "x-bookmark") == ["Likes", "Bookmarks"])
        #expect(titles("x-like", "github-star") == ["Liked on X", "Starred on GitHub"])
        #expect(titles("github-star") == ["Starred on GitHub"])
        // A reaction of the button, which is in no group, keeps its title.
        #expect(ReactionGroup.title(of: Reaction.standard[0], among: reactions) == Reaction.standard[0].title)
    }
}
