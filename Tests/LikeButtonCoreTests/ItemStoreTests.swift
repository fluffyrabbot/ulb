import Foundation
import Testing
@testable import LikeButtonCore

/// A store in a fresh temporary directory, removed when the test ends.
final class TemporaryStore {
    let directory: URL
    let store: ItemStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = ItemStore(rootDirectory: directory.appending(path: "store", directoryHint: .isDirectory))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite struct ItemStoreTests {
    private let heart = Reaction(id: "heart", symbol: "❤️", title: "Love")
    private let date = Date(timeIntervalSince1970: 1_800_000_000.25)

    @Test func emptyStoreHasNoItems() throws {
        let temporary = try TemporaryStore()
        #expect(try temporary.store.items().isEmpty)
    }

    @Test func savedLinkIsReadBackWithProvenance() throws {
        let temporary = try TemporaryStore()
        let capture = Capture(
            content: .link(URL(string: "https://example.com/article")!),
            title: "An article"
        )
        let application = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let saved = try temporary.store.save(
            capture, reaction: heart, method: .drop, application: application, date: date
        )

        let items = try temporary.store.items()
        #expect(items == [saved])
        #expect(items.first?.reactionIdentifier == "heart")
        #expect(items.first?.payload == .link(URL(string: "https://example.com/article")!))
        #expect(items.first?.provenance == Provenance(method: .drop, application: application, title: "An article"))
        #expect(items.first?.captureDate == date)
        #expect(temporary.store.payloadFileURL(of: saved) == nil)
    }

    @Test(arguments: [0.0004, 0.1234567, 0.9996, 1.0 / 3.0, 0.0625])
    func returnedItemEqualsTheStoredRecordForAnyDate(fraction: Double) throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("note")), reaction: heart, method: .drop,
            date: Date(timeIntervalSince1970: 1_800_000_000 + fraction)
        )
        #expect(try temporary.store.items() == [saved])
        #expect(abs(saved.captureDate.timeIntervalSince1970 - (1_800_000_000 + fraction)) < 0.001)
    }

    @Test func savedImageBytesAreWrittenBesideTheRecord() throws {
        let temporary = try TemporaryStore()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let saved = try temporary.store.save(
            Capture(content: .image(bytes, typeIdentifier: "public.png"), sourceURL: URL(string: "https://example.com/a.png")),
            reaction: heart, method: .clipboard, date: date
        )
        #expect(saved.payload == .image(fileName: "image.png"))
        #expect(saved.provenance.sourceURL == URL(string: "https://example.com/a.png"))
        let fileURL = try #require(temporary.store.payloadFileURL(of: saved))
        #expect(try Data(contentsOf: fileURL) == bytes)
    }

    @Test func savedFileIsCopiedAndClassifiedByItsExtension() throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "photo.jpg")
        let notes = temporary.directory.appending(path: "notes.txt")
        try Data([1, 2]).write(to: photo)
        try Data("notes".utf8).write(to: notes)

        let savedPhoto = try temporary.store.save(Capture(content: .file(photo)), reaction: heart, method: .drop, date: date)
        let savedNotes = try temporary.store.save(Capture(content: .file(notes)), reaction: heart, method: .drop, date: date)

        #expect(savedPhoto.payload == .image(fileName: "photo.jpg"))
        #expect(savedNotes.payload == .file(fileName: "notes.txt"))
        try FileManager.default.removeItem(at: notes)
        let copy = try #require(temporary.store.payloadFileURL(of: savedNotes))
        #expect(try Data(contentsOf: copy) == Data("notes".utf8))
    }

    @Test func fileNamedLikeTheRecordIsStoredIntact() throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: ItemStore.recordFileName)
        try Data("{\"mine\": true}".utf8).write(to: file)
        let saved = try temporary.store.save(Capture(content: .file(file)), reaction: heart, method: .drop, date: date)

        #expect(saved.payload == .file(fileName: ItemStore.recordFileName))
        #expect(try temporary.store.items() == [saved])
        let copy = try #require(temporary.store.payloadFileURL(of: saved))
        #expect(try Data(contentsOf: copy) == Data("{\"mine\": true}".utf8))
    }

    @Test func directoryIsRecordedByReference() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .file(temporary.directory)), reaction: heart, method: .drop, date: date
        )
        #expect(saved.payload == .link(temporary.directory))
    }

    @Test func missingFileFailsAndLeavesNothingBehind() throws {
        let temporary = try TemporaryStore()
        let missing = temporary.directory.appending(path: "missing.png")
        #expect(throws: ItemStore.StoreError.fileNotFound(missing)) {
            try temporary.store.save(Capture(content: .file(missing)), reaction: heart, method: .drop)
        }
        #expect(try temporary.store.items().isEmpty)
        let staged = try FileManager.default.contentsOfDirectory(atPath: temporary.store.incomingDirectory.path(percentEncoded: false))
        #expect(staged.isEmpty)
    }

    @Test func itemsAreListedNewestFirst() throws {
        let temporary = try TemporaryStore()
        let older = try temporary.store.save(Capture(content: .text("older")), reaction: heart, method: .drop, date: date)
        let newer = try temporary.store.save(
            Capture(content: .text("newer")), reaction: heart, method: .drop, date: date.addingTimeInterval(0.5)
        )
        #expect(try temporary.store.items().map(\.id) == [newer.id, older.id])
    }

    @Test func itemsCapturedAtTheSameInstantKeepAStableOrder() throws {
        let temporary = try TemporaryStore()
        for index in 0..<8 {
            try temporary.store.save(Capture(content: .text("note \(index)")), reaction: heart, method: .drop, date: date)
        }
        let first = try temporary.store.items().map(\.id)
        #expect(first.count == 8)
        #expect(first == first.sorted { $0.uuidString > $1.uuidString })
        #expect(try temporary.store.items().map(\.id) == first)
    }

    /// Records written before page addresses existed must still be read.
    @Test func recordsInTheFirstFormatAreStillRead() throws {
        let temporary = try TemporaryStore()
        let records = [
            "6F9619FF-8B86-D011-B42D-00C04FC964FF": """
                {"captureDate": 1800000000250, "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
                 "payload": {"image": {"fileName": "cat.jpg"}},
                 "provenance": {"application": {"identifier": "com.apple.Safari", "name": "Safari"},
                                "method": "drop", "sourceURL": "https://example.com/cat.jpg", "title": "A cat"},
                 "reactionIdentifier": "heart"}
                """,
            "7F9619FF-8B86-D011-B42D-00C04FC964FF": """
                {"captureDate": 1800000000000, "id": "7F9619FF-8B86-D011-B42D-00C04FC964FF",
                 "payload": {"text": {"_0": "a note"}},
                 "provenance": {"method": "clipboard"},
                 "reactionIdentifier": "thumbs-up"}
                """,
        ]
        for (identifier, record) in records {
            let directory = temporary.store.itemsDirectory.appending(path: identifier, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(record.utf8).write(to: directory.appending(path: ItemStore.recordFileName))
        }

        let items = try temporary.store.items()
        #expect(items.map(\.payload) == [.image(fileName: "cat.jpg"), .text("a note")])
        #expect(items[0].provenance == Provenance(
            method: .drop,
            application: SourceApplication(identifier: "com.apple.Safari", name: "Safari"),
            sourceURL: URL(string: "https://example.com/cat.jpg"),
            title: "A cat"
        ))
        #expect(items[0].captureDate == Date(timeIntervalSince1970: 1_800_000_000.25))
        #expect(items[1].provenance == Provenance(method: .clipboard))
    }

    @Test func pageAddressAndTitleAreStoredWithTheItem() throws {
        let temporary = try TemporaryStore()
        let page = URL(string: "https://example.com/gallery")!
        let saved = try temporary.store.save(
            Capture(content: .text("note"), pageURL: page, pageTitle: "Cats"),
            reaction: heart, method: .browserExtension, date: date
        )
        let read = try #require(try temporary.store.items().first)
        #expect(read == saved)
        #expect(read.provenance.method == .browserExtension)
        #expect(read.provenance.pageURL == page)
        #expect(read.provenance.pageTitle == "Cats")
    }

    @Test func removedItemIsGone() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .image(Data([1]), typeIdentifier: "public.png")), reaction: heart, method: .drop, date: date
        )
        try temporary.store.remove(saved)
        #expect(try temporary.store.items().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: temporary.store.directory(of: saved.id).path(percentEncoded: false)))
    }

    @Test func directoryWithoutReadableRecordIsSkipped() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(Capture(content: .text("kept")), reaction: heart, method: .drop, date: date)
        let damaged = temporary.store.itemsDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: damaged.appending(path: ItemStore.recordFileName))
        #expect(try temporary.store.items() == [saved])
    }
}
