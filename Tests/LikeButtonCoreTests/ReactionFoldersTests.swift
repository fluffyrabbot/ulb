import Foundation
import Testing
@testable import LikeButtonCore

/// Reactions as the store's folders: how they are named, read, recorded and edited.
@Suite struct ReactionFoldersTests {
    private let icon = ReactionIcon(name: "music", tint: .purple)

    private func folder(_ temporary: TemporaryStore, _ name: String) -> URL {
        temporary.store.rootDirectory.appending(path: name, directoryHint: .isDirectory)
    }

    @Test func aFolderNameIsALeadingEmojiAndATitle() {
        #expect(Reaction.parse(folderName: "❤️ Love") == ("❤️", "Love"))
        #expect(Reaction.parse(folderName: "👨‍👩‍👧 Family photos") == ("👨‍👩‍👧", "Family photos"))
        #expect(Reaction.parse(folderName: "Love") == (nil, "Love"))
        // Digits and symbols that can be emoji are not, unless drawn as one.
        #expect(Reaction.parse(folderName: "1 thing") == (nil, "1 thing"))
        #expect(Reaction.parse(folderName: "# notes") == (nil, "# notes"))
        // An emoji alone, or with no space after it, is the title.
        #expect(Reaction.parse(folderName: "❤️") == (nil, "❤️"))
        #expect(Reaction.parse(folderName: "❤️Love") == (nil, "❤️Love"))
        #expect(Reaction.folderName(emoji: "❤️", title: "Love") == "❤️ Love")
        #expect(Reaction.folderName(emoji: nil, title: "Love") == "Love")
    }

    @Test func aNewStoreHasTheStandardReactionsRecordedAndInOrder() throws {
        let temporary = try TemporaryStore()
        let reactions = temporary.store.reactions()
        #expect(reactions == Reaction.standard)
        for reaction in reactions {
            #expect(temporary.store.reactionRecord(of: temporary.store.folder(of: reaction))?.id == reaction.id)
        }
        #expect(temporary.store.reactionOrder() == Reaction.standard.map(\.id))
    }

    @Test func folderNamedByAStandardTitleAloneIsRenamedToCarryItsEmojiAndKeepsItsItems() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: folder(temporary, "Love"), withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: folder(temporary, "Love").appending(path: "note.txt"))

        let reactions = try temporary.store.prepareReactions()
        #expect(reactions.map(\.folderName) == ["❤️ Love"])
        #expect(reactions.first?.id == "heart")
        #expect(reactions.first?.icon == ReactionIcon(name: "heart", tint: .red))
        #expect(try temporary.store.items().map(\.id) == ["❤️ Love/note.txt"])
    }

    @Test func aStoreFromBeforeEmojiKeepsTheStandardOrderNotTheOrderOfNames() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        try FileManager.default.removeItem(at: root)
        for name in ["Zebra", "Funny", "Read Later", "Favorite", "Love", "Like"] {
            try FileManager.default.createDirectory(at: folder(temporary, name), withIntermediateDirectories: true)
        }
        // Sorted by name, "❤️ Love" would come before "👍 Like".
        let reactions = try temporary.store.prepareReactions()
        #expect(reactions.map(\.id) == Reaction.standard.map(\.id) + ["zebra"])
        #expect(temporary.store.reactionOrder() == reactions.map(\.id))
    }

    @Test func aFolderMadeInTheFinderIsAReactionWhoseIdentifierSurvivesARename() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.createDirectory(at: folder(temporary, "🎵 Music"), withIntermediateDirectories: false)
        // Read before anything is recorded, then as recorded: the same identifier.
        let unrecorded = try #require(temporary.store.reactions().last)
        #expect(unrecorded.id == "music")
        #expect(unrecorded.emoji == "🎵")
        #expect(unrecorded.title == "Music")
        #expect(unrecorded.icon == ReactionIcon(name: "music", tint: .purple))
        try temporary.store.prepareReactions()
        #expect(temporary.store.reactionRecord(of: folder(temporary, "🎵 Music"))?.id == "music")

        try FileManager.default.moveItem(at: folder(temporary, "🎵 Music"), to: folder(temporary, "🎶 Songs"))
        let renamed = try #require(temporary.store.reactions().last)
        #expect(renamed.id == "music")
        #expect(renamed.title == "Songs")
    }

    @Test func aCopiedFolderGetsAnIdentifierOfItsOwn() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.copyItem(at: folder(temporary, "❤️ Love"), to: folder(temporary, "❤️ Love copy"))
        let reactions = try temporary.store.prepareReactions()
        let identifiers = reactions.map(\.id)
        #expect(Set(identifiers).count == identifiers.count)
        #expect(reactions.first { $0.folderName == "❤️ Love" }?.id == "heart")
        #expect(reactions.first { $0.folderName == "❤️ Love copy" }?.id == "love-copy")
    }

    @Test func anAddedReactionIsAFolderPlacedLast() throws {
        let temporary = try TemporaryStore()
        let added = try temporary.store.addReaction(emoji: "🎵", title: " Music ", icon: icon)
        #expect(added.id == "music")
        #expect(added.folderName == "🎵 Music")
        #expect(temporary.store.reactions().last == added)
        // A reaction without an emoji is named by its title alone.
        let plain = try temporary.store.addReaction(emoji: nil, title: "Recipes", icon: icon)
        #expect(FileManager.default.fileExists(atPath: folder(temporary, "Recipes").path(percentEncoded: false)))
        #expect(temporary.store.reactions().map(\.id).suffix(2) == [added.id, plain.id])
    }

    @Test func problemsAreFoundBeforeAnythingIsMade() throws {
        let temporary = try TemporaryStore()
        let reactions = temporary.store.reactions()
        #expect(ReactionProblem.of(emoji: "🎵", title: "  ", among: reactions) == .emptyTitle)
        #expect(ReactionProblem.of(emoji: "🎵", title: "love", among: reactions) == .duplicateTitle("Love"))
        #expect(ReactionProblem.of(emoji: "🎵", title: "a/b", among: reactions) == .forbiddenCharacter)
        #expect(ReactionProblem.of(emoji: "🎵", title: ".hidden", among: reactions) == .forbiddenCharacter)
        #expect(ReactionProblem.of(emoji: "ab", title: "Music", among: reactions) == .notOneEmoji)
        #expect(ReactionProblem.of(emoji: "🎵", title: String(repeating: "x", count: 41), among: reactions) == .titleTooLong)
        // Renaming a reaction to its own title, in other case, is no duplicate.
        #expect(ReactionProblem.of(emoji: "❤️", title: "LOVE", among: reactions, excluding: "heart") == nil)
        #expect(throws: ReactionProblem.duplicateTitle("Like")) {
            try temporary.store.addReaction(emoji: nil, title: "Like", icon: icon)
        }
        for number in 1...4 { try temporary.store.addReaction(emoji: nil, title: "Extra \(number)", icon: icon) }
        #expect(temporary.store.reactions().count == Reaction.maximumCount)
        #expect(throws: ReactionProblem.tooMany) {
            try temporary.store.addReaction(emoji: nil, title: "One too many", icon: icon)
        }
    }

    @Test func renamingAReactionRenamesItsFolderAndItsItemsFollow() throws {
        let temporary = try TemporaryStore()
        var love = try #require(temporary.store.reactions().first { $0.id == "heart" })
        try temporary.store.save(Capture(content: .text("kept")), reaction: love, method: .drop)
        love.emoji = "😍"
        love.title = "Adore"
        love.icon = ReactionIcon(name: "heart", tint: .pink)
        let updated = try temporary.store.updateReaction(love)
        #expect(updated.folderName == "😍 Adore")
        #expect(temporary.store.reactions().first { $0.id == "heart" } == updated)
        #expect(try temporary.store.items().map(\.reactionIdentifier) == ["heart"])
        #expect(try temporary.store.items().first?.id.hasPrefix("😍 Adore/") == true)
        // A change of case alone is a rename too.
        var lower = updated
        lower.title = "adore"
        #expect(try temporary.store.updateReaction(lower).folderName == "😍 adore")
        #expect(temporary.names(in: temporary.store.rootDirectory).contains("😍 adore"))
    }

    @Test func aRenameNeverReplacesAnotherFolder() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.createDirectory(at: folder(temporary, ".taken"), withIntermediateDirectories: false)
        var love = try #require(temporary.store.reactions().first { $0.id == "heart" })
        love.emoji = nil
        // "Love" is free, as the reaction's folder is "❤️ Love"; a hidden folder is not a reaction.
        #expect(try temporary.store.updateReaction(love).folderName == "Love")
        // A file in the root is no reaction, but its name is taken all the same.
        try Data([1]).write(to: temporary.store.rootDirectory.appending(path: "😍 Love"))
        love = try #require(temporary.store.reactions().first { $0.id == "heart" })
        love.emoji = "😍"
        #expect(throws: ItemStore.StoreError.nameTaken("😍 Love")) { try temporary.store.updateReaction(love) }
        #expect(temporary.store.reactions().first { $0.id == "heart" }?.folderName == "Love")
    }

    @Test func reactionsAreReorderedAndOnesLeftOutFollow() throws {
        let temporary = try TemporaryStore()
        try temporary.store.reorderReactions(["laugh", "heart", "nonexistent"])
        #expect(temporary.store.reactions().map(\.id) == ["laugh", "heart", "thumbs-up", "star", "bookmark"])
    }

    @Test func aRemovedReactionsItemsCanMoveToAnotherFirst() throws {
        let temporary = try TemporaryStore()
        let reactions = temporary.store.reactions()
        let like = reactions[0], love = reactions[1]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try temporary.store.save(Capture(content: .text("same")), reaction: like, method: .drop, date: date)
        try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .drop, date: date)

        try temporary.store.removeReaction(love.id, movingItemsTo: like.id)
        #expect(!temporary.store.reactions().contains { $0.id == love.id })
        let prefix = ItemStore.datePrefix(of: date)
        #expect(try temporary.store.items().map(\.id).sorted() == ["👍 Like/\(prefix) same 2.txt", "👍 Like/\(prefix) same.txt"])
        // Moved items keep their record.
        #expect(try temporary.store.items().allSatisfy { $0.provenance.method == .drop })
        #expect(temporary.names(in: temporary.trash) == ["❤️ Love"])
        #expect(!temporary.store.reactionOrder().contains(love.id))

        // Without a destination the folder goes to the Trash with its items.
        try temporary.store.removeReaction(like.id)
        #expect(try temporary.store.items().isEmpty)
        for reaction in temporary.store.reactions().dropFirst() { try temporary.store.removeReaction(reaction.id) }
        #expect(throws: ItemStore.StoreError.lastReaction) {
            try temporary.store.removeReaction(temporary.store.reactions()[0].id)
        }
    }

    @Test func aPictureIsAHiddenFileOfTheFolder() throws {
        let temporary = try TemporaryStore()
        try temporary.store.setImage(Data([0x89, 0x50]), of: "star")
        let star = try #require(temporary.store.reactions().first { $0.id == "star" })
        #expect(star.hasImage)
        #expect(temporary.names(in: temporary.store.folder(of: star)) == [".reaction.png"])
        try temporary.store.setImage(nil, of: "star")
        #expect(temporary.store.reactions().first { $0.id == "star" }?.hasImage == false)
    }

    @Test func anIconIsSuggestedFromTheEmojiThenTheTitle() {
        #expect(ReactionIcon.suggestion(emoji: "❤️", title: "Anything") == ReactionIcon(name: "heart", tint: .red))
        #expect(ReactionIcon.suggestion(emoji: "❤", title: "Anything") == ReactionIcon(name: "heart", tint: .red))
        #expect(ReactionIcon.suggestion(emoji: nil, title: "Weekend recipes") == ReactionIcon(name: "tools-kitchen-2", tint: .orange))
        #expect(ReactionIcon.suggestion(emoji: "🦄", title: "Zzz") == ReactionIcon(name: "mood-smile", tint: .blue))
    }
}
