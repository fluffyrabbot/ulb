import Foundation
import Testing
@testable import LikeButtonCore

/// What an address names on each site reactions are given on, in the one form it is
/// recorded in, and the record of a pin, which holds its picture.
@Suite struct ExternalReactionSiteTests {
    private func subject(_ external: ExternalReaction, _ address: String) throws -> ExternalReaction.Subject? {
        external.subject(at: try #require(URL(string: address)))
    }

    // MARK: YouTube

    @Test(arguments: [
        "https://www.youtube.com/watch?v=jNQXAC9IVRw",
        "https://www.youtube.com/watch?list=PL1&v=jNQXAC9IVRw&t=4s",
        "https://youtube.com/watch?v=jNQXAC9IVRw",
        "https://m.youtube.com/watch?v=jNQXAC9IVRw",
        "https://music.youtube.com/watch?v=jNQXAC9IVRw",
        "https://youtu.be/jNQXAC9IVRw?t=4",
        "https://www.youtube.com/shorts/jNQXAC9IVRw",
        "https://www.youtube.com/live/jNQXAC9IVRw?feature=share",
        "https://www.youtube-nocookie.com/embed/jNQXAC9IVRw",
    ])
    func everyFormOfAVideosAddressNamesTheVideoInOneForm(address: String) throws {
        let video = try #require(try subject(.likeOnYouTube, address))
        #expect(video.address.absoluteString == "https://www.youtube.com/watch?v=jNQXAC9IVRw")
        #expect(video.key == "jNQXAC9IVRw")
    }

    @Test(arguments: [
        "https://www.youtube.com/", "https://www.youtube.com/watch", "https://www.youtube.com/watch?v=",
        "https://www.youtube.com/watch?v=a%20b%20c%20d", "https://www.youtube.com/@jawed",
        "https://www.youtube.com/playlist?list=PL1", "https://www.youtube.com/shorts/",
        "https://youtube.com.example.com/watch?v=jNQXAC9IVRw", "https://example.com/watch?v=jNQXAC9IVRw",
        "https://x.com/NASA/status/2123520987698270687",
    ])
    func anyOtherAddressNamesNoVideo(address: String) throws {
        #expect(try subject(.likeOnYouTube, address) == nil)
    }

    /// An identifier is told apart by the case of its letters: two videos differ so.
    @Test func aVideosIdentifierKeepsTheCaseOfItsLetters() throws {
        #expect(try subject(.likeOnYouTube, "https://youtu.be/AbCdEfGhIjK")?.key == "AbCdEfGhIjK")
        #expect(try subject(.likeOnYouTube, "https://youtu.be/abcdefghijk")?.key == "abcdefghijk")
    }

    // MARK: Reddit

    @Test(arguments: [
        ("https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/", "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/"),
        ("https://old.reddit.com/r/swift/comments/1ABC2D/a_title_of_words", "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/"),
        ("https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/k9zzz1/?context=3", "https://www.reddit.com/r/swift/comments/1abc2d/a_title_of_words/"),
        ("https://reddit.com/r/swift/comments/1abc2d", "https://www.reddit.com/r/swift/comments/1abc2d/"),
        ("https://www.reddit.com/comments/1abc2d", "https://www.reddit.com/comments/1abc2d/"),
        ("https://redd.it/1abc2d", "https://www.reddit.com/comments/1abc2d/"),
        ("https://www.reddit.com/user/someone/comments/1abc2d/a_post_on_a_profile/", "https://www.reddit.com/user/someone/comments/1abc2d/a_post_on_a_profile/"),
        ("https://www.reddit.com/u/someone/comments/1abc2d/a_post_on_a_profile/", "https://www.reddit.com/user/someone/comments/1abc2d/a_post_on_a_profile/"),
    ])
    func everyFormOfARedditPostsAddressNamesThePostByItsIdentifier(address: String, canonical: String) throws {
        for external in [ExternalReaction.upvoteOnReddit, .saveOnReddit] {
            let post = try #require(try subject(external, address))
            #expect(post.address.absoluteString == canonical)
            #expect(post.key == "1abc2d")
        }
    }

    @Test(arguments: [
        "https://www.reddit.com/", "https://www.reddit.com/r/swift/", "https://www.reddit.com/r/swift/comments/",
        "https://www.reddit.com/r/swift/wiki/index", "https://www.reddit.com/user/someone/",
        "https://www.reddit.com/r/swift/comments/not%20one/", "https://reddit.com.example.com/r/swift/comments/1abc2d/",
        "https://notreddit.com/r/swift/comments/1abc2d/", "https://github.com/swiftlang/swift",
    ])
    func anyOtherAddressNamesNoRedditPost(address: String) throws {
        #expect(try subject(.upvoteOnReddit, address) == nil)
    }

    // MARK: GitHub

    @Test(arguments: [
        "https://github.com/swiftlang/swift",
        "https://github.com/SwiftLang/Swift/",
        "https://www.github.com/swiftlang/swift.git",
        "https://github.com/swiftlang/swift/issues/1?q=is%3Aopen",
        "https://github.com/swiftlang/swift/tree/main/stdlib",
    ])
    func everyAddressUnderARepositoryNamesTheRepository(address: String) throws {
        let repository = try #require(try subject(.starOnGitHub, address))
        #expect(repository.key == "swiftlang/swift")
        #expect(repository.address.absoluteString.lowercased() == "https://github.com/swiftlang/swift")
    }

    @Test(arguments: [
        "https://github.com/", "https://github.com/swiftlang", "https://github.com/settings/profile",
        "https://github.com/orgs/swiftlang/repositories", "https://github.com/topics/swift",
        "https://github.com/search/advanced", "https://github.com/marketplace/actions", "https://github.com/a_b/c",
        "https://github.com/swiftlang/..", "https://gist.github.com/someone/0123456789abcdef",
        "https://github.com.example.com/swiftlang/swift", "https://example.com/swiftlang/swift",
    ])
    func anyOtherAddressNamesNoRepository(address: String) throws {
        #expect(try subject(.starOnGitHub, address) == nil)
    }

    @Test func aRepositorysNameMayHoldDotsAndKeepsItsCaseInTheAddress() throws {
        let repository = try #require(try subject(.starOnGitHub, "https://github.com/Apple/swift-NIO.docs"))
        #expect(repository.address.absoluteString == "https://github.com/Apple/swift-NIO.docs")
        #expect(repository.key == "apple/swift-nio.docs")
    }

    // MARK: Bluesky

    @Test(arguments: [
        "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l",
        "https://bsky.app/profile/BSKY.app/post/3l6oveex3ii2l/liked-by",
        "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l/quotes?x=1",
    ])
    func everyAddressOfABlueskyPostNamesThePost(address: String) throws {
        for external in [ExternalReaction.likeOnBluesky, .saveOnBluesky] {
            let post = try #require(try subject(external, address))
            #expect(post.key == "bsky.app/3l6oveex3ii2l")
            #expect(post.address.absoluteString.lowercased() == "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l")
        }
    }

    @Test func aBlueskyPostMayBeNamedByItsAuthorsIdentifier() throws {
        let post = try #require(try subject(.likeOnBluesky, "https://bsky.app/profile/did:plc:z72i7hdynmk6r22z27h6tvur/post/3l6oveex3ii2l"))
        #expect(post.key == "did:plc:z72i7hdynmk6r22z27h6tvur/3l6oveex3ii2l")
    }

    @Test(arguments: [
        "https://bsky.app/", "https://bsky.app/profile/bsky.app", "https://bsky.app/profile/bsky.app/post/",
        "https://bsky.app/profile/bsky.app/feed/3l6oveex3ii2l", "https://bsky.app/profile/a%20b/post/3l6oveex3ii2l",
        "https://bsky.app.example.com/profile/bsky.app/post/3l6oveex3ii2l", "https://staging.bsky.app/profile/bsky.app/post/3l6oveex3ii2l",
    ])
    func anyOtherAddressNamesNoBlueskyPost(address: String) throws {
        #expect(try subject(.likeOnBluesky, address) == nil)
    }

    // MARK: Pinterest

    @Test(arguments: [
        "https://www.pinterest.com/pin/99360735500167749/",
        "https://pinterest.com/pin/99360735500167749",
        "https://uk.pinterest.com/pin/99360735500167749/?x=1",
        "https://www.pinterest.co.uk/pin/99360735500167749/",
        "https://www.pinterest.de/pin/99360735500167749/",
        "https://www.pinterest.com/pin/what-a-cute-animal--99360735500167749/",
    ])
    func everyFormOfAPinsAddressNamesThePinByItsNumber(address: String) throws {
        let pin = try #require(try subject(.saveOnPinterest, address))
        #expect(pin.address.absoluteString == "https://www.pinterest.com/pin/99360735500167749/")
        #expect(pin.key == "99360735500167749")
    }

    @Test(arguments: [
        "https://www.pinterest.com/", "https://www.pinterest.com/someone/a-board/", "https://www.pinterest.com/pin/",
        "https://www.pinterest.com/ideas/", "https://pinterest.com.example.com/pin/99360735500167749/",
        "https://www.pinterest.example/pin/99360735500167749/", "https://a.b.pinterest.com/pin/99360735500167749/",
        "https://notpinterest.com/pin/99360735500167749/",
    ])
    func anyOtherAddressNamesNoPin(address: String) throws {
        #expect(try subject(.saveOnPinterest, address) == nil)
    }

    // MARK: A site's reactions are given on that site alone

    @Test func anAddressOnOneSiteNamesNothingForAnothersReactions() throws {
        let addresses: [ExternalReaction.Site: String] = [
            .x: "https://x.com/NASA/status/1",
            .youTube: "https://www.youtube.com/watch?v=jNQXAC9IVRw",
            .reddit: "https://www.reddit.com/r/swift/comments/1abc2d/words/",
            .gitHub: "https://github.com/swiftlang/swift",
            .bluesky: "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l",
            .pinterest: "https://www.pinterest.com/pin/99360735500167749/",
            .discord: "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890",
        ]
        #expect(Set(addresses.keys) == Set(ExternalReaction.Site.allCases))
        for external in ExternalReaction.allCases {
            for (site, address) in addresses {
                #expect((try subject(external, address) != nil) == (site == external.site), "\(external.rawValue) at \(address)")
            }
        }
    }

    // MARK: Copies

    private let pin = ExternalReaction.Subject(address: URL(string: "https://www.pinterest.com/pin/99360735500167749/")!, key: "99360735500167749")
    private let pictureAddress = URL(string: "https://i.pinimg.com/originals/a7/66/56/a76656e966b1958f568d63c3f1c05aec.jpg")!
    private let date = Date(timeIntervalSince1970: 1_800_000_000.25)
    /// The store keeps a picture's bytes as given, so any will do.
    private let pictureData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    /// A copy is fetched from the host a site serves that kind of thing from, by https,
    /// and from nowhere else: not from another site's host, nor from a host that only
    /// begins with the right name.
    @Test func aCopyIsKeptOnlyFromTheHostTheSiteServesItFrom() throws {
        let kept: [(ExternalReaction, BrowserMedia, String)] = [
            (.likeOnX, .image, "https://pbs.twimg.com/media/HXlVce1X0AARumK?format=jpg&name=orig"),
            (.bookmarkOnX, .video, "https://video.twimg.com/ext_tw_video/1/pu/vid/avc1/1280x720/a.mp4"),
            (.likeOnBluesky, .image, "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:z72i7hdynmk6r22z27h6tvur/bafkreiau3zyexluy3ri4q4az2fiiagzsmn5x4drfv2pttv7z4bzxd7nopu"),
            (.upvoteOnReddit, .image, "https://i.redd.it/abcdef123.jpeg"),
            (.saveOnPinterest, .image, pictureAddress.absoluteString),
            (.saveOnDiscord, .image, "https://cdn.discordapp.com/attachments/123456789012345678/234567890123456789/photo.png?ex=7fffffff&is=60000000&hm=abc"),
            (.saveOnDiscord, .video, "https://media.discordapp.net/attachments/123456789012345678/234567890123456789/clip.mp4?ex=7fffffff&is=60000000&hm=abc"),
        ]
        for (external, media, address) in kept {
            let url = try #require(URL(string: address))
            #expect(external.copy(of: media, at: url) == url, "\(external.rawValue) keeps \(address)")
        }
        let refused: [(ExternalReaction, BrowserMedia, String)] = [
            // A profile's picture and a link's card are not the post's.
            (.likeOnX, .image, "https://pbs.twimg.com/profile_images/1/a.jpg"),
            (.likeOnX, .image, "https://pbs.twimg.com/card_img/2120989428113956864/0aB_1tfE?format=jpg"),
            (.likeOnX, .video, "https://pbs.twimg.com/media/a.jpg"),
            (.likeOnX, .image, "http://pbs.twimg.com/media/a.jpg"),
            (.likeOnBluesky, .video, "https://video.bsky.app/watch/did/cid/playlist.m3u8"),
            (.likeOnBluesky, .image, "https://cdn.bsky.app.example.com/img/a.jpg"),
            (.upvoteOnReddit, .video, "https://v.redd.it/abc/DASH_720.mp4"),
            (.likeOnYouTube, .image, "https://i.ytimg.com/vi/jNQXAC9IVRw/maxresdefault.jpg"),
            (.starOnGitHub, .image, "https://opengraph.githubassets.com/1/swiftlang/swift"),
            (.saveOnPinterest, .image, "https://example.com/a.jpg"),
            (.saveOnPinterest, .image, "https://i.pinimg.com.example.com/a.jpg"),
            (.saveOnPinterest, .image, "https://pinimg.com/a.jpg"),
            (.saveOnPinterest, .image, "https://pbs.twimg.com/media/a.jpg"),
            (.saveOnDiscord, .image, "https://cdn.discordapp.com/avatars/123456789012345678/avatar.png"),
            (.saveOnDiscord, .image, "https://cdn.discordapp.com/emojis/123456789012345678.png"),
        ]
        for (external, media, address) in refused {
            #expect(external.copy(of: media, at: try #require(URL(string: address))) == nil, "\(external.rawValue) refuses \(address)")
        }
        #expect(ExternalReaction.allCases.filter(\.keepsWords) == [.likeOnX, .bookmarkOnX, .upvoteOnReddit, .saveOnReddit, .likeOnBluesky, .saveOnBluesky, .saveOnDiscord])
    }

    @Test func aPinIsRecordedAsItsPictureWithThePinsOwnPageAndIsFoundAgainByIt() throws {
        let temporary = try TemporaryStore()
        let picture = ExternalReaction.Copy.image(pictureData, typeIdentifier: "public.png", address: pictureAddress)
        let item = try #require(try temporary.store.record(
            .saveOnPinterest, givenTo: pin, title: "A cute animal", pageURL: URL(string: "https://www.pinterest.com/")!,
            copies: [picture], date: date
        ).first)
        #expect(item.id.rawValue.hasPrefix("📍 Saved on Pinterest/"))
        guard case .image = item.payload else {
            Issue.record("The record of a pin with its picture is not an image: \(item.payload)")
            return
        }
        // The page is the pin's own, whatever page it was saved from: the picture leads back to it.
        #expect(item.provenance == Provenance(
            method: .externalReaction, externalReaction: "pinterest-save", sourceURL: pictureAddress,
            title: "A cute animal", pageURL: pin.address
        ))
        #expect(temporary.store.isOnRecord(pin, of: .saveOnPinterest))

        // Saved again, in whatever form its address takes, it is on record already.
        let again = try #require(try subject(.saveOnPinterest, "https://uk.pinterest.com/pin/words--99360735500167749/"))
        #expect(try temporary.store.record(.saveOnPinterest, givenTo: again, copies: [picture], date: date).isEmpty)
        #expect(try temporary.store.record(.saveOnPinterest, givenTo: again, date: date).isEmpty)
        #expect(try temporary.store.items().count == 1)

        // Another pin, whose picture could not be had, is a link; each is withdrawn by its own pin.
        let other = ExternalReaction.Subject(address: URL(string: "https://www.pinterest.com/pin/7/")!, key: "7")
        let link = try #require(try temporary.store.record(.saveOnPinterest, givenTo: other, title: "Another", date: date).first)
        #expect(link.payload == .link(other.address))
        #expect(try temporary.store.withdraw(.saveOnPinterest, from: pin) == 1)
        #expect(try temporary.store.items() == [link])
        #expect(!temporary.store.isOnRecord(pin, of: .saveOnPinterest))
        #expect(try temporary.store.withdraw(.saveOnPinterest, from: other) == 1)
        #expect(try temporary.store.items().isEmpty)
    }

    /// A post with pictures is recorded as each of them, named for the post and leading
    /// back to it, and is on record by any of them; taken back, every one is withdrawn.
    @Test func aPostIsRecordedAsEachOfItsPicturesAndWithdrawnWhole() throws {
        let temporary = try TemporaryStore()
        let post = try #require(try subject(.likeOnX, "https://x.com/NASA/status/1858000000000000000"))
        let addresses = ["a", "b"].map { URL(string: "https://pbs.twimg.com/media/\($0)?format=jpg&name=orig")! }
        let items = try temporary.store.record(
            .likeOnX, givenTo: post, title: "NASA on X: \"Two pictures\"",
            pageURL: URL(string: "https://x.com/home")!, pageTitle: "Home / X",
            copies: addresses.map { .image(pictureData, typeIdentifier: "public.png", address: $0) }, date: date
        )
        #expect(items.count == 2)
        #expect(items.map(\.provenance.sourceURL) == addresses)
        #expect(items.allSatisfy { $0.provenance.pageURL == post.address && $0.provenance.title == "NASA on X: \"Two pictures\"" })
        let stem = "\(ItemStore.datePrefix(of: date)) NASA on X- 'Two pictures'"
        #expect(items.map { ($0.id.rawValue as NSString).lastPathComponent } == ["\(stem).png", "\(stem) 2.png"])
        #expect(temporary.store.isOnRecord(post, of: .likeOnX))
        #expect(try temporary.store.record(.likeOnX, givenTo: post, date: date).isEmpty)
        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 2)
        #expect(try temporary.store.items().isEmpty)
    }

    /// A post of words alone is recorded as its words, in a text file named for the post.
    @Test func aPostOfWordsAloneIsRecordedAsItsWords() throws {
        let temporary = try TemporaryStore()
        let post = try #require(try subject(.likeOnBluesky, "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l"))
        let item = try #require(try temporary.store.record(
            .likeOnBluesky, givenTo: post, title: "Bluesky on Bluesky: \"Hello\"",
            copies: [.words("Hello\n\nfrom the open social web")], date: date
        ).first)
        #expect(item.payload == .text("Hello\n\nfrom the open social web"))
        #expect((item.id.rawValue as NSString).lastPathComponent == "\(ItemStore.datePrefix(of: date)) Bluesky on Bluesky- 'Hello'.txt")
        #expect(item.provenance.pageURL == post.address)
        #expect(temporary.store.isOnRecord(post, of: .likeOnBluesky))
        #expect(try temporary.store.withdraw(.likeOnBluesky, from: post) == 1)
    }

    /// A picture a person put in the folder themselves, or one saved from the same page
    /// by other means, is no record of the pin and is not withdrawn with it.
    @Test func aPictureThatIsNotTheRecordOfThePinStaysWhenThePinIsWithdrawn() throws {
        let temporary = try TemporaryStore()
        try temporary.store.record(.saveOnPinterest, givenTo: pin, date: date)
        let reaction = try #require(temporary.store.reaction(holding: .saveOnPinterest))
        let own = try temporary.store.save(
            Capture(content: .image(pictureData, typeIdentifier: "public.png"), pageURL: pin.address),
            reaction: reaction, method: .drop, date: date
        )
        #expect(try temporary.store.withdraw(.saveOnPinterest, from: pin) == 1)
        #expect(try temporary.store.items() == [own])
    }
}
