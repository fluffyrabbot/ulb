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
        // A name is written in the composed Unicode form, whichever form the title came in.
        #expect(Array(Reaction.folderName(emoji: "☕️", title: "Cafe\u{301}").unicodeScalars) == Array("☕️ Caf\u{E9}".unicodeScalars))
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
        // What some platform's file systems refuse in a name is refused on all of them.
        for title in [#"a\b"#, "a:b", "a*b", "why?", #"so "called""#, "a<b", "a>b", "a|b", "a/\u{301}b", "bell\u{7}", "etc."] {
            #expect(ReactionProblem.of(emoji: "🎵", title: title, among: reactions) == .forbiddenCharacter, "\(title)")
        }
        #expect(ReactionProblem.forbiddenCharacter.message == #"A name cannot start or end with a dot, or contain / \ : * ? " < > |."#)
        // A folder named for a Windows device is refused; with an emoji before it, it is another name.
        #expect(ReactionProblem.of(emoji: nil, title: "nul", among: reactions) == .deviceName("nul"))
        #expect(ReactionProblem.of(emoji: nil, title: "COM1", among: reactions) == .deviceName("COM1"))
        #expect(ReactionProblem.of(emoji: "🎵", title: "nul", among: reactions) == nil)
        #expect(ReactionProblem.of(emoji: nil, title: "Console", among: reactions) == nil)
        // A title is the same one in either Unicode form.
        let cafe = reactions + [Reaction(id: "cafe", emoji: nil, title: "Caf\u{E9}", icon: icon)]
        #expect(ReactionProblem.of(emoji: nil, title: "CAFE\u{301}", among: cafe) == .duplicateTitle("Caf\u{E9}"))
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

    #if !os(Windows)
    /// Windows makes no folder by these names, so there the case does not arise.
    @Test func aFolderNamedByHandKeepsItsNameWhileOnlyItsFaceIsEdited() throws {
        let temporary = try TemporaryStore()
        try temporary.store.removeReaction("bookmark")
        // Names the application would not write, given in the Finder.
        for name in ["Q: what next", "AUX"] {
            try FileManager.default.createDirectory(at: folder(temporary, name), withIntermediateDirectories: false)
        }
        var question = try #require(try temporary.store.prepareReactions().first { $0.title == "Q: what next" })
        question.icon = icon
        #expect(try temporary.store.updateReaction(question).folderName == "Q: what next")
        question.emoji = "❓"
        #expect(try temporary.store.updateReaction(question).folderName == "❓ Q: what next")
        // A new title follows the rules.
        question.title = "Q: what now"
        #expect(throws: ReactionProblem.forbiddenCharacter) { try temporary.store.updateReaction(question) }

        var device = try #require(temporary.store.reactions().first { $0.title == "AUX" })
        device.icon = icon
        #expect(try temporary.store.updateReaction(device).folderName == "AUX")
        device.emoji = "🎧"
        #expect(try temporary.store.updateReaction(device).folderName == "🎧 AUX")
        // Without its emoji the folder would be the device's name again.
        device.emoji = nil
        #expect(throws: ReactionProblem.deviceName("AUX")) { try temporary.store.updateReaction(device) }
    }
    #endif

    @Test func foldersAreListedByTheComposedFormOfTheirNames() throws {
        // "é" as one character sorts after "f"; as "e" and an accent, before it.
        let names = ["Caf\u{E9}", "Cafe\u{301} au lait", "Caff"]
        let sorted = names.sorted(by: ItemStore.isOrderedBefore)
        #expect(sorted.map { Array($0.unicodeScalars) } == ["Caff", "Caf\u{E9}", "Cafe\u{301} au lait"].map { Array($0.unicodeScalars) })
        // Two names that differ only in form have an order all the same.
        #expect(ItemStore.isOrderedBefore("Cafe\u{301}", "Caf\u{E9}"))
        #expect(!ItemStore.isOrderedBefore("Caf\u{E9}", "Cafe\u{301}"))
        #expect(!ItemStore.isOrderedBefore("Love", "Love"))
    }

    @Test func aNewReactionsIdentifierIsInTheComposedForm() throws {
        let temporary = try TemporaryStore()
        try temporary.store.removeReaction("bookmark")
        let added = try temporary.store.addReaction(emoji: nil, title: "Cafe\u{301}", icon: icon)
        #expect(Array(added.id.unicodeScalars) == Array("caf\u{E9}".unicodeScalars))
        #expect(Array(added.folderName.unicodeScalars) == Array("Caf\u{E9}".unicodeScalars))
    }

    @Test func aReactionsRecordIsAHiddenFileOfItsFolder() throws {
        let temporary = try TemporaryStore()
        let star = try #require(temporary.store.reactions().first { $0.id == "star" })
        let folder = temporary.store.folder(of: star)
        #expect(temporary.names(in: folder) == [".reaction.json"])
        let text = try String(contentsOf: temporary.store.reactionRecordFile(in: folder), encoding: .utf8)
        let record = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(record["id"] as? String == "star")
        #expect(record["version"] as? Int == ItemStore.reactionRecordVersion)
        // The record is no item, and nothing is kept on the folder itself.
        #expect(try temporary.store.items().isEmpty)
        #expect(ExtendedAttribute.value(ItemStore.earlierReactionAttributeName, of: folder) == nil)
    }

    @Test func aFolderCopiedWithItsRecordIsStillThatReaction() throws {
        // The record travels with the folder through anything that copies files, which
        // an attribute on the folder did not.
        let temporary = try TemporaryStore()
        var love = try #require(temporary.store.reactions().first { $0.id == "heart" })
        love.icon = icon
        try temporary.store.updateReaction(love)
        let elsewhere = try TemporaryStore()
        try FileManager.default.removeItem(at: elsewhere.store.rootDirectory)
        try FileManager.default.createDirectory(at: elsewhere.store.rootDirectory, withIntermediateDirectories: true)
        let copy = elsewhere.store.rootDirectory.appending(path: "Anything at all", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
        try Data(contentsOf: temporary.store.reactionRecordFile(in: temporary.store.folder(of: love)))
            .write(to: elsewhere.store.reactionRecordFile(in: copy))
        let reactions = try elsewhere.store.prepareReactions()
        #expect(reactions.map(\.id) == ["heart"])
        #expect(reactions.first?.icon == icon)
        #expect(reactions.first?.title == "Anything at all")
    }

    @Test func aRecordKeptOnTheFolderByAnEarlierVersionIsWrittenToTheFile() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        try FileManager.default.removeItem(at: root)
        let music = folder(temporary, "🎵 Tunes")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        let earlier = Data(#"{"version":1,"id":"music","icon":{"name":"music","tint":"purple"}}"#.utf8)
        do {
            try ExtendedAttribute.set(ItemStore.earlierReactionAttributeName, to: earlier, on: music)
        } catch {
            // A file system that keeps no attributes never held such a record.
            return
        }
        let reactions = try temporary.store.prepareReactions()
        #expect(reactions.map(\.id) == ["music"])
        #expect(reactions.first?.icon == icon)
        #expect(temporary.store.reactionRecordInFile(of: music)?.id == "music")
        #expect(temporary.store.reactionRecordInFile(of: music)?.icon == icon)
        // The earlier record stays where it was, for an earlier version still running,
        // and is read no more: the file is the record.
        #expect(ExtendedAttribute.value(ItemStore.earlierReactionAttributeName, of: music) == earlier)
        var edited = try #require(reactions.first)
        edited.icon = ReactionIcon(name: "heart", tint: .red)
        try temporary.store.updateReaction(edited)
        #expect(temporary.store.reactions().first?.icon == ReactionIcon(name: "heart", tint: .red))
    }

    @Test func aDamagedRecordFileIsWrittenAnew() throws {
        let temporary = try TemporaryStore()
        let star = try #require(temporary.store.reactions().first { $0.id == "star" })
        let file = temporary.store.reactionRecordFile(in: temporary.store.folder(of: star))
        try Data("not a record".utf8).write(to: file)
        // The folder is still the standard reaction its name stands for.
        let reactions = try temporary.store.prepareReactions()
        #expect(reactions.contains { $0.id == "star" && $0.icon == star.icon })
        #expect(temporary.store.reactionRecordInFile(of: temporary.store.folder(of: star))?.id == "star")
    }

    @Test func processesThatMeetOnANewStoreAllReadItWhole() async throws {
        // A browser starts a host for each request, and the first few may all find no
        // store. Each must read the five standard reactions in their order, never a
        // store another is still making.
        for _ in 1...20 {
            let temporary = try TemporaryStore()
            try FileManager.default.removeItem(at: temporary.store.rootDirectory)
            try FileManager.default.createDirectory(at: temporary.store.rootDirectory, withIntermediateDirectories: true)
            let root = temporary.store.rootDirectory
            let read = await withTaskGroup(of: [String].self) { group in
                for _ in 1...8 {
                    group.addTask {
                        let store = ItemStore(rootDirectory: root)
                        return ((try? store.prepareReactions()) ?? store.reactions()).map(\.id)
                    }
                }
                var all: [[String]] = []
                for await identifiers in group { all.append(identifiers) }
                return all
            }
            #expect(read.allSatisfy { $0 == Reaction.standard.map(\.id) }, "\(read)")
            #expect(temporary.store.reactionOrder() == Reaction.standard.map(\.id))
            #expect(!temporary.names(in: root).contains(ItemStore.preparationLockName))
        }
    }

    @Test func aPreparationLockLeftByAProcessThatDiedIsRemoved() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        try FileManager.default.removeItem(at: root)
        let lock = root.appending(path: ItemStore.preparationLockName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * ItemStore.stalePreparationLockAge)],
            ofItemAtPath: lock.path(percentEncoded: false)
        )
        let started = Date()
        #expect(try temporary.store.prepareReactions() == Reaction.standard)
        #expect(Date().timeIntervalSince(started) < ItemStore.preparationLockWait / 2)
        #expect(!temporary.names(in: root).contains(ItemStore.preparationLockName))
    }

    @Test func aStoreIsReadWholeWhileAnotherProcessTakesAndLeavesItsLock() async throws {
        // Outside Apple's platforms a directory listed with its properties was given up
        // whole when an entry went while it was read, so a store read at the moment
        // another process removed its lock looked empty, and a save into it failed.
        let temporary = try TemporaryStore()
        let store = temporary.store
        let expected = try store.prepareReactions().map(\.id)
        let read = await withTaskGroup(of: Set<[String]>.self) { group in
            group.addTask {
                for _ in 1...300 { try? store.withPreparationLock {} }
                return []
            }
            for _ in 1...4 {
                group.addTask {
                    var read = Set<[String]>()
                    for _ in 1...150 { read.insert(store.reactions().map(\.id)) }
                    return read
                }
            }
            var all = Set<[String]>()
            for await some in group { all.formUnion(some) }
            return all
        }
        #expect(read == [expected], "\(read)")
    }

    @Test func aFolderOfItemsIsReadWholeWhileAnItemLeavesIt() async throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let reaction = try #require(try store.prepareReactions().first)
        for number in 1...3 {
            try store.save(
                Capture(content: .link(URL(string: "https://example.com/\(number)")!), title: "Kept \(number)"),
                reaction: reaction, method: nil
            )
        }
        let kept = Set(store.itemFiles(of: reaction).map(\.lastPathComponent))
        #expect(kept.count == 3)
        let folder = store.folder(of: reaction)
        let read = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for number in 1...300 {
                    let passing = folder.appending(path: "Passing \(number).txt")
                    try? Data([1]).write(to: passing)
                    try? FileManager.default.removeItem(at: passing)
                }
                return true
            }
            for _ in 1...4 {
                group.addTask {
                    (1...150).allSatisfy { _ in kept.isSubset(of: store.itemFiles(of: reaction).map(\.lastPathComponent)) }
                }
            }
            var isWhole = true
            for await some in group { isWhole = isWhole && some }
            return isWhole
        }
        #expect(read)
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
        try Data([1]).write(to: temporary.store.folder(of: love).appending(path: "put in by hand.pdf"))
        let byHand = try #require(try temporary.store.items().first { $0.provenance.method == nil })

        try temporary.store.removeReaction(love.id, movingItemsTo: like.id)
        #expect(!temporary.store.reactions().contains { $0.id == love.id })
        let prefix = ItemStore.datePrefix(of: date)
        let items = try temporary.store.items()
        #expect(items.map(\.id).sorted() == ["👍 Like/\(prefix) same 2.txt", "👍 Like/\(prefix) same.txt", "👍 Like/put in by hand.pdf"])
        // Moved items keep their record.
        #expect(items.filter { $0.payload == .text("same") }.allSatisfy { $0.provenance.method == .drop })
        // One that had none is given the date it was read with, where a move would make it today's.
        let moved = try #require(items.first { $0.id == "👍 Like/put in by hand.pdf" })
        #expect(ExtendedAttribute.value(ItemStore.recordAttributeName, of: temporary.store.fileURL(of: moved)) != nil)
        #expect(abs(moved.captureDate.timeIntervalSince(byHand.captureDate)) < 0.001)
        #expect(moved.provenance == byHand.provenance)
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
        #expect(temporary.names(in: temporary.store.folder(of: star)) == [".reaction.json", ".reaction.png"])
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
