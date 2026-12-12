import Foundation
import Testing
@testable import LikeButtonCore

/// An item saved as a link or text while its images or videos were fetched later says so
/// once they could not be: which addresses, written beside the file, never into it.
@Suite struct MediaNotFetchedTests {
    private let image = URL(string: "https://cdn.example.com/photo.png")!
    private let video = URL(string: "https://cdn.example.com/clip.mp4")!

    @Test func aPlaceholderSaysWhichMediaCouldNotBeFetched() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = try #require(store.reactions().first)
        let link = try store.save(Capture(content: .link(URL(string: "https://example.com/post")!)), reaction: like, method: .browserExtension)
        let file = store.fileURL(of: link)
        let bytes = try Data(contentsOf: file)
        let fingerprint = try store.placeholderFingerprint(of: link)

        let reaction = try store.markMediaNotFetched(
            link.id, reaction: like.id, fingerprint: fingerprint,
            addresses: [image, video, image, URL(string: "file:///etc/passwd")!]
        )
        #expect(reaction?.id == like.id)
        let marked = try #require(store.item(id: link.id)?.item)
        #expect(marked.provenance.mediaNotFetched == [image, video])
        #expect(marked.provenance.pageURL == link.provenance.pageURL)
        #expect(marked.captureDate == link.captureDate)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(store.snapshot().items.first { $0.id == link.id }?.provenance.mediaNotFetched == [image, video])
    }

    @Test func aPlaceholderChangedSinceOrNoPlaceholderIsLeftAlone() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = try #require(store.reactions().first)
        let text = try store.save(Capture(content: .text("A post")), reaction: like, method: .browserExtension)
        let fingerprint = try store.placeholderFingerprint(of: text)
        try Data("A post, edited".utf8).write(to: store.fileURL(of: text))
        #expect(try store.markMediaNotFetched(text.id, reaction: like.id, fingerprint: fingerprint, addresses: [image]) == nil)
        #expect(store.item(id: text.id)?.item.provenance.mediaNotFetched == nil)

        // Nothing to say when no address is one a person may be shown.
        let other = try store.save(Capture(content: .text("Another")), reaction: like, method: .browserExtension)
        let otherFingerprint = try store.placeholderFingerprint(of: other)
        #expect(try store.markMediaNotFetched(
            other.id, reaction: like.id, fingerprint: otherFingerprint, addresses: [URL(string: "file:///etc/passwd")!]
        ) == nil)
        #expect(store.item(id: other.id)?.item.provenance.mediaNotFetched == nil)
    }

    /// Read as kept, and leniently: a damaged list costs only itself, never the record.
    @Test func theListIsReadLeniently() throws {
        func decoded(_ json: String) throws -> Provenance {
            try JSONDecoder().decode(Provenance.self, from: Data(json.utf8))
        }
        let kept = try decoded(#"{"method":"browser-extension","title":"A post","mediaNotFetched":["https://cdn.example.com/photo.png"]}"#)
        #expect(kept.mediaNotFetched == [image])
        #expect(try decoded(String(data: JSONEncoder().encode(kept), encoding: .utf8)!) == kept)

        let damaged = try decoded(#"{"method":"browser-extension","title":"A post","mediaNotFetched":[3, {"a":1}]}"#)
        #expect(damaged.title == "A post")
        #expect(damaged.mediaNotFetched == nil)
        let notWeb = try decoded(#"{"title":"A post","mediaNotFetched":["javascript:alert(1)","file:///etc/passwd"]}"#)
        #expect(notWeb.mediaNotFetched == nil)

        let many = (0..<40).map { URL(string: "https://cdn.example.com/\($0).png")! }
        #expect(Provenance(method: nil, mediaNotFetched: many).mediaNotFetched?.count == Provenance.maximumMediaNotFetchedCount)
        // An item with none says nothing of it when written.
        let none = try JSONEncoder().encode(Provenance(method: .clipboard))
        #expect(!String(decoding: none, as: UTF8.self).contains("mediaNotFetched"))
    }
}
