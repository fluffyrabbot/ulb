import Foundation

/// A request the browser extension sends to the application, one JSON object per message.
///
/// A request is untrusted input: it names content by web address or carries text, and
/// can never name a file on this machine.
public struct BrowserRequest: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public enum Action: String, Codable, Sendable {
        /// Asks for the reactions to offer.
        case listReactions = "list-reactions"
        /// Asks to store content under a reaction.
        case save
        /// Reports that the person gave an external reaction, to be recorded.
        case recordExternalReaction = "record-external-reaction"
        /// Reports that the person took an external reaction back, so its record is withdrawn.
        case withdrawExternalReaction = "withdraw-external-reaction"
        /// Asks to turn an external reaction's own switch on or off, as the switch in
        /// the browser does. The setting is the application's; the reply says how it stands.
        case setExternalReactionRecorded = "set-external-reaction-recorded"
        /// Asks to turn the record of every external reaction on or off at once: the
        /// one switch over all the others, which leaves each reaction's own as it was.
        case setRecording = "set-recording"
        /// Reports what the browser counted on a site: posts seen there for the first
        /// time that day, and the change in the count of each external reaction given
        /// there. Only while the person has turned the count on.
        case countSeen = "count-seen"
        /// Asks to turn the count of posts seen on or off, as the switch in the browser
        /// does. The setting is the application's; the reply says how it stands.
        case setCountingSeen = "set-counting-seen"
        /// Asks to lay the reaction bar out in a row or a column, as the choice in the
        /// browser does. The setting is the application's; the reply says how it stands.
        case setReactionBarOrientation = "set-reaction-bar-orientation"
        /// Reports that the person copied something on a page: where and when, and
        /// never what. Only while the application notes where the clipboard came from,
        /// which is the application's setting; the reply says how it stands.
        case noteCopy = "note-copy"
        /// Asks to turn the noting of where the clipboard came from on or off, as the
        /// switch in the browser does. The setting is the application's; the reply says
        /// how it stands.
        case setNotingClipboardOrigin = "set-noting-clipboard-origin"
    }

    /// What the person reacted to.
    public enum Kind: String, Codable, Sendable {
        case image, video, link, text, page
    }

    public var version: Int
    public var action: Action
    /// The identifier of the chosen reaction; required for `save`.
    public var reaction: String?
    public var kind: Kind?
    /// The address of the image, video or link, or of what an external reaction was given to.
    public var url: String?
    /// The selected text.
    public var text: String?
    public var pageURL: String?
    public var pageTitle: String?
    /// The identifier of the external reaction given or taken back, or whose record is
    /// turned on or off (see `ExternalReaction`).
    public var externalReaction: String?
    /// Whether the external reaction, or with `set-recording` any at all, is to be
    /// recorded; required for `set-external-reaction-recorded` and `set-recording`.
    public var recorded: Bool?
    /// What an external reaction was given to is called, as its page names it.
    public var title: String?
    /// The address of a picture of what an external reaction was given to. Extensions
    /// before `media` sent a pin's picture here alone.
    public var imageURL: String?
    /// The pictures and videos of what an external reaction was given to, which its
    /// record keeps copies of (see `ExternalReaction.copy(of:at:)`). With these, `text`
    /// is the words of the post the reaction was given to.
    public var media: [Media]?
    /// The last reaction revision already known by the browser for `list-reactions`.
    public var knownRevision: String?
    /// One seen/reaction-delta entry in a batched `count-seen` request.
    public var day: String?
    /// The site a count is of (see `ExternalReaction.Site`); required for single-entry `count-seen`.
    public var site: String?
    /// How many posts were seen for the first time that day; required for single-entry `count-seen`.
    public var seen: Int?
    /// The change in the count of each external reaction given, by its identifier.
    public var given: [String: Int]?
    /// Multiple daily/per-site counts sent together in one `count-seen` batch request.
    public var counts: [CountEntry]?
    /// Whether posts seen are to be counted; required for `set-counting-seen`.
    public var counting: Bool?
    /// The orientation to lay the reaction bar out in; required for `set-reaction-bar-orientation`.
    public var orientation: Orientation?
    /// When a copy was made, in milliseconds since 1970 on the person's own clock;
    /// required for `note-copy`.
    public var time: Double?
    /// Whether the origin of the clipboard is to be noted; required for
    /// `set-noting-clipboard-origin`.
    public var noting: Bool?

    /// A picture or video named by its address.
    public struct Media: Codable, Sendable, Equatable {
        public var kind: Kind
        public var url: String

        public init(kind: Kind, url: String) {
            self.kind = kind
            self.url = url
        }
    }

    /// One day/site entry inside a batched `count-seen` request.
    public struct CountEntry: Codable, Sendable, Equatable {
        public var day: String
        public var site: String
        public var seen: Int
        public var given: [String: Int]?

        public init(day: String, site: String, seen: Int, given: [String: Int]? = nil) {
            self.day = day
            self.site = site
            self.seen = seen
            self.given = given
        }
    }

    public init(
        version: Int = BrowserRequest.currentVersion,
        action: Action,
        knownRevision: String? = nil,
        reaction: String? = nil,
        kind: Kind? = nil,
        url: String? = nil,
        text: String? = nil,
        pageURL: String? = nil,
        pageTitle: String? = nil,
        externalReaction: String? = nil,
        title: String? = nil,
        imageURL: String? = nil,
        media: [Media]? = nil,
        recorded: Bool? = nil,
        day: String? = nil,
        site: String? = nil,
        seen: Int? = nil,
        given: [String: Int]? = nil,
        counts: [CountEntry]? = nil,
        counting: Bool? = nil,
        orientation: Orientation? = nil,
        time: Double? = nil,
        noting: Bool? = nil
    ) {
        self.knownRevision = knownRevision
        self.noting = noting
        self.time = time
        self.orientation = orientation
        self.day = day
        self.site = site
        self.seen = seen
        self.given = given
        self.counts = counts
        self.counting = counting
        self.media = media
        self.version = version
        self.action = action
        self.reaction = reaction
        self.kind = kind
        self.url = url
        self.text = text
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.externalReaction = externalReaction
        self.title = title
        self.imageURL = imageURL
        self.recorded = recorded
    }
}

/// A reaction as a browser shows it.
public struct BrowserReaction: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    /// The reaction's emoji, or a dot when it has none. Earlier extensions drew this.
    public var symbol: String
    /// What a menu that shows text alone says for the reaction: its emoji and title when
    /// reactions are drawn as emoji, else its title.
    public var menuTitle: String
    /// What to draw in place of `symbol`, as a `data:` address: the reaction's icon as
    /// SVG, or its picture as PNG. Nil when its emoji is what is drawn.
    public var picture: String?

    public init(id: String, title: String, symbol: String, menuTitle: String, picture: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.menuTitle = menuTitle
        self.picture = picture
    }
}

/// The application's answer to a browser request.
public struct BrowserReply: Codable, Sendable, Equatable {
    public var ok: Bool
    /// The reactions to offer, in answer to `list-reactions`.
    public var reactions: [BrowserReaction]?
    /// What was stored, in answer to `save`: `image`, `file` (a video), `link` or `text`.
    /// In answer to `record-external-reaction` it is what the record kept, in the same
    /// words, or absent when the record already held what the reaction was given to.
    public var saved: String?
    /// How many items were moved to the Trash, in answer to `withdraw-external-reaction`.
    public var removed: Int?
    public var error: String?
    /// Names the reactions and how they are drawn as they are now. It differs from an
    /// earlier reply's when anything about them changed, so the browser knows to read
    /// them again. Every reply carries it.
    public var revision: String?
    /// The identifiers of the external reactions the application records, in order:
    /// those whose own switch is on, while the one over all is. Every reply carries
    /// it, so the browser, which keeps no setting of its own, knows what to report; an
    /// application from before the setting was its own sends none.
    public var recordedExternalReactions: [String]?
    /// Whether the application records external reactions at all: the one switch over
    /// all the others. Every reply carries it; an application from before there was
    /// such a switch sends none.
    public var recordsExternalReactions: Bool?
    /// The identifiers of the external reactions whose own switch is on, in order,
    /// whatever the one over all says. Every reply carries it, with that switch.
    public var includedExternalReactions: [String]?
    /// Whether the application counts the posts seen on sites, for the rate of
    /// reactions given to them. Every reply carries it; it is off until the person
    /// turns it on, and an application from before the count sends none.
    public var countsPostsSeen: Bool?
    /// Whether the reaction bar in the browser is laid out in a row or a column. Every
    /// reply carries it; an application from before the choice sends none, and the bar
    /// is then a row.
    public var reactionBarOrientation: Orientation?
    /// Whether the application notes where the clipboard's contents came from, and so
    /// takes word of a copy made on a page. Every reply of an application that can note
    /// it carries it, and it is off until the person turns it on; an application from
    /// before the note, and a host with no application beside it, send none.
    public var notesClipboardOrigin: Bool?

    public init(
        ok: Bool, reactions: [BrowserReaction]? = nil, saved: String? = nil, removed: Int? = nil, error: String? = nil,
        revision: String? = nil, recordedExternalReactions: [String]? = nil, recordsExternalReactions: Bool? = nil,
        includedExternalReactions: [String]? = nil, countsPostsSeen: Bool? = nil,
        reactionBarOrientation: Orientation? = nil, notesClipboardOrigin: Bool? = nil
    ) {
        self.notesClipboardOrigin = notesClipboardOrigin
        self.countsPostsSeen = countsPostsSeen
        self.reactionBarOrientation = reactionBarOrientation
        self.ok = ok
        self.reactions = reactions
        self.saved = saved
        self.removed = removed
        self.error = error
        self.revision = revision
        self.recordedExternalReactions = recordedExternalReactions
        self.recordsExternalReactions = recordsExternalReactions
        self.includedExternalReactions = includedExternalReactions
    }

    public static func failure(_ error: BrowserRequestError) -> BrowserReply {
        BrowserReply(ok: false, error: error.message)
    }
}

public enum BrowserRequestError: Error, Equatable, Sendable {
    case unreadable
    case unsupportedVersion(Int)
    case missingReaction
    case unknownReaction(String)
    case missingKind
    case missingContent
    case unsupportedAddress
    case storeFailed
    /// The folder the person chose to keep the store in is not there, as on a disk not
    /// connected, so nothing is stored until it is back or another is chosen.
    case storeMissing
    /// The store is being moved to another folder, and takes nothing until that is done.
    case storeBeingMoved
    case missingExternalReaction
    case unknownExternalReaction(String)
    /// The address names nothing the external reaction is given to.
    case notSubject
    /// The record of the external reaction is turned off in the application.
    case notRecorded
    /// A request to turn a record on or off does not say which.
    case missingRecorded
    case settingNotKept
    case invalidCount
    case notCounted
    case missingCounting
    /// A request to lay the reaction bar out does not say how.
    case missingOrientation
    /// A report of a copy does not say when it was made.
    case missingTime
    /// The application does not note where the clipboard came from.
    case originNotNoted
    /// A request to turn the noting of the clipboard's origin on or off does not say which.
    case missingNoting

    /// The text shown to the person in the browser.
    public var message: String {
        switch self {
        case .unreadable: "The request could not be read."
        case .unsupportedVersion(let version): "Request version \(version) is not supported. Update the application."
        case .missingReaction: "The request names no reaction."
        case .unknownReaction(let identifier): "The reaction \"\(identifier)\" does not exist."
        case .missingKind: "The request does not say what to save."
        case .missingContent: "There is nothing to save."
        case .unsupportedAddress: "Only http and https addresses can be saved."
        case .storeFailed: "The item could not be stored."
        case .storeMissing:
            "The folder your items are kept in cannot be found. Open Universal Like Button to find it or choose another."
        case .storeBeingMoved: "Your items are being moved to another folder. Try again when that is done."
        case .missingExternalReaction: "The request does not say which reaction was given."
        case .unknownExternalReaction(let identifier):
            "The reaction \"\(identifier)\" is not one this application records. Update the application."
        case .notSubject: "That address is not of something the reaction is given to, so nothing was recorded."
        case .notRecorded: "The record of that reaction is turned off in the application, so nothing was recorded."
        case .missingRecorded: "The request does not say whether to turn the record on or off."
        case .settingNotKept: "The setting could not be kept."
        case .invalidCount: "The count could not be read."
        case .notCounted: "The count of posts seen is turned off in the application, so nothing was counted."
        case .missingCounting: "The request does not say whether to turn the count on or off."
        case .missingOrientation: "The request does not say whether to lay the reactions out in a row or a column."
        case .missingTime: "The request does not say when the copy was made."
        case .originNotNoted:
            "Noting where copies come from is turned off in the application, so nothing was noted."
        case .missingNoting: "The request does not say whether to note where copies come from."
        }
    }
}

/// The kinds of content the application fetches by address.
public enum BrowserMedia: String, Sendable, Equatable {
    case image, video
}

/// An image or video the application should fetch, and what to store when it cannot.
public struct BrowserMediaDownload: Sendable, Equatable {
    public let media: BrowserMedia
    public let url: URL
    /// The page the image or video was on.
    public let pageURL: URL?
    public let pageTitle: String?
    /// The external reaction whose CDN allowlist governs redirects, if this fetch is for one.
    public let externalReaction: ExternalReaction?

    public init(
        media: BrowserMedia, url: URL, pageURL: URL?, pageTitle: String?, externalReaction: ExternalReaction? = nil
    ) {
        self.media = media
        self.url = url
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.externalReaction = externalReaction
    }

    /// The referrer to send when fetching, so the server answers as it did for
    /// the browser. It follows a browser's default policy: the whole page address to the
    /// page's own origin, only the origin to any other, and nothing from https to http.
    public var referrer: String? {
        Self.referrer(for: url, from: pageURL)
    }

    /// Computes the `Referer` header for fetching `targetURL` from `pageURL`, dropping
    /// it on HTTPS-to-HTTP downgrades and stripping path/query across origins.
    public static func referrer(for targetURL: URL, from pageURL: URL?) -> String? {
        guard let pageURL,
              let pageScheme = pageURL.scheme?.lowercased(), let pageHost = pageURL.host()?.lowercased(),
              let targetScheme = targetURL.scheme?.lowercased(), let targetHost = targetURL.host()?.lowercased()
        else { return nil }
        if pageScheme == "https" && targetScheme != "https" { return nil }

        var origin = URLComponents()
        origin.scheme = pageScheme
        origin.host = pageHost
        origin.port = pageURL.port
        origin.path = "/"
        let isSameOrigin = pageScheme == targetScheme && pageHost == targetHost
            && effectivePort(of: pageURL) == effectivePort(of: targetURL)
        guard isSameOrigin, var page = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else {
            return origin.string
        }
        page.fragment = nil
        page.user = nil
        page.password = nil
        return page.string
    }

    private static func effectivePort(of url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    /// The capture for a fetched video. `file` is one the application itself wrote:
    /// a request never names a file.
    public func capture(file: URL) -> Capture {
        Capture(content: .file(file), sourceURL: url, pageURL: pageURL, pageTitle: pageTitle)
    }

    /// The capture for a fetched image's bytes.
    public func capture(data: Data, typeIdentifier: String) -> Capture {
        Capture(
            content: .image(data, typeIdentifier: typeIdentifier),
            sourceURL: url,
            pageURL: pageURL,
            pageTitle: pageTitle
        )
    }

    /// The capture stored when the image or video cannot be fetched: a link to it.
    public var fallback: Capture {
        Capture(content: .link(url), pageURL: pageURL, pageTitle: pageTitle)
    }
}

/// An external reaction given or taken back, as a request reports it, once validated.
public struct ExternalReactionEvent: Sendable, Equatable {
    public let externalReaction: ExternalReaction
    public let subject: ExternalReaction.Subject
    /// What the subject is called.
    public let title: String?
    /// The page the reaction was given on, when that is not the subject's own page.
    public let pageURL: URL?
    public let pageTitle: String?
    /// The pictures and videos of the subject to keep copies of, each on the host the
    /// site serves it from, to be fetched as if from the subject's own page.
    public let media: [BrowserMediaDownload]
    /// The words of the subject, kept where no picture or video of it could be had.
    public let words: String?

    public init(
        externalReaction: ExternalReaction, subject: ExternalReaction.Subject, title: String? = nil,
        pageURL: URL? = nil, pageTitle: String? = nil, media: [BrowserMediaDownload] = [], words: String? = nil
    ) {
        self.externalReaction = externalReaction
        self.subject = subject
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.media = media
        self.words = words
    }
}

/// What to do with a `save` request.
public enum BrowserCapturePlan: Sendable, Equatable {
    case capture(Capture)
    case download(BrowserMediaDownload)
}

/// A validated browser request ready for execution by the native messaging host.
public enum ValidatedBrowserRequest: Sendable, Equatable {
    case listReactions(knownRevision: String?)
    case save(reaction: Reaction, plan: BrowserCapturePlan)
    case recordExternalReaction(ExternalReactionEvent)
    case withdrawExternalReaction(ExternalReactionEvent)
    case setExternalReactionRecorded(ExternalReaction, Bool)
    case setRecording(Bool)
    case countSeen([SeenCount])
    case setCountingSeen(Bool)
    case setReactionBarOrientation(Orientation)
    /// A copy made on a page. The browser it was made in is the host's to say.
    case noteCopy(PageCopy)
    case setNotingClipboardOrigin(Bool)
}

/// Validates a `save` request and decides what to store.
public enum BrowserCapturePlanner {
    public static let maximumTextLength = 100_000
    public static let maximumTitleLength = 1_000
    public static let maximumAddressLength = 8_192
    public static let maximumInlineImageSize = 20 * 1024 * 1024
    public static let maximumSeenCountBatch = 100

    /// Validates a decoded browser request against `reactions`, returning a typed payload for dispatch.
    public static func validate(
        _ request: BrowserRequest,
        today: CalendarDay = CalendarDay(Date()),
        reactions: () -> [Reaction]
    ) throws -> ValidatedBrowserRequest {
        guard request.version == BrowserRequest.currentVersion else {
            throw BrowserRequestError.unsupportedVersion(request.version)
        }
        switch request.action {
        case .listReactions:
            return .listReactions(knownRevision: request.knownRevision)
        case .save:
            // Nothing is saved by hand under an external reaction: it is no one's to choose.
            let reaction = try reaction(for: request, among: reactions().filter { !$0.isExternal })
            return .save(reaction: reaction, plan: try plan(for: request))
        case .recordExternalReaction:
            return .recordExternalReaction(try externalReactionEvent(in: request))
        case .withdrawExternalReaction:
            return .withdrawExternalReaction(try externalReactionEvent(in: request))
        case .setExternalReactionRecorded:
            let external = try externalReaction(in: request)
            guard let recorded = request.recorded else { throw BrowserRequestError.missingRecorded }
            return .setExternalReactionRecorded(external, recorded)
        case .setRecording:
            guard let recorded = request.recorded else { throw BrowserRequestError.missingRecorded }
            return .setRecording(recorded)
        case .countSeen:
            return .countSeen(try seenCounts(in: request, today: today))
        case .setCountingSeen:
            guard let counting = request.counting else { throw BrowserRequestError.missingCounting }
            return .setCountingSeen(counting)
        case .setReactionBarOrientation:
            guard let orientation = request.orientation else { throw BrowserRequestError.missingOrientation }
            return .setReactionBarOrientation(orientation)
        case .noteCopy:
            return .noteCopy(try pageCopy(in: request))
        case .setNotingClipboardOrigin:
            guard let noting = request.noting else { throw BrowserRequestError.missingNoting }
            return .setNotingClipboardOrigin(noting)
        }
    }

    /// The copy a `note-copy` request reports: on a page with a web address, at a time.
    public static func pageCopy(in request: BrowserRequest) throws -> PageCopy {
        guard let pageURL = request.pageURL.flatMap(webAddress) else { throw BrowserRequestError.unsupportedAddress }
        guard let time = request.time, time.isFinite, time > 0 else { throw BrowserRequestError.missingTime }
        return PageCopy(
            pageURL: pageURL, pageTitle: request.pageTitle.flatMap(title), date: Date(timeIntervalSince1970: time / 1000)
        )
    }

    public static func validate(
        _ request: BrowserRequest,
        reactions: [Reaction]
    ) throws -> ValidatedBrowserRequest {
        try validate(request) { reactions }
    }

    public static func reaction(for request: BrowserRequest, among reactions: [Reaction]) throws -> Reaction {
        guard let identifier = request.reaction, !identifier.isEmpty else {
            throw BrowserRequestError.missingReaction
        }
        guard let reaction = reactions.first(where: { $0.id == ReactionID(identifier) }) else {
            throw BrowserRequestError.unknownReaction(String(identifier.prefix(64)))
        }
        return reaction
    }

    public static func plan(for request: BrowserRequest) throws -> BrowserCapturePlan {
        guard request.version == BrowserRequest.currentVersion else {
            throw BrowserRequestError.unsupportedVersion(request.version)
        }
        guard let kind = request.kind else { throw BrowserRequestError.missingKind }
        let pageURL = request.pageURL.flatMap(webAddress)
        let pageTitle = request.pageTitle.flatMap(title)

        switch kind {
        case .page:
            guard let pageURL else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: pageTitle))

        case .link:
            guard let string = request.url else { throw BrowserRequestError.missingContent }
            guard let url = webAddress(string) else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(url), pageURL: pageURL, pageTitle: pageTitle))

        case .text:
            let text = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw BrowserRequestError.missingContent }
            return .capture(
                Capture(content: .text(String(text.prefix(maximumTextLength))), pageURL: pageURL, pageTitle: pageTitle)
            )

        case .image:
            guard let string = request.url else { throw BrowserRequestError.missingContent }
            if let url = webAddress(string) {
                return .download(BrowserMediaDownload(media: .image, url: url, pageURL: pageURL, pageTitle: pageTitle))
            }
            if let inline = inlineImage(string) {
                return .capture(
                    Capture(
                        content: .image(inline.data, typeIdentifier: inline.typeIdentifier),
                        pageURL: pageURL,
                        pageTitle: pageTitle
                    )
                )
            }
            // An image the application cannot reach, such as a `blob:` address: keep the page instead.
            guard let pageURL else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: pageTitle))

        case .video:
            guard let string = request.url else { throw BrowserRequestError.missingContent }
            if let url = webAddress(string) {
                return .download(BrowserMediaDownload(media: .video, url: url, pageURL: pageURL, pageTitle: pageTitle))
            }
            // A streamed video has a `blob:` address, which names nothing outside the
            // browser: keep the page it plays on instead.
            guard let pageURL else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: pageTitle))
        }
    }

    /// The external reaction a request names.
    /// The most posts one count may say were seen, and the most any reaction's count may change by.
    public static let maximumSeenCount = 10_000
    /// How many days before today a count may still be of: a browser that was asleep
    /// sends what it counted when it wakes.
    public static let countableDaysBefore = 7

    /// Validates a single-entry or batched `count-seen` request.
    public static func seenCounts(in request: BrowserRequest, today: CalendarDay = CalendarDay(Date())) throws -> [SeenCount] {
        if let entries = request.counts {
            guard !entries.isEmpty, entries.count <= maximumSeenCountBatch else {
                throw BrowserRequestError.invalidCount
            }
            return try entries.map { entry in
                try seenCount(day: entry.day, site: entry.site, seen: entry.seen, given: entry.given, today: today)
            }
        }
        return [try seenCount(in: request, today: today)]
    }

    /// The count a single-entry `count-seen` request reports. Its day is today, or a day of the week
    /// before, or tomorrow, which is today on a clock that is ahead; its counts are
    /// within bounds, and its reactions are those of its site.
    public static func seenCount(in request: BrowserRequest, today: CalendarDay = CalendarDay(Date())) throws -> SeenCount {
        guard let seen = request.seen else { throw BrowserRequestError.invalidCount }
        return try seenCount(day: request.day, site: request.site, seen: seen, given: request.given, today: today)
    }

    private static func seenCount(
        day dayText: String?,
        site siteName: String?,
        seen: Int,
        given rawGiven: [String: Int]?,
        today: CalendarDay
    ) throws -> SeenCount {
        guard let dayText, let day = CalendarDay(dayText),
              day >= today.adding(days: -countableDaysBefore), day <= today.adding(days: 1)
        else { throw BrowserRequestError.invalidCount }
        guard let siteName, let site = ExternalReaction.Site(rawValue: siteName) else {
            throw BrowserRequestError.invalidCount
        }
        guard (0...maximumSeenCount).contains(seen) else { throw BrowserRequestError.invalidCount }
        var given: [ExternalReaction: Int] = [:]
        for (identifier, change) in rawGiven ?? [:] {
            guard let external = ExternalReaction(rawValue: identifier), external.site == site,
                  (-maximumSeenCount...maximumSeenCount).contains(change)
            else { throw BrowserRequestError.invalidCount }
            given[external] = change
        }
        return SeenCount(day: day, site: site, seen: seen, given: given)
    }

    public static func externalReaction(in request: BrowserRequest) throws -> ExternalReaction {
        guard request.version == BrowserRequest.currentVersion else {
            throw BrowserRequestError.unsupportedVersion(request.version)
        }
        guard let identifier = request.externalReaction, !identifier.isEmpty else {
            throw BrowserRequestError.missingExternalReaction
        }
        guard let external = ExternalReaction(rawValue: identifier) else {
            throw BrowserRequestError.unknownExternalReaction(String(identifier.prefix(64)))
        }
        return external
    }

    /// Validates a request that reports an external reaction. The address must name
    /// something that reaction is given to, on the site's own hosts; the page is left
    /// out when it is the subject's own, since it then says nothing more.
    ///
    /// Of the pictures and videos sent with it, those the site serves from its own hosts
    /// for them are kept, the first few and each once; one from anywhere else is left
    /// out. The words are kept only for a reaction whose record keeps a post's words.
    public static func externalReactionEvent(in request: BrowserRequest) throws -> ExternalReactionEvent {
        let external = try externalReaction(in: request)
        guard let string = request.url else { throw BrowserRequestError.missingContent }
        guard let address = webAddress(string) else { throw BrowserRequestError.unsupportedAddress }
        guard let subject = external.subject(at: address) else { throw BrowserRequestError.notSubject }
        let pageURL = request.pageURL.flatMap(webAddress).flatMap { page in
            external.subject(at: page)?.key == subject.key ? nil : page
        }
        // An extension from before `media` sent a pin's picture alone.
        let sent = request.media ?? request.imageURL.map { [BrowserRequest.Media(kind: .image, url: $0)] } ?? []
        var media: [BrowserMediaDownload] = []
        for each in sent where media.count < ExternalReaction.maximumCopyCount {
            let kind: BrowserMedia
            switch each.kind {
            case .image: kind = .image
            case .video: kind = .video
            case .link, .text, .page: continue
            }
            guard let url = webAddress(each.url).flatMap({ external.copy(of: kind, at: $0) }),
                  !media.contains(where: { $0.url == url })
            else { continue }
            media.append(BrowserMediaDownload(
                media: kind, url: url, pageURL: subject.address, pageTitle: nil, externalReaction: external
            ))
        }
        let words = external.keepsWords
            ? request.text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(maximumTextLength)) }
            : nil
        return ExternalReactionEvent(
            externalReaction: external,
            subject: subject,
            title: request.title.flatMap(title),
            pageURL: pageURL,
            pageTitle: pageURL == nil ? nil : request.pageTitle.flatMap(title),
            media: media,
            words: words
        )
    }

    /// The string as an `http` or `https` address with a host, or `nil`.
    static func webAddress(_ string: String) -> URL? {
        WebURL(string: string, maximumByteLength: maximumAddressLength)?.url
    }

    static func title(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maximumTitleLength))
    }

    /// The image carried inside a `data:image/…;base64,…` address.
    static func inlineImage(_ string: String) -> (data: Data, typeIdentifier: String)? {
        let prefix = "data:"
        guard string.utf8.count <= maximumInlineImageSize * 4 / 3 + 256,
              string.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame,
              let comma = string.prefix(256).firstIndex(of: ",")
        else { return nil }
        let header = string[string.index(string.startIndex, offsetBy: prefix.count)..<comma].lowercased()
        let parts = header.split(separator: ";").map(String.init)
        guard let mimeType = parts.first, mimeType.hasPrefix("image/"), parts.contains("base64"),
              let typeIdentifier = ImageFormat.typeIdentifier(ofMediaType: mimeType),
              let data = Data(base64Encoded: Data(string[string.index(after: comma)...].utf8)),
              !data.isEmpty, data.count <= maximumInlineImageSize
        else { return nil }
        return (data, typeIdentifier)
    }
}
