import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// What History says of an item kept as a link or text because its images or videos could
/// not be downloaded, and the symbol that marks it.
@Suite struct MediaNotFetchedNoteTests {
    private func item(_ payload: Item.Payload, missing: [URL]?) -> Item {
        Item(
            id: "👍 Like/2026-12-12 A post.webloc", reactionIdentifier: "like", payload: payload,
            provenance: Provenance(method: .browserExtension, mediaNotFetched: missing), captureDate: Date()
        )
    }

    @Test func itSaysWhatCouldNotBeDownloadedAndWhatIsKept() {
        let photo = URL(string: "https://cdn.example.com/photo.png")!
        let clip = URL(string: "https://cdn.example.com/clip.mp4")!
        let post = URL(string: "https://example.com/post")!
        #expect(ItemFormatter.mediaNotFetchedNote(of: item(.link(post), missing: [photo]))
            == "Its image or video could not be downloaded, so its link is kept in its place.")
        #expect(ItemFormatter.mediaNotFetchedNote(of: item(.text("A post"), missing: [photo, clip]))
            == "Its 2 images or videos could not be downloaded, so its text is kept in their place.")
        #expect(ItemFormatter.mediaNotFetchedNote(of: item(.link(post), missing: nil)) == nil)
        #expect(ItemFormatter.mediaNotFetchedNote(of: item(.image(fileName: "photo.png"), missing: [photo]))
            == "Another image or video from this post could not be downloaded.")
        #expect(ItemFormatter.mediaNotFetchedNote(of: item(.image(fileName: "photo.png"), missing: [photo, clip]))
            == "2 other images or videos from this post could not be downloaded.")
        let discordOmitted = Item(
            id: "📎 Saved on Discord/2026-12-12 Message.txt",
            reactionIdentifier: "discord-save",
            payload: .text("Hello"),
            provenance: Provenance(method: .externalReaction, mediaNotFetchedCount: 2),
            captureDate: Date()
        )
        #expect(ItemFormatter.mediaNotFetchedNote(of: discordOmitted)
            == "Its 2 images or videos could not be downloaded, so its text is kept in their place.")
    }

    /// A symbol the system does not have draws nothing, and says nothing of why.
    @Test func itsSymbolIsOneTheSystemHas() {
        #expect(NSImage(systemSymbolName: ItemFormatter.mediaNotFetchedSymbolName, accessibilityDescription: nil) != nil)
    }
}
