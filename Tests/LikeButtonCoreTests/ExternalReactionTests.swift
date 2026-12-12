import Foundation
import Testing
@testable import LikeButtonCore

/// External reactions: what an address names, the reaction a store files them under,
/// and their recording and withdrawal.
@Suite struct ExternalReactionTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000.25)
    private let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/2123520987698270687")!, key: "2123520987698270687")
    private let timeline = URL(string: "https://x.com/home")!

    @Test(arguments: [
        "https://x.com/NASA/status/2123520987698270687",
        "https://twitter.com/NASA/status/2123520987698270687",
        "http://www.x.com/NASA/status/2123520987698270687",
        "https://mobile.twitter.com/NASA/status/2123520987698270687/photo/1",
        "https://x.com/NASA/status/2123520987698270687?s=20#m",
    ])
    func everyFormOfAPostsAddressNamesThePostInOneForm(address: String) throws {
        #expect(ExternalReaction.likeOnX.subject(at: try #require(URL(string: address))) == post)
    }

    struct SubjectRules: Decodable {
        struct Case: Decodable {
            let externalReaction: String
            let address: String?
            let key: String
            let identity: String
        }

        let cases: [Case]

        static func load() throws -> SubjectRules {
            let repository = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let data = try Data(contentsOf: repository.appending(path: "TestSupport/subjectRules.json"))
            return try JSONDecoder().decode(SubjectRules.self, from: data)
        }
    }

    @Test func subjectsAreToldApartAsTheSharedRulesSay() throws {
        let rules = try SubjectRules.load()
        #expect(!rules.cases.isEmpty)
        for rule in rules.cases {
            let reaction = try #require(ExternalReaction(rawValue: rule.externalReaction))
            if let address = rule.address {
                #expect(reaction.subject(at: try #require(URL(string: address)))?.key == rule.key, "\(address)")
            }
            #expect(reaction.site.subjectIdentity(of: rule.key) == rule.identity, "\(rule.key)")
        }
    }

    /// An archive names a post's author by DID, a page by handle, and a handle can change:
    /// a post is one subject under every name, for deduplication as for History.
    @Test(arguments: [
        ["did:plc:abc123", "alice.bsky.social"],
        ["alice.bsky.social", "did:plc:abc123"],
        ["alice.bsky.social", "alice.example.com"],
    ])
    func aBlueskyPostIsOneSubjectUnderEveryNameOfItsAuthor(authors: [String]) throws {
        let temporary = try TemporaryStore()
        let reaction = ExternalReaction.likeOnBluesky
        let first = try #require(reaction.subject(at: URL(string: "https://bsky.app/profile/\(authors[0])/post/3k2abc")!))
        let second = try #require(reaction.subject(at: URL(string: "https://bsky.app/profile/\(authors[1])/post/3k2abc")!))
        #expect(reaction.matchesSubjectKey(first.key, second.key))
        #expect(try temporary.store.record(reaction, givenTo: first).count == 1)
        #expect(temporary.store.isOnRecord(second, of: reaction))
        #expect(try temporary.store.record(reaction, givenTo: second).isEmpty)
        #expect(try temporary.store.withdraw(reaction, from: second) == 1)
        #expect(!temporary.store.isOnRecord(first, of: reaction))
    }

    @Test func aPostWithoutItsAuthorIsNamedByItsNumber() throws {
        let subject = try #require(ExternalReaction.likeOnX.subject(at: URL(string: "https://x.com/i/web/status/42")!))
        #expect(subject.key == "42")
        #expect(subject.address.absoluteString == "https://x.com/i/status/42")
    }

    @Test(arguments: [
        "https://x.com/NASA",
        "https://x.com/home",
        "https://x.com/NASA/status/",
        "https://x.com/NASA/status/abc",
        "https://x.com/NASA/likes/2123520987698270687",
        "https://x.com/a-b/status/1",
        "https://x.com/aNameLongerThanXAllows/status/1",
        "https://example.com/NASA/status/2123520987698270687",
        "https://x.com.example.com/NASA/status/2123520987698270687",
        "https://notx.com/NASA/status/2123520987698270687",
        "ftp://x.com/NASA/status/2123520987698270687",
        "file:///NASA/status/2123520987698270687",
    ])
    func anyOtherAddressNamesNothingALikeIsGivenTo(address: String) throws {
        #expect(ExternalReaction.likeOnX.subject(at: try #require(URL(string: address))) == nil)
    }

    @Test func theFirstRecordMakesAReactionOfItsOwnThatIsNotOfTheButton() throws {
        let temporary = try TemporaryStore()
        #expect(temporary.store.reaction(holding: .likeOnX) == nil)

        let item = try #require(try temporary.store.record(.likeOnX, givenTo: post, title: "NASA on X", pageURL: timeline, pageTitle: "Home / X", date: date).first)

        let reaction = try #require(temporary.store.reaction(holding: .likeOnX))
        #expect(reaction.id == "x-like")
        #expect(reaction.folderName == "🤍 Liked on X")
        #expect(reaction.icon == ReactionIcon(name: "brand-x", tint: .gray))
        #expect(reaction.isExternal)
        #expect(temporary.store.reactionRecord(of: temporary.store.folder(of: reaction))?.external == "x-like")
        // The reactions of the button are as they were, in their order, and the store needs nothing done.
        #expect(temporary.store.reactions().filter { !$0.isExternal } == Reaction.standard)
        #expect(temporary.store.reactionsIfPrepared()?.count == Reaction.standard.count + 1)
        #expect(temporary.names(in: temporary.store.incomingDirectory) == [])

        #expect(item.id.rawValue == "🤍 Liked on X/\(ItemStore.datePrefix(of: date)) NASA on X.\(LinkFile.filenameExtension)")
        #expect(item.reactionIdentifier == "x-like")
        #expect(item.payload == .link(post.address))
        #expect(item.captureDate == Date.fromUnixMilliseconds(date.unixMilliseconds))
        #expect(item.provenance == Provenance(
            method: .externalReaction, externalReaction: "x-like", title: "NASA on X", pageURL: timeline, pageTitle: "Home / X"
        ))
        #expect(try temporary.store.items() == [item])
    }

    /// Each external reaction is one gesture on one site, named by the two.
    @Test func anExternalReactionIsAGestureOnASiteAndIsNamedByBoth() {
        #expect(ExternalReaction.allCases.map(\.rawValue) == [
            "x-like", "x-bookmark", "youtube-like", "reddit-upvote", "reddit-save", "github-star",
            "bluesky-like", "bluesky-save", "pinterest-save", "discord-save",
        ])
        for external in ExternalReaction.allCases {
            #expect(external.rawValue == "\(external.site.rawValue)-\(external.gesture.rawValue)")
        }
        #expect(ExternalReaction.reactions(on: .x) == [.likeOnX, .bookmarkOnX])
        #expect(ExternalReaction.reactions(on: .reddit) == [.upvoteOnReddit, .saveOnReddit])
        #expect(ExternalReaction.allCases.map(\.title) == [
            "Liked on X", "Bookmarked on X", "Liked on YouTube", "Upvoted on Reddit", "Saved on Reddit",
            "Starred on GitHub", "Liked on Bluesky", "Saved on Bluesky", "Saved on Pinterest", "Saved on Discord",
        ])
        #expect(ExternalReaction.allCases.map(\.recordTitle) == [
            "Likes on X", "Bookmarks on X", "Likes on YouTube", "Upvotes on Reddit", "Saves on Reddit",
            "Stars on GitHub", "Likes on Bluesky", "Saves on Bluesky", "Saves on Pinterest", "Saves on Discord",
        ])
        // Every mark is one the icon font holds.
        for external in ExternalReaction.allCases {
            #expect(TablerIconSet.pathData(named: external.icon.name) != nil, "\(external.icon.name)")
        }
        // No two are drawn alike, and none as a reaction of the button is.
        #expect(Set(ExternalReaction.allCases.map(\.emoji)).count == ExternalReaction.allCases.count)
        #expect(Set(ExternalReaction.allCases.map(\.icon)).count == ExternalReaction.allCases.count)
        #expect(Set(ExternalReaction.allCases.map(\.emoji)).isDisjoint(with: Reaction.standard.compactMap(\.emoji)))
        // Both gestures on X are given to a post.
        let address = URL(string: "https://twitter.com/NASA/status/2123520987698270687/photo/1")!
        #expect(ExternalReaction.bookmarkOnX.subject(at: address) == post)
        #expect(ExternalReaction.likeOnX.subject(at: address) == post)
    }

    /// A like is not a bookmark: each has a reaction and a record of its own, of the
    /// same post as of any, and taking one back leaves the other.
    @Test func aBookmarkAndALikeOfOnePostAreRecordedApartAndEachItemSaysWhichItIs() throws {
        let temporary = try TemporaryStore()
        let liked = try #require(try temporary.store.record(.likeOnX, givenTo: post, title: "NASA on X", date: date).first)
        let bookmarked = try #require(try temporary.store.record(.bookmarkOnX, givenTo: post, title: "NASA on X", date: date).first)
        #expect(try temporary.store.record(.bookmarkOnX, givenTo: post, title: "NASA on X", date: date).isEmpty)

        let reaction = try #require(temporary.store.reaction(holding: .bookmarkOnX))
        #expect(reaction.id == "x-bookmark")
        #expect(reaction.folderName == "📑 Bookmarked on X")
        #expect(reaction.icon == ReactionIcon(name: "bookmarks", tint: .gray))
        #expect(reaction.isExternal)
        #expect(liked.reactionIdentifier == "x-like")
        #expect(bookmarked.reactionIdentifier == "x-bookmark")
        #expect(liked.provenance.externalReaction == "x-like")
        #expect(bookmarked.provenance.externalReaction == "x-bookmark")
        #expect(temporary.store.reactions().filter { !$0.isExternal } == Reaction.standard)

        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 1)
        #expect(try temporary.store.items() == [bookmarked])
        #expect(try temporary.store.withdraw(.bookmarkOnX, from: post) == 1)
        #expect(try temporary.store.items().isEmpty)
    }

    /// What an item is the record of stays with it: a like moved to a reaction of the
    /// button is the person's own save, and is still known for a like.
    @Test func anItemMovedToAnotherReactionStillSaysWhatItIsTheRecordOf() throws {
        let temporary = try TemporaryStore()
        let liked = try #require(try temporary.store.record(.likeOnX, givenTo: post, title: "NASA on X", date: date).first)
        let moved = try temporary.store.move(liked, to: Reaction.standard[1].id)
        #expect(moved.reactionIdentifier == Reaction.standard[1].id)
        #expect(moved.provenance.externalReaction == "x-like")
        #expect(moved.provenance.method == .externalReaction)
        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 0)
        #expect(try temporary.store.items().count == 1)
    }

    @Test func aSubjectAlreadyOnRecordIsNotRecordedAgainWhateverFormItsAddressTakes() throws {
        let temporary = try TemporaryStore()
        try temporary.store.record(.likeOnX, givenTo: post, title: "NASA on X", date: date)
        let again = try #require(ExternalReaction.likeOnX.subject(at: URL(string: "https://twitter.com/nasa/status/2123520987698270687/photo/1")!))
        #expect(try temporary.store.record(.likeOnX, givenTo: again, title: "NASA on X", date: date.addingTimeInterval(60)).isEmpty)
        #expect(try temporary.store.items().count == 1)

        let other = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/7")!, key: "7")
        #expect(try temporary.store.record(.likeOnX, givenTo: other, date: date).isEmpty == false)
        #expect(try temporary.store.items().count == 2)
    }

    @Test func withdrawingMovesTheRecordToTheTrashAndLeavesWhatWasMovedToAnotherReaction() throws {
        let temporary = try TemporaryStore()
        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 0)

        let other = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/7")!, key: "7")
        let kept = try #require(try temporary.store.record(.likeOnX, givenTo: other, title: "Kept", date: date).first)
        let recorded = try #require(try temporary.store.record(.likeOnX, givenTo: post, title: "Withdrawn", date: date).first)
        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 1)
        #expect(try temporary.store.items() == [kept])
        #expect(temporary.names(in: temporary.trash) == [(recorded.id.rawValue as NSString).lastPathComponent])
        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 0)

        // A record a person moved under a reaction of the button is theirs: it stays.
        let moved = try temporary.store.move(kept, to: "heart")
        #expect(try temporary.store.withdraw(.likeOnX, from: other) == 0)
        #expect(try temporary.store.items() == [moved])
        // And the reaction given again is recorded again.
        #expect(try temporary.store.record(.likeOnX, givenTo: other, date: date).isEmpty == false)
    }

    @Test func aRenamedFolderStillHoldsTheRecordAndATitleTakenIsLeftToItsFolder() throws {
        let temporary = try TemporaryStore()
        try temporary.store.addReaction(emoji: nil, title: "liked on x", icon: ReactionIcon(name: "heart", tint: .red))
        try temporary.store.record(.likeOnX, givenTo: post, date: date)
        var reaction = try #require(temporary.store.reaction(holding: .likeOnX))
        #expect(reaction.title == "Liked on X 2")

        reaction.title = "Posts I liked"
        reaction.emoji = "🐦"
        let renamed = try temporary.store.updateReaction(reaction)
        #expect(renamed.externalIdentifier == "x-like")
        #expect(temporary.store.reaction(holding: .likeOnX)?.folderName == "🐦 Posts I liked")
        #expect(try temporary.store.record(.likeOnX, givenTo: post, date: date).isEmpty)
        #expect(try temporary.store.items().map(\.reactionIdentifier) == ["x-like"])
    }

    @Test func anExternalReactionTakesNoPlaceOnTheButtonAndIsNeverTheLastReaction() throws {
        let temporary = try TemporaryStore()
        try temporary.store.record(.likeOnX, givenTo: post, date: date)
        let icon = ReactionIcon(name: "music", tint: .purple)
        for number in Reaction.standard.count..<Reaction.maximumCount {
            try temporary.store.addReaction(emoji: nil, title: "Reaction \(number)", icon: icon)
        }
        #expect(temporary.store.reactions().filter { !$0.isExternal }.count == Reaction.maximumCount)
        #expect(throws: ReactionProblem.tooMany) { try temporary.store.addReaction(emoji: nil, title: "One more", icon: icon) }
        // Its title is still taken: two folders cannot have one name.
        #expect(throws: ReactionProblem.duplicateTitle("Liked on X")) {
            try temporary.store.addReaction(emoji: nil, title: "liked on x", icon: icon)
        }

        for reaction in temporary.store.reactions().filter({ !$0.isExternal }).dropFirst() {
            try temporary.store.removeReaction(reaction.id)
        }
        #expect(throws: ItemStore.StoreError.lastReaction) { try temporary.store.removeReaction("thumbs-up") }
        try temporary.store.removeReaction("x-like")
        #expect(temporary.store.reactions().map(\.id) == ["thumbs-up"])
    }

    @Test func anExternalReactionALaterVersionRecordsIsKeptAsItIsRead() throws {
        let temporary = try TemporaryStore()
        let folder = temporary.store.rootDirectory.appending(path: "Favourited on Mastodon", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version":1,"id":"mastodon-favourite","icon":{"name":"brand-mastodon","tint":"purple"},"external":"mastodon-favourite"}"#.utf8)
            .write(to: temporary.store.reactionRecordFile(in: folder))

        let reaction = try #require(try temporary.store.prepareReactions().first { $0.id == "mastodon-favourite" })
        #expect(reaction.isExternal)
        // Writing its record again, as an edit does, keeps what it holds the record of.
        try temporary.store.writeRecord(of: reaction)
        #expect(temporary.store.reactionRecord(of: folder)?.external == "mastodon-favourite")
    }

    @Test func recordsMadeFromManyThreadsAtOnceShareOneReaction() async throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 1...12 {
                group.addTask {
                    let subject = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/\(number)")!, key: "\(number)")
                    try store.record(.likeOnX, givenTo: subject)
                }
            }
            try await group.waitForAll()
        }
        #expect(store.reactions().filter(\.isExternal).map(\.folderName) == ["🤍 Liked on X"])
        #expect(try store.items().count == 12)
    }

    @Test func recordsMadeFromManyThreadsAtOnceForTheSameSubjectProduceOneEntry() async throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let subject = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/42")!, key: "42")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 1...12 {
                group.addTask {
                    try store.record(.likeOnX, givenTo: subject)
                }
            }
            try await group.waitForAll()
        }
        #expect(store.reactions().filter(\.isExternal).map(\.folderName) == ["🤍 Liked on X"])
        #expect(try store.items().count == 1)
    }
}
