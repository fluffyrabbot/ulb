import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost

@Suite struct BrowserRequestTests {
    private let page = "https://example.com/gallery"
    private let pageURL = URL(string: "https://example.com/gallery")!
    private let essayURL = URL(string: "https://example.com/essay")!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func decode(_ json: String) throws -> BrowserRequest {
        try JSONDecoder().decode(BrowserRequest.self, from: Data(json.utf8))
    }

    /// A `save` request, under a standard reaction unless the test says otherwise.
    private func saveRequest(
        reaction: String? = "heart",
        kind: BrowserRequest.Kind? = nil,
        url: String? = nil,
        title: String? = nil,
        text: String? = nil,
        pageURL: String? = nil,
        pageTitle: String? = nil,
        media: [BrowserRequest.Media]? = nil
    ) -> BrowserRequest {
        BrowserRequest(
            payload: .save(
                reaction: reaction,
                kind: kind,
                url: url,
                title: title,
                text: text,
                pageURL: pageURL,
                pageTitle: pageTitle,
                media: media
            )
        )
    }

    @Test func requestIsDecodedFromTheExtensionsJSON() throws {
        let request = try decode("""
            {"version": 2, "action": "save", "reaction": "heart", "kind": "image",
             "url": "https://cdn.example.com/cat.jpg", "pageURL": "https://example.com/gallery", "pageTitle": "Cats"}
            """)
        #expect(request == saveRequest(
            reaction: "heart", kind: .image, url: "https://cdn.example.com/cat.jpg", pageURL: page, pageTitle: "Cats"
        ))
        #expect(try decode(#"{"version": 2, "action": "list-reactions"}"#).action == .listReactions)
    }

    /// The version is read before the action, so a peer of another version is told which
    /// side to update whatever it asks; an action this version does not define is refused
    /// by its name, and one no version could define as unreadable.
    @Test func theVersionIsReadBeforeTheActionAndAnUnknownActionIsNamed() {
        #expect(throws: BrowserRequestError.unsupportedVersion(1)) {
            try decode(#"{"version": 1, "action": "list-reactions"}"#)
        }
        #expect(throws: BrowserRequestError.unsupportedVersion(3)) {
            try decode(#"{"version": 3, "action": "an-action-of-version-three"}"#)
        }
        #expect(throws: BrowserRequestError.unsupportedAction("delete-everything")) {
            try decode(#"{"version": 2, "action": "delete-everything"}"#)
        }
        #expect(BrowserRequestError.unsupportedAction("delete-everything").message
            == #"This version of the application does not support "delete-everything". Update the application."#)
        #expect(throws: BrowserRequestError.unreadable) {
            try decode(#"{"version": 2, "action": "<b>Delete</b>"}"#)
        }
        #expect(throws: (any Error).self) { try decode(#"{"action": "list-reactions"}"#) }
    }

    /// A value of each field a request can carry, by the field's name.
    private static let fieldSamples: [String: String] = [
        "knownRevision": #""0123456789abcdef""#,
        "reaction": #""heart""#,
        "kind": #""post""#,
        "url": #""https://example.com/post/1""#,
        "title": #""A post""#,
        "text": #""Words of the post""#,
        "pageURL": #""https://example.com/""#,
        "pageTitle": #""Example""#,
        "media": #"[{"kind": "image", "url": "https://example.com/picture.png"}]"#,
        "product": #"{"price": "10.00", "currency": "USD"}"#,
        "externalReaction": #""x-like""#,
        "cursor": #""did:plc:abc/3k2""#,
        "postedAt": "1750000000000",
        "silent": "true",
        "recorded": "false",
        "counts": #"[{"day": "2026-12-10", "site": "x", "seen": 2, "given": {"x-like": 1}}]"#,
        "counting": "true",
        "captureBar": #"{"orientation": "vertical"}"#,
        "time": "1750000000000",
        "noting": "true",
        "site": #""pinterest""#,
        "found": #""post""#,
    ]

    /// What an action is said to carry is what it reads and writes: a request with every
    /// field its action defines decodes and encodes again with those fields and no others.
    @Test(arguments: BrowserRequest.Action.allCases)
    func everyFieldAnActionDefinesIsReadAndWritten(action: BrowserRequest.Action) throws {
        let members = try action.fields.map { field in
            "\"\(field)\": \(try #require(Self.fieldSamples[field], "no sample of \(field)"))"
        }
        let json = "{\"version\": 2, \"requestId\": \"r1\", \"action\": \"\(action.rawValue)\", \(members.joined(separator: ", "))}"
        let request = try decode(json)
        #expect(request.action == action)
        let encoded = try JSONEncoder().encode(request)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(object.keys) == Set(BrowserRequest.envelopeFields + action.fields))
    }

    @Test func replyOmitsAbsentFieldsAndEncodesHostState() throws {
        let data = try JSONEncoder().encode(BrowserReply(ok: true, saved: "image", state: HostState(revision: "0123456789abcdef")))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["ok", "saved", "state"])
        let state = try #require(object["state"] as? [String: Any])
        #expect(state["revision"] as? String == "0123456789abcdef")
    }

    @Test func reactionMustBeOneOfTheOffered() throws {
        let reactions = Reaction.standard
        let request = saveRequest(reaction: "heart", kind: .page, pageURL: page)
        #expect(try BrowserCapturePlanner.reaction(for: request, among: reactions).id == "heart")
        #expect(throws: BrowserRequestError.missingReaction) {
            try BrowserCapturePlanner.reaction(for: saveRequest(reaction: nil, kind: .page, pageURL: page), among: reactions)
        }
        #expect(throws: BrowserRequestError.unknownReaction("applause")) {
            try BrowserCapturePlanner.reaction(for: saveRequest(reaction: "applause"), among: reactions)
        }
    }

    @Test func pageBecomesTitledLinkWithSourceURL() throws {
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(reaction: "heart", kind: .page, pageURL: page, pageTitle: "  Cats ")
        )
        #expect(plan == .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: "Cats")))
    }

    @Test func linkKeepsThePageItWasOn() throws {
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .link, url: "https://other.example/a", title: "  Next Article ", pageURL: page, pageTitle: "Cats")
        )
        #expect(plan == .capture(
            Capture(content: .link(URL(string: "https://other.example/a")!), title: "Next Article", pageURL: pageURL, pageTitle: "Cats")
        ))

        let postPlan = try BrowserCapturePlanner.plan(
            for: saveRequest(
                kind: .post,
                url: "https://x.com/NASA/status/2123520987698270687",
                title: "NASA on X: \"Liftoff\"",
                text: "Liftoff from the pad",
                pageURL: "https://x.com/home",
                pageTitle: "Home / X",
                media: [
                    .init(kind: .image, url: "https://pbs.twimg.com/media/one?name=orig"),
                    .init(kind: .image, url: "https://pbs.twimg.com/media/one?name=orig"),
                    .init(kind: .link, url: "https://example.com/ignored"),
                ]
            )
        )
        let postURL = URL(string: "https://x.com/NASA/status/2123520987698270687")!
        #expect(postPlan == .post(BrowserPostCapture(
            url: postURL,
            title: "NASA on X: \"Liftoff\"",
            pageURL: URL(string: "https://x.com/home"),
            pageTitle: "Home / X",
            media: [BrowserMediaDownload(
                media: .image,
                url: URL(string: "https://pbs.twimg.com/media/one?name=orig")!,
                title: "NASA on X: \"Liftoff\"",
                pageURL: postURL,
                pageTitle: nil
            )],
            text: "Liftoff from the pad"
        )))
    }

    @Test func selectedTextIsTrimmedAndCapped() throws {
        let long = String(repeating: "a", count: BrowserCapturePlanner.maximumTextLength + 50)
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .text, text: "  \(long)\n", pageURL: page)
        )
        guard case .capture(let capture) = plan, case .text(let text) = capture.content else {
            Issue.record("expected text, got \(plan)")
            return
        }
        #expect(text.count == BrowserCapturePlanner.maximumTextLength)
        #expect(capture.pageURL == pageURL)
        #expect(throws: BrowserRequestError.missingContent) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .text, text: " \n"))
        }
    }

    @Test func webImageIsDownloadedWithALinkAsFallback() throws {
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .image, url: "https://cdn.example.com/cat.jpg", pageURL: page, pageTitle: "Cats")
        )
        let imageURL = URL(string: "https://cdn.example.com/cat.jpg")!
        let download = BrowserMediaDownload(media: .image, url: imageURL, pageURL: pageURL, pageTitle: "Cats")
        #expect(plan == .download(download))
        #expect(download.fallback == Capture(content: .link(imageURL), pageURL: pageURL, pageTitle: "Cats"))
        #expect(download.capture(data: Data([1]), typeIdentifier: "public.jpeg") == Capture(
            content: .image(Data([1]), typeIdentifier: "public.jpeg"),
            sourceURL: imageURL, pageURL: pageURL, pageTitle: "Cats"
        ))
    }

    @Test(arguments: [
        // The page's own origin receives the page address, without fragment or credentials.
        ("https://example.com/cat.jpg", "https://user:secret@example.com/private/album?token=abc#photo-3",
         "https://example.com/private/album?token=abc"),
        // Any other origin receives the origin only.
        ("https://cdn.example.net/cat.jpg", "https://example.com/private/album?token=abc", "https://example.com/"),
        ("https://example.com:8443/cat.jpg", "https://example.com/private/album", "https://example.com/"),
        ("http://127.0.0.1:8080/cat.png", "http://127.0.0.1:9090/page.html", "http://127.0.0.1:9090/"),
        ("https://cdn.example.net/cat.jpg", "http://example.com/album", "http://example.com/"),
    ])
    func referrerFollowsTheBrowsersDefaultPolicy(image: String, page: String, expected: String) {
        let download = BrowserMediaDownload(media: .image, url: URL(string: image)!, pageURL: URL(string: page)!, pageTitle: nil)
        #expect(download.referrer == expected)
    }

    @Test func referrerIsWithheldFromHTTPSToHTTPAndWithoutAPage() {
        let insecure = URL(string: "http://cdn.example.net/cat.jpg")!
        let page = URL(string: "https://example.com/private/album")!
        #expect(BrowserMediaDownload(media: .image, url: insecure, pageURL: page, pageTitle: nil).referrer == nil)
        #expect(BrowserMediaDownload(media: .image, url: insecure, pageURL: nil, pageTitle: nil).referrer == nil)
    }

    @Test func inlineImageIsDecodedWithoutAnyDownloadAndRejectsSpoofedOrActiveContent() throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .image, url: "data:image/png;base64,\(bytes.base64EncodedString())", pageURL: page)
        )
        #expect(plan == .capture(Capture(content: .image(bytes, typeIdentifier: "public.png"), pageURL: pageURL)))

        let safeSVG = Data("<svg xmlns='http://www.w3.org/2000/svg'><circle r='4'/></svg>".utf8)
        let svgPlan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .image, url: "data:image/svg+xml;base64,\(safeSVG.base64EncodedString())", pageURL: page)
        )
        #expect(svgPlan == .capture(Capture(content: .image(safeSVG, typeIdentifier: "public.svg-image"), pageURL: pageURL)))

        for rejected in [
            "data:image/png;base64,\(Data("<html>not a png</html>".utf8).base64EncodedString())",
            "data:image/svg+xml;base64,\(Data("<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>".utf8).base64EncodedString())",
            "data:image/svg+xml;base64,\(Data("<svg xmlns='http://www.w3.org/2000/svg' onload='alert(1)'/>".utf8).base64EncodedString())",
        ] {
            let fallback = try BrowserCapturePlanner.plan(
                for: saveRequest(kind: .image, url: rejected, pageURL: page, pageTitle: "Cats")
            )
            #expect(fallback == .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: "Cats")))
        }
    }

    @Test(arguments: ["blob:https://example.com/0a1b", "data:text/html;base64,PGI+", "data:image/png,notbase64", "about:blank"])
    func unreachableImageFallsBackToThePage(address: String) throws {
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .image, url: address, pageURL: page, pageTitle: "Cats")
        )
        #expect(plan == .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: "Cats")))
        #expect(throws: BrowserRequestError.unsupportedAddress) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .image, url: address))
        }
    }

    /// No request may reach a file on this machine or use a scheme other than http and https.
    @Test(arguments: [
        "file:///etc/passwd", "/etc/passwd", "javascript:alert(1)", "ftp://example.com/a",
        "chrome://settings", "https://", "",
    ])
    func addressesOtherThanWebAddressesAreRefused(address: String) throws {
        #expect(throws: BrowserRequestError.unsupportedAddress) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .link, url: address, pageURL: address))
        }
        #expect(throws: BrowserRequestError.unsupportedAddress) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .page, pageURL: address))
        }
        #expect(throws: BrowserRequestError.unsupportedAddress) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .image, url: address, pageURL: address))
        }
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .text, text: "note", pageURL: address)
        )
        #expect(plan == .capture(Capture(content: .text("note"))))
    }

    @Test func noPlanEverNamesAFile() throws {
        let requests = [
            saveRequest(kind: .image, url: "file:///tmp/a.png", pageURL: page),
            saveRequest(kind: .link, url: "https://example.com/a.png", pageURL: "file:///tmp/"),
            saveRequest(kind: .text, text: "file:///tmp/a.png"),
        ]
        for request in requests {
            guard case .capture(let capture) = try BrowserCapturePlanner.plan(for: request) else { continue }
            if case .file = capture.content { Issue.record("a request produced a file capture") }
        }
    }

    @Test func missingKindsAreRefused() {
        #expect(throws: BrowserRequestError.missingKind) {
            try BrowserCapturePlanner.plan(for: saveRequest(pageURL: page))
        }
    }

    @Test func aVideoIsFetchedByItsAddressAndKeptAsAFileTheApplicationWrote() throws {
        let page = "https://example.com/gallery/clip"
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .video, url: "https://i.example.com/clip.mp4", pageURL: page, pageTitle: "A clip")
        )
        let videoURL = URL(string: "https://i.example.com/clip.mp4")!
        let download = BrowserMediaDownload(media: .video, url: videoURL, pageURL: URL(string: page), pageTitle: "A clip")
        #expect(plan == .download(download))
        #expect(download.fallback == Capture(content: .link(videoURL), pageURL: URL(string: page), pageTitle: "A clip"))
        let file = URL(fileURLWithPath: "/tmp/download/video.mp4")
        #expect(download.capture(file: file) == Capture(
            content: .file(file), sourceURL: videoURL, pageURL: URL(string: page), pageTitle: "A clip"
        ))
        #expect(download.referrer == "https://example.com/")
    }

    @Test(arguments: ["blob:https://example.com/0a1b", "data:video/mp4;base64,AAAA", "about:blank", "file:///tmp/clip.mp4"])
    func aVideoTheApplicationCannotReachBecomesItsPage(address: String) throws {
        let page = "https://example.com/watch"
        let plan = try BrowserCapturePlanner.plan(
            for: saveRequest(kind: .video, url: address, pageURL: page, pageTitle: "A stream")
        )
        #expect(plan == .capture(Capture(content: .link(URL(string: page)!), sourceURL: URL(string: page), title: "A stream")))
        #expect(throws: BrowserRequestError.unsupportedAddress) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .video, url: address))
        }
        #expect(throws: BrowserRequestError.missingContent) {
            try BrowserCapturePlanner.plan(for: saveRequest(kind: .video, pageURL: page))
        }
    }

    // MARK: - External reactions

    private let post = "https://x.com/NASA/status/2123520987698270687"

    @Test func aReportOfAnExternalReactionIsDecodedFromTheExtensionsJSON() throws {
        let request = try decode("""
            {"version": 2, "action": "record-external-reaction", "externalReaction": "x-like",
             "url": "https://x.com/NASA/status/2123520987698270687", "title": "NASA on X",
             "pageURL": "https://x.com/home", "pageTitle": "Home / X"}
            """)
        #expect(request == BrowserRequest(payload: .recordExternalReaction(
            externalReaction: "x-like", url: post, title: "NASA on X", pageURL: "https://x.com/home", pageTitle: "Home / X",
            media: nil, text: nil
        )))
        #expect(try decode(#"{"version": 2, "action": "withdraw-external-reaction"}"#).action == .withdrawExternalReaction)
        #expect(try decode(#"{"version": 2, "action": "set-external-reaction-recorded", "externalReaction": "x-like", "recorded": false}"#)
            == BrowserRequest(payload: .setExternalReactionRecorded(externalReaction: "x-like", recorded: false)))
    }

    @Test func anExternalReactionIsRecordedForItsSubjectWithThePageItWasGivenOn() throws {
        let event = try BrowserCapturePlanner.externalReactionEvent(in: BrowserRequest(payload: .recordExternalReaction(
            externalReaction: "x-like",
            url: "https://twitter.com/NASA/status/2123520987698270687/photo/1",
            title: " NASA on X ",
            pageURL: "https://x.com/home",
            pageTitle: " Home / X ",
            media: nil,
            text: nil
        )))
        #expect(event == ExternalReactionEvent(
            externalReaction: .likeOnX,
            subject: ExternalReaction.Subject(address: URL(string: post)!, key: "2123520987698270687"),
            title: "NASA on X", pageURL: URL(string: "https://x.com/home"), pageTitle: "Home / X"
        ))
    }

    @Test func thePageIsLeftOutWhenItIsTheSubjectsOwn() throws {
        let event = try BrowserCapturePlanner.externalReactionEvent(in: BrowserRequest(payload: .recordExternalReaction(
            externalReaction: "x-like", url: post, title: nil, pageURL: post + "/photo/1", pageTitle: "NASA on X",
            media: nil, text: nil
        )))
        #expect(event.pageURL == nil)
        #expect(event.pageTitle == nil)
        #expect(event.title == nil)
    }

    @Test func aReportThatNamesNoKnownReactionOrNoSubjectIsRefused() {
        func event(_ request: BrowserRequest) throws -> ExternalReactionEvent {
            try BrowserCapturePlanner.externalReactionEvent(in: request)
        }
        #expect(throws: BrowserRequestError.missingExternalReaction) {
            try event(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: nil, url: post, title: nil, pageURL: nil, pageTitle: nil, media: nil, text: nil
            )))
        }
        #expect(throws: BrowserRequestError.unknownExternalReaction("applause")) {
            try event(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: "applause", url: post, title: nil, pageURL: nil, pageTitle: nil, media: nil, text: nil
            )))
        }
        #expect(throws: BrowserRequestError.missingContent) {
            try event(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: "x-like", url: nil, title: nil, pageURL: nil, pageTitle: nil, media: nil, text: nil
            )))
        }
        #expect(throws: BrowserRequestError.unsupportedAddress) {
            try event(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: "x-like", url: "file:///NASA/status/1", title: nil, pageURL: nil, pageTitle: nil, media: nil, text: nil
            )))
        }
        #expect(throws: BrowserRequestError.notSubject) {
            try event(BrowserRequest(payload: .recordExternalReaction(
                externalReaction: "x-like", url: "https://example.com/NASA/status/1", title: nil, pageURL: nil, pageTitle: nil, media: nil, text: nil
            )))
        }
    }

    // MARK: - Clipboard origin requests

    @Test func aRequestReportsACopyByItsPageAndItsTime() throws {
        let request = BrowserRequest(
            payload: .noteCopy(pageURL: "https://example.com/essay", pageTitle: "  An Essay ", time: 1_800_000_000_250)
        )
        let copy = PageCopy(pageURL: essayURL, pageTitle: "An Essay", date: start.addingTimeInterval(0.25))
        #expect(try BrowserCapturePlanner.validate(request, reactions: []) == .noteCopy(copy))

        let decoded = try decode(
            #"{"version":2,"action":"note-copy","pageURL":"https://example.com/essay","pageTitle":"An Essay","time":1800000000250}"#
        )
        #expect(try BrowserCapturePlanner.pageCopy(in: decoded) == copy)
    }

    @Test func aCopyOnNoWebPageOrAtNoTimeIsRefused() {
        for address in [nil, "", "file:///etc/passwd", "chrome://settings", "javascript:alert(1)"] {
            let request = BrowserRequest(payload: .noteCopy(pageURL: address, pageTitle: nil, time: 1_800_000_000_000))
            #expect(throws: BrowserRequestError.unsupportedAddress, "\(address ?? "nil")") {
                try BrowserCapturePlanner.pageCopy(in: request)
            }
        }
        for time in [nil, 0, -5, Double.infinity, Double.nan] {
            let request = BrowserRequest(payload: .noteCopy(pageURL: "https://example.com/", pageTitle: nil, time: time))
            #expect(throws: BrowserRequestError.missingTime) { try BrowserCapturePlanner.pageCopy(in: request) }
        }
    }

    @Test func aRequestToTurnTheNoteOnOrOffSaysWhich() throws {
        let on = BrowserRequest(payload: .setNotingClipboardOrigin(noting: true))
        #expect(try BrowserCapturePlanner.validate(on, reactions: []) == .setNotingClipboardOrigin(true))
        let decoded = try decode(#"{"version":2,"action":"set-noting-clipboard-origin","noting":false}"#)
        #expect(try BrowserCapturePlanner.validate(decoded, reactions: []) == .setNotingClipboardOrigin(false))
        #expect(throws: BrowserRequestError.missingNoting) {
            try BrowserCapturePlanner.validate(BrowserRequest(payload: .setNotingClipboardOrigin(noting: nil)), reactions: [])
        }
    }

    // MARK: - Tagged Validation

    @Test func validateFunnelsEveryRequestThroughTypedValidation() throws {
        let externalFolder = Reaction(
            id: "x-like",
            emoji: "🤍",
            title: "Liked on X",
            icon: ReactionIcon(name: "brand-x", tint: .gray),
            externalIdentifier: "x-like"
        )
        let reactions = Reaction.standard + [externalFolder]

        #expect(try BrowserCapturePlanner.validate(BrowserRequest(payload: .listReactions(knownRevision: nil)), reactions: reactions) == .listReactions(knownRevision: nil))
        #expect(
            try BrowserCapturePlanner.validate(
                BrowserRequest(payload: .listReactions(knownRevision: "abc123")),
                reactions: reactions
            ) == .listReactions(knownRevision: "abc123")
        )

        let today = CalendarDay("2026-11-21")!
        let batched = try BrowserCapturePlanner.validate(
            BrowserRequest(payload: .countSeen(counts: [
                .init(day: "2026-11-21", site: "x", seen: 3, given: ["x-like": 1]),
                .init(day: "2026-11-20", site: "bluesky", seen: 2, given: nil),
            ])),
            today: today,
            reactions: { reactions }
        )
        #expect(batched == .countSeen([
            SeenCount(day: today, site: .x, seen: 3, given: [.likeOnX: 1]),
            SeenCount(day: today.adding(days: -1), site: .bluesky, seen: 2),
        ]))

        let save = try BrowserCapturePlanner.validate(
            saveRequest(reaction: "heart", kind: .page, pageURL: page, pageTitle: "Home"),
            reactions: reactions
        )
        #expect(save == .save(
            reaction: Reaction.standard[1],
            plan: .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: "Home"))
        ))

        // External reactions cannot be chosen for manual `.save`.
        #expect(throws: BrowserRequestError.unknownReaction("x-like")) {
            try BrowserCapturePlanner.validate(
                saveRequest(reaction: "x-like", kind: .page, pageURL: page),
                reactions: reactions
            )
        }

        let recorded = try BrowserCapturePlanner.validate(
            BrowserRequest(payload: .recordExternalReaction(
                externalReaction: "x-like", url: post, title: nil, pageURL: nil, pageTitle: nil, media: nil, text: nil
            )),
            reactions: reactions
        )
        #expect(recorded == .recordExternalReaction(
            ExternalReactionEvent(
                externalReaction: .likeOnX,
                subject: ExternalReaction.Subject(address: URL(string: post)!, key: "2123520987698270687")
            )
        ))

        let withdrawn = try BrowserCapturePlanner.validate(
            BrowserRequest(payload: .withdrawExternalReaction(
                externalReaction: "x-like", url: post, title: nil, pageURL: nil, pageTitle: nil
            )),
            reactions: reactions
        )
        #expect(withdrawn == .withdrawExternalReaction(
            ExternalReactionEvent(
                externalReaction: .likeOnX,
                subject: ExternalReaction.Subject(address: URL(string: post)!, key: "2123520987698270687")
            )
        ))

        #expect(
            try BrowserCapturePlanner.validate(
                BrowserRequest(payload: .setExternalReactionRecorded(externalReaction: "x-like", recorded: true)),
                reactions: reactions
            ) == .setExternalReactionRecorded(.likeOnX, true)
        )
        #expect(throws: BrowserRequestError.missingRecorded) {
            try BrowserCapturePlanner.validate(
                BrowserRequest(payload: .setExternalReactionRecorded(externalReaction: "x-like", recorded: nil)),
                reactions: reactions
            )
        }

        #expect(
            try BrowserCapturePlanner.validate(
                BrowserRequest(payload: .setRecording(recorded: false)),
                reactions: reactions
            ) == .setRecording(false)
        )
        #expect(throws: BrowserRequestError.missingRecorded) {
            try BrowserCapturePlanner.validate(BrowserRequest(payload: .setRecording(recorded: nil)), reactions: reactions)
        }
    }
}
