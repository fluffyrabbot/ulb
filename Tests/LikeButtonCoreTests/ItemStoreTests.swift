import Foundation
import Testing
@testable import LikeButtonCore

/// A store in a fresh temporary directory, removed when the test ends. Its Trash is a
/// folder of that directory, so no test puts files into the person's own Trash.
final class TemporaryStore {
    let directory: URL
    let trash: URL
    let store: ItemStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let trash = directory.appending(path: "Trash", directoryHint: .isDirectory)
        self.trash = trash
        store = ItemStore(
            rootDirectory: directory.appending(path: "store", directoryHint: .isDirectory),
            moveToTrash: { file in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                // Under its own name, or as a Trash does when that is taken, another.
                var trashed = trash.appending(path: file.lastPathComponent)
                var number = 2
                while FileManager.default.fileExists(atPath: trashed.path(percentEncoded: false)) {
                    trashed = trash.appending(path: "\(number) \(file.lastPathComponent)")
                    number += 1
                }
                try FileManager.default.moveItem(at: file, to: trashed)
                return trashed
            }
        )
        try store.prepareReactions()
    }

    /// The names in a directory, sorted; none for a directory that does not exist.
    func names(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

@Suite struct ItemStoreTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let date = Date(timeIntervalSince1970: 1_800_000_000.25)
    private var prefix: String { ItemStore.datePrefix(of: date) }

    @Test func emptyStoreHasNoItems() throws {
        let temporary = try TemporaryStore()
        #expect(try temporary.store.items().isEmpty)
    }

    @Test func everyReactionHasAFolderNamedByItsTitle() throws {
        let temporary = try TemporaryStore()
        #expect(temporary.names(in: temporary.store.rootDirectory) == [".reaction-order"] + Reaction.standard.map(\.folderName).sorted())
    }

    @Test func aNewItemIsOneFileInItsReactionsFolderNamedByDateAndTitle() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50]), typeIdentifier: "public.png"), pageTitle: "NASA on X"),
            reaction: love, method: .browserExtension, date: date
        )
        #expect(prefix.count == "2027-01-15 08.00".count)
        #expect(saved.id == "❤️ Love/\(prefix) NASA on X.png")
        #expect(saved.payload == .image(fileName: "\(prefix) NASA on X.png"))
        #expect(temporary.names(in: temporary.store.folder(of: love)) == [".reaction.json", "\(prefix) NASA on X.png"])
        #expect(try Data(contentsOf: temporary.store.fileURL(of: saved)) == Data([0x89, 0x50]))
    }

    @Test func savedLinkIsALinkFileReadBackWithItsProvenance() throws {
        let temporary = try TemporaryStore()
        let address = URL(string: "https://example.com/article?a=1&b=2")!
        let application = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        let saved = try temporary.store.save(
            Capture(content: .link(address), title: "An article"),
            reaction: love, method: .drop, application: application, date: date
        )
        #expect(try temporary.store.items() == [saved])
        #expect(saved.id == "❤️ Love/\(prefix) An article.\(LinkFile.filenameExtension)")
        #expect(saved.payload == .link(address))
        #expect(saved.provenance == Provenance(method: .drop, application: application, title: "An article"))
        #expect(saved.captureDate == date)
        #expect(temporary.store.payloadFileURL(of: saved) == nil)
        let contents = try Data(contentsOf: temporary.store.fileURL(of: saved))
        #if canImport(Darwin)
        // The Finder opens a .webloc file at the address its URL key holds.
        #expect(LinkFile.filenameExtension == "webloc")
        let list = try PropertyListSerialization.propertyList(from: contents, format: nil) as? [String: String]
        #expect(list == ["URL": address.absoluteString])
        #else
        // A file manager opens a .url file at the address its URL key holds.
        #expect(LinkFile.filenameExtension == "url")
        #expect(String(decoding: contents, as: UTF8.self) == "[InternetShortcut]\r\nURL=https://example.com/article?a=1&b=2\r\n")
        #endif
    }

    @Test func aLinkFileOfEitherFormIsALinkOnEveryPlatform() throws {
        let temporary = try TemporaryStore()
        let folder = temporary.store.folder(of: love)
        try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.com/mac"], format: .xml, options: 0)
            .write(to: folder.appending(path: "From a Mac.webloc"))
        try LinkFile.internetShortcut(linkingTo: URL(string: "https://example.com/elsewhere?a=1&b=2")!)
            .write(to: folder.appending(path: "From elsewhere.url"))
        // As Windows writes one: other sections and keys, and the key in another case.
        try Data("[{000214A0-0000-0000-C000-000000000046}]\r\nProp3=19,2\r\n[InternetShortcut]\r\nIDList=\r\nurl=https://example.com/windows\r\n".utf8)
            .write(to: folder.appending(path: "From Windows.URL"))
        // A URL key outside the shortcut's section is not the link.
        try Data("[Other]\r\nURL=https://example.com/not-this\r\n".utf8).write(to: folder.appending(path: "No shortcut.url"))

        let payloads = Dictionary(uniqueKeysWithValues: try temporary.store.items().map { ($0.id, $0.payload) })
        #expect(payloads["❤️ Love/From a Mac.webloc"] == .link(URL(string: "https://example.com/mac")!))
        #expect(payloads["❤️ Love/From elsewhere.url"] == .link(URL(string: "https://example.com/elsewhere?a=1&b=2")!))
        #expect(payloads["❤️ Love/From Windows.URL"] == .link(URL(string: "https://example.com/windows")!))
        #expect(payloads["❤️ Love/No shortcut.url"] == .file(fileName: "No shortcut.url"))
    }

    @Test func savedTextIsATextFileNamedByItsFirstLine() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("A first line\nand more")), reaction: like, method: .clipboard, date: date
        )
        #expect(saved.id == "👍 Like/\(prefix) A first line.txt")
        #expect(saved.payload == .text("A first line\nand more"))
        #expect(try String(contentsOf: temporary.store.fileURL(of: saved), encoding: .utf8) == "A first line\nand more")
    }

    @Test(arguments: [0.0004, 0.1234567, 0.9996, 1.0 / 3.0, 0.0625])
    func returnedItemEqualsTheStoredRecordForAnyDate(fraction: Double) throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("note")), reaction: love, method: .drop,
            date: Date(timeIntervalSince1970: 1_800_000_000 + fraction)
        )
        #expect(try temporary.store.items() == [saved])
        #expect(abs(saved.captureDate.timeIntervalSince1970 - (1_800_000_000 + fraction)) < 0.001)
    }

    @Test func addressesAreWrittenWhereTheFinderShowsWhereAFileCameFrom() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(
                content: .image(Data([1]), typeIdentifier: "public.jpeg"),
                sourceURL: URL(string: "https://pbs.twimg.com/media/A?name=orig"),
                pageURL: URL(string: "https://x.com/NASA/status/1")
            ),
            reaction: love, method: .browserExtension, date: date
        )
        let file = temporary.store.fileURL(of: saved)
        #if canImport(Darwin)
        let data = try #require(ExtendedAttribute.value("com.apple.metadata:kMDItemWhereFroms", of: file))
        let addresses = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String]
        #expect(addresses == ["https://pbs.twimg.com/media/A?name=orig", "https://x.com/NASA/status/1"])
        #elseif os(Windows)
        // The stream Windows browsers write on downloads, which marks the file as from the internet.
        let stream = try #require(ExtendedAttribute.value("Zone.Identifier", of: file))
        #expect(String(decoding: stream, as: UTF8.self) ==
            "[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=https://x.com/NASA/status/1\r\nHostUrl=https://pbs.twimg.com/media/A?name=orig\r\n")
        #else
        // The attributes freedesktop.org names, which Linux browsers write on downloads.
        let origin = try #require(ExtendedAttribute.value("xdg.origin.url", of: file))
        let referrer = try #require(ExtendedAttribute.value("xdg.referrer.url", of: file))
        #expect(String(decoding: origin, as: UTF8.self) == "https://pbs.twimg.com/media/A?name=orig")
        #expect(String(decoding: referrer, as: UTF8.self) == "https://x.com/NASA/status/1")
        #endif
    }

    #if os(Linux)
    @Test func attributesAreKeptInTheNamespaceLinuxGivesAPersonsPrograms() throws {
        #expect(ExtendedAttribute.platformName("xdg.origin.url") == "user.xdg.origin.url")
        #expect(ExtendedAttribute.platformName(ItemStore.recordAttributeName) == "user.io.github.fluffyrabbot.universal-like-button.record")
    }

    @Test func anItemWhoseRecordTheFileSystemCannotHoldIsStoredWithoutIt() throws {
        let temporary = try TemporaryStore()
        // Linux holds no attribute value over 64 KB, on any file system.
        let title = String(repeating: "long ", count: 20_000)
        let saved = try temporary.store.save(
            Capture(content: .text("kept"), title: title, pageURL: URL(string: "https://example.com/page")),
            reaction: love, method: .clipboard, date: date
        )
        #expect(saved.payload == .text("kept"))
        #expect(saved.provenance.method == nil)
        #expect(ExtendedAttribute.value(ItemStore.recordAttributeName, of: temporary.store.fileURL(of: saved)) == nil)
        // The page's address is short enough to keep where the platform keeps it.
        #expect(saved.provenance.sourceURL == URL(string: "https://example.com/page"))
        #expect(try temporary.store.items() == [saved])
    }
    #endif

    @Test func savedFileIsCopiedUnderItsOwnNameAndClassifiedByItsExtension() throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "photo.jpg")
        let notes = temporary.directory.appending(path: "notes.pdf")
        try Data([1, 2]).write(to: photo)
        try Data("notes".utf8).write(to: notes)

        let savedPhoto = try temporary.store.save(Capture(content: .file(photo)), reaction: love, method: .drop, date: date)
        let savedNotes = try temporary.store.save(Capture(content: .file(notes)), reaction: love, method: .drop, date: date)

        #expect(savedPhoto.payload == .image(fileName: "\(prefix) photo.jpg"))
        #expect(savedNotes.payload == .file(fileName: "\(prefix) notes.pdf"))
        try FileManager.default.removeItem(at: notes)
        let copy = try #require(temporary.store.payloadFileURL(of: savedNotes))
        #expect(try Data(contentsOf: copy) == Data("notes".utf8))
    }

    @Test func aBrowserVideoIsNamedByItsPageNotItsDownloadName() throws {
        let temporary = try TemporaryStore()
        let video = temporary.directory.appending(path: "video.mp4")
        try Data([0, 0, 0, 0x18]).write(to: video)
        let saved = try temporary.store.save(
            Capture(content: .file(video), pageTitle: "someone on X: \"a clip\""), reaction: love, method: .browserExtension, date: date
        )
        #expect(saved.payload == .file(fileName: "\(prefix) someone on X- 'a clip'.mp4"))
    }

    @Test func titlesAreMadeSafeForFileNames() {
        #expect(ItemStore.fileNameSafe("a/b:c") == "a-b-c")
        #expect(ItemStore.fileNameSafe("  spaced \n\t out  ") == "spaced out")
        #expect(ItemStore.fileNameSafe("...hidden") == "hidden")
        #expect(ItemStore.fileNameSafe("bell\u{7}ring") == "bell ring")
        // What Windows refuses in a name: a separator becomes a hyphen, a double
        // quotation mark a single one, and the rest are left out.
        #expect(ItemStore.fileNameSafe(#"a\b|c"#) == "a-b-c")
        #expect(ItemStore.fileNameSafe(#"NASA on X: "Launch" / live"#) == "NASA on X- 'Launch' - live")
        #expect(ItemStore.fileNameSafe("Why? <b>Because</b> *") == "Why bBecause-b")
        // A title may end with a dot, as a sentence does, but never with a space.
        #expect(ItemStore.fileNameSafe("To be continued...") == "To be continued...")
        #expect(ItemStore.fileNameSafe(String(repeating: "x", count: 79) + "  more") == String(repeating: "x", count: 79))
        // A whole name ends with neither, which Windows would drop; before an extension a dot stays.
        #expect(PortableFileName.name(stem: "To be continued...", fileExtension: "txt") == "To be continued....txt")
        #expect(PortableFileName.name(stem: "To be continued. . ", fileExtension: "") == "To be continued")
        #expect(PortableFileName.name(stem: "Makefile", fileExtension: "") == "Makefile")
        // A character is judged by all it is made of: a slash with an accent on it is a slash.
        #expect(!ItemStore.fileNameSafe("a/\u{301}b").unicodeScalars.contains("/"))
        // A name is written in the composed Unicode form, whichever form it came in.
        #expect(Array(ItemStore.fileNameSafe("Cafe\u{301}").unicodeScalars) == Array("Caf\u{E9}".unicodeScalars))
        #expect(ItemStore.fileNameSafe(String(repeating: "é", count: 200)).count == ItemStore.maximumTitleLength)
        #expect(ItemStore.title(of: Capture(content: .text("   "))) == "Text")
        #expect(ItemStore.title(of: Capture(content: .link(URL(string: "https://example.com/x")!))) == "example.com")
    }

    @Test func aNameAlreadyTakenGetsTheNextNumberAndNothingIsReplaced() throws {
        let temporary = try TemporaryStore()
        let first = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .drop, date: date)
        let second = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .drop, date: date)
        let third = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .drop, date: date)
        #expect([first.id, second.id, third.id] == [
            "❤️ Love/\(prefix) same.txt", "❤️ Love/\(prefix) same 2.txt", "❤️ Love/\(prefix) same 3.txt",
        ])
        #expect(try temporary.store.items().count == 3)
    }

    @Test func savesFromManyThreadsAtOnceAllLandUnderDistinctNames() async throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let reaction = love
        let date = date
        let identifiers = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    try store.save(Capture(content: .text("race")), reaction: reaction, method: .drop, date: date).id
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(identifiers).count == 24)
        #expect(try store.items().count == 24)
    }

    @Test func directoryIsRecordedByReference() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .file(temporary.directory)), reaction: love, method: .drop, date: date
        )
        #expect(saved.payload == .link(temporary.directory))
        #expect(saved.id.hasSuffix(".\(LinkFile.filenameExtension)"))
    }

    @Test func missingFileFailsAndLeavesNothingBehind() throws {
        let temporary = try TemporaryStore()
        let missing = temporary.directory.appending(path: "missing.png")
        #expect(throws: ItemStore.StoreError.fileNotFound(missing)) {
            try temporary.store.save(Capture(content: .file(missing)), reaction: love, method: .drop)
        }
        #expect(try temporary.store.items().isEmpty)
        #expect(temporary.names(in: temporary.store.incomingDirectory).isEmpty)
    }

    @Test func aReactionTheStoreDoesNotKnowIsRefused() throws {
        let temporary = try TemporaryStore()
        let stranger = Reaction(id: "stranger", emoji: nil, title: "Stranger", icon: .init(name: "help", tint: .gray))
        #expect(throws: ItemStore.StoreError.unknownReaction("stranger")) {
            try temporary.store.save(Capture(content: .text("x")), reaction: stranger, method: .drop)
        }
    }

    @Test func itemsAreListedNewestFirstWithAStableOrderForTies() throws {
        let temporary = try TemporaryStore()
        let older = try temporary.store.save(Capture(content: .text("older")), reaction: love, method: .drop, date: date)
        let newer = try temporary.store.save(
            Capture(content: .text("newer")), reaction: like, method: .drop, date: date.addingTimeInterval(0.5)
        )
        for index in 0..<4 {
            try temporary.store.save(Capture(content: .text("tie \(index)")), reaction: love, method: .drop, date: date)
        }
        let listed = try temporary.store.items().map(\.id)
        #expect(listed.first == newer.id)
        #expect(listed.contains(older.id))
        #expect(Array(listed.dropFirst()) == listed.dropFirst().sorted(by: >))
        #expect(try temporary.store.items().map(\.id) == listed)
    }

    @Test func pageAddressAndTitleAreStoredWithTheItem() throws {
        let temporary = try TemporaryStore()
        let page = URL(string: "https://example.com/gallery")!
        let saved = try temporary.store.save(
            Capture(content: .text("note"), pageURL: page, pageTitle: "Cats"),
            reaction: love, method: .browserExtension, date: date
        )
        let read = try #require(try temporary.store.items().first)
        #expect(read == saved)
        #expect(read.provenance.method == .browserExtension)
        #expect(read.provenance.pageURL == page)
        #expect(read.provenance.pageTitle == "Cats")
    }

    // MARK: - The folder edited from outside the application

    @Test func aFileMovedToAnotherReactionsFolderTakesThatReactionAndKeepsItsRecord() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("moving"), pageURL: URL(string: "https://example.com")), reaction: love, method: .clipboard, date: date
        )
        let name = temporary.store.fileURL(of: saved).lastPathComponent
        try FileManager.default.moveItem(
            at: temporary.store.fileURL(of: saved), to: temporary.store.folder(of: like).appending(path: name)
        )
        let moved = try #require(try temporary.store.items().first)
        #expect(moved.reactionIdentifier == like.id)
        #expect(moved.id == "👍 Like/\(name)")
        #expect(moved.provenance == saved.provenance)
        #expect(moved.captureDate == saved.captureDate)
    }

    @Test func anItemMovedToAnotherReactionKeepsItsNameRecordAndDate() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("moving"), pageURL: URL(string: "https://example.com")), reaction: love, method: .clipboard, date: date
        )
        let moved = try temporary.store.move(saved, to: like.id)
        #expect(moved.id == "👍 Like/\(prefix) moving.txt")
        #expect(moved.reactionIdentifier == like.id)
        #expect(moved.payload == saved.payload)
        #expect(moved.provenance == saved.provenance)
        #expect(moved.captureDate == saved.captureDate)
        #expect(try temporary.store.items() == [moved])
        #expect(temporary.names(in: temporary.store.folder(of: love)).filter { !$0.hasPrefix(".") }.isEmpty)
    }

    @Test func anItemMovedOntoATakenNameGetsTheNextNumberAndNothingIsReplaced() throws {
        let temporary = try TemporaryStore()
        let kept = try temporary.store.save(Capture(content: .text("same")), reaction: like, method: .drop, date: date)
        let other = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .clipboard, date: date)
        let moved = try temporary.store.move(other, to: like.id)
        #expect(moved.id == "👍 Like/\(prefix) same 2.txt")
        #expect(moved.provenance.method == .clipboard)
        #expect(try temporary.store.items().first { $0.id == kept.id }?.provenance.method == .drop)
        // Moved back, it keeps the name it was given: the number is part of its name now.
        #expect(try temporary.store.move(moved, to: love.id).id == "❤️ Love/\(prefix) same 2.txt")
    }

    /// A file with no record is dated by when it came into its folder, which a move
    /// would make today; the move records the date the item was read with instead.
    @Test func anItemWithNoRecordIsMovedWithTheDateItWasReadWith() throws {
        let temporary = try TemporaryStore()
        try Data([1]).write(to: temporary.store.folder(of: love).appending(path: "put in by hand.pdf"))
        let read = try #require(try temporary.store.items().first)
        #expect(read.provenance.method == nil)
        // As the history read it some days ago.
        let earlier = Item(
            id: read.id, reactionIdentifier: read.reactionIdentifier, payload: read.payload, provenance: read.provenance, captureDate: date
        )
        let moved = try temporary.store.move(earlier, to: like.id)
        #expect(moved.id == "👍 Like/put in by hand.pdf")
        #expect(moved.captureDate == ItemStore.date(milliseconds: ItemStore.milliseconds(of: date)))
        #expect(moved.provenance == read.provenance)
        #expect(try temporary.store.items() == [moved])
    }

    @Test func aMoveToTheSameReactionAnUnknownOneOrOfAMissingFileChangesNothing() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(Capture(content: .text("staying")), reaction: love, method: .drop, date: date)
        #expect(try temporary.store.move(saved, to: love.id) == saved)
        #expect(throws: ItemStore.StoreError.unknownReaction("nonexistent")) { try temporary.store.move(saved, to: "nonexistent") }
        #expect(try temporary.store.items() == [saved])
        try FileManager.default.removeItem(at: temporary.store.fileURL(of: saved))
        #expect(throws: ItemStore.StoreError.fileNotFound(temporary.store.fileURL(of: saved))) { try temporary.store.move(saved, to: like.id) }
        #expect(try temporary.store.items().isEmpty)
    }

    @Test func aFileRenamedInTheFinderIsTheSameItemUnderItsNewName() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(Capture(content: .image(Data([1]), typeIdentifier: "public.png")), reaction: love, method: .drop, date: date)
        let renamed = temporary.store.folder(of: love).appending(path: "My favourite.png")
        try FileManager.default.moveItem(at: temporary.store.fileURL(of: saved), to: renamed)
        let read = try #require(try temporary.store.items().first)
        #expect(read.payload == .image(fileName: "My favourite.png"))
        #expect(read.captureDate == saved.captureDate)
    }

    @Test func aFilePutIntoAReactionsFolderIsAnItemWithWhatTheBrowserRecordedOnIt() throws {
        let temporary = try TemporaryStore()
        let file = temporary.store.folder(of: love).appending(path: "downloaded.pdf")
        try Data([1]).write(to: file)
        // What a browser writes on a file it downloads.
        #if canImport(Darwin)
        let addresses = try PropertyListSerialization.data(
            fromPropertyList: ["https://example.com/a.pdf", "https://example.com/page"], format: .binary, options: 0
        )
        try ExtendedAttribute.set("com.apple.metadata:kMDItemWhereFroms", to: addresses, on: file)
        #elseif os(Windows)
        let stream = "[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=https://example.com/page\r\nHostUrl=https://example.com/a.pdf\r\n"
        try ExtendedAttribute.set("Zone.Identifier", to: Data(stream.utf8), on: file)
        #else
        try ExtendedAttribute.set("xdg.origin.url", to: Data("https://example.com/a.pdf".utf8), on: file)
        try ExtendedAttribute.set("xdg.referrer.url", to: Data("https://example.com/page".utf8), on: file)
        #endif

        let item = try #require(try temporary.store.items().first)
        #expect(item.id == "❤️ Love/downloaded.pdf")
        #expect(item.reactionIdentifier == love.id)
        #expect(item.payload == .file(fileName: "downloaded.pdf"))
        #expect(item.provenance == Provenance(
            method: nil, sourceURL: URL(string: "https://example.com/a.pdf"), pageURL: URL(string: "https://example.com/page")
        ))
        #expect(item.captureDate > Date(timeIntervalSinceNow: -60))
    }

    @Test func aFolderPutIntoAReactionsFolderIsAFileItem() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.createDirectory(at: temporary.store.folder(of: like).appending(path: "Project"), withIntermediateDirectories: false)
        #expect(try temporary.store.items().map(\.payload) == [.file(fileName: "Project")])
    }

    @Test func aDamagedRecordOrUnreadableLinkStillLeavesTheFileAnItem() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(Capture(content: .text("kept")), reaction: love, method: .drop, date: date)
        try ExtendedAttribute.set(ItemStore.recordAttributeName, to: Data("not json".utf8), on: temporary.store.fileURL(of: saved))
        try Data("not a property list".utf8).write(to: temporary.store.folder(of: love).appending(path: "broken.webloc"))
        try Data("not a shortcut".utf8).write(to: temporary.store.folder(of: love).appending(path: "broken.url"))

        let items = try temporary.store.items()
        #expect(items.count == 3)
        #expect(items.contains { $0.payload == .text("kept") })
        #expect(items.contains { $0.payload == .file(fileName: "broken.webloc") })
        #expect(items.contains { $0.payload == .file(fileName: "broken.url") })
        #expect(items.allSatisfy { $0.provenance.method == nil })
    }

    @Test func hiddenFilesFilesInTheRootAndHiddenFoldersAreNotItems() throws {
        let temporary = try TemporaryStore()
        let root = temporary.store.rootDirectory
        try Data([1]).write(to: temporary.store.folder(of: love).appending(path: ".DS_Store"))
        #if !os(Windows)
        // The file the Finder keeps a folder's icon in, whose name Windows refuses.
        try Data([1]).write(to: temporary.store.folder(of: love).appending(path: "Icon\r"))
        #endif
        try temporary.store.setImage(Data([1]), of: love.id)
        try Data([1]).write(to: root.appending(path: "loose.png"))
        try FileManager.default.createDirectory(at: root.appending(path: ".Hidden"), withIntermediateDirectories: false)
        try Data([1]).write(to: root.appending(path: ".Hidden/photo.png"))
        #expect(try temporary.store.items().isEmpty)
    }

    @Test func aDeletedReactionFolderMeansTheReactionIsGone() throws {
        let temporary = try TemporaryStore()
        try FileManager.default.removeItem(at: temporary.store.folder(of: love))
        #expect(try temporary.store.items().isEmpty)
        #expect(!temporary.store.reactions().contains { $0.id == love.id })
        #expect(throws: ItemStore.StoreError.unknownReaction(love.id)) {
            try temporary.store.save(Capture(content: .text("back")), reaction: love, method: .drop, date: date)
        }
    }

    // MARK: - Removing

    @Test func removedItemGoesToTheTrashNotAway() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .image(Data([1]), typeIdentifier: "public.png")), reaction: love, method: .drop, date: date
        )
        try temporary.store.remove(saved)
        #expect(try temporary.store.items().isEmpty)
        #expect(temporary.names(in: temporary.trash) == [temporary.store.fileURL(of: saved).lastPathComponent])
    }

    @Test func aRemovedItemIsPutBackFromWhereTheTrashKeptIt() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("back again"), pageURL: URL(string: "https://example.com")), reaction: love, method: .clipboard, date: date
        )
        let trashed = try #require(try temporary.store.remove(saved))
        #expect(try temporary.store.items().isEmpty)
        #expect(temporary.names(in: temporary.trash) == ["\(prefix) back again.txt"])

        let restored = try temporary.store.restore(saved, from: trashed)
        #expect(restored == saved)
        #expect(try temporary.store.items() == [saved])
        #expect(temporary.names(in: temporary.trash).isEmpty)
        // A second time there is nothing in the Trash to put back, and nothing changes.
        #expect(throws: ItemStore.StoreError.fileNotFound(trashed)) { try temporary.store.restore(saved, from: trashed) }
        #expect(try temporary.store.items() == [saved])
    }

    @Test func anItemIsPutBackUnderItsOwnNameOrTheNextFreeOneAndUnderItsReactionAsItIsNow() throws {
        let temporary = try TemporaryStore()
        let first = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .drop, date: date)
        let firstTrashed = try #require(try temporary.store.remove(first))
        // The same name is taken in the folder, and was taken in the Trash.
        let second = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .clipboard, date: date)
        #expect(second.id == first.id)
        let secondTrashed = try #require(try temporary.store.remove(second))
        #expect(secondTrashed.lastPathComponent != firstTrashed.lastPathComponent)
        let third = try temporary.store.save(Capture(content: .text("same")), reaction: love, method: .drop, date: date)

        // Whatever the Trash called it, it comes back under the name it had.
        let restored = try temporary.store.restore(second, from: secondTrashed)
        #expect(restored.id == "❤️ Love/\(prefix) same 2.txt")
        #expect(restored.provenance.method == .clipboard)
        #expect(try temporary.store.items().contains(third))

        // The reaction renamed since: the item goes into its folder as it is now.
        var renamed = try #require(temporary.store.reactions().first { $0.id == love.id })
        renamed.title = "Adore"
        _ = try temporary.store.updateReaction(renamed)
        #expect(try temporary.store.restore(first, from: firstTrashed).id == "❤️ Adore/\(prefix) same 3.txt")
        // The reaction gone: there is nowhere to put it, and it stays in the Trash.
        let other = try temporary.store.save(Capture(content: .text("other")), reaction: like, method: .drop, date: date)
        let otherTrashed = try #require(try temporary.store.remove(other))
        try temporary.store.removeReaction(like.id)
        #expect(throws: ItemStore.StoreError.unknownReaction(like.id)) { try temporary.store.restore(other, from: otherTrashed) }
        #expect(FileManager.default.fileExists(atPath: otherTrashed.path(percentEncoded: false)))
    }

    /// As with a move: back from the Trash a file with no record would be dated today.
    @Test func anItemWithNoRecordIsPutBackWithTheDateItWasReadWith() throws {
        let temporary = try TemporaryStore()
        try Data([1]).write(to: temporary.store.folder(of: love).appending(path: "put in by hand.pdf"))
        let read = try #require(try temporary.store.items().first)
        let earlier = Item(
            id: read.id, reactionIdentifier: read.reactionIdentifier, payload: read.payload, provenance: read.provenance, captureDate: date
        )
        let trashed = try #require(try temporary.store.remove(earlier))
        let restored = try temporary.store.restore(earlier, from: trashed)
        #expect(restored.id == read.id)
        #expect(restored.captureDate == ItemStore.date(milliseconds: ItemStore.milliseconds(of: date)))
    }

    @Test func abandonedStagingOlderThanTheAgeIsRemovedAndRecentStagingIsLeft() throws {
        let temporary = try TemporaryStore()
        let incoming = temporary.store.incomingDirectory
        let old = incoming.appending(path: "old", directoryHint: .isDirectory)
        let recent = incoming.appending(path: "recent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recent, withIntermediateDirectories: true)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: old.path(percentEncoded: false))

        #expect(temporary.store.removeAbandonedStaging(olderThan: 3600, now: now) == 1)
        #expect(temporary.names(in: incoming) == ["recent"])
    }

    // MARK: - The first format

    /// Writes a store in the first format: one directory per item under `items/`.
    private func writeLegacyItem(_ record: String, identifier: String, payload: (String, Data)? = nil, in root: URL) throws {
        let directory = root.appending(path: "items/\(identifier)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(record.utf8).write(to: directory.appending(path: "item.json"))
        if let (name, data) = payload {
            try FileManager.default.createDirectory(at: directory.appending(path: "payload"), withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: "payload/\(name)"))
        }
    }

    @Test func itemsOfTheFirstFormatAreMovedInWithTheirReactionProvenanceAndDate() throws {
        let temporary = try TemporaryStore()
        let legacy = temporary.directory.appending(path: "legacy", directoryHint: .isDirectory)
        try writeLegacyItem("""
            {"captureDate": 1800000000250, "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
             "payload": {"image": {"fileName": "image.jpeg"}},
             "provenance": {"application": {"identifier": "com.apple.Safari", "name": "Safari"},
                            "method": "drop", "sourceURL": "https://example.com/cat.jpg", "title": "A cat"},
             "reactionIdentifier": "heart"}
            """, identifier: "6F9619FF-8B86-D011-B42D-00C04FC964FF", payload: ("image.jpeg", Data([7, 7])), in: legacy)
        try writeLegacyItem("""
            {"captureDate": 1800000000000, "id": "7F9619FF-8B86-D011-B42D-00C04FC964FF",
             "payload": {"text": {"_0": "a note"}}, "provenance": {"method": "clipboard"},
             "reactionIdentifier": "thumbs-up"}
            """, identifier: "7F9619FF-8B86-D011-B42D-00C04FC964FF", in: legacy)
        try writeLegacyItem("""
            {"captureDate": 1800000000000, "id": "8F9619FF-8B86-D011-B42D-00C04FC964FF",
             "payload": {"link": {"_0": "https://example.com/x"}}, "provenance": {"method": "drop"},
             "reactionIdentifier": "no-longer-a-reaction"}
            """, identifier: "8F9619FF-8B86-D011-B42D-00C04FC964FF", in: legacy)
        try writeLegacyItem("not json", identifier: "damaged", in: legacy)

        #expect(LegacyStore.hasItems(at: legacy))
        let outcome = LegacyStore.migrate(from: legacy, into: temporary.store)
        #expect(outcome == LegacyStore.Outcome(moved: 2, kept: 2))

        let items = try temporary.store.items()
        #expect(items.map(\.payload) == [
            .image(fileName: "\(ItemStore.datePrefix(of: Date(timeIntervalSince1970: 1_800_000_000.25))) A cat.jpeg"),
            .text("a note"),
        ])
        #expect(items.map(\.reactionIdentifier) == ["heart", "thumbs-up"])
        #expect(items[0].provenance == Provenance(
            method: .drop,
            application: SourceApplication(identifier: "com.apple.Safari", name: "Safari"),
            sourceURL: URL(string: "https://example.com/cat.jpg"),
            title: "A cat"
        ))
        #expect(items[0].captureDate == Date(timeIntervalSince1970: 1_800_000_000.25))
        #expect(try Data(contentsOf: temporary.store.fileURL(of: items[0])) == Data([7, 7]))
        // What could not be moved is left exactly where it was.
        #expect(temporary.names(in: legacy.appending(path: "items")) == ["8F9619FF-8B86-D011-B42D-00C04FC964FF", "damaged"])
    }

    @Test func anEmptiedOldStoreIsRemoved() throws {
        let temporary = try TemporaryStore()
        let legacy = temporary.directory.appending(path: "legacy", directoryHint: .isDirectory)
        try writeLegacyItem("""
            {"captureDate": 1800000000000, "id": "7F9619FF-8B86-D011-B42D-00C04FC964FF",
             "payload": {"text": {"_0": "a note"}}, "provenance": {"method": "clipboard"}, "reactionIdentifier": "heart"}
            """, identifier: "7F9619FF-8B86-D011-B42D-00C04FC964FF", in: legacy)
        try FileManager.default.createDirectory(at: legacy.appending(path: "incoming"), withIntermediateDirectories: true)
        #expect(LegacyStore.migrate(from: legacy, into: temporary.store) == LegacyStore.Outcome(moved: 1, kept: 0))
        #expect(!FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))
        #expect(!LegacyStore.hasItems(at: legacy))
    }
}
