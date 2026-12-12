import Foundation
import Testing
@testable import LikeButtonCore

/// A store's identity stays with it when its folder is moved or renamed, and a copy of it is
/// another store.
struct StoreIdentityTests {
    /// A store at `directory` whose known folders are noted in `known`, as the application's are.
    private func store(at directory: URL, known: KnownStores) -> ItemStore {
        ItemStore(rootDirectory: directory, catalogCacheDirectory: nil, knownStores: known)
    }

    private func known(in temporary: TemporaryStore) -> KnownStores {
        KnownStores(file: temporary.directory.appending(path: "known-stores.json"))
    }

    @Test func aStoreHasNoIdentityUntilTheApplicationGivesItOne() throws {
        let temporary = try TemporaryStore()
        let store = store(at: temporary.store.rootDirectory, known: known(in: temporary))
        #expect(store.identity == nil)

        let identity = try #require(try store.establishIdentity())
        #expect(store.identity == identity)
        #expect(try store.establishIdentity() == identity)
        #expect(temporary.names(in: store.rootDirectory).contains(".store.json"))
        // The record is the store's own, never an item or a reaction.
        #expect(store.reactions().map(\.id) == Reaction.standard.map(\.id))
        #expect(try store.items().isEmpty)
    }

    @Test func aRenamedStoreKeepsItsIdentityAndItsCopyIsGivenOneOfItsOwn() throws {
        let temporary = try TemporaryStore()
        let known = known(in: temporary)
        let original = store(at: temporary.store.rootDirectory, known: known)
        let identity = try #require(try original.establishIdentity())

        // Renamed in Finder: the same store.
        let renamed = temporary.directory.appending(path: "Renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: original.rootDirectory, to: renamed)
        let moved = store(at: renamed, known: known)
        #expect(moved.identity == identity)
        #expect(try moved.establishIdentity() == identity)

        // Duplicated in Finder: the copy holds the identifier of a store still here, so it
        // has none until it is opened, and then one of its own.
        let duplicate = temporary.directory.appending(path: "Renamed copy", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: renamed, to: duplicate)
        let copy = store(at: duplicate, known: known)
        #expect(copy.identity == nil)
        let copyIdentity = try #require(try copy.establishIdentity())
        #expect(copyIdentity != identity)
        #expect(copy.identity == copyIdentity)
        #expect(moved.identity == identity)
    }

    @Test func theSameFolderUnderAnotherSpellingIsNotACopyOfItself() throws {
        let temporary = try TemporaryStore()
        let known = known(in: temporary)
        let identity = try #require(try store(at: temporary.store.rootDirectory, known: known).establishIdentity())
        let resolved = temporary.store.rootDirectory.resolvingSymlinksInPath()
        let comparable = StoreLocation.comparablePath(of: resolved)
        // The folder in another case, where the volume ignores case and resolving a path
        // keeps the case it is given, as on Windows. On macOS resolving a path gives the
        // case on disk, and on Linux another case is another folder, so there is nothing to try.
        let spellings = [
            temporary.directory.resolvingSymlinksInPath().appending(path: "STORE", directoryHint: .isDirectory),
        ].filter {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
                && StoreLocation.comparablePath(of: $0.resolvingSymlinksInPath()) != comparable
        }
        for spelling in spellings {
            let spelledOtherwise = store(at: spelling, known: known)
            #expect(spelledOtherwise.identity == identity, "\(spelling.path(percentEncoded: false))")
            #expect(try spelledOtherwise.establishIdentity() == identity)
            #expect(store(at: temporary.store.rootDirectory, known: known).identity == identity)
        }
    }

    @Test func aStoreMadeWhereAnotherWasIsAnotherStore() throws {
        let temporary = try TemporaryStore()
        let known = known(in: temporary)
        let first = store(at: temporary.store.rootDirectory, known: known)
        let identity = try #require(try first.establishIdentity())

        try FileManager.default.removeItem(at: first.rootDirectory)
        let replacement = store(at: temporary.store.rootDirectory, known: known)
        try replacement.prepareReactions()
        #expect(replacement.identity == nil)
        #expect(try replacement.establishIdentity() != identity)
    }

    @Test func aMovedStoreIsNotedWhereItIsNow() throws {
        let temporary = try TemporaryStore()
        let known = known(in: temporary)
        let store = store(at: temporary.store.rootDirectory, known: known)
        let identity = try #require(try store.establishIdentity())
        let destination = temporary.directory.appending(path: "Moved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        try store.move(to: destination)
        #expect(known.folder(of: identity) == StoreLocation.comparablePath(of: destination.resolvingSymlinksInPath()))
        #expect(self.store(at: destination, known: known).identity == identity)
    }

    @Test func aRecordInTheCloudIsLeftAloneAndGivesNoIdentity() throws {
        let temporary = try TemporaryStore()
        let known = known(in: temporary)
        let identity = try #require(try store(at: temporary.store.rootDirectory, known: known).establishIdentity())
        let record = temporary.store.rootDirectory.appending(path: ".store.json")
        let recorded = try Data(contentsOf: record)
        let evicted = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { $0.lastPathComponent == ".store.json" },
            catalogCacheDirectory: nil,
            knownStores: known
        )
        #expect(evicted.identity == nil)
        #expect(try evicted.establishIdentity() == nil)
        #expect(try Data(contentsOf: record) == recorded)
        #expect(store(at: temporary.store.rootDirectory, known: known).identity == identity)
    }

    @Test func storesInTemporaryFoldersAreNotNotedOnThisComputer() {
        let temporaryFolder = FileManager.default.temporaryDirectory.appending(path: "AStore", directoryHint: .isDirectory)
        #expect(KnownStores.default(for: temporaryFolder, environment: [:]) == nil)
        #expect(KnownStores.default(for: temporaryFolder, environment: [KnownStores.environmentKey: "/tmp/known.json"])?.file.path == "/tmp/known.json")
        let home = URL(fileURLWithPath: "/Users/someone/Universal Like Button", isDirectory: true)
        #expect(KnownStores.default(for: home, environment: [KnownStores.disableEnvironmentKey: "1"]) == nil)
        #expect(KnownStores.default(for: home, environment: [:])?.file.lastPathComponent == "known-stores.json")
    }

    @Test func anIdentityIsWrittenAsItsIdentifierAlone() throws {
        let id = StoreID(try #require(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")))
        #expect(String(decoding: try JSONEncoder().encode(id), as: UTF8.self) == #""6F9619FF-8B86-D011-B42D-00C04FC964FF""#)
        #expect(try JSONDecoder().decode(StoreID.self, from: Data(#""6f9619ff-8b86-d011-b42d-00c04fc964ff""#.utf8)) == id)
        #expect(id.description == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
    }
}
