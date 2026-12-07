import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StorageSharingTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private static let clip = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 251) })

    private func source(named name: String, holding bytes: Data, in temporary: TemporaryStore) throws -> URL {
        let folder = temporary.directory.appending(path: "sources-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try bytes.write(to: file)
        return file
    }

    /// Whether two files keep their bytes once, where the file system says; nil where it does not.
    private func shareStorage(_ one: URL, _ other: URL) throws -> Bool? {
        #if canImport(Darwin)
        let first = try VerifiedPath.openFile(one)
        defer { close(first) }
        let second = try VerifiedPath.openFile(other)
        defer { close(second) }
        guard let identifier = StorageSharing.cloneIdentifier(of: first) else { return nil }
        return identifier == StorageSharing.cloneIdentifier(of: second)
        #else
        return nil
        #endif
    }

    /// A file's date as the file system has it now: a `URL` answers again with what it read before.
    private func date(_ key: FileAttributeKey, of file: URL) throws -> Date {
        try #require(FileManager.default.attributesOfItem(atPath: file.nativePath)[key] as? Date)
    }

    private func record(of item: Item, in store: ItemStore) throws -> StoreCodec.Record {
        try #require(StoreCodec.readRecord(of: store.fileURL(of: item)))
    }

    @Test func aCopyOfAnItemSharesItsStorageAndHasItsRecord() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        let video = try source(named: "video.mp4", holding: Self.clip, in: temporary)
        let liked = try #require(try store.record(
            .likeOnX, givenTo: post, copies: [.video(file: video, address: URL(string: "https://video.twimg.com/1.mp4")!)], date: date
        ).first)
        let copy = try store.copy(liked, to: love.id)

        #expect(try Data(contentsOf: store.fileURL(of: copy)) == Self.clip)
        var copiedRecord = try record(of: copy, in: store)
        let likedRecord = try record(of: liked, in: store)
        #expect(copiedRecord.itemUUID != nil)
        #expect(copiedRecord.itemUUID != likedRecord.itemUUID)
        copiedRecord.itemUUID = likedRecord.itemUUID
        #expect(copiedRecord == likedRecord)
        if let shared = try shareStorage(store.fileURL(of: liked), store.fileURL(of: copy)) { #expect(shared) }
    }

    @Test func aFileSavedAgainIsKeptOnceAndEachSaveHasItsOwnRecord() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let first = try store.save(
            Capture(content: .file(source(named: "clip.mp4", holding: Self.clip, in: temporary)), pageURL: URL(string: "https://example.org/one")),
            reaction: like, method: .drop, date: date
        )
        // A save looks for the same bytes among the items the store has read.
        _ = store.snapshot()
        let second = try store.save(
            Capture(content: .file(source(named: "again.mp4", holding: Self.clip, in: temporary)), pageURL: URL(string: "https://example.org/two")),
            reaction: love, method: .drop, date: date.addingTimeInterval(3600)
        )
        var changed = Self.clip
        changed[1000] ^= 0xFF
        let different = try store.save(
            Capture(content: .file(source(named: "other.mp4", holding: changed, in: temporary))), reaction: love, method: .drop, date: date
        )

        #expect(try Data(contentsOf: store.fileURL(of: second)) == Self.clip)
        #expect(try Data(contentsOf: store.fileURL(of: different)) == changed)
        #expect(second.captureDate == date.addingTimeInterval(3600))
        #expect(second.provenance.pageURL == URL(string: "https://example.org/two"))
        #expect(first.provenance.pageURL == URL(string: "https://example.org/one"))
        #expect(try record(of: second, in: store).captureDate == date.addingTimeInterval(3600).unixMilliseconds)
        #expect(temporary.names(in: store.incomingDirectory).isEmpty)
        if let shared = try shareStorage(store.fileURL(of: first), store.fileURL(of: second)) { #expect(shared) }
        if let shared = try shareStorage(store.fileURL(of: first), store.fileURL(of: different)) { #expect(!shared) }
    }

    @Test func thePassMakesDuplicatesShareStorageAndLeavesEveryFileItsOwn() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        // Saved before the store has read anything, so each is kept whole.
        let first = try store.save(
            Capture(content: .file(source(named: "clip.mp4", holding: Self.clip, in: temporary)), pageURL: URL(string: "https://example.org/one")),
            reaction: like, method: .drop, date: date
        )
        let second = try store.save(
            Capture(content: .file(source(named: "clip.mp4", holding: Self.clip, in: temporary)), pageURL: URL(string: "https://example.org/two")),
            reaction: love, method: .browserExtension, date: date.addingTimeInterval(3600)
        )
        let third = try store.save(
            Capture(content: .file(source(named: "clip.mp4", holding: Self.clip, in: temporary))),
            reaction: love, method: .drop, date: date.addingTimeInterval(7200)
        )
        var changed = Self.clip
        changed[1000] ^= 0xFF
        let different = try store.save(
            Capture(content: .file(source(named: "other.mp4", holding: changed, in: temporary))), reaction: like, method: .drop, date: date
        )
        let files = [first, second, third, different].map(store.fileURL(of:))
        if let shared = try shareStorage(files[0], files[1]) { #expect(!shared) }
        let comment = Data("kept".utf8)
        try ExtendedAttribute.set("org.example.comment", to: comment, on: files[1])
        #if canImport(Darwin)
        // Each created at a moment of its own, a day before it was last written to.
        for (index, file) in files.enumerated() {
            let created = Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            try FileManager.default.setAttributes(
                [.creationDate: created, .modificationDate: created.addingTimeInterval(86_400)], ofItemAtPath: file.nativePath
            )
        }
        let creationDatesBefore = try files.map { try date(.creationDate, of: $0) }
        #endif
        let recordsBefore = try [first, second, third, different].map { try record(of: $0, in: store) }
        let datesBefore = try files.map { try date(.modificationDate, of: $0) }
        let itemsBefore = try store.items()

        let report = try store.shareStorageOfDuplicates()

        #if canImport(Darwin)
        #expect(report.isSupported)
        #endif
        #expect(try store.items() == itemsBefore)
        #expect(try [first, second, third, different].map { try record(of: $0, in: store) } == recordsBefore)
        #expect(try files.map { try Data(contentsOf: $0) } == [Self.clip, Self.clip, Self.clip, changed])
        #expect(try files.map { try date(.modificationDate, of: $0) } == datesBefore)
        #expect(temporary.names(in: store.incomingDirectory).isEmpty)
        guard report.isSupported else {
            #expect(report.sharedFileCount == 0)
            return
        }
        #expect(report.sharedFileCount == 2)
        #expect(report.sharedByteCount == Int64(2 * Self.clip.count))
        #expect(report.alreadySharedFileCount == 0)
        #if canImport(Darwin)
        #expect(try files.map { try date(.creationDate, of: $0) } == creationDatesBefore)
        #expect(ExtendedAttribute.value("org.example.comment", of: files[1]) == comment)
        #expect(ExtendedAttribute.value("org.example.comment", of: files[0]) == nil)
        #endif
        if let shared = try shareStorage(files[0], files[1]) { #expect(shared) }
        if let shared = try shareStorage(files[0], files[2]) { #expect(shared) }
        if let shared = try shareStorage(files[0], files[3]) { #expect(!shared) }

        // Each is still a file of its own: writing to one leaves the others as they were.
        let handle = try FileHandle(forWritingTo: files[2])
        try handle.seek(toOffset: 10)
        try handle.write(contentsOf: Data([1, 2, 3]))
        try handle.close()
        #expect(try Data(contentsOf: files[0]) == Self.clip)
        #expect(try Data(contentsOf: files[1]) == Self.clip)

        #if canImport(Darwin)
        let again = try store.shareStorageOfDuplicates()
        #expect(again.sharedFileCount == 0)
        #expect(again.alreadySharedFileCount == 1)
        #endif
    }

    @Test func thePassLeavesTwoSavesOfOnePictureWhole() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let picture = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        let first = try store.save(Capture(content: .image(picture, typeIdentifier: "public.png")), reaction: like, method: .drop, date: date)
        let second = try store.save(
            Capture(content: .image(picture, typeIdentifier: "public.png")), reaction: love, method: .drop,
            date: date.addingTimeInterval(1)
        )
        let before = try [first, second].map { try Data(contentsOf: store.fileURL(of: $0)) }
        #expect(before[0].count == before[1].count)
        #expect(before[0] != before[1])

        let report = try store.shareStorageOfDuplicates()
        #expect(report.sharedFileCount == 0)
        #expect(report.alreadySharedFileCount == 0)
        #expect(try [first, second].map { try Data(contentsOf: store.fileURL(of: $0)) } == before)
        #expect(temporary.names(in: store.incomingDirectory).isEmpty)
    }

    #if !os(Windows)
    @Test func readOnlyDuplicateFilesShareStorageAndKeepTheirPermissions() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let first = try store.save(
            Capture(content: .file(source(named: "readonly.bin", holding: Self.clip, in: temporary))),
            reaction: like, method: .drop, date: date
        )
        let second = try store.save(
            Capture(content: .file(source(named: "readonly.bin", holding: Self.clip, in: temporary))),
            reaction: love, method: .drop, date: date.addingTimeInterval(60)
        )
        let files = [first, second].map(store.fileURL(of:))
        for file in files {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.nativePath)
        }
        let recordsBefore = try [first, second].map { try record(of: $0, in: store) }

        let report = try store.shareStorageOfDuplicates()
        #expect(try [first, second].map { try record(of: $0, in: store) } == recordsBefore)
        #expect(try files.map { try Data(contentsOf: $0) } == [Self.clip, Self.clip])
        for file in files {
            let mode = try #require(FileManager.default.attributesOfItem(atPath: file.nativePath)[.posixPermissions] as? Int)
            #expect(mode & 0o777 == 0o444)
        }
        guard report.isSupported else { return }
        #expect(report.sharedFileCount == 1)
        if let shared = try shareStorage(files[0], files[1]) { #expect(shared) }
    }
    #endif

    @Test func reentrantLocalFileAccessDoesNotDeadlock() throws {
        let result = try VerifiedPath.withLocalFileAccess {
            try VerifiedPath.withLocalFileAccess { 42 }
        }
        #expect(result == 42)
    }
}
