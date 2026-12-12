import Foundation
import Testing
@testable import LikeButtonCore

/// A folder of the store that cannot be read is not an empty one: the snapshot says
/// which it is and why, and keeps every item of the folders it could read.
@Suite struct UnreadableFolderTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    /// Whether a folder's mode keeps this process out of it, which it does not on Windows
    /// or for the superuser, as a test in a container often is.
    static var foldersCanBeClosed: Bool {
        #if os(Windows)
        false
        #else
        geteuid() != 0
        #endif
    }

    private func close(_ folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path(percentEncoded: false))
    }

    private func open(_ folder: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false))
    }

    @Test(.enabled(if: Self.foldersCanBeClosed))
    func aReactionFolderThatCannotBeReadIsSaidToBe() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = Reaction.standard[0], love = Reaction.standard[1]
        let kept = try store.save(Capture(content: .text("kept")), reaction: like, method: .clipboard, date: date)
        _ = try store.save(Capture(content: .text("behind a closed door")), reaction: love, method: .clipboard, date: date)
        #expect(store.snapshot().unreadableFolders.isEmpty)

        let folder = store.rootDirectory.appending(path: love.folderName, directoryHint: .isDirectory)
        try close(folder)
        defer { open(folder) }
        let snapshot = store.snapshot()
        #expect(snapshot.items.map(\.id) == [kept.id])
        #expect(Array(snapshot.unreadableFolders.keys) == [love.folderName])
        #expect(snapshot.unreadableFolders[love.folderName] == "Permission denied")

        open(folder)
        let reopened = store.snapshot()
        #expect(reopened.unreadableFolders.isEmpty)
        #expect(reopened.items.count == 2)
    }

    @Test(.enabled(if: Self.foldersCanBeClosed))
    func aStoreWhoseFolderCannotBeReadIsSaidToBe() throws {
        let temporary = try TemporaryStore()
        try close(temporary.store.rootDirectory)
        defer { open(temporary.store.rootDirectory) }
        let snapshot = temporary.store.snapshot()
        #expect(snapshot.reactions.isEmpty)
        #expect(snapshot.unreadableFolders == ["": "Permission denied"])
    }

    @Test func aFolderThatIsNotThereIsNotSaidToBeUnreadable() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let folder = temporary.store.rootDirectory.appending(path: like.folderName, directoryHint: .isDirectory)
        try FileManager.default.removeItem(at: folder)
        var unreadable: [String: String] = [:]
        #expect(temporary.store.itemRepository.readEntries(for: [like], unreadableFolders: &unreadable).isEmpty)
        #expect(unreadable.isEmpty)
    }
}
