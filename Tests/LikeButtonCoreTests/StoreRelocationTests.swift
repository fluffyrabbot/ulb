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

    @Test func aStoreBeingMovedTakesNothingAndIsStillRead() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let saved = try saveText("kept", in: store)
        let reactions = store.reactions()
        try store.writeMoveMarker(naming: temporary.directory.appending(path: "elsewhere"))
        #expect(store.isBeingMoved())

        let refused = ItemStore.StoreError.beingMoved
        #expect(throws: refused) { try saveText("late", in: store) }
        #expect(throws: refused) { try store.move(saved, to: reactions[1].id) }
        #expect(throws: refused) { try store.copy(saved, to: reactions[1].id) }
        #expect(throws: refused) { try store.remove(saved) }
        #expect(throws: refused) { try store.restore(saved, from: store.fileURL(of: saved)) }
        #expect(throws: refused) { try store.addReaction(emoji: "🧪", title: "Tried", icon: .init(name: "flask", tint: .green)) }
        #expect(throws: refused) { try store.updateReaction(reactions[0]) }
        #expect(throws: refused) { try store.reorderReactions(reactions.map(\.id).reversed()) }
        #expect(throws: refused) { try store.removeReaction(reactions[1].id) }
        #expect(throws: refused) { try store.setImage(nil, of: reactions[0].id) }
        #expect(throws: refused) { try store.apply(ReactionSet(entries: Array(ReactionRegistry.entries.prefix(2)))) }
        let address = try #require(URL(string: "https://x.com/someone/status/1"))
        let post = try #require(ExternalReaction.likeOnX.subject(at: address))
        #expect(throws: refused) { try store.record(.likeOnX, givenTo: post) }
        #expect(throws: refused) { try store.withdraw(.likeOnX, from: post) }

        // What it holds is read as ever, and a store that needs nothing is only read.
        #expect(try store.items().map(\.id) == [saved.id])
        #expect(try store.prepareReactions() == reactions)
        #expect(store.reactions() == reactions)

        try FileManager.default.removeItem(at: store.moveMarker)
        #expect(!store.isBeingMoved())
        _ = try saveText("after", in: store)
        #expect(try store.items().count == 2)
    }

    @Test func aRootBeingEmptiedIsNotMadeReadyAsANewStore() throws {
        let temporary = try TemporaryStore()
        let root = try makeFolder(temporary, "emptied")
        let store = ItemStore(rootDirectory: root)
        try store.writeMoveMarker(naming: temporary.directory.appending(path: "elsewhere"))

        #expect(throws: ItemStore.StoreError.beingMoved) { try store.prepareReactions() }
        #expect(temporary.names(in: root) == [ItemStore.moveMarkerName])
    }

    @Test func aMarkerNotWrittenForAWhileWasLeftByAProcessThatDied() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        try store.writeMoveMarker(naming: temporary.directory.appending(path: "elsewhere"))
        let written = Date()

        #expect(store.isBeingMoved(now: written.addingTimeInterval(ItemStore.staleMoveMarkerAge - 2)))
        #expect(!store.isBeingMoved(now: written.addingTimeInterval(ItemStore.staleMoveMarkerAge + 2)))
    }

    @Test func aStoreIsMarkedForAsLongAsItsMoveTakesAndNoLonger() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let destination = temporary.directory.appending(path: "elsewhere")
        // A marker written again very often: it must still be gone once the move ends.
        for _ in 0..<20 {
            try store.whileMarkedAsBeingMoved(to: destination, refreshingEvery: 0.001) {
                #expect(store.isBeingMoved())
                #expect(throws: ItemStore.StoreError.beingMoved) { try saveText("late", in: store) }
                Thread.sleep(forTimeInterval: 0.005)
            }
            #expect(!FileManager.default.fileExists(atPath: store.moveMarker.path(percentEncoded: false)))
        }
        #expect(!store.isBeingMoved())
        #expect(try store.items().isEmpty)
    }

    @Test func aMoveThatFailsLeavesTheStoreUnmarked() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        struct Failure: Error {}

        #expect(throws: Failure.self) {
            try store.whileMarkedAsBeingMoved(to: temporary.directory.appending(path: "elsewhere")) { throw Failure() }
        }
        #expect(!store.isBeingMoved())
        _ = try saveText("after", in: store)
    }

    @Test(arguments: [true, false])
    func aMoveLeavesNoMarkerInEitherFolder(isOnSameVolume: Bool) throws {
        let temporary = try TemporaryStore()
        _ = try saveText("kept", in: temporary.store)
        let destination = try makeFolder(temporary, "moved")

        try temporary.store.move(to: destination, isOnSameVolume: isOnSameVolume)

        #expect(!temporary.names(in: destination).contains(ItemStore.moveMarkerName))
        #expect(!FileManager.default.fileExists(atPath: temporary.store.rootDirectory.path(percentEncoded: false)))
        #expect(!ItemStore(rootDirectory: destination).isBeingMoved())
    }

    @Test func whatWasPutIntoAFolderAfterItWasCopiedIsCopiedBeforeTheOriginalGoes() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let first = try saveText("first", in: store)
        let folder = store.folder(of: try reaction(store))
        let destination = try makeFolder(temporary, "copied")
        let copy = destination.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: folder, to: copy)
        try ItemStore.copyRecords(from: folder, to: copy)

        // A save that found the store unmarked places its item once the folder is copied.
        let late = try store.save(
            Capture(content: .text("late"), sourceURL: URL(string: "https://example.com/late"), title: "late"),
            reaction: reaction(store), method: .browserExtension
        )
        try ItemStore.copyWhatArrivedLater(in: folder, to: copy)

        let copied = try ItemStore(rootDirectory: destination).items()
        #expect(Set(copied.map(\.id)) == [first.id, late.id])
        #expect(copied.first { $0.id == late.id }?.provenance == late.provenance)
        #expect(copied.first { $0.id == late.id }?.captureDate == late.captureDate)
        // What the copy held already is left as it is.
        #expect(temporary.names(in: copy).count == temporary.names(in: folder).count)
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
