import Foundation
import Testing
@testable import LikeButtonCore

/// What the store holds is never guessed while the file that says it is in the cloud: a
/// change that depends on it waits for it, and an identity is read from the record or not
/// given at all.
struct RecordsInTheCloudTests {
    private let love = Reaction.standard[1]
    private let date = Date(timeIntervalSince1970: 1_800_000_000.25)

    /// The store as it is while the files in `evicted` are in the cloud: still there, with
    /// their extended attributes, but their contents not on this computer.
    private func store(_ temporary: TemporaryStore, evicting evicted: [URL]) -> ItemStore {
        let evicted = Set(evicted.map(\.standardizedFileURL))
        return ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { evicted.contains($0.standardizedFileURL) }
        )
    }

    @Test func aReactionWhoseRecordIsInTheCloudIsNotRewrittenFromAGuess() throws {
        let temporary = try TemporaryStore()
        let x = try temporary.store.ensureReactionFolder(holding: .likeOnX)
        let xRecord = temporary.store.reactionRecordFile(in: temporary.store.folder(of: x))
        let recorded = try Data(contentsOf: xRecord)
        let order = try Data(contentsOf: temporary.store.reactionOrderFile)
        let cloud = store(temporary, evicting: [xRecord])

        // Shown from its folder's name: an identifier made from the title, and no site.
        let shown = try #require(cloud.reactions().first { $0.folderName == x.folderName })
        #expect(shown.externalIdentifier == nil)

        var renamed = shown
        renamed.title = "Liked on X (old)"
        #expect(throws: StoreError.notDownloaded(xRecord)) { try cloud.updateReaction(renamed) }
        #expect(throws: StoreError.notDownloaded(xRecord)) { try cloud.reorderReactions(cloud.reactions().map(\.id).reversed()) }
        #expect(throws: StoreError.notDownloaded(xRecord)) {
            try cloud.addReaction(emoji: "🎵", title: "Music", icon: ReactionIcon(name: "music", tint: .blue))
        }
        #expect(throws: StoreError.notDownloaded(xRecord)) { try cloud.removeReaction("star") }
        #expect(try Data(contentsOf: xRecord) == recorded)
        #expect(try Data(contentsOf: temporary.store.reactionOrderFile) == order)
        #expect(temporary.names(in: temporary.store.folder(of: x)).contains(".reaction.json"))

        // Another reaction, whose record is here, is still edited.
        var star = try #require(cloud.reactions().first { $0.id == "star" })
        star.title = "Starred"
        #expect(try cloud.updateReaction(star).title == "Starred")
    }

    @Test func aLikeWhileItsReactionsRecordIsInTheCloudMakesNoSecondFolder() throws {
        let temporary = try TemporaryStore()
        let first = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        let second = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/2")!, key: "2")
        _ = try temporary.store.record(.likeOnX, givenTo: first, title: "First", date: date)
        let x = try #require(temporary.store.reactions().first { $0.externalIdentifier == ExternalReaction.likeOnX.rawValue })
        let xRecord = temporary.store.reactionRecordFile(in: temporary.store.folder(of: x))
        let folders = temporary.names(in: temporary.store.rootDirectory)
        let cloud = store(temporary, evicting: [xRecord])

        #expect(throws: StoreError.notDownloaded(xRecord)) {
            try cloud.record(.likeOnX, givenTo: second, title: "Second", date: date)
        }
        #expect(throws: StoreError.notDownloaded(xRecord)) { try cloud.withdraw(.likeOnX, from: first) }
        #expect(throws: StoreError.notDownloaded(xRecord)) { try cloud.ensureReactionFolder(holding: .likeOnX) }
        #expect(temporary.names(in: temporary.store.rootDirectory) == folders)

        // Once the record is here, the like is recorded in the one folder, and withdrawn from it.
        #expect(try temporary.store.record(.likeOnX, givenTo: second, title: "Second", date: date).count == 1)
        #expect(try temporary.store.withdraw(.likeOnX, from: first) == 1)
        #expect(temporary.names(in: temporary.store.rootDirectory) == folders)
    }

    @Test func anItemInTheCloudKeepsTheIdentifierItsRecordHolds() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("A note kept in iCloud"), title: "Kept"), reaction: love, method: .clipboard, date: date
        )
        let identifier = try #require(temporary.store.ensureItemUUID(for: saved))
        let file = temporary.store.fileURL(of: saved)
        let cloud = store(temporary, evicting: [file])
        #expect(cloud.itemUUID(of: saved) == identifier)
        #expect(cloud.ensureItemUUID(for: saved) == identifier)

        // A file put in the folder by hand has no record: while it is in the cloud it has no
        // identifier, and none is made up for it.
        let dropped = temporary.store.folder(of: love).appending(path: "Dropped.txt")
        try Data("dropped in Finder".utf8).write(to: dropped)
        let item = try #require(try temporary.store.items().first { $0.id.rawValue.hasSuffix("/Dropped.txt") })
        let cloudWithDropped = store(temporary, evicting: [file, dropped])
        #expect(cloudWithDropped.ensureItemUUID(for: item) == nil)
        #expect(StoreCodec.readRecord(of: dropped)?.itemUUID == nil)

        // Here again, it is given one, and keeps it.
        let given = try #require(temporary.store.ensureItemUUID(for: item))
        #expect(temporary.store.ensureItemUUID(for: item) == given)
        #expect(store(temporary, evicting: [dropped]).itemUUID(of: item) == given)
    }

    @Test func noOrderIsMadeFromAGuessedIdentifier() throws {
        let temporary = try TemporaryStore()
        let x = try temporary.store.ensureReactionFolder(holding: .likeOnX)
        let xRecord = temporary.store.reactionRecordFile(in: temporary.store.folder(of: x))
        try FileManager.default.removeItem(at: temporary.store.reactionOrderFile)

        let cloud = store(temporary, evicting: [xRecord])
        _ = try cloud.prepareReactions()
        #expect(!FileManager.default.fileExists(atPath: temporary.store.reactionOrderFile.path(percentEncoded: false)))

        let order = try temporary.store.prepareReactions().map(\.id)
        #expect(order.contains(x.id))
        #expect(temporary.store.reactionOrder() == order)
    }

    @Test func theOrderInTheCloudIsAskedForAndNamedWhenAChangeWaitsForIt() throws {
        let temporary = try TemporaryStore()
        let cloud = store(temporary, evicting: [temporary.store.reactionOrderFile])
        #expect(throws: StoreError.notDownloaded(temporary.store.reactionOrderFile)) {
            try cloud.reorderReactions(cloud.reactions().map(\.id).reversed())
        }
        let message = StoreError.notDownloaded(temporary.store.reactionOrderFile).localizedDescription
        #expect(message.contains("still downloading"))
    }
}
