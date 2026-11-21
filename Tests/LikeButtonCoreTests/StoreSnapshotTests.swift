import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StoreSnapshotTests {
    @Test func snapshotReadsReactionsGroupsItemsSizesAndModificationDatesInOnePass() throws {
        let temporary = try TemporaryStore()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let like = Reaction.standard[0]

        let note = try temporary.store.save(Capture(content: .text("hello snapshot")), reaction: like, method: .clipboard, date: date)
        let folder = temporary.store.folder(of: like).appending(path: "Subfolder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        try temporary.store.record(.likeOnX, givenTo: post, date: date.addingTimeInterval(60))
        let bsky = ExternalReaction.Subject(address: URL(string: "https://bsky.app/profile/a.bsky.social/post/2")!, key: "a.bsky.social/2")
        try temporary.store.record(.likeOnBluesky, givenTo: bsky, date: date.addingTimeInterval(120))
        _ = try temporary.store.groupReactions(["x-like"], with: "bluesky-like")

        let snapshot = temporary.store.snapshot()
        #expect(snapshot.reactions == temporary.store.reactions())
        #expect(snapshot.groups == temporary.store.reactionGroups())
        #expect(snapshot.items == (try temporary.store.items()))
        #expect(snapshot.fileSizes[note.id] == Data("hello snapshot".utf8).count)
        #expect(snapshot.fileSizes["👍 Like/Subfolder"] == nil)
        #expect(snapshot.modificationDates[note.id] != nil)
    }

    @Test func snapshotWithPreparingPreparesUnpreparedStore() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.removeItem(at: temporary.store.rootDirectory)
        let snapshot = temporary.store.snapshot(preparing: true)
        #expect(snapshot.reactions == Reaction.standard)
        #expect(snapshot.items.isEmpty)
        #expect(temporary.store.reactionsIfPrepared() == Reaction.standard)
    }
}
