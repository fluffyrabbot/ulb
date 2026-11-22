import Foundation
import Testing
@testable import LikeButtonCore

struct StoreRelocationTests {
    private func reaction(_ store: ItemStore) throws -> Reaction {
        try #require(store.reactions().first)
    }

    private func saveText(_ text: String, in store: ItemStore) throws -> Item {
        try store.save(Capture(content: .text(text), title: text), reaction: reaction(store), method: .clipboard)
    }

    private func makeFolder(_ temporary: TemporaryStore, _ name: String) throws -> URL {
        let folder = temporary.directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aFolderIsEmptyAStoreOrOther() throws {
        let temporary = try TemporaryStore()
        #expect(StoreFolderContents.of(temporary.store.rootDirectory) == .store)

        let empty = try makeFolder(temporary, "empty")
        try Data().write(to: empty.appending(path: ".DS_Store"))
        #expect(StoreFolderContents.of(empty) == .empty)

        // A store copied without its order still has the record of each reaction.
        let copied = try makeFolder(temporary, "copied")
        let folder = try makeFolder(temporary, "copied/❤️ Love")
        try Data("{}".utf8).write(to: folder.appending(path: ItemStore.reactionRecordFileName))
        #expect(StoreFolderContents.of(copied) == .store)

        let other = try makeFolder(temporary, "other")
        try Data("notes".utf8).write(to: other.appending(path: "notes.txt"))
        #expect(StoreFolderContents.of(other) == .other)
    }

    @Test func aMoveOnOneVolumeTakesEverythingAndRemovesTheFolder() throws {
        let temporary = try TemporaryStore()
        let saved = try saveText("kept", in: temporary.store)
        let order = temporary.names(in: temporary.store.rootDirectory)
        let destination = try makeFolder(temporary, "moved")

        try temporary.store.move(to: destination, isOnSameVolume: true)

        let moved = ItemStore(rootDirectory: destination)
        #expect(temporary.names(in: destination) == order.filter { !ItemStore.entriesNotMoved.contains($0) })
        #expect(try moved.items().map(\.id) == [saved.id])
        #expect(!FileManager.default.fileExists(atPath: temporary.store.rootDirectory.path(percentEncoded: false)))
    }

    @Test func aMoveToAnotherVolumeCopiesWithWhereEachItemCameFrom() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("quoted"), sourceURL: URL(string: "https://example.com/post"), title: "quoted"),
            reaction: reaction(temporary.store), method: .browserExtension
        )
        let destination = try makeFolder(temporary, "copied")

        try temporary.store.move(to: destination, isOnSameVolume: false)

        let moved = try #require(try ItemStore(rootDirectory: destination).items().first)
        #expect(moved.id == saved.id)
        #expect(moved.provenance == saved.provenance)
        #expect(!FileManager.default.fileExists(atPath: temporary.store.rootDirectory.path(percentEncoded: false)))
    }

    @Test func aMoveLeavesASaveBeingStagedAndTheFolderWithIt() throws {
        let temporary = try TemporaryStore()
        let staging = temporary.store.incomingDirectory.appending(path: "in-progress", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let destination = try makeFolder(temporary, "moved")

        try temporary.store.move(to: destination, isOnSameVolume: true)

        #expect(temporary.names(in: temporary.store.rootDirectory) == [ItemStore.incomingDirectoryName])
        #expect(StoreFolderContents.of(destination) == .store)
    }

    @Test func aMoveIsRefusedWhereTheFolderHoldsAnything() throws {
        let temporary = try TemporaryStore()
        let destination = try makeFolder(temporary, "other")
        try Data("notes".utf8).write(to: destination.appending(path: "notes.txt"))
        let before = temporary.names(in: temporary.store.rootDirectory)

        #expect(throws: (any Error).self) { try temporary.store.move(to: destination, isOnSameVolume: true) }
        #expect(temporary.names(in: temporary.store.rootDirectory) == before)
    }

    @Test(arguments: [true, false])
    func aMoveThatFailsPartWayLeavesTheStoreAsItWas(isOnSameVolume: Bool) throws {
        let temporary = try TemporaryStore()
        _ = try saveText("kept", in: temporary.store)
        let before = temporary.names(in: temporary.store.rootDirectory)
        let destination = try makeFolder(temporary, "taken")
        // A folder named as the last reaction's, as another process might make once
        // the destination was found empty, so the move of that one entry fails.
        let last = try #require(before.last)
        let blocker = try makeFolder(temporary, "taken/\(last)")
        try Data("theirs".utf8).write(to: blocker.appending(path: "theirs.txt"))

        #expect(throws: (any Error).self) { try temporary.store.moveEntries(to: destination, isOnSameVolume: isOnSameVolume) }

        #expect(temporary.names(in: temporary.store.rootDirectory) == before)
        #expect(temporary.names(in: destination) == [last])
        #expect(temporary.names(in: blocker) == ["theirs.txt"])
    }

    @Test func aNewStoreIsInTheHomeFolderAndTheEarlierOneIsLookedForOnlyWhenAllowed() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(StoreLocation.defaultDirectory == home.appending(path: "Universal Like Button", directoryHint: .isDirectory))
        #expect(StoreLocation.standardDirectory(mayLookInDownloads: false) == StoreLocation.defaultDirectory)
        #expect(StoreLocation.isStandard(StoreLocation.defaultDirectory))
        #expect(StoreLocation.isStandard(StoreLocation.earlierDirectory))
        #expect(!StoreLocation.isStandard(URL(fileURLWithPath: "/Volumes/Archive/Likes", isDirectory: true)))
        #expect(StoreLocation.comparablePath(of: URL(fileURLWithPath: "/tmp/a/../b/", isDirectory: true)) == "/tmp/b")
    }
}
