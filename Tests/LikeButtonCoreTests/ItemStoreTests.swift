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
        #expect(temporary.names(in: temporary.store.rootDirectory) == [".reaction-order", ItemStore.storeLockFileName] + Reaction.standard.map(\.folderName).sorted())
    }

    @Test func aNewItemIsOneFileInItsReactionsFolderNamedByDateAndTitle() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .image(Data([0x89, 0x50]), typeIdentifier: "public.png"), pageTitle: "NASA on X"),
            reaction: love, method: .browserExtension, date: date
        )
        #expect(prefix.count == "2027-01-15 08.00".count)
        #expect(saved.id.rawValue == "❤️ Love/\(prefix) NASA on X.png")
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
        #expect(saved.id.rawValue == "❤️ Love/\(prefix) An article.\(LinkFile.filenameExtension)")
        #expect(saved.payload == .link(address))
        #expect(saved.provenance == Provenance(method: .drop, application: application, title: "An article"))
        #expect(saved.captureDate == date)
        #expect(temporary.store.payloadFileURL(of: saved) == nil)
        let contents = try Data(contentsOf: temporary.store.fileURL(of: saved))
        #if canImport(Darwin)
        // The Finder opens a .webloc file at the address its URL key holds, while ULB keys preserve provenance across xattr-stripping transfers.
        #expect(LinkFile.filenameExtension == "webloc")
        let list = try PropertyListSerialization.propertyList(from: contents, format: nil) as? [String: String]
        #expect(list?["URL"] == address.absoluteString)
        #expect(list?[LinkFile.ProvenanceKey.method] == Provenance.Method.drop.rawValue)
        #expect(list?[LinkFile.ProvenanceKey.title] == "An article")
        #expect(list?[LinkFile.ProvenanceKey.applicationIdentifier] == "com.apple.Safari")
        #expect(list?[LinkFile.ProvenanceKey.applicationName] == "Safari")
        #expect(list?[LinkFile.ProvenanceKey.recordedAt] != nil)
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
        #expect(saved.id.rawValue == "👍 Like/\(prefix) A first line.txt")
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
        #expect(ExtendedAttribute.platformName(ItemStore.recordAttributeName) == "user.com.memorysynchub.universal-like-button.record")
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
        #expect([first.id.rawValue, second.id.rawValue, third.id.rawValue] == [
            "❤️ Love/\(prefix) same.txt", "❤️ Love/\(prefix) same 2.txt", "❤️ Love/\(prefix) same 3.txt",
        ])
        #expect(try temporary.store.items().count == 3)
    }

    @Test func savesFromManyThreadsAtOnceAllLandUnderDistinctNames() async throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let reaction = love
        let date = date
        let identifiers = try await withThrowingTaskGroup(of: ItemID.self) { group in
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
        #expect(saved.id.rawValue.hasSuffix(".\(LinkFile.filenameExtension)"))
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
        #expect(moved.id.rawValue == "👍 Like/\(name)")
        #expect(moved.provenance == saved.provenance)
        #expect(moved.captureDate == saved.captureDate)
    }

    @Test func anItemMovedToAnotherReactionKeepsItsNameRecordAndDate() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("moving"), pageURL: URL(string: "https://example.com")), reaction: love, method: .clipboard, date: date
        )
        let moved = try temporary.store.move(saved, to: like.id)
        #expect(moved.id.rawValue == "👍 Like/\(prefix) moving.txt")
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
        #expect(moved.id.rawValue == "👍 Like/\(prefix) same 2.txt")
        #expect(moved.provenance.method == .clipboard)
        #expect(try temporary.store.items().first { $0.id == kept.id }?.provenance.method == .drop)
        // Moved back, it keeps the name it was given: the number is part of its name now.
        #expect(try temporary.store.move(moved, to: love.id).id.rawValue == "❤️ Love/\(prefix) same 2.txt")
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
        #expect(moved.captureDate == Date.fromUnixMilliseconds(date.unixMilliseconds))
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
        #expect(restored.id.rawValue == "❤️ Love/\(prefix) same 2.txt")
        #expect(restored.provenance.method == .clipboard)
        #expect(try temporary.store.items().contains(third))

        // The reaction renamed since: the item goes into its folder as it is now.
        var renamed = try #require(temporary.store.reactions().first { $0.id == love.id })
        renamed.title = "Adore"
        _ = try temporary.store.updateReaction(renamed)
        #expect(try temporary.store.restore(first, from: firstTrashed).id.rawValue == "❤️ Adore/\(prefix) same 3.txt")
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
        #expect(restored.captureDate == Date.fromUnixMilliseconds(date.unixMilliseconds))
    }

    @Test func linkFileRejectsDangerousSchemesRemoteUNCAndOversizedPayloads() throws {
        let temporary = try TemporaryStore()
        let folder = temporary.store.folder(of: love)
        try PropertyListSerialization.data(fromPropertyList: ["URL": "ssh://user@host"], format: .xml, options: 0)
            .write(to: folder.appending(path: "ssh.webloc"))
        try Data("[InternetShortcut]\r\nURL=javascript:alert(1)\r\n".utf8)
            .write(to: folder.appending(path: "js.url"))
        try Data("[InternetShortcut]\r\nURL=file://attacker.example/share/payload\r\n".utf8)
            .write(to: folder.appending(path: "unc.url"))
        let oversized = "[InternetShortcut]\r\nURL=https://example.com/\r\n" + String(repeating: "x", count: LinkFile.maximumFileSize + 1)
        try Data(oversized.utf8).write(to: folder.appending(path: "huge.url"))

        let payloads = Dictionary(uniqueKeysWithValues: try temporary.store.items().map { ($0.id, $0.payload) })
        #expect(payloads["❤️ Love/ssh.webloc"] == .file(fileName: "ssh.webloc"))
        #expect(payloads["❤️ Love/js.url"] == .file(fileName: "js.url"))
        #expect(payloads["❤️ Love/unc.url"] == .file(fileName: "unc.url"))
        #expect(payloads["❤️ Love/huge.url"] == .file(fileName: "huge.url"))

        let traversal = Item(
            id: ItemID("../outside.txt"),
            reactionIdentifier: love.id,
            payload: .text("x"),
            provenance: Provenance(method: nil),
            captureDate: date
        )
        #expect(temporary.store.fileURL(of: traversal).standardizedFileURL.path(percentEncoded: false)
            .hasPrefix(temporary.store.rootDirectory.standardizedFileURL.path(percentEncoded: false)))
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

    @Test func linkFileUrlIgnoresNonLinkExtensionsWithoutReading() throws {
        let temporary = try TemporaryStore()
        let plist = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.com/"], format: .xml, options: 0)
        let video = temporary.directory.appending(path: "clip.mp4")
        try plist.write(to: video)
        #expect(LinkFile.url(in: video) == nil)
    }

    @Test func emptyTextFileIsTextAndInvalidUtf8TextFileIsAFile() throws {
        let temporary = try TemporaryStore()
        let folder = temporary.store.folder(of: love)
        try Data().write(to: folder.appending(path: "empty.txt"))
        try Data([0xFF, 0xFE, 0x00, 0x41]).write(to: folder.appending(path: "binary.txt"))

        let payloads = Dictionary(uniqueKeysWithValues: try temporary.store.items().map { ($0.id, $0.payload) })
        #expect(payloads["❤️ Love/empty.txt"] == .text(""))
        #expect(payloads["❤️ Love/binary.txt"] == .file(fileName: "binary.txt"))
    }

    @Test func longTextFileLoadsBoundedPreviewAndSupportsOnDemandFullReadAndSearch() throws {
        let temporary = try TemporaryStore()
        // Split a 4-byte emoji right across `textPreviewByteLimit` (4096 bytes).
        let leading = String(repeating: "a", count: ItemStore.textPreviewByteLimit - 2)
        let trailing = "🎉 tail-needle beyond-preview"
        let full = leading + trailing
        let saved = try temporary.store.save(Capture(content: .text(full)), reaction: love, method: .clipboard, date: date)

        guard case .text(let preview) = saved.payload else {
            Issue.record("Expected bounded text payload")
            return
        }
        #expect(preview == leading)
        #expect(preview.utf8.count <= ItemStore.textPreviewByteLimit)
        #expect(temporary.store.fullText(of: saved) == full)

        let fullDescription = ItemDescription(
            item: saved, reaction: love, store: temporary.store, fileSize: Data(full.utf8).count
        )
        #expect(fullDescription.text == full)
        #expect(fullDescription.isTextShortened == nil)

        let limitedDescription = ItemDescription(
            item: saved, reaction: love, store: temporary.store, fileSize: Data(full.utf8).count, textLimit: 10
        )
        #expect(limitedDescription.text == String(full.prefix(10)))
        #expect(limitedDescription.isTextShortened == true)

        let snapshot = temporary.store.snapshot()
        #expect(ItemQuery(words: ["tail-needle"]).items(of: snapshot).isEmpty)
        #expect(ItemQuery(words: ["tail-needle"]).items(of: snapshot, store: temporary.store).map(\.id) == [saved.id])
    }

    @Test func anItemIsFoundByEitherFormOfItsNameAndKeepsTheNameOnDisk() throws {
        let temporary = try TemporaryStore()
        let decomposedName = "cafe\u{301}.txt"
        let composedName = "caf\u{E9}.txt"
        let file = temporary.store.folder(of: like).appending(path: decomposedName)
        try Data("espresso".utf8).write(to: file)

        let loaded = try #require(try temporary.store.items().first)
        // A file system that keeps names as they were written (as Linux does) is
        // reached by the name the listing gave, not a composed copy of it.
        #expect(FileManager.default.fileExists(atPath: temporary.store.fileURL(of: loaded).path(percentEncoded: false)))
        #expect(temporary.store.fullText(of: loaded) == "espresso")
        #expect(temporary.store.item(id: ItemID("\(like.folderName)/\(decomposedName)"))?.item.id == loaded.id)
        #expect(temporary.store.item(id: ItemID("\(like.folderName)/\(composedName)"))?.item.id == loaded.id)
    }

    @Test func stableItemUUIDPersistsAcrossMovesGetsFreshIDOnCopyAndBackfillsLegacyFilesWithoutMutatingBytes() throws {
        let temporary = try TemporaryStore()
        let saved = try temporary.store.save(
            Capture(content: .text("Stable identity note"), title: "Identity"),
            reaction: like,
            method: .clipboard,
            date: date
        )
        let originalUUID = try #require(temporary.store.itemUUID(of: saved))
        #expect(temporary.store.ensureItemUUID(for: saved) == originalUUID)

        // Moving preserves the same stable item UUID.
        let moved = try temporary.store.move(saved, to: love.id)
        #expect(moved.id != saved.id)
        #expect(temporary.store.itemUUID(of: moved) == originalUUID)

        // Copying assigns a fresh UUID so duplicated items remain distinct in downstream vaults.
        let copied = try temporary.store.copy(moved, to: like.id)
        let copiedUUID = try #require(temporary.store.itemUUID(of: copied))
        #expect(copiedUUID != originalUUID)

        // A hand-placed legacy file without xattrs gets lazily backfilled without mutating its file bytes.
        let rawBytes = Data("hand-placed legacy content".utf8)
        let legacyFile = temporary.store.folder(of: like).appending(path: "legacy.txt")
        try rawBytes.write(to: legacyFile)
        let legacyItem = try #require(try temporary.store.items().first { $0.id == ItemID("\(like.folderName)/legacy.txt") })
        #expect(temporary.store.itemUUID(of: legacyItem) == nil)

        let backfilled = temporary.store.ensureItemUUID(for: legacyItem)
        #expect(temporary.store.itemUUID(of: legacyItem) == backfilled)
        #expect(temporary.store.ensureItemUUID(for: legacyItem) == backfilled)
        #expect(try Data(contentsOf: legacyFile) == rawBytes)
    }
}
