import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ContentDigestTests {
    /// The examples of FIPS 180-4, and the digest of nothing.
    private static let vectors: [(message: String, digest: String)] = [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        (
            "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        ),
        (String(repeating: "a", count: 1_000_000), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"),
    ]

    private static func portableDigest(of bytes: [UInt8], inPiecesOf pieceSize: Int) -> String {
        var algorithm = SecureHashAlgorithm256()
        var start = 0
        while start < bytes.count {
            let end = min(start + pieceSize, bytes.count)
            bytes[start..<end].withUnsafeBytes { algorithm.update($0) }
            start = end
        }
        return ContentDigest(bytes: algorithm.finalized())!.description
    }

    @Test func theDigestIsSHA256WhicheverImplementationTakesIt() {
        for (message, digest) in Self.vectors {
            let bytes = Array(message.utf8)
            #expect(ContentDigest(of: Data(bytes)).description == digest)
            // Pieces that end short of, on and past the 64-byte blocks the algorithm works in.
            for pieceSize in [1, 55, 56, 63, 64, 65, 4096] where pieceSize == 4096 || bytes.count < 100 {
                #expect(Self.portableDigest(of: bytes, inPiecesOf: pieceSize) == digest)
            }
        }
        // Every length around the two blocks the padding can take.
        for length in 0...130 {
            let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
            #expect(Self.portableDigest(of: bytes, inPiecesOf: 7) == Self.portableDigest(of: bytes, inPiecesOf: 4096))
            var digester = ContentDigester()
            digester.update(Data(bytes))
            #expect(digester.finalized().description == Self.portableDigest(of: bytes, inPiecesOf: 4096))
        }
    }

    @Test func aDigestIsItsThirtyTwoBytes() throws {
        let digest = ContentDigest(of: Data("abc".utf8))
        #expect(digest.bytes.count == ContentDigest.byteCount)
        #expect(ContentDigest(bytes: digest.bytes) == digest)
        #expect(ContentDigest(bytes: digest.bytes.dropLast()) == nil)
        #expect(ContentDigest(bytes: digest.bytes + [0]) == nil)
    }
}

@Suite struct StoreContentDigestTests {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func file(named name: String, holding bytes: Data, in temporary: TemporaryStore) throws -> URL {
        let folder = temporary.directory.appending(path: "sources-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try bytes.write(to: file)
        return file
    }

    @Test func everySaveOfOnePictureHasOneDigestThoughTheFilesDiffer() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let first = try store.save(
            Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png"), pageURL: URL(string: "https://example.org/one")),
            reaction: like, method: .drop, date: date
        )
        let second = try store.save(
            Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png"), pageURL: URL(string: "https://example.org/two")),
            reaction: love, method: .drop, date: date.addingTimeInterval(3600)
        )
        var other = Self.minimalPNG
        other[other.count - 13] ^= 0xFF
        let third = try store.save(
            Capture(content: .image(other, typeIdentifier: "public.png")), reaction: like, method: .drop, date: date
        )
        #expect(try Data(contentsOf: store.fileURL(of: first)) != Data(contentsOf: store.fileURL(of: second)))

        #expect(store.snapshot().contentDigests.isEmpty)
        let digests = store.snapshot(digestingContent: true).contentDigests
        #expect(digests[first.id] == ContentDigest(of: Self.minimalPNG))
        #expect(digests[second.id] == digests[first.id])
        #expect(digests[third.id] != nil)
        #expect(digests[third.id] != digests[first.id])
    }

    @Test func whatAnItemHoldsHasOneDigestForEveryBuild() throws {
        let temporary = try TemporaryStore()
        let saves = try (0..<2).map { number in
            try temporary.store.save(
                Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png"), pageURL: URL(string: "https://example.org/\(number)")),
                reaction: Reaction.standard[number], method: .drop, date: Date(timeIntervalSince1970: 1_800_000_000 + Double(number))
            )
        }
        let files = saves.map(temporary.store.fileURL(of:))
        #expect(try Data(contentsOf: files[0]) != Data(contentsOf: files[1]))
        let digests = try files.map { try ContentDigest.ofContent(at: $0, kind: .images) }
        #expect(digests[0] == digests[1])
        #expect(try ContentDigest.ofContent(Data(contentsOf: files[0]), kind: .images) == digests[0])
        #expect(temporary.store.snapshot(digestingContent: true).contentDigests[saves[0].id] == digests[0])

        let note = try temporary.store.save(Capture(content: .text("words")), reaction: Reaction.standard[0], method: .clipboard)
        let noteFile = temporary.store.fileURL(of: note)
        #expect(try ContentDigest.ofContent(at: noteFile, kind: .text) == ContentDigest(of: Data(contentsOf: noteFile)))
    }

    @Test func otherFilesAreDigestedOnlyWhenAsLargeAsAnother() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let clip = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0) })
        var changed = clip
        changed[100] ^= 0xFF
        let first = try store.save(
            Capture(content: .file(file(named: "clip.mp4", holding: clip, in: temporary))), reaction: like, method: .drop, date: date
        )
        let second = try store.save(
            Capture(content: .file(file(named: "clip.mp4", holding: clip, in: temporary))), reaction: love, method: .drop, date: date
        )
        let sameSize = try store.save(
            Capture(content: .file(file(named: "other.mp4", holding: changed, in: temporary))), reaction: like, method: .drop, date: date
        )
        let alone = try store.save(
            Capture(content: .file(file(named: "alone.mp4", holding: clip + clip, in: temporary))), reaction: like, method: .drop, date: date
        )
        let empty = try store.save(
            Capture(content: .file(file(named: "empty.bin", holding: Data(), in: temporary))), reaction: like, method: .drop, date: date
        )
        let alsoEmpty = try store.save(
            Capture(content: .file(file(named: "empty.bin", holding: Data(), in: temporary))), reaction: love, method: .drop, date: date
        )
        let link = try store.save(Capture(content: .link(URL(string: "https://example.org/")!)), reaction: like, method: .drop, date: date)

        let digests = store.snapshot(digestingContent: true).contentDigests
        #expect(digests[first.id] == ContentDigest(of: clip))
        #expect(digests[second.id] == digests[first.id])
        #expect(digests[sameSize.id] == ContentDigest(of: changed))
        #expect(digests[alone.id] == nil)
        #expect(digests[empty.id] == nil)
        #expect(digests[alsoEmpty.id] == nil)
        #expect(digests[link.id] == nil)
    }

    @Test func aDigestIsKeptUntilTheFileChanges() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let saved = try store.save(
            Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png")), reaction: like, method: .drop, date: date
        )
        let key = SnapshotEntryCache.Key(reactionID: like.id, relativePath: saved.id.rawValue)
        _ = store.snapshot()
        #expect(store.snapshotCache.snapshotEntries().1[key]?.contentDigest == nil)

        let before = try #require(store.snapshot(digestingContent: true).contentDigests[saved.id])
        #expect(store.snapshotCache.snapshotEntries().1[key]?.contentDigest == before)
        // A pass that takes no digests keeps the ones taken.
        _ = store.snapshot()
        #expect(store.snapshotCache.snapshotEntries().1[key]?.contentDigest == before)

        var other = Self.minimalPNG
        other[other.count - 13] ^= 0xFF
        try other.write(to: store.fileURL(of: saved))
        _ = store.snapshot()
        #expect(store.snapshotCache.snapshotEntries().1[key]?.contentDigest == nil)
        #expect(store.snapshot(digestingContent: true).contentDigests[saved.id] == ContentDigest(of: other))
    }

    @Test func theCatalogKeepsDigests() throws {
        let temporary = try TemporaryStore()
        let key = SnapshotEntryCache.Key(reactionID: like.id, folderName: like.folderName, fileName: "picture.png")
        let other = SnapshotEntryCache.Key(reactionID: like.id, folderName: like.folderName, fileName: "note.txt")
        func entry(named name: String, digest: ContentDigest?) -> SnapshotEntryCache.Entry {
            SnapshotEntryCache.Entry(
                fingerprint: SnapshotEntryCache.FileFingerprint(deviceID: 1, inode: 2, fileSize: 3, mtimeNs: 4, ctimeNs: 5),
                isDataless: false,
                item: Item(
                    id: ItemID("\(like.folderName)/\(name)"), reactionIdentifier: like.id, payload: .file(fileName: name),
                    provenance: Provenance(method: .drop), captureDate: date
                ),
                fileSize: 3,
                modificationDate: date,
                contentDigest: digest
            )
        }
        let digest = ContentDigest(of: Data("abc".utf8))
        let directory = temporary.directory.appending(path: "catalog", directoryHint: .isDirectory)
        for (key, entry) in [(key, entry(named: "picture.png", digest: digest)), (other, entry(named: "note.txt", digest: nil))] {
            StoreCatalogCache.saveSegment(
                .init(entries: [key: entry]), number: StoreCatalogCache.segment(for: key), storePath: "/store", in: directory
            )
        }
        let loaded = try #require(StoreCatalogCache.load(from: directory, expectedStorePath: "/store"))
        #expect(loaded.entries[key]?.contentDigest == digest)
        #expect(loaded.entries[other] != nil)
        #expect(loaded.entries[other]?.contentDigest == nil)
    }
}

@Suite struct SubjectKeyTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(
        _ payload: Item.Payload, named name: String = "item", externalReaction: ExternalReaction? = nil,
        sourceURL: String? = nil, pageURL: String? = nil
    ) -> Item {
        Item(
            id: ItemID("Folder/\(name)"), reactionIdentifier: "like", payload: payload,
            provenance: Provenance(
                method: .browserExtension, externalReaction: externalReaction?.rawValue,
                sourceURL: sourceURL.flatMap(URL.init(string:)), pageURL: pageURL.flatMap(URL.init(string:))
            ),
            captureDate: date
        )
    }

    @Test func aPostIsOneSubjectHoweverItWasReactedToOrSaved() {
        let post = SubjectKey.named(.x, "20")
        let like = item(.link(URL(string: "https://x.com/jack/status/20")!), externalReaction: .likeOnX)
        let bookmarkedPicture = item(
            .image(fileName: "a.jpg"), externalReaction: .bookmarkOnX,
            sourceURL: "https://pbs.twimg.com/media/a.jpg", pageURL: "https://x.com/jack/status/20"
        )
        let savedFromItsPage = item(
            .image(fileName: "b.jpg"), sourceURL: "https://pbs.twimg.com/media/a.jpg",
            pageURL: "https://twitter.com/jack/status/20/photo/1"
        )
        let linkToIt = item(.link(URL(string: "https://mobile.twitter.com/jack/status/20?s=20")!))
        let wordsFromItsPage = item(.text("just setting up my twttr"), pageURL: "https://x.com/jack/status/20")
        for item in [like, bookmarkedPicture, savedFromItsPage, linkToIt, wordsFromItsPage] {
            #expect(SubjectKey(of: item, contentDigest: ContentDigest(of: Data("anything".utf8))) == post)
        }
        #expect(SubjectKey(of: item(.link(URL(string: "https://x.com/jack/status/21")!))) == .named(.x, "21"))
        #expect(
            SubjectKey(of: item(.link(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=4s")!), externalReaction: .likeOnYouTube))
                == SubjectKey(of: item(.link(URL(string: "https://youtu.be/dQw4w9WgXcQ")!)))
        )
    }

    @Test func anImportedBlueskyLikeAndALaterSaveOfThePostAreOneSubject() {
        let imported = item(
            .link(URL(string: "https://bsky.app/profile/did:plc:abc123/post/3k2abc")!), named: "imported",
            externalReaction: .likeOnBluesky
        )
        let saved = item(
            .image(fileName: "a.jpg"), named: "saved", externalReaction: .saveOnBluesky,
            sourceURL: "https://cdn.bsky.app/img/feed_fullsize/a.jpg",
            pageURL: "https://bsky.app/profile/alice.bsky.social/post/3k2abc"
        )
        let wordsFromItsPage = item(.text("hello"), named: "words", pageURL: "https://bsky.app/profile/Alice.Bsky.Social/post/3k2abc")
        let visited = SubjectKey(page: URL(string: "https://bsky.app/profile/alice.example.com/post/3k2abc")!)
        #expect(SubjectKey(of: imported) == SubjectKey(of: saved))
        #expect(SubjectKey(of: saved) == SubjectKey(of: wordsFromItsPage))
        #expect(SubjectKey(of: imported) == visited)
        #expect(SubjectKey(of: imported) != SubjectKey(page: URL(string: "https://bsky.app/profile/alice.bsky.social/post/3k2xyz")!))
    }

    @Test func aLinkFoundOnAPostIsOfThePageItLeadsTo() {
        let found = item(.link(URL(string: "https://example.org/article")!), pageURL: "https://x.com/jack/status/20")
        #expect(SubjectKey(of: found) == .address("https://example.org/article"))
    }

    @Test func aRepositoryIsNamedByItsOwnAddressAlone() {
        let star = item(.link(URL(string: "https://github.com/apple/swift")!), externalReaction: .starOnGitHub)
        let link = item(.link(URL(string: "https://github.com/apple/swift/")!))
        let issue = item(.link(URL(string: "https://github.com/apple/swift/issues/1")!))
        let pictureFromReadme = item(.image(fileName: "a.png"), pageURL: "https://github.com/apple/swift")
        let pictureFromIssue = item(.image(fileName: "b.png"), named: "b", pageURL: "https://github.com/apple/swift/issues/1")
        #expect(SubjectKey(of: star) == .named(.gitHub, "apple/swift"))
        #expect(SubjectKey(of: link) == .named(.gitHub, "apple/swift"))
        #expect(SubjectKey(of: pictureFromReadme) == .named(.gitHub, "apple/swift"))
        #expect(SubjectKey(of: issue) == .address("https://github.com/apple/swift/issues/1"))
        #expect(SubjectKey(of: pictureFromIssue) == .item("Folder/b"))
    }

    @Test func aPageIsToldByItsAddressInOneForm() {
        #expect(SubjectKey.ruleVersion == 3)
        let plain = item(.link(URL(string: "https://example.org/article")!))
        let tracked = item(.link(URL(string: "https://www.Example.org/article/?utm_source=feed#top")!))
        let other = item(.link(URL(string: "https://example.org/article?page=2")!))
        #expect(SubjectKey(of: plain) == SubjectKey(of: tracked))
        #expect(SubjectKey(of: plain) != SubjectKey(of: other))
        // Client-side SPA `#/` and `#!/` routes stay distinct while tracking params still collapse.
        let routeA = item(.link(URL(string: "https://shop.example/#/a")!))
        let routeATracked = item(.link(URL(string: "https://www.shop.example/?utm_source=news#/a?fbclid=123")!))
        let routeB = item(.link(URL(string: "https://shop.example/#/b")!))
        let hashbangA = item(.link(URL(string: "https://shop.example/#!/a")!))
        let hashbangATracked = item(.link(URL(string: "https://shop.example/?gclid=9#!/a?utm_medium=email")!))
        let hashbangB = item(.link(URL(string: "https://shop.example/#!/b")!))
        #expect(SubjectKey(of: routeA) == SubjectKey(of: routeATracked))
        #expect(SubjectKey(of: routeA) != SubjectKey(of: routeB))
        #expect(SubjectKey(of: hashbangA) == SubjectKey(of: hashbangATracked))
        #expect(SubjectKey(of: hashbangA) != SubjectKey(of: hashbangB))
        #expect(SubjectKey(of: routeA) != SubjectKey(of: hashbangA))
        #expect(SubjectKey(of: routeA) == .address("https://shop.example/#/a"))
        // A link is its address whatever digest is offered.
        #expect(SubjectKey(of: plain, contentDigest: ContentDigest(of: Data())) == .address("https://example.org/article"))
    }

    @Test func anythingElseIsToldByWhatItHoldsAndElseByItself() {
        let digest = ContentDigest(of: Data("picture".utf8))
        let first = item(.image(fileName: "a.png"), named: "a", pageURL: "https://example.org/one")
        let second = item(.image(fileName: "b.png"), named: "b", pageURL: "https://example.org/two")
        #expect(SubjectKey(of: first, contentDigest: digest) == .content(digest))
        #expect(SubjectKey(of: first, contentDigest: digest) == SubjectKey(of: second, contentDigest: digest))
        #expect(SubjectKey(of: first) == .item("Folder/a"))
        #expect(SubjectKey(of: first) != SubjectKey(of: second))
    }

    @Test func aSnapshotSaysWhatEachItemIsOf() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        let liked = try #require(try store.record(.likeOnX, givenTo: post, date: date).first)
        let bookmarked = try #require(try store.record(.bookmarkOnX, givenTo: post, date: date.addingTimeInterval(60)).first)
        let note = try store.save(Capture(content: .text("a note")), reaction: Reaction.standard[0], method: .clipboard, date: date)
        let keys = store.snapshot(digestingContent: true).subjectKeys
        #expect(keys[liked.id] == .named(.x, "1"))
        #expect(keys[bookmarked.id] == .named(.x, "1"))
        #expect(keys[note.id] == .item(note.id))
    }
}
