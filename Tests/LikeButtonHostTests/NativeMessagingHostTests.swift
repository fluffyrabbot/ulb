import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
#if canImport(Network)
import Network
#endif

@Suite struct NativeMessageFramingTests {
    private func pipe(holding data: Data) throws -> FileHandle {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: data)
        try pipe.fileHandleForWriting.close()
        return pipe.fileHandleForReading
    }

    @Test func framedMessagesAreReadBackInOrder() throws {
        let first = Data(#"{"a":1}"#.utf8)
        let second = Data(#"{"b":"é"}"#.utf8)
        let input = try pipe(holding: NativeMessageFraming.frame(first) + NativeMessageFraming.frame(second))
        #expect(try NativeMessageFraming.readMessage(from: input) == first)
        #expect(try NativeMessageFraming.readMessage(from: input) == second)
        #expect(try NativeMessageFraming.readMessage(from: input) == nil)
    }

    @Test func lengthIsThirtyTwoBitsInNativeByteOrder() throws {
        let framed = try NativeMessageFraming.frame(Data(repeating: 0x20, count: 258))
        #expect(framed.count == 262)
        #expect(Array(framed.prefix(4)) == [0x02, 0x01, 0x00, 0x00])
    }

    @Test func truncatedAndOversizedMessagesAreErrors() throws {
        let cut = try pipe(holding: NativeMessageFraming.frame(Data("abcdef".utf8)).dropLast(2))
        #expect(throws: NativeMessageFraming.FramingError.truncated) { try NativeMessageFraming.readMessage(from: cut) }

        let header = try pipe(holding: Data([0x05, 0x00]))
        #expect(throws: NativeMessageFraming.FramingError.truncated) { try NativeMessageFraming.readMessage(from: header) }

        var length = UInt32(NativeMessageFraming.maximumMessageSize + 1)
        let large = try pipe(holding: Data(bytes: &length, count: 4))
        #expect(throws: NativeMessageFraming.FramingError.tooLarge(NativeMessageFraming.maximumMessageSize + 1)) {
            try NativeMessageFraming.readMessage(from: large)
        }
    }
}

@Suite struct NativeMessagingHostTests {
    private let browser = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")

    private func host(
        _ temporary: TemporaryStore,
        changes: Recorder<Reaction> = Recorder(),
        rateChanges: Recorder<Void> = Recorder(),
        style: SymbolStyle = .emoji,
        supportsClipboardOrigin: Bool = false,
        fetch: @escaping @Sendable (BrowserMediaDownload) async -> DownloadedMedia? = { _ in nil }
    ) -> NativeMessagingHost {
        NativeMessagingHost(
            store: temporary.store,
            settings: settingsStore(temporary),
            symbolStyle: { style },
            supportsClipboardOrigin: supportsClipboardOrigin,
            downloader: MediaDownloader(fetch: fetch),
            rates: ratesFile(temporary),
            ratesDidChange: { rateChanges.record(()) },
            application: browser,
            itemsDidChange: { changes.record($0) }
        )
    }

    /// The file a test's host keeps its counts of reaction rates in, beside the store.
    private func ratesFile(_ temporary: TemporaryStore) -> ReactionRateFile {
        ReactionRateFile(url: temporary.directory.appending(path: "settings/reaction-rates.json"))
    }

    /// The file a test's host keeps its setting in, beside the store.
    private func settingsFile(_ temporary: TemporaryStore) -> URL {
        temporary.directory.appending(path: "settings/settings.json")
    }

    private func settingsStore(_ temporary: TemporaryStore) -> HostSettingsStore {
        HostSettingsStore(file: settingsFile(temporary))
    }

    private func message(_ json: String) -> Data { Data(json.utf8) }

    // MARK: A copy made on a page

    private let copyMessage =
        #"{"version":2,"action":"note-copy","pageURL":"https://example.com/essay","pageTitle":"An Essay","time":1800000000250}"#

    @Test func wordOfACopyIsRefusedWhileTheOriginOfTheClipboardIsNotNoted() async throws {
        let temporary = try TemporaryStore()
        let copies = Recorder<PageCopy>()
        let host = NativeMessagingHost(
            store: temporary.store, settings: settingsStore(temporary), symbolStyle: { .emoji },
            pageCopyDidOccur: { copies.record($0) },
            downloader: MediaDownloader(fetch: { _ in nil }), rates: ratesFile(temporary), application: browser,
            itemsDidChange: { _ in }
        )
        let reply = await host.reply(to: message(copyMessage))
        #expect(!reply.ok)
        #expect(reply.error == BrowserRequestError.originNotNoted.message)
        #expect(copies.values.isEmpty)
        // A host with no application beside it names neither action, notes nothing, and keeps no setting.
        let listed = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        let actions = try #require(listed.state?.actions)
        #expect(!actions.contains("note-copy") && !actions.contains("set-noting-clipboard-origin"))
        #expect(actions.contains("save"))
        #expect(reply.state?.notesClipboardOrigin == false)
        let set = await host.reply(to: message(#"{"version":2,"action":"set-noting-clipboard-origin","noting":true}"#))
        #expect(set.error == BrowserRequestError.settingNotKept.message)
        #expect(set.state?.notesClipboardOrigin == false)
    }

    @Test func theSwitchInTheBrowserSetsTheApplicationsSettingAndEveryReplySaysHowItStands() async throws {
        let temporary = try TemporaryStore()
        let copies = Recorder<PageCopy>()
        let store = settingsStore(temporary)
        let announcements = Recorder<Void>()
        let host = NativeMessagingHost(
            store: temporary.store, settings: store, symbolStyle: { .emoji },
            supportsClipboardOrigin: true,
            settingsDidChange: { announcements.record(()) },
            pageCopyDidOccur: { copies.record($0) },
            downloader: MediaDownloader(fetch: { _ in nil }), rates: ratesFile(temporary), application: browser,
            itemsDidChange: { _ in }
        )
        let listed = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(listed.state?.notesClipboardOrigin == false)
        #expect(listed.state?.actions.contains("set-noting-clipboard-origin") == true)
        // Off until turned on: word of a copy is refused, and the refusal says so.
        let refused = await host.reply(to: message(copyMessage))
        #expect(refused.error == BrowserRequestError.originNotNoted.message)
        #expect(refused.state?.notesClipboardOrigin == false)

        let turnedOn = await host.reply(to: message(#"{"version":2,"action":"set-noting-clipboard-origin","noting":true}"#))
        #expect(turnedOn.ok)
        #expect(turnedOn.state?.notesClipboardOrigin == true)
        #expect(store.read().notesClipboardOrigin == true)
        #expect(await host.reply(to: message(copyMessage)).ok)
        #expect(copies.values.count == 1)

        let turnedOff = await host.reply(to: message(#"{"version":2,"action":"set-noting-clipboard-origin","noting":false}"#))
        #expect(turnedOff.ok)
        #expect(turnedOff.state?.notesClipboardOrigin == false)
        #expect(store.read().notesClipboardOrigin == false)
        #expect(announcements.values.count == 2)

        let unsaid = await host.reply(to: message(#"{"version":2,"action":"set-noting-clipboard-origin"}"#))
        #expect(unsaid.error == BrowserRequestError.missingNoting.message)
        #expect(announcements.values.count == 2)
    }

    @Test func aCopyIsToldToTheApplicationWithTheBrowserItWasMadeInAndNothingIsStored() async throws {
        let temporary = try TemporaryStore()
        let copies = Recorder<PageCopy>()
        let changes = Recorder<Reaction>()
        let store = settingsStore(temporary)
        try store.mutate { $0.notesClipboardOrigin = true }
        let host = NativeMessagingHost(
            store: temporary.store, settings: store, symbolStyle: { .emoji },
            supportsClipboardOrigin: true, pageCopyDidOccur: { copies.record($0) },
            downloader: MediaDownloader(fetch: { _ in nil }), rates: ratesFile(temporary), application: browser,
            itemsDidChange: { changes.record($0) }
        )
        let reply = await host.reply(to: message(copyMessage))
        #expect(reply.ok)
        #expect(reply.state?.notesClipboardOrigin == true)
        #expect(reply.saved == nil)
        #expect(copies.values == [PageCopy(
            pageURL: URL(string: "https://example.com/essay")!, pageTitle: "An Essay",
            date: Date(timeIntervalSince1970: 1_800_000_000.25), application: browser
        )])
        #expect(changes.values.isEmpty)
        #expect(try temporary.store.items().isEmpty)

        let refused = await host.reply(to: message(#"{"version":2,"action":"note-copy","pageURL":"chrome://settings","time":1}"#))
        #expect(refused.error == BrowserRequestError.unsupportedAddress.message)
        #expect(copies.values.count == 1)
    }

    @Test func aCopyIsCarriedToAnotherProcessAndReadThereAsARequestIs() throws {
        let copy = PageCopy(
            pageURL: URL(string: "https://example.com/essay?page=2#part")!, pageTitle: "An Essay",
            date: Date(timeIntervalSince1970: 1_800_000_000.25), application: browser
        )
        #expect(PageCopy(userInfo: copy.userInfo) == copy)

        let bare = PageCopy(pageURL: URL(string: "https://example.com/")!, date: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(PageCopy(userInfo: bare.userInfo) == bare)

        #expect(PageCopy(userInfo: nil) == nil)
        #expect(PageCopy(userInfo: ["page": "file:///etc/passwd", "time": "1800000000000"]) == nil)
        #expect(PageCopy(userInfo: ["page": "https://example.com/"]) == nil)
        #expect(PageCopy(userInfo: ["page": "https://example.com/", "time": "soon"]) == nil)
    }

    @Test func hostModeIsRecognisedByTheExtensionOriginArgument() {
        let executable = "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
        #expect(NativeMessagingHost.isHostInvocation(arguments: [executable, "chrome-extension://abcdefghijklmnopabcdefghijklmnop/"]))
        #expect(NativeMessagingHost.isHostInvocation(arguments: [executable, "chrome-extension://abcdefghijklmnopabcdefghijklmnop"]))
        #expect(!NativeMessagingHost.isHostInvocation(arguments: [executable]))
        #expect(!NativeMessagingHost.isHostInvocation(arguments: [executable, "-StoreDirectory", "/tmp/store"]))
        #expect(!NativeMessagingHost.isHostInvocation(arguments: ["chrome-extension://only-the-executable-name"]))
    }

    @Test func browserIsTheOutermostApplicationOnTheParentsPath() {
        let main = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        let helper = URL(fileURLWithPath:
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        )
        // Compared by components: whether a path ends in a slash depends on whether the
        // browser is installed on the machine running the test.
        let chrome = ["/", "Applications", "Google Chrome.app"]
        #expect(NativeMessagingHost.applicationBundle(containing: main)?.pathComponents == chrome)
        #expect(NativeMessagingHost.applicationBundle(containing: helper)?.pathComponents == chrome)
        #expect(NativeMessagingHost.applicationBundle(containing: URL(fileURLWithPath: "/usr/bin/python3")) == nil)
    }

    @Test func onLinuxTheBrowserIsNamedByItsExecutable() {
        #expect(NativeMessagingHost.application(ofExecutableAt: "/opt/google/chrome/chrome") == SourceApplication(identifier: nil, name: "chrome"))
        // As Linux names the executable of a browser that was updated while running.
        #expect(NativeMessagingHost.application(ofExecutableAt: "/usr/lib/chromium/chromium (deleted)")?.name == "chromium")
        #expect(NativeMessagingHost.application(ofExecutableAt: "/") == nil)
    }

    @Test func downloadEndsBeforeABrowserStopsListening() {
        #expect(MediaDownloader.totalTimeout < 30)
    }

    @Test func reactionsAreListed() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(reply.ok)
        #expect(reply.reactions?.map(\.id) == Reaction.standard.map(\.id.rawValue))
        #expect(reply.reactions?.map(\.menuTitle) == ["👍 Like", "❤️ Love", "⭐️ Favorite", "🔖 Read Later", "😂 Funny"])
        // Drawn as emoji, a reaction with an emoji needs no picture.
        #expect(reply.reactions?.allSatisfy { $0.picture == nil } == true)
        #expect(reply.state?.revision?.wholeMatch(of: /[0-9a-f]{16}/) != nil)
    }

    @Test func theRevisionIsTheSameForTheSameReactionsAndPaddedToSixteenDigits() throws {
        let temporary = try TemporaryStore()
        let reactions = temporary.store.reactions()
        let baseline = NativeMessagingHost.revision(of: reactions, style: .emoji, in: temporary.store)
        #expect(baseline.wholeMatch(of: /[0-9a-f]{16}/) != nil)
        #expect(NativeMessagingHost.revision(of: reactions, style: .emoji, in: temporary.store) == baseline)
        #expect(NativeMessagingHost.revision(of: reactions, style: .icons, in: temporary.store) != baseline)
        #expect(NativeMessagingHost.revision(of: [], style: .emoji, in: temporary.store).wholeMatch(of: /[0-9a-f]{16}/) != nil)
    }

    @Test func drawnAsIconsEachReactionIsATintedSVGAndMenusShowTitlesAlone() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary, style: .icons).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        let love = try #require(reply.reactions?[1])
        #expect(love.menuTitle == "Love")
        #expect(love.symbol == "❤️")
        let picture = try #require(love.picture)
        #expect(picture.hasPrefix("data:image/svg+xml;base64,"))
        let svg = String(decoding: Data(base64Encoded: String(picture.dropFirst("data:image/svg+xml;base64,".count)))!, as: UTF8.self)
        #expect(svg.hasPrefix("<svg"))
        #expect(svg.contains(#"fill="\#(ReactionTint.red.hexadecimal)""#))
        #expect(svg.contains(#" d="M"#))
        // A reaction whose icon the set does not have is drawn as the smiling face.
        var odd = try #require(temporary.store.reactions().first { $0.id == "star" })
        odd.icon = ReactionIcon(name: "no-such-icon", tint: .green)
        try temporary.store.updateReaction(odd)
        let again = await host(temporary, style: .icons).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        let smile = "data:image/svg+xml;base64," + Data(try #require(TablerIconSet.svg(named: "mood-smile", fill: ReactionTint.green.hexadecimal)).utf8).base64EncodedString()
        #expect(again.reactions?[2].picture == smile)
        // An animal's icon is a picture of Fluent UI Emoji, sent the same way.
        odd.icon = ReactionIcon(name: "fluent-fox", tint: .orange)
        try temporary.store.updateReaction(odd)
        let animal = await host(temporary, style: .icons).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        let fox = "data:image/svg+xml;base64," + Data(try #require(FluentEmojiSet.svg(named: "fluent-fox", fill: ReactionTint.orange.hexadecimal)).utf8).base64EncodedString()
        #expect(animal.reactions?[2].picture == fox)
    }

    @Test func aPictureIsSentInEitherStyleAndARenameChangesTheRevision() async throws {
        let temporary = try TemporaryStore()
        let before = await host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        try temporary.store.setImage(smallestPNG, of: "star")
        var renamed = try #require(temporary.store.reactions().first { $0.id == "heart" })
        renamed.title = "Adore"
        try temporary.store.updateReaction(renamed)
        let after = await host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(after.state?.revision != before.state?.revision)
        #expect(after.reactions?[1].title == "Adore")
        // With nothing given to scale it, the picture is sent as it is stored.
        #expect(after.reactions?[2].picture == "data:image/png;base64,\(smallestPNG.base64EncodedString())")
        // A save's reply carries the revision too, so a stale menu learns of the change.
        let saved = await host(temporary).reply(to: message(
            #"{"version":2,"action":"save","reaction":"heart","kind":"page","pageURL":"https://example.com/"}"#
        ))
        #expect(saved.ok)
        #expect(saved.reactions == nil)
        #expect(saved.state?.revision == after.state?.revision)
    }

    // MARK: - External reactions

    private let bookmarkReport = """
        "externalReaction":"x-bookmark","url":"https://x.com/NASA/status/2123520987698270687","title":"NASA on X: \\"A launch\\"",
        "pageURL":"https://x.com/home","pageTitle":"Home / X"
        """

    private let likeReport = """
        "externalReaction":"x-like","url":"https://x.com/NASA/status/2123520987698270687","title":"NASA on X: \\"A launch\\"",
        "pageURL":"https://x.com/home","pageTitle":"Home / X"
        """

    @Test func aLikeGivenOnXIsRecordedAsALinkUnderAReactionTheBrowserIsNotOffered() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let before = await host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        let reply = await host(temporary, changes: changes).reply(to: message(
            #"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#
        ))

        #expect(reply.outcome == BrowserReply(ok: true, saved: "link"))
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .link(URL(string: "https://x.com/NASA/status/2123520987698270687")!))
        #expect(item.reactionIdentifier == "x-like")
        #expect(item.provenance == Provenance(
            method: .externalReaction, externalReaction: "x-like", application: browser, title: #"NASA on X: "A launch""#,
            pageURL: URL(string: "https://x.com/home"), pageTitle: "Home / X"
        ))
        #expect(changes.values.map(\.id) == ["x-like"])

        // The browser's reactions, and so its menus, are as they were.
        let after = await host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(after.reactions == before.reactions)
        #expect(after.state?.revision == before.state?.revision)
        #expect(reply.state?.revision == before.state?.revision)
        // Nor can anything be saved under it by hand.
        let saved = await host(temporary).reply(to: message(
            #"{"version":2,"action":"save","reaction":"x-like","kind":"page","pageURL":"https://example.com/"}"#
        ))
        #expect(saved.outcome == .failure(.unknownReaction("x-like")))
    }

    @Test func aLikeAlreadyOnRecordStoresNothingAndALikeTakenBackIsWithdrawn() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let host = host(temporary, changes: changes)
        _ = await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#))
        let again = await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#))
        #expect(again.outcome == BrowserReply(ok: true))
        #expect(try temporary.store.items().count == 1)

        let withdrawn = await host.reply(to: message(#"{"version":2,"action":"withdraw-external-reaction",\#(likeReport)}"#))
        #expect(withdrawn.outcome == BrowserReply(ok: true, removed: 1))
        #expect(try temporary.store.items().isEmpty)
        let nothing = await host.reply(to: message(#"{"version":2,"action":"withdraw-external-reaction",\#(likeReport)}"#))
        #expect(nothing.outcome == BrowserReply(ok: true, removed: 0))
        // The application is told of what changed, and of nothing else.
        #expect(changes.values.map(\.id) == ["x-like", "x-like"])
    }

    /// A like is not a bookmark: each gesture is recorded apart from every other, of
    /// the same post as of any, and taking one back leaves the other on record.
    @Test func aBookmarkOnXIsRecordedApartFromALikeOfTheSamePost() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let host = host(temporary, changes: changes)
        #expect(await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#)).saved == "link")
        #expect(await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(bookmarkReport)}"#)).saved == "link")
        let items = try temporary.store.items()
        #expect(Set(items.map(\.reactionIdentifier)) == ["x-like", "x-bookmark"])
        #expect(Set(items.compactMap(\.provenance.externalReaction)) == ["x-like", "x-bookmark"])
        #expect(temporary.store.reaction(holding: .bookmarkOnX)?.title == "Bookmarked on X")
        #expect(changes.values.map(\.id) == ["x-like", "x-bookmark"])

        let withdrawn = await host.reply(to: message(#"{"version":2,"action":"withdraw-external-reaction",\#(likeReport)}"#))
        #expect(withdrawn.outcome == BrowserReply(ok: true, removed: 1))
        #expect(try temporary.store.items().map(\.reactionIdentifier) == ["x-bookmark"])
        // Neither is offered to the browser to save under.
        let list = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(list.reactions?.map(\.id) == Reaction.standard.map(\.id.rawValue))
    }

    /// A pin is its picture: the application fetches it from the site's own host for
    /// pictures and files that, with the pin's page; without it, a link to the pin.
    @Test func aPinSavedOnPinterestIsRecordedAsItsPictureAndAsALinkWhenThatCannotBeHad() async throws {
        let temporary = try TemporaryStore()
        let fetched = Recorder<BrowserMediaDownload>()
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let host = host(temporary) { download in
            fetched.record(download)
            return download.url.lastPathComponent == "missing.jpg" ? nil : .image(picture, typeIdentifier: "public.png")
        }
        func report(_ action: String, pin: String, image: String?) -> Data {
            let mediaPart = image.map { #","media":[{"kind":"image","url":"\#($0)"}]"# } ?? ""
            return message(
                #"{"version":2,"action":"\#(action)","externalReaction":"pinterest-save","url":"https://www.pinterest.com/pin/\#(pin)/","title":"A pin","pageURL":"https://www.pinterest.com/","pageTitle":"Pinterest"\#(mediaPart)}"#
            )
        }
        let saved = await host.reply(to: report("record-external-reaction", pin: "1", image: "https://i.pinimg.com/originals/aa/bb/one.jpg"))
        #expect(saved.outcome == BrowserReply(ok: true, saved: "image"))
        #expect(fetched.values.map(\.url.absoluteString) == ["https://i.pinimg.com/originals/aa/bb/one.jpg"])
        #expect(fetched.values.first?.media == .image)
        #expect(fetched.values.first?.pageURL?.absoluteString == "https://www.pinterest.com/pin/1/")
        let item = try #require(try temporary.store.items().first)
        #expect(item.reactionIdentifier == "pinterest-save")
        #expect(item.provenance.sourceURL?.absoluteString == "https://i.pinimg.com/originals/aa/bb/one.jpg")
        #expect(item.provenance.pageURL?.absoluteString == "https://www.pinterest.com/pin/1/")
        #expect(item.provenance.title == "A pin")
        guard case .image = item.payload else {
            Issue.record("The pin was not recorded as its picture: \(item.payload)")
            return
        }

        // Saved again: it is on record, and the picture is not fetched a second time.
        let again = await host.reply(to: report("record-external-reaction", pin: "1", image: "https://i.pinimg.com/originals/aa/bb/one.jpg"))
        #expect(again.outcome == BrowserReply(ok: true))
        #expect(fetched.values.count == 1)

        // A picture that cannot be fetched, one from another host, and none at all: a link.
        let missing = await host.reply(to: report("record-external-reaction", pin: "2", image: "https://i.pinimg.com/originals/missing.jpg"))
        #expect(missing.outcome == BrowserReply(ok: true, saved: "link"))
        let elsewhere = await host.reply(to: report("record-external-reaction", pin: "3", image: "https://example.com/three.jpg"))
        #expect(elsewhere.outcome == BrowserReply(ok: true, saved: "link"))
        let none = await host.reply(to: report("record-external-reaction", pin: "4", image: nil))
        #expect(none.outcome == BrowserReply(ok: true, saved: "link"))
        #expect(fetched.values.count == 2)
        #expect(try temporary.store.items().count == 4)

        // Taken off the board, each record goes, the picture as the links do.
        for pin in ["1", "2"] {
            let withdrawn = await host.reply(to: report("withdraw-external-reaction", pin: pin, image: nil))
            #expect(withdrawn.outcome == BrowserReply(ok: true, removed: 1))
        }
        #expect(try temporary.store.items().count == 2)
    }

    /// A repository has no picture to keep, and a picture from another site's host is
    /// not fetched, whatever a request sends with it.
    @Test func aPictureSentWithAReactionWhoseRecordKeepsNoneIsNotFetched() async throws {
        let temporary = try TemporaryStore()
        let fetched = Recorder<BrowserMediaDownload>()
        let host = host(temporary) { download in
            fetched.record(download)
            return .image(Data([1]), typeIdentifier: "public.png")
        }
        let reply = await host.reply(to: message(
            #"{"version":2,"action":"record-external-reaction","externalReaction":"github-star","url":"https://github.com/swiftlang/swift/issues","title":"swiftlang/swift","media":[{"kind":"image","url":"https://i.pinimg.com/originals/aa/bb/one.jpg"}]}"#
        ))
        #expect(reply.outcome == BrowserReply(ok: true, saved: "link"))
        #expect(fetched.values.isEmpty)
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .link(URL(string: "https://github.com/swiftlang/swift")!))
        #expect(item.id.rawValue.hasPrefix("🌟 Starred on GitHub/"))
    }

    /// A like of a post with pictures and a video keeps a copy of each, fetched together
    /// from X's own hosts as if from the post's page, and the post is then on record.
    /// Only the first four are fetched, each once; one from another host is left out.
    @Test func aPostIsRecordedAsCopiesOfItsPicturesAndVideoFetchedTogether() async throws {
        let temporary = try TemporaryStore()
        let fetched = Recorder<BrowserMediaDownload>()
        let movie = temporary.directory.appending(path: "download/video.mp4")
        try FileManager.default.createDirectory(at: movie.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0, 0, 0, 0x18]).write(to: movie)
        let host = host(temporary) { download in
            fetched.record(download)
            if download.media == .video { return .video(file: movie) }
            return .image(Data([0x89, 0x50, 0x4E, 0x47]), typeIdentifier: "public.png")
        }
        let media = [
            #"{"kind":"image","url":"https://pbs.twimg.com/media/a?format=jpg&name=orig"}"#,
            #"{"kind":"image","url":"https://example.com/elsewhere.jpg"}"#,
            #"{"kind":"image","url":"https://pbs.twimg.com/media/a?format=jpg&name=orig"}"#,
            #"{"kind":"video","url":"https://video.twimg.com/ext_tw_video/1/pu/vid/a.mp4"}"#,
            #"{"kind":"image","url":"https://pbs.twimg.com/media/b?format=jpg&name=orig"}"#,
            #"{"kind":"image","url":"https://pbs.twimg.com/media/c?format=jpg&name=orig"}"#,
            #"{"kind":"image","url":"https://pbs.twimg.com/media/d?format=jpg&name=orig"}"#,
        ].joined(separator: ",")
        let report = #"{"version":2,"action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/NASA/status/1858000000000000000","title":"NASA on X: \"Liftoff\"","pageURL":"https://x.com/home","pageTitle":"Home / X","text":"Liftoff","media":[\#(media)]}"#
        let reply = await host.reply(to: message(report))
        #expect(reply.outcome == BrowserReply(ok: true, saved: "image"))
        let post = "https://x.com/NASA/status/1858000000000000000"
        #expect(Set(fetched.values.map(\.url.lastPathComponent)) == ["a", "a.mp4", "b", "c"])
        #expect(fetched.values.allSatisfy { $0.pageURL?.absoluteString == post && $0.referrer == "https://x.com/" })
        let items = try temporary.store.items()
        #expect(items.count == 5)
        #expect(items.allSatisfy { $0.reactionIdentifier == "x-like" && $0.provenance.pageURL?.absoluteString == post })
        #expect(items.filter { if case .file = $0.payload { true } else { false } }.count == 1)
        #expect(items.filter { $0.payload == .text("Liftoff") }.count == 1)
        // The downloaded video was copied into the store, and its directory is gone.
        #expect(!FileManager.default.fileExists(atPath: movie.deletingLastPathComponent().path(percentEncoded: false)))

        let again = await host.reply(to: message(report))
        #expect(again.outcome == BrowserReply(ok: true))
        #expect(fetched.values.count == 4)
        let withdrawn = await host.reply(to: message(report.replacingOccurrences(of: "record-external-reaction", with: "withdraw-external-reaction")))
        #expect(withdrawn.outcome == BrowserReply(ok: true, removed: 5))
    }

    /// Where no picture or video can be had, a post is kept as its words; a reaction to
    /// what is no post keeps no words, and is a link.
    @Test func aPostWithoutPicturesIsRecordedAsItsWordsAndAnythingElseAsALink() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        let unfetched = await host.reply(to: message(
            #"{"version":2,"action":"record-external-reaction","externalReaction":"bluesky-like","url":"https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l","title":"Bluesky on Bluesky: \"Hello\"","text":"  Hello\n\nfrom the open social web ","media":[{"kind":"image","url":"https://cdn.bsky.app/img/feed_fullsize/plain/did/cid"}]}"#
        ))
        #expect(unfetched.outcome == BrowserReply(ok: true, saved: "text"))
        let words = try #require(try temporary.store.items().first)
        #expect(words.payload == .text("Hello\n\nfrom the open social web"))
        #expect(words.provenance.title == "Bluesky on Bluesky: \"Hello\"")

        let video = await host.reply(to: message(
            #"{"version":2,"action":"record-external-reaction","externalReaction":"youtube-like","url":"https://www.youtube.com/watch?v=jNQXAC9IVRw","title":"Me at the zoo","text":"Words a page sent"}"#
        ))
        #expect(video.outcome == BrowserReply(ok: true, saved: "link"))
        let blank = await host.reply(to: message(
            #"{"version":2,"action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/NASA/status/1","text":"   "}"#
        ))
        #expect(blank.outcome == BrowserReply(ok: true, saved: "link"))
    }

    /// Each site's reaction is recorded from that site's addresses and no other's.
    @Test func eachSitesReactionIsRecordedUnderItsOwnReactionFromItsOwnAddresses() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        let addresses: [(ExternalReaction, String)] = [
            (.likeOnYouTube, "https://www.youtube.com/shorts/jNQXAC9IVRw"),
            (.upvoteOnReddit, "https://old.reddit.com/r/swift/comments/1abc2d/words/"),
            (.saveOnReddit, "https://www.reddit.com/r/swift/comments/1abc2d/words/"),
            (.starOnGitHub, "https://github.com/swiftlang/swift"),
            (.likeOnBluesky, "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l"),
            (.saveOnBluesky, "https://bsky.app/profile/bsky.app/post/3l6oveex3ii2l"),
            (.saveOnPinterest, "https://www.pinterest.com/pin/99360735500167749/"),
            (.saveOnDiscord, "https://discord.com/channels/123456789012345678/234567890123456789/345678901234567890"),
        ]
        for (external, address) in addresses {
            let reply = await host.reply(to: message(
                #"{"version":2,"action":"record-external-reaction","externalReaction":"\#(external.rawValue)","url":"\#(address)"}"#
            ))
            #expect(reply.outcome == BrowserReply(ok: true, saved: "link"), "\(external.rawValue)")
            // The same address is no subject of a reaction on another site.
            let other: ExternalReaction = external.site == .x ? .starOnGitHub : .likeOnX
            let refused = await host.reply(to: message(
                #"{"version":2,"action":"record-external-reaction","externalReaction":"\#(other.rawValue)","url":"\#(address)"}"#
            ))
            #expect(refused.outcome == .failure(.notSubject), "\(other.rawValue) at \(address)")
        }
        let items = try temporary.store.items()
        #expect(Set(items.map(\.reactionIdentifier.rawValue)) == Set(addresses.map(\.0.rawValue)))
        #expect(items.count == addresses.count)
        // None of them is offered to the browser to save under.
        let list = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(list.reactions?.map(\.id) == Reaction.standard.map(\.id.rawValue))
    }

    @Test func aReportForAnAddressThatIsNoPostRecordsNothing() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary).reply(to: message(
            #"{"version":2,"action":"record-external-reaction","externalReaction":"x-like","url":"https://example.com/NASA/status/1"}"#
        ))
        #expect(reply.outcome == .failure(.notSubject))
        #expect(try temporary.store.items().isEmpty)
        #expect(temporary.store.reaction(holding: .likeOnX) == nil)
    }

    // MARK: - The setting of a record

    @Test func aLikeReportedWhileItsRecordIsOffIsRefusedAndTheReplySaysSo() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let host = host(temporary, changes: changes)
        try settingsStore(temporary).mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        let refused = await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#))
        #expect(refused.outcome == .failure(.notRecorded))
        // The browser learns from the same reply that the record is off, and that
        // the record of another gesture on the same site is not.
        #expect(refused.state?.recordedExternalReactions == everyIdentifier(but: .likeOnX))
        #expect(try temporary.store.items().isEmpty)
        #expect(temporary.store.reaction(holding: .likeOnX) == nil)

        // Turned off after likes were recorded, nothing more is done with them: one
        // taken back then stays on record.
        try settingsStore(temporary).mutate { $0.recordingChoice.setIncluded(.likeOnX, true) }
        _ = await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#))
        try settingsStore(temporary).mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        let kept = await host.reply(to: message(#"{"version":2,"action":"withdraw-external-reaction",\#(likeReport)}"#))
        #expect(kept.outcome == .failure(.notRecorded))
        #expect(try temporary.store.items().count == 1)
        #expect(changes.values.count == 1)
    }

    @Test func everythingIsRecordedUntilTurnedOffAndEveryReplySaysHowTheSettingStands() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        let list = message(#"{"version":2,"action":"list-reactions"}"#)
        let first = await host.reply(to: list)
        #expect(first.state?.recordedExternalReactions == everyIdentifier())
        #expect(first.state?.includedExternalReactions == everyIdentifier())
        #expect(first.state?.recordsExternalReactions == true)

        let off = await host.reply(to: message(
            #"{"version":2,"action":"set-external-reaction-recorded","externalReaction":"x-like","recorded":false}"#
        ))
        #expect(off.outcome == BrowserReply(ok: true))
        #expect(off.state?.recordedExternalReactions == everyIdentifier(but: .likeOnX))
        #expect(off.state?.includedExternalReactions == everyIdentifier(but: .likeOnX))
        #expect(off.state?.recordsExternalReactions == true)
        // Non-store mutations skip scanning the store directory and omit `revision`.
        #expect(off.state?.revision == nil)
        // It is kept: a host started for the next request reads it.
        #expect(await self.host(temporary).reply(to: list).state?.recordedExternalReactions == everyIdentifier(but: .likeOnX))
        let save = await host.reply(to: message(
            #"{"version":2,"action":"save","reaction":"heart","kind":"page","pageURL":"https://example.com/"}"#
        ))
        #expect(save.state?.recordedExternalReactions == everyIdentifier(but: .likeOnX))
        #expect(await host.reply(to: message("not JSON")).state?.recordedExternalReactions == everyIdentifier(but: .likeOnX))

        let on = await host.reply(to: message(
            #"{"version":2,"action":"set-external-reaction-recorded","externalReaction":"x-like","recorded":true}"#
        ))
        #expect(on.outcome == BrowserReply(ok: true))
        #expect(on.state?.recordedExternalReactions == everyIdentifier())
        // The setting makes no reaction's folder: that is made at the first like.
        #expect(temporary.store.reaction(holding: .likeOnX) == nil)
    }

    @Test func theOneSwitchStopsEveryRecordAndLeavesEachOwnSwitchAsItWas() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        try settingsStore(temporary).mutate { $0.recordingChoice.setIncluded(.bookmarkOnX, false) }

        let stopped = await host.reply(to: message(#"{"version":2,"action":"set-recording","recorded":false}"#))
        #expect(stopped.outcome == BrowserReply(ok: true))
        #expect(stopped.state?.recordsExternalReactions == false)
        #expect(stopped.state?.recordedExternalReactions == [])
        #expect(stopped.state?.includedExternalReactions == everyIdentifier(but: .bookmarkOnX))
        let refused = await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#))
        #expect(refused.outcome == .failure(.notRecorded))
        #expect(try temporary.store.items().isEmpty)
        // A switch of its own can still be set while nothing is recorded.
        let included = await host.reply(to: message(
            #"{"version":2,"action":"set-external-reaction-recorded","externalReaction":"x-bookmark","recorded":true}"#
        ))
        #expect(included.state?.recordedExternalReactions == [])
        #expect(included.state?.includedExternalReactions == everyIdentifier())
        _ = await host.reply(to: message(
            #"{"version":2,"action":"set-external-reaction-recorded","externalReaction":"x-bookmark","recorded":false}"#
        ))

        // On again, what was chosen is back: the like recorded, the bookmark not.
        let resumed = await host.reply(to: message(#"{"version":2,"action":"set-recording","recorded":true}"#))
        #expect(resumed.state?.recordsExternalReactions == true)
        #expect(resumed.state?.recordedExternalReactions == everyIdentifier(but: .bookmarkOnX))
        #expect(await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(likeReport)}"#)).saved == "link")
        let bookmark = await host.reply(to: message(#"{"version":2,"action":"record-external-reaction",\#(bookmarkReport)}"#))
        #expect(bookmark.outcome == .failure(.notRecorded))
    }

    @Test func everyRequestSaysWhichBrowserReachedTheHost() async throws {
        let temporary = try TemporaryStore()
        let contacts = Recorder<SourceApplication?>()
        let host = NativeMessagingHost(
            store: temporary.store,
            settings: settingsStore(temporary),
            symbolStyle: { .emoji },
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _ in },
            browserDidConnect: { contacts.record($0) }
        )
        _ = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        // A request refused is a contact all the same: the extension is there.
        _ = await host.reply(to: message("not json"))
        #expect(contacts.values == [browser, browser])
    }

    @Test func aChosenFolderThatIsNotThereMakesNoStoreAndStoresNothing() async throws {
        let temporary = try TemporaryStore()
        let missing = ItemStore(rootDirectory: temporary.directory.appending(path: "Unplugged/Likes", directoryHint: .isDirectory))
        let host = NativeMessagingHost(
            store: missing,
            isStoreMissing: true,
            settings: settingsStore(temporary),
            symbolStyle: { .emoji },
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _ in }
        )
        let listed = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(listed.outcome == .failure(.storeMissing))
        // The browser still learns how the record stands, for its switches.
        #expect(listed.state?.recordsExternalReactions == true)
        let saved = await host.reply(to: message(
            #"{"version":2,"action":"save","reaction":"like","kind":"text","text":"kept"}"#
        ))
        #expect(saved.outcome == .failure(.storeMissing))
        #expect(!FileManager.default.fileExists(atPath: temporary.directory.appending(path: "Unplugged").path(percentEncoded: false)))
    }

    @Test func aStoreBeingMovedIsOfferedToNoOneAndStoresNothing() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        // The marker the process that moves a store keeps in it (see `ItemStore.isBeingMoved(now:)`).
        let marker = temporary.store.rootDirectory.appending(path: ".moving")
        try Data("elsewhere\n".utf8).write(to: marker)

        let listed = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(listed.outcome == .failure(.storeBeingMoved))
        // The browser still learns how the record stands, for its switches.
        #expect(listed.state?.recordsExternalReactions == true)
        let saved = await host.reply(to: message(
            #"{"version":2,"action":"save","reaction":"thumbs-up","kind":"text","text":"late"}"#
        ))
        #expect(saved.outcome == .failure(.storeBeingMoved))
        let liked = await host.reply(to: message(
            #"{"version":2,"action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/someone/status/1"}"#
        ))
        #expect(liked.outcome == .failure(.storeBeingMoved))
        #expect(try temporary.store.items().isEmpty)
        #expect(temporary.store.reactions().allSatisfy { !$0.isExternal })

        // Once the move is done with, the store takes what it is given again.
        try FileManager.default.removeItem(at: marker)
        let afterwards = await host.reply(to: message(
            #"{"version":2,"action":"save","reaction":"thumbs-up","kind":"text","text":"kept"}"#
        ))
        #expect(afterwards.outcome == BrowserReply(ok: true, saved: "text"))
    }

    @Test func aSwitchThatSaysTooLittleSetsNothing() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        func reply(_ fields: String) async -> BrowserReply {
            await host.reply(to: message(#"{"version":2,"action":"set-external-reaction-recorded"\#(fields)}"#))
        }
        #expect(await reply(#","recorded":false"#).outcome == .failure(.missingExternalReaction))
        #expect(await reply(#","externalReaction":"mastodon-favourite","recorded":false"#).outcome == .failure(.unknownExternalReaction("mastodon-favourite")))
        #expect(await reply(#","externalReaction":"x-like""#).outcome == .failure(.missingRecorded))
        // Anything but true or false is no request this version reads.
        #expect(await reply(#","externalReaction":"x-like","recorded":"no""#).outcome == .failure(.unreadable))
        #expect(await host.reply(to: message(#"{"version":2,"action":"set-recording"}"#)).outcome == .failure(.missingRecorded))
        #expect(await host.reply(to: message(#"{"version":2,"action":"set-recording","recorded":0}"#)).outcome == .failure(.unreadable))
        #expect(settingsStore(temporary).read().recordingChoice == .everything)
    }

    @Test func aSettingThatCannotBeKeptIsSaidSo() async throws {
        let temporary = try TemporaryStore()
        // A file where the settings' directory would be: nothing can be written in it.
        try Data().write(to: settingsFile(temporary).deletingLastPathComponent())
        let reply = await host(temporary).reply(to: message(
            #"{"version":2,"action":"set-external-reaction-recorded","externalReaction":"x-like","recorded":false}"#
        ))
        #expect(reply.outcome == .failure(.settingNotKept))
        #expect(reply.state?.recordedExternalReactions == [])
        let stopped = await host(temporary).reply(to: message(#"{"version":2,"action":"set-recording","recorded":false}"#))
        #expect(stopped.outcome == .failure(.settingNotKept))
        #expect(stopped.state?.recordsExternalReactions == false)
    }

    @Test func theSettingsFileKeepsWhatALaterVersionWroteAndDisablesRecordingWhenUnreadable() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        let store = HostSettingsStore(file: file)
        #expect(store.read().recordingChoice == .everything)
        #expect(store.read().recordingChoice.recorded == everyExternalReaction())

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A later version turned off a record this one does not know.
        try Data(#"{"version":\#(HostSettings.currentVersion),"recordsExternalReactions":true,"excludedExternalReactions":["mastodon-favourite"]}"#.utf8).write(to: file)
        #expect(store.read().recordingChoice.recorded == everyExternalReaction())
        try store.mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        try store.mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        #expect(store.read().recordingChoice.recorded == everyExternalReaction(but: .likeOnX))
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["excludedExternalReactions"] as? [String] == ["mastodon-favourite", "x-like"])
        #expect(written?["recordsExternalReactions"] as? Bool == true)
        #expect(written?["version"] as? Int == HostSettings.currentVersion)
        try store.mutate { $0.recordingChoice.setIncluded(.likeOnX, true) }
        #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["excludedExternalReactions"] as? [String] == ["mastodon-favourite"])

        try store.mutate { $0.recordsExternalReactions = false }
        #expect(store.read().recordingChoice.recorded == [])
        #expect(store.read().recordingChoice.included == everyExternalReaction())
        #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["recordsExternalReactions"] as? Bool == false)

        // A file from before everything was recorded unless turned off says nothing
        // this version reads, and upgrading from before v5 keeps Discord off until opted in.
        // An unreadable file disables recording and remains untouched.
        try Data(#"{"version":1,"recordedExternalReactions":[]}"#.utf8).write(to: file)
        #expect(store.read().recordingChoice.recorded == everyExternalReaction(but: .saveOnDiscord))
        let corrupt = Data("not JSON".utf8)
        try corrupt.write(to: file)
        #expect(!store.read().recordingChoice.isRecording)
        #expect(throws: (any Error).self) { try store.mutate { $0.recordingChoice.setIncluded(.bookmarkOnX, false) } }
        #expect(try Data(contentsOf: file) == corrupt)
    }

    @Test func theEnvironmentNamesAnotherFileToKeepTheSettingIn() throws {
        let temporary = try TemporaryStore()
        #expect(HostSettingsStore.resolved(environment: [:]).file == HostSettingsStore.defaultFile(environment: [:]))
        #expect(HostSettingsStore.resolved(environment: [HostSettingsStore.environmentKey: ""]).file == HostSettingsStore.defaultFile(environment: [HostSettingsStore.environmentKey: ""]))
        let file = settingsFile(temporary)
        let replaced = HostSettingsStore.resolved(environment: [HostSettingsStore.environmentKey: file.path(percentEncoded: false)])
        try replaced.mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        #expect(HostSettingsStore(file: file).read().recordingChoice.recorded == everyExternalReaction(but: .likeOnX))
    }

    @Test func theHostCommandKeepsItsSettingWhereProgramsKeepSettings() {
        let file = HostSettingsStore.defaultFile(environment: ["XDG_CONFIG_HOME": "/home/ada/.config", "LOCALAPPDATA": "/Users/ada/AppData/Local", "HOME": "/home/ada"])
        #expect(Array(file.pathComponents.suffix(2)) == ["com.memorysynchub.universal-like-button", "settings.json"])
        #expect(file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
            == BrowserIntegration.supportDirectory(environment: ["XDG_CONFIG_HOME": "/home/ada/.config", "LOCALAPPDATA": "/Users/ada/AppData/Local", "HOME": "/home/ada"]).standardizedFileURL)
    }

    @Test func selectedTextIsStoredWithBrowserProvenance() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let reply = await host(temporary, changes: changes).reply(to: message("""
            {"version":2,"action":"save","reaction":"star","kind":"text","text":"A sentence.",
             "pageURL":"https://example.com/essay","pageTitle":"An essay"}
            """))

        #expect(reply.outcome == BrowserReply(ok: true, saved: "text"))
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .text("A sentence."))
        #expect(item.reactionIdentifier == "star")
        #expect(item.provenance == Provenance(
            method: .browserExtension, application: browser,
            pageURL: URL(string: "https://example.com/essay"), pageTitle: "An essay"
        ))
        #expect(changes.values.map(\.id) == ["star"])
    }

    @Test func imageIsFetchedAndStoredWithItsAddresses() async throws {
        let temporary = try TemporaryStore()
        let requested = Recorder<BrowserMediaDownload>()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let reply = await host(temporary, fetch: { download in
            requested.record(download)
            return .image(bytes, typeIdentifier: "public.png")
        }).reply(to: message("""
            {"version":2,"action":"save","reaction":"heart","kind":"image",
             "url":"https://cdn.example.com/cat.png","pageURL":"https://example.com/gallery","pageTitle":"Cats"}
            """))

        #expect(reply.outcome == BrowserReply(ok: true, saved: "image"))
        #expect(requested.values.map(\.url) == [URL(string: "https://cdn.example.com/cat.png")!])
        #expect(requested.values.map(\.pageURL) == [URL(string: "https://example.com/gallery")])
        let item = try #require(try temporary.store.items().first)
        // Named by when it was saved and the page it was on.
        #expect(item.payload == .image(fileName: temporary.store.fileURL(of: item).lastPathComponent))
        #expect(item.id.rawValue.hasPrefix("❤️ Love/") && item.id.rawValue.hasSuffix(" Cats.png"))
        #expect(item.provenance.sourceURL == URL(string: "https://cdn.example.com/cat.png"))
        #expect(item.provenance.pageURL == URL(string: "https://example.com/gallery"))
        let file = try #require(temporary.store.payloadFileURL(of: item))
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func imageThatCannotBeFetchedIsStoredAsLink() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary).reply(to: message("""
            {"version":2,"action":"save","reaction":"heart","kind":"image",
             "url":"https://cdn.example.com/cat.png","pageURL":"https://example.com/gallery"}
            """))
        #expect(reply.outcome == BrowserReply(ok: true, saved: "link"))
        #expect(try temporary.store.items().map(\.payload) == [.link(URL(string: "https://cdn.example.com/cat.png")!)])
    }

    @Test(arguments: [
        (#"not json"#, BrowserRequestError.unreadable),
        (#"{"version":2,"action":"format-disk"}"#, .unsupportedAction("format-disk")),
        (#"{"version":1,"action":"list-reactions"}"#, .unsupportedVersion(1)),
        (#"{"version":7,"action":"list-reactions"}"#, .unsupportedVersion(7)),
        (#"{"version":2,"action":"save","kind":"page","pageURL":"https://example.com/"}"#, .missingReaction),
        (#"{"version":2,"action":"save","reaction":"applause","kind":"page","pageURL":"https://example.com/"}"#, .unknownReaction("applause")),
        (#"{"version":2,"action":"save","reaction":"heart","kind":"link","url":"file:///etc/passwd"}"#, .unsupportedAddress),
        (#"{"version":2,"action":"save","reaction":"heart","kind":"image","url":"file:///etc/passwd"}"#, .unsupportedAddress),
    ])
    func refusedRequestsStoreNothing(json: String, error: BrowserRequestError) async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let reply = await host(temporary, changes: changes).reply(to: message(json))
        #expect(reply.outcome == BrowserReply.failure(error))
        #expect(try temporary.store.items().isEmpty)
        #expect(changes.values.isEmpty)
    }

    @Test func everyMessageOnTheInputGetsOneFramedReply() async throws {
        let temporary = try TemporaryStore()
        let input = Pipe()
        let output = Pipe()
        try input.fileHandleForWriting.write(contentsOf:
            NativeMessageFraming.frame(message(#"{"version":2,"action":"list-reactions"}"#))
                + NativeMessageFraming.frame(message(
                    #"{"version":2,"action":"save","reaction":"heart","kind":"page","pageURL":"https://example.com/","pageTitle":"Example"}"#
                ))
        )
        try input.fileHandleForWriting.close()

        let status = await host(temporary).run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
        try output.fileHandleForWriting.close()

        #expect(status == 0)
        let first = try #require(try NativeMessageFraming.readMessage(from: output.fileHandleForReading))
        let second = try #require(try NativeMessageFraming.readMessage(from: output.fileHandleForReading))
        #expect(try NativeMessageFraming.readMessage(from: output.fileHandleForReading) == nil)
        #expect(try JSONDecoder().decode(BrowserReply.self, from: first).reactions?.map(\.id) == Reaction.standard.map(\.id.rawValue))
        #expect(try JSONDecoder().decode(BrowserReply.self, from: second).outcome == BrowserReply(ok: true, saved: "link"))
        #expect(try temporary.store.items().map(\.provenance.title) == ["Example"])
    }

    @Test func truncatedInputEndsWithAFailureStatus() async throws {
        let temporary = try TemporaryStore()
        let input = Pipe()
        let output = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data([0x10, 0x00, 0x00, 0x00, 0x7B]))
        try input.fileHandleForWriting.close()
        #expect(await host(temporary).run(input: input.fileHandleForReading, output: output.fileHandleForWriting) == 1)
    }

    @Test func aStoredPictureIsSentOnlyWhenItIsAPNGSmallEnoughForAReply() throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: "picture")
        try smallestPNG.write(to: file)
        #expect(NativeMessagingHost.storedPicture(file) == smallestPNG)
        try Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 16]).write(to: file)
        #expect(NativeMessagingHost.storedPicture(file) == nil)
        try (smallestPNG + Data(count: NativeMessagingHost.maximumStoredPictureSize)).write(to: file)
        #expect(NativeMessagingHost.storedPicture(file) == nil)
        #expect(NativeMessagingHost.storedPicture(temporary.directory.appending(path: "missing")) == nil)
        // Nine pictures of the largest size, as text, fit in one reply.
        #expect(Reaction.maximumCount * (NativeMessagingHost.maximumStoredPictureSize * 4 / 3 + 512) < NativeMessageFraming.maximumReplySize)
    }

    @Test func imageFormatIsJudgedFromTheBytes() {
        #expect(MediaDownloader.imageType(of: smallestPNG, mimeType: "text/html") == "public.png")
        #expect(MediaDownloader.imageType(of: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]), mimeType: nil) == "public.jpeg")
        #expect(MediaDownloader.imageType(of: Data("<html>not an image</html>".utf8), mimeType: "image/png") == nil)
        #expect(MediaDownloader.imageType(of: Data("<html><body>hi</body></html>".utf8), mimeType: "image/svg+xml") == nil)
        #expect(MediaDownloader.imageType(of: Data("<svg-evil/>".utf8), mimeType: "image/svg+xml") == nil)
        #expect(MediaDownloader.imageType(of: Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), mimeType: "image/svg+xml") == "public.svg-image")
        #expect(MediaDownloader.imageType(
            of: Data("<?xml version=\"1.0\"?><!-- comment --><svg xmlns='http://www.w3.org/2000/svg'/>".utf8),
            mimeType: "image/svg+xml"
        ) == "public.svg-image")
        // Active SVG payloads, entity-encoded javascript: URIs, and internal DTD subsets are rejected.
        #expect(MediaDownloader.imageType(
            of: Data("<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>".utf8),
            mimeType: "image/svg+xml"
        ) == nil)
        #expect(MediaDownloader.imageType(
            of: Data("<svg xmlns='http://www.w3.org/2000/svg'><foreignObject><body>hi</body></foreignObject></svg>".utf8),
            mimeType: "image/svg+xml"
        ) == nil)
        #expect(MediaDownloader.imageType(
            of: Data("<svg xmlns='http://www.w3.org/2000/svg' onload='alert(1)'/>".utf8),
            mimeType: "image/svg+xml"
        ) == nil)
        #expect(MediaDownloader.imageType(
            of: Data("<svg xmlns='http://www.w3.org/2000/svg'><a href='&#x6a;avascript:alert(1)'/></svg>".utf8),
            mimeType: "image/svg+xml"
        ) == nil)
        #expect(MediaDownloader.imageType(
            of: Data("<!DOCTYPE svg [<!ENTITY x 'y'>]><svg xmlns='http://www.w3.org/2000/svg'/>".utf8),
            mimeType: "image/svg+xml"
        ) == nil)
        #expect(MediaDownloader.imageType(of: Data(), mimeType: "image/png") == nil)
    }

    @Test func downloadAddressPolicyBlocksPrivateAndLocalAddresses() {
        for blocked in [
            "http://localhost:8080/a.png",
            "http://sub.localhost/a.png",
            "http://127.0.0.1:8080/a.png",
            "http://127.1/a.png",
            "http://0x7f000001/a.png",
            "http://2130706433/a.png",
            "http://[::1]/a.png",
            "http://10.0.0.1/a.png",
            "http://172.16.0.1/a.png",
            "http://192.168.1.1/a.png",
            "http://169.254.169.254/latest/meta-data/",
            "http://[::ffff:127.0.0.1]/a.png",
            "http://[::ffff:0:127.0.0.1]/a.png",
            "http://[64:ff9b::127.0.0.1]/a.png",
            "http://[64:ff9b::169.254.169.254]/a.png",
            "http://[64:ff9b:1::1]/a.png",
            "http://[2002:7f00:0001::1]/a.png",
            "http://[2001:0000:4136:e378:8000:63bf:3fff:fdd2]/a.png",
            "http://[fd00::1]/a.png",
            "http://[fe80::1]/a.png",
            "http://printer.local/a.png",
            "file:///tmp/a.png",
        ] {
            let url = URL(string: blocked)!
            #expect(!MediaDownloader.isAllowedAddress(url, allowLoopback: false), "\(blocked)")
        }

        // Loopback opt-in allows loopback only, keeping RFC1918 and metadata IPs blocked.
        #expect(MediaDownloader.isAllowedAddress(URL(string: "http://127.0.0.1:8080/a.png")!, allowLoopback: true))
        #expect(MediaDownloader.isAllowedAddress(URL(string: "http://[::1]:8080/a.png")!, allowLoopback: true))
        #expect(!MediaDownloader.isAllowedAddress(URL(string: "http://169.254.169.254/a.png")!, allowLoopback: true))
        #expect(!MediaDownloader.isAllowedAddress(URL(string: "http://10.0.0.1/a.png")!, allowLoopback: true))

        // Public hosts are allowed for general saves, while external reactions enforce their CDN allowlists.
        #expect(MediaDownloader.isAllowedAddress(URL(string: "https://cdn.example.com/a.png")!, allowLoopback: false))
        #expect(!MediaDownloader.isAllowedAddress(
            URL(string: "https://evil.example.com/a.jpg")!, externalReaction: .likeOnX, media: .image, allowLoopback: true
        ))
        #expect(MediaDownloader.isAllowedAddress(
            URL(string: "https://pbs.twimg.com/media/a.jpg")!, externalReaction: .likeOnX, media: .image, allowLoopback: false
        ))
    }

    @Test func oversizedReplyDropsPicturesOrErrorsInsteadOfExceedingLimit() throws {
        let hugePicture = "data:image/png;base64," + String(repeating: "A", count: 300_000)
        let reactions = (0..<5).map {
            BrowserReaction(id: "r\($0)", title: "Reaction \($0)", symbol: "❤️", menuTitle: "❤️ Reaction \($0)", picture: hugePicture)
        }
        let encoded = NativeMessagingHost.encode(BrowserReply(ok: true, reactions: reactions))
        #expect(encoded.count <= NativeMessageFraming.maximumReplySize)
        let decoded = try JSONDecoder().decode(BrowserReply.self, from: encoded)
        #expect(decoded.ok)
        #expect(decoded.reactions?.count == 5)
        #expect(decoded.reactions?.allSatisfy { $0.picture == nil } == true)

        let hugeError = BrowserReply(ok: false, error: String(repeating: "x", count: NativeMessageFraming.maximumReplySize + 100))
        let errorEncoded = NativeMessagingHost.encode(hugeError)
        #expect(errorEncoded.count <= NativeMessageFraming.maximumReplySize)
        let errorDecoded = try JSONDecoder().decode(BrowserReply.self, from: errorEncoded)
        #expect(!errorDecoded.ok)
    }

    #if canImport(Network)
    @Test func liveDownloaderHandlesRedirectsAndRejectsNonSuccessEarly() async throws {
        let png = smallestPNG
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "MediaDownloaderTestServer")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let firstLine = text.split(separator: "\r\n").first ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let response: Data
                switch path {
                case "/redirect-ok":
                    response = Data("HTTP/1.1 302 Found\r\nLocation: /ok.png\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                case "/redirect-private":
                    response = Data("HTTP/1.1 302 Found\r\nLocation: http://169.254.169.254/meta\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                case "/not-found":
                    let body = Data(repeating: 0x41, count: 1024)
                    response = Data("HTTP/1.1 404 Not Found\r\nContent-Type: image/png\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
                default:
                    response = Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(png.count)\r\nConnection: close\r\n\r\n".utf8) + png
                }
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        defer { listener.cancel() }

        let okDownload = BrowserMediaDownload(
            media: .image, url: URL(string: "http://127.0.0.1:\(port)/redirect-ok")!, pageURL: nil, pageTitle: nil
        )
        #expect(await MediaDownloader.downloadLive(okDownload, allowLoopback: true) == .image(png, typeIdentifier: "public.png"))

        let blockedRedirect = BrowserMediaDownload(
            media: .image, url: URL(string: "http://127.0.0.1:\(port)/redirect-private")!, pageURL: nil, pageTitle: nil
        )
        #expect(await MediaDownloader.downloadLive(blockedRedirect, allowLoopback: true) == nil)

        let notFound = BrowserMediaDownload(
            media: .image, url: URL(string: "http://127.0.0.1:\(port)/not-found")!, pageURL: nil, pageTitle: nil
        )
        #expect(await MediaDownloader.downloadLive(notFound, allowLoopback: true) == nil)
    }
    #endif

    /// The first bytes of an MPEG-4 file with the given brand, padded as a real one is.
    private func mpeg4Start(brand: String) -> Data {
        Data([0x00, 0x00, 0x00, 0x18]) + Data("ftyp\(brand)".utf8) + Data(repeating: 0, count: 52)
    }

    @Test func videoContainerIsJudgedFromTheBytes() {
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: mpeg4Start(brand: "isom")) == "mp4")
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: mpeg4Start(brand: "mp42")) == "mp4")
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: mpeg4Start(brand: "qt  ")) == "mov")
        let ebml = Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0x82, 0x84])
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: ebml + Data("webm".utf8)) == "webm")
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: ebml + Data("matroska".utf8)) == "mkv")
        // A page served in place of the video, an image, and too little to tell.
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: Data("<!doctype html><html>".utf8)) == nil)
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])) == nil)
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74])) == nil)
        #expect(MediaDownloader.videoFileExtension(ofFileStartingWith: Data()) == nil)
    }

    @Test func videoIsFetchedAndStoredAsAFileWithItsAddresses() async throws {
        let temporary = try TemporaryStore()
        let requested = Recorder<BrowserMediaDownload>()
        let bytes = mpeg4Start(brand: "isom")
        // As the downloader leaves it: a file alone in a directory of its own.
        let downloadDirectory = temporary.directory.appending(path: "download", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        let downloaded = downloadDirectory.appending(path: "video.mp4")
        try bytes.write(to: downloaded)

        let changes = Recorder<Reaction>()
        let reply = await host(temporary, changes: changes, fetch: { download in
            requested.record(download)
            return .video(file: downloaded)
        }).reply(to: message("""
            {"version":2,"action":"save","reaction":"laugh","kind":"video",
             "url":"https://i.example.com/clip.mp4","pageURL":"https://example.com/gallery/clip","pageTitle":"A clip"}
            """))

        #expect(reply.outcome == BrowserReply(ok: true, saved: "file"))
        #expect(requested.values == [BrowserMediaDownload(
            media: .video, url: URL(string: "https://i.example.com/clip.mp4")!,
            pageURL: URL(string: "https://example.com/gallery/clip"), pageTitle: "A clip"
        )])
        let item = try #require(try temporary.store.items().first)
        // Named by the page it played on, not the downloader's file name.
        #expect(item.payload == .file(fileName: temporary.store.fileURL(of: item).lastPathComponent))
        #expect(item.id.rawValue.hasPrefix("😂 Funny/") && item.id.rawValue.hasSuffix(" A clip.mp4"))
        #expect(item.reactionIdentifier == "laugh")
        #expect(item.provenance == Provenance(
            method: .browserExtension, application: browser,
            sourceURL: URL(string: "https://i.example.com/clip.mp4"),
            pageURL: URL(string: "https://example.com/gallery/clip"), pageTitle: "A clip"
        ))
        let stored = try #require(temporary.store.payloadFileURL(of: item))
        #expect(try Data(contentsOf: stored) == bytes)
        // The store keeps its own copy, and the downloader's directory is gone.
        #expect(!FileManager.default.fileExists(atPath: downloadDirectory.path(percentEncoded: false)))
        #expect(changes.values.map(\.id) == ["laugh"])
    }

    @Test func aVideoThatCannotBeFetchedIsStoredAsALinkToIt() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary).reply(to: message("""
            {"version":2,"action":"save","reaction":"heart","kind":"video",
             "url":"https://i.example.com/clip.mp4","pageURL":"https://example.com/gallery/clip"}
            """))
        #expect(reply.outcome == BrowserReply(ok: true, saved: "link"))
        #expect(try temporary.store.items().map(\.payload) == [.link(URL(string: "https://i.example.com/clip.mp4")!)])
    }

    @Test func aStreamedVideoIsStoredAsThePageItPlaysOn() async throws {
        let temporary = try TemporaryStore()
        let requested = Recorder<BrowserMediaDownload>()
        let reply = await host(temporary, fetch: { download in
            requested.record(download)
            return nil
        }).reply(to: message("""
            {"version":2,"action":"save","reaction":"heart","kind":"video",
             "url":"blob:https://video.example.com/0a1b","pageURL":"https://video.example.com/watch","pageTitle":"A stream"}
            """))
        #expect(reply.outcome == BrowserReply(ok: true, saved: "link"))
        #expect(requested.values.isEmpty)
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .link(URL(string: "https://video.example.com/watch")!))
        #expect(item.provenance.title == "A stream")
    }

    @Test func aVideoRequestCanNameNoFile() async throws {
        let temporary = try TemporaryStore()
        for address in ["file:///etc/passwd", "/etc/passwd", "blob:https://example.com/0a1b"] {
            let reply = await host(temporary).reply(to: message("""
                {"version":2,"action":"save","reaction":"heart","kind":"video","url":"\(address)"}
                """))
            #expect(reply.outcome == .failure(.unsupportedAddress), "\(address)")
        }
        #expect(try temporary.store.items().isEmpty)
    }
}

extension BrowserReply {
    /// The reply without its `state` and additive `captureSummary` metadata, to compare legacy outcomes cleanly.
    var outcome: BrowserReply {
        var reply = self
        reply.state = nil
        reply.captureSummary = nil
        return reply
    }
}

/// Every external reaction but those named: what is recorded with their switches off.
private func everyExternalReaction(but excluded: ExternalReaction...) -> [ExternalReaction] {
    ExternalReaction.allCases.filter { !excluded.contains($0) }
}

/// The same by identifier, in the order a reply lists them.
private func everyIdentifier(but excluded: ExternalReaction...) -> [String] {
    ExternalReaction.allCases.filter { !excluded.contains($0) }.map(\.rawValue).sorted()
}

// MARK: - The count of posts seen

extension NativeMessagingHostTests {
    /// A count of posts seen on X today, with a like given there.
    private func countReport(day: CalendarDay = CalendarDay(Date()), seen: Int = 3, given: String = #"{"x-like":1}"#) -> String {
        #"{"version":2,"action":"count-seen","counts":[{"day":"\#(day)","site":"x","seen":\#(seen),"given":\#(given)}]}"#
    }

    @Test func postsSeenAreCountedOnlyOnceThePersonTurnsTheCountOn() async throws {
        let temporary = try TemporaryStore()
        let rateChanges = Recorder<Void>()
        let host = host(temporary, rateChanges: rateChanges)

        let listed = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(listed.state?.countsPostsSeen == false)
        #expect(await host.reply(to: message(countReport())).outcome == .failure(.notCounted))
        #expect(ratesFile(temporary).tally() == ReactionRateTally())

        let turnedOn = await host.reply(to: message(#"{"version":2,"action":"set-counting-seen","counting":true}"#))
        #expect(turnedOn.outcome == BrowserReply(ok: true))
        #expect(turnedOn.state?.countsPostsSeen == true)
        // The count is apart from the record: turning it on leaves what is recorded as it was.
        #expect(turnedOn.state?.recordedExternalReactions == everyIdentifier())

        #expect(await host.reply(to: message(countReport())).outcome == BrowserReply(ok: true))
        #expect(await host.reply(to: message(countReport(seen: 5, given: #"{"x-like":-1,"x-bookmark":1}"#))).ok)
        let today = CalendarDay(Date())
        #expect(ratesFile(temporary).tally().entries == [
            ReactionRateTally.Entry(day: today, site: .x, seen: 8, given: [.bookmarkOnX: 1]),
        ])
        #expect(rateChanges.values.count == 2)

        let turnedOff = await host.reply(to: message(#"{"version":2,"action":"set-counting-seen","counting":false}"#))
        #expect(turnedOff.state?.countsPostsSeen == false)
        #expect(await host.reply(to: message(countReport())).outcome == .failure(.notCounted))
        #expect(ratesFile(temporary).tally().entries.first?.seen == 8)
    }

    @Test func aCountThatCannotBeTrustedCountsNothing() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        try settingsStore(temporary).mutate { $0.countsPostsSeen = true }
        let today = CalendarDay(Date())
        for refused in [
            countReport(day: today.adding(days: 2)),
            countReport(day: today.adding(days: -8)),
            countReport(seen: -1),
            countReport(seen: 10_001),
            // A reaction of another site is not counted on this one.
            countReport(given: #"{"reddit-upvote":1}"#),
            countReport(given: #"{"mastodon-favourite":1}"#),
            #"{"version":2,"action":"count-seen","counts":[{"day":"2026-02-30","site":"x","seen":1}]}"#,
            #"{"version":2,"action":"count-seen","counts":[{"day":"\#(today)","site":"mastodon","seen":1}]}"#,
            #"{"version":2,"action":"count-seen"}"#,
        ] {
            #expect(await host.reply(to: message(refused)).outcome == .failure(.invalidCount), "\(refused)")
        }
        #expect(await host.reply(to: message(#"{"version":2,"action":"set-counting-seen"}"#)).outcome == .failure(.missingCounting))
        #expect(ratesFile(temporary).tally() == ReactionRateTally())
        // A day of the week before is still counted: a browser asleep sends what it counted on waking.
        #expect(await host.reply(to: message(countReport(day: today.adding(days: -7)))).ok)
    }

    @Test func theCountIsKeptInTheSettingsFileWithTheRestOfTheChoice() throws {
        let temporary = try TemporaryStore()
        let store = settingsStore(temporary)
        try store.mutate {
            $0.recordingChoice.setIncluded(.likeOnX, false)
            $0.countsPostsSeen = true
        }
        #expect(store.read().recordingChoice == RecordingChoice(isRecording: true, excludedIdentifiers: ["x-like"], countsPostsSeen: true))
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile(temporary))) as? [String: Any]
        #expect(written?["countsPostsSeen"] as? Bool == true)
    }

    @Test func nonStoreActionsAndMatchingKnownRevisionSkipPictureWorkAndDoNotPrepareEmptyStore() async throws {
        let temporary = try TemporaryStore()
        let unpreparedRoot = temporary.directory.appending(path: "unprepared-store", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unpreparedRoot, withIntermediateDirectories: true)
        let pictureCalls = Recorder<URL>()
        let store = settingsStore(temporary)
        try store.mutate { $0.notesClipboardOrigin = true }
        let unpreparedHost = NativeMessagingHost(
            store: ItemStore(rootDirectory: unpreparedRoot),
            settings: store,
            symbolStyle: { .emoji },
            supportsClipboardOrigin: true,
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _ in },
            picture: { url in
                pictureCalls.record(url)
                return smallestPNG
            }
        )
        #expect(await unpreparedHost.reply(to: message(#"{"version":2,"action":"set-recording","recorded":true}"#)).ok)
        #expect(await unpreparedHost.reply(to: message(#"{"version":2,"action":"set-counting-seen","counting":true}"#)).ok)
        #expect(await unpreparedHost.reply(to: message(countReport())).ok)
        #expect(await unpreparedHost.reply(to: message(copyMessage)).ok)
        let entries = try FileManager.default.contentsOfDirectory(atPath: unpreparedRoot.path(percentEncoded: false))
        #expect(entries.isEmpty)
        #expect(pictureCalls.values.isEmpty)

        // With custom artwork stored, only uncached `list-reactions` calls encode artwork pictures.
        try temporary.store.setImage(smallestPNG, of: "star")
        let hostWithImage = NativeMessagingHost(
            store: temporary.store,
            settings: store,
            symbolStyle: { .emoji },
            supportsClipboardOrigin: true,
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _ in },
            picture: { url in
                pictureCalls.record(url)
                return smallestPNG
            }
        )
        #expect(await hostWithImage.reply(to: message(#"{"version":2,"action":"save","reaction":"heart","kind":"page","pageURL":"https://example.com/"}"#)).ok)
        #expect(await hostWithImage.reply(to: message(#"{"version":2,"action":"set-recording","recorded":true}"#)).ok)
        #expect(await hostWithImage.reply(to: message(countReport())).ok)
        #expect(await hostWithImage.reply(to: message(copyMessage)).ok)
        #expect(pictureCalls.values.isEmpty)

        let full = await hostWithImage.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(full.reactions?.count == Reaction.standard.count)
        #expect(pictureCalls.values.count == 1)
        let revision = try #require(full.state?.revision)

        let cached = await hostWithImage.reply(to: message(#"{"version":2,"action":"list-reactions","knownRevision":"\#(revision)"}"#))
        #expect(cached.ok)
        #expect(cached.reactions == nil)
        #expect(cached.state?.revision == revision)
        #expect(pictureCalls.values.count == 1)

        let stale = await hostWithImage.reply(to: message(#"{"version":2,"action":"list-reactions","knownRevision":"0000000000000000"}"#))
        #expect(stale.ok)
        #expect(stale.reactions?.count == Reaction.standard.count)
        #expect(pictureCalls.values.count == 2)
    }

    @Test func replacingReactionImageChangesRevision() throws {
        let temporary = try TemporaryStore()
        try temporary.store.setImage(smallestPNG, of: "star")
        let before = NativeMessagingHost.revision(of: temporary.store.reactions(), style: .emoji, in: temporary.store)

        let secondPNG = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
            0xDE,
        ])
        try temporary.store.setImage(secondPNG, of: "star")
        let after = NativeMessagingHost.revision(of: temporary.store.reactions(), style: .emoji, in: temporary.store)
        #expect(after != before)
    }

    @Test func batchedCountSeenAddsMultipleEntriesAndRejectsInvalidBatches() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        try settingsStore(temporary).mutate { $0.countsPostsSeen = true }
        let today = CalendarDay(Date())
        let yesterday = today.adding(days: -1)

        let batch = await host.reply(to: message("""
            {"version":2,"action":"count-seen","counts":[
              {"day":"\(yesterday)","site":"bluesky","seen":4,"given":{"bluesky-like":1}},
              {"day":"\(today)","site":"x","seen":6,"given":{"x-like":2,"x-bookmark":1}}
            ]}
            """))
        #expect(batch.outcome == BrowserReply(ok: true))
        #expect(ratesFile(temporary).tally().entries == [
            ReactionRateTally.Entry(day: yesterday, site: .bluesky, seen: 4, given: [.likeOnBluesky: 1]),
            ReactionRateTally.Entry(day: today, site: .x, seen: 6, given: [.likeOnX: 2, .bookmarkOnX: 1]),
        ])

        let emptyBatch = await host.reply(to: message(#"{"version":2,"action":"count-seen","counts":[]}"#))
        #expect(emptyBatch.outcome == .failure(.invalidCount))

        let oversizedEntries = (0...BrowserCapturePlanner.maximumSeenCountBatch)
            .map { _ in #"{"day":"\#(today)","site":"x","seen":1}"# }
            .joined(separator: ",")
        let overLimitBatch = await host.reply(to: message(#"{"version":2,"action":"count-seen","counts":[\#(oversizedEntries)]}"#))
        #expect(overLimitBatch.outcome == .failure(.invalidCount))

        let badEntryBatch = await host.reply(to: message("""
            {"version":2,"action":"count-seen","counts":[
              {"day":"\(today)","site":"x","seen":1},
              {"day":"\(today)","site":"x","seen":1,"given":{"reddit-upvote":1}}
            ]}
            """))
        #expect(badEntryBatch.outcome == .failure(.invalidCount))
        // None of the invalid batch was committed.
        #expect(ratesFile(temporary).tally().entries.first { $0.day == today }?.seen == 6)
    }

    @Test func dynamicStoreResolverReflectsStoreRelocationOnSingleHostInstance() async throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        var love = try #require(first.store.reactions().first { $0.id == "heart" })
        love.title = "First Store Love"
        try first.store.updateReaction(love)

        final class Box: @unchecked Sendable {
            var store: ItemStore
            init(_ store: ItemStore) { self.store = store }
        }
        let active = Box(first.store)
        let host = NativeMessagingHost(
            resolveStore: { (active.store, false) },
            settings: settingsStore(first),
            symbolStyle: { .emoji },
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ratesFile(first),
            application: browser,
            itemsDidChange: { _, _ in }
        )
        let fromFirst = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(fromFirst.reactions?.first { $0.id == "heart" }?.title == "First Store Love")

        active.store = second.store
        let fromSecond = await host.reply(to: message(#"{"version":2,"action":"list-reactions","knownRevision":"\#(fromFirst.state?.revision ?? "")"}"#))
        #expect(fromSecond.reactions?.first { $0.id == "heart" }?.title == "Love")
        #expect(await host.reply(to: message(#"{"version":2,"action":"save","reaction":"heart","kind":"text","text":"in second"}"#)).ok)
        #expect(try first.store.items().isEmpty)
        #expect(try second.store.items().count == 1)
    }

    @Test func saturatedMediaLaneStillAnswersFastRequestsAndDrainsBeforeLegacyReplies() async throws {
        actor DownloadGate {
            private var count = 0
            private var started: CheckedContinuation<Void, Never>?
            private var waiters: [CheckedContinuation<Void, Never>] = []
            private var released = false

            func blockDownload() async {
                count += 1
                if count == 4 {
                    started?.resume()
                    started = nil
                }
                guard !released else { return }
                await withCheckedContinuation { waiters.append($0) }
            }

            func waitForFourDownloads() async {
                guard count < 4 else { return }
                await withCheckedContinuation { started = $0 }
            }

            func release() {
                released = true
                waiters.forEach { $0.resume() }
                waiters.removeAll()
            }
        }

        let temporary = try TemporaryStore()
        let gate = DownloadGate()
        let host = NativeMessagingHost(
            store: temporary.store,
            settings: settingsStore(temporary),
            symbolStyle: { .emoji },
            downloader: MediaDownloader(scheduler: AttachmentScheduler(), download: { _ in
                await gate.blockDownload()
                return .transportError
            }),
            rates: ratesFile(temporary),
            application: browser,
            itemsDidChange: { _ in }
        )

        let input = Pipe()
        let output = Pipe()
        let runTask = Task {
            let status = await host.run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
            try? output.fileHandleForWriting.close()
            return status
        }
        func send(_ message: String) throws {
            try input.fileHandleForWriting.write(contentsOf: NativeMessageFraming.frame(Data(message.utf8)))
        }
        func sendMedia(_ index: Int) throws {
            try send(#"{"version":2,"requestId":"media-\#(index)","action":"save","reaction":"heart","kind":"image","url":"https://example.com/slow-\#(index).png"}"#)
        }
        func readReply() throws -> BrowserReply {
            guard let data = try NativeMessageFraming.readMessage(from: output.fileHandleForReading) else {
                throw CocoaError(.coderValueNotFound)
            }
            return try JSONDecoder().decode(BrowserReply.self, from: data)
        }

        for index in 1...4 { try sendMedia(index) }
        await gate.waitForFourDownloads()
        try sendMedia(5)
        try send(#"{"version":2,"requestId":"fast","action":"list-reactions"}"#)

        // If the reader stalls behind the fifth media frame, release the gate so the
        // test can fail on reply ordering and let the host drain.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await gate.release()
        }
        let fastReply = try readReply()
        #expect(fastReply.requestId == "fast")
        #expect(fastReply.ok)
        #expect(fastReply.reactions?.isEmpty == false)
        if fastReply.requestId == "fast" {
            for index in 6...9 { try sendMedia(index) }
            let overload = try readReply()
            #expect(overload.requestId == "media-9")
            #expect(!overload.ok)
        }

        try send(#"{"version":2,"action":"list-reactions"}"#)
        try input.fileHandleForWriting.close()
        watchdog.cancel()
        await gate.release()

        var replies: [BrowserReply] = []
        while let data = try NativeMessageFraming.readMessage(from: output.fileHandleForReading) {
            replies.append(try JSONDecoder().decode(BrowserReply.self, from: data))
        }
        #expect(replies.last?.requestId == nil)
        #expect(replies.last?.ok == true)
        #expect(Set(replies.dropLast().compactMap(\.requestId)) == Set((1...8).map { "media-\($0)" }))
        #expect(await runTask.value == 0)
    }
}
