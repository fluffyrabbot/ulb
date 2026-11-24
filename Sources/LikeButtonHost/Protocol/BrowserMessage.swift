import Foundation
import LikeButtonCore

/// A request the browser extension sends to the native messaging host, one JSON object per message.
///
/// A request is untrusted input: it names content by web address or carries text, and
/// can never name a file on this machine.
package struct BrowserRequest: Codable, Sendable, Equatable {
    package static let currentVersion = 2

    package enum Action: String, Codable, Sendable, CaseIterable {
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
        /// there. Only while the person has turned the count on. The counts of several
        /// days and sites are sent together, one entry each.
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
    package enum Kind: String, Codable, Sendable, CaseIterable {
        case image, video, link, text, page
    }

    /// A picture or video named by its address.
    package struct Media: Codable, Sendable, Equatable {
        package var kind: Kind
        package var url: String

        package init(kind: Kind, url: String) {
            self.kind = kind
            self.url = url
        }
    }

    /// One day/site entry inside a batched `count-seen` request.
    package struct CountEntry: Codable, Sendable, Equatable {
        package var day: String
        package var site: String
        package var seen: Int
        package var given: [String: Int]?

        package init(day: String, site: String, seen: Int, given: [String: Int]? = nil) {
            self.day = day
            self.site = site
            self.seen = seen
            self.given = given
        }
    }

    /// Tagged per-action request payload, encoding only the fields valid for that action.
    package enum Payload: Sendable, Equatable {
        case listReactions(knownRevision: String?)
        case save(reaction: String?, kind: Kind?, url: String?, text: String?, pageURL: String?, pageTitle: String?)
        case recordExternalReaction(
            externalReaction: String?, url: String?, title: String?, pageURL: String?, pageTitle: String?,
            media: [Media]?, text: String?
        )
        case withdrawExternalReaction(
            externalReaction: String?, url: String?, title: String?, pageURL: String?, pageTitle: String?
        )
        case setExternalReactionRecorded(externalReaction: String?, recorded: Bool?)
        case setRecording(recorded: Bool?)
        case countSeen(counts: [CountEntry]?)
        case setCountingSeen(counting: Bool?)
        case setReactionBarOrientation(orientation: Orientation?)
        case noteCopy(pageURL: String?, pageTitle: String?, time: Double?)
        case setNotingClipboardOrigin(noting: Bool?)

        package var action: Action {
            switch self {
            case .listReactions: .listReactions
            case .save: .save
            case .recordExternalReaction: .recordExternalReaction
            case .withdrawExternalReaction: .withdrawExternalReaction
            case .setExternalReactionRecorded: .setExternalReactionRecorded
            case .setRecording: .setRecording
            case .countSeen: .countSeen
            case .setCountingSeen: .setCountingSeen
            case .setReactionBarOrientation: .setReactionBarOrientation
            case .noteCopy: .noteCopy
            case .setNotingClipboardOrigin: .setNotingClipboardOrigin
            }
        }
    }

    package var version: Int
    package var payload: Payload
    package var action: Action { payload.action }

    package init(version: Int = BrowserRequest.currentVersion, payload: Payload) {
        self.version = version
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case action
        /// The last reaction revision already known by the browser for `list-reactions`.
        case knownRevision
        /// The identifier of the chosen reaction; required for `save`.
        case reaction
        case kind
        /// The address of the image, video or link, or of what an external reaction was given to.
        case url
        /// The selected text.
        case text
        case pageURL
        case pageTitle
        /// The identifier of the external reaction given or taken back, or whose record is
        /// turned on or off (see `ExternalReaction`).
        case externalReaction
        /// Whether the external reaction, or with `set-recording` any at all, is to be
        /// recorded; required for `set-external-reaction-recorded` and `set-recording`.
        case recorded
        /// What an external reaction was given to is called, as its page names it.
        case title
        /// The pictures and videos of what an external reaction was given to, which its
        /// record keeps copies of (see `ExternalReaction.copy(of:at:)`). With these, `text`
        /// is the words of the post the reaction was given to.
        case media
        /// Multiple daily/per-site counts sent together in one `count-seen` batch request.
        case counts
        /// Whether posts seen are to be counted; required for `set-counting-seen`.
        case counting
        /// The orientation to lay the reaction bar out in; required for `set-reaction-bar-orientation`.
        case orientation
        /// When a copy was made, in milliseconds since 1970 on the person's own clock;
        /// required for `note-copy`.
        case time
        /// Whether the origin of the clipboard is to be noted; required for
        /// `set-noting-clipboard-origin`.
        case noting
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        let action = try container.decode(Action.self, forKey: .action)
        let payload: Payload
        switch action {
        case .listReactions:
            payload = .listReactions(knownRevision: try container.decodeIfPresent(String.self, forKey: .knownRevision))
        case .save:
            payload = .save(
                reaction: try container.decodeIfPresent(String.self, forKey: .reaction),
                kind: try container.decodeIfPresent(Kind.self, forKey: .kind),
                url: try container.decodeIfPresent(String.self, forKey: .url),
                text: try container.decodeIfPresent(String.self, forKey: .text),
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle)
            )
        case .recordExternalReaction:
            payload = .recordExternalReaction(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction),
                url: try container.decodeIfPresent(String.self, forKey: .url),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle),
                media: try container.decodeIfPresent([Media].self, forKey: .media),
                text: try container.decodeIfPresent(String.self, forKey: .text)
            )
        case .withdrawExternalReaction:
            payload = .withdrawExternalReaction(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction),
                url: try container.decodeIfPresent(String.self, forKey: .url),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle)
            )
        case .setExternalReactionRecorded:
            payload = .setExternalReactionRecorded(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction),
                recorded: try container.decodeIfPresent(Bool.self, forKey: .recorded)
            )
        case .setRecording:
            payload = .setRecording(recorded: try container.decodeIfPresent(Bool.self, forKey: .recorded))
        case .countSeen:
            payload = .countSeen(counts: try container.decodeIfPresent([CountEntry].self, forKey: .counts))
        case .setCountingSeen:
            payload = .setCountingSeen(counting: try container.decodeIfPresent(Bool.self, forKey: .counting))
        case .setReactionBarOrientation:
            payload = .setReactionBarOrientation(orientation: try container.decodeIfPresent(Orientation.self, forKey: .orientation))
        case .noteCopy:
            payload = .noteCopy(
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle),
                time: try container.decodeIfPresent(Double.self, forKey: .time)
            )
        case .setNotingClipboardOrigin:
            payload = .setNotingClipboardOrigin(noting: try container.decodeIfPresent(Bool.self, forKey: .noting))
        }
        self.init(version: version, payload: payload)
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(payload.action, forKey: .action)
        switch payload {
        case .listReactions(let knownRevision):
            try container.encodeIfPresent(knownRevision, forKey: .knownRevision)
        case .save(let reaction, let kind, let url, let text, let pageURL, let pageTitle):
            try container.encodeIfPresent(reaction, forKey: .reaction)
            try container.encodeIfPresent(kind, forKey: .kind)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(text, forKey: .text)
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
        case .recordExternalReaction(let externalReaction, let url, let title, let pageURL, let pageTitle, let media, let text):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try container.encodeIfPresent(media, forKey: .media)
            try container.encodeIfPresent(text, forKey: .text)
        case .withdrawExternalReaction(let externalReaction, let url, let title, let pageURL, let pageTitle):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
        case .setExternalReactionRecorded(let externalReaction, let recorded):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try container.encodeIfPresent(recorded, forKey: .recorded)
        case .setRecording(let recorded):
            try container.encodeIfPresent(recorded, forKey: .recorded)
        case .countSeen(let counts):
            try container.encodeIfPresent(counts, forKey: .counts)
        case .setCountingSeen(let counting):
            try container.encodeIfPresent(counting, forKey: .counting)
        case .setReactionBarOrientation(let orientation):
            try container.encodeIfPresent(orientation, forKey: .orientation)
        case .noteCopy(let pageURL, let pageTitle, let time):
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try container.encodeIfPresent(time, forKey: .time)
        case .setNotingClipboardOrigin(let noting):
            try container.encodeIfPresent(noting, forKey: .noting)
        }
    }
}

/// Host state carried on every `BrowserReply`, keeping browser switches and caches in sync.
package struct HostState: Codable, Sendable, Equatable {
    /// Names the reactions and how they are drawn as they are now. It differs from an
    /// earlier reply's when anything about them changed, so the browser knows to read
    /// them again. Every reply carries it.
    package var revision: String
    /// The identifiers of the external reactions the application records, in order:
    /// those whose own switch is on, while the one over all is. Every reply carries
    /// it, so the browser, which keeps no setting of its own, knows what to report.
    package var recordedExternalReactions: [String]
    /// Whether the application records external reactions at all: the one switch over
    /// all the others. Every reply carries it.
    package var recordsExternalReactions: Bool
    /// The identifiers of the external reactions whose own switch is on, in order,
    /// whatever the one over all says. Every reply carries it, with that switch.
    package var includedExternalReactions: [String]
    /// Whether the application counts the posts seen on sites, for the rate of
    /// reactions given to them. Every reply carries it; it is off until the person
    /// turns it on.
    package var countsPostsSeen: Bool
    /// Whether the reaction bar in the browser is laid out in a row or a column. Every
    /// reply carries it.
    package var reactionBarOrientation: Orientation
    /// Whether the application notes where the clipboard's contents came from, and so
    /// takes word of a copy made on a page. Every reply of an application that can note
    /// it carries it, and it is off until the person turns it on; a host with no
    /// application beside it sends none.
    package var notesClipboardOrigin: Bool?

    package init(
        revision: String = "",
        recordedExternalReactions: [String] = [],
        recordsExternalReactions: Bool = true,
        includedExternalReactions: [String] = [],
        countsPostsSeen: Bool = false,
        reactionBarOrientation: Orientation = .horizontal,
        notesClipboardOrigin: Bool? = nil
    ) {
        self.revision = revision
        self.recordedExternalReactions = recordedExternalReactions
        self.recordsExternalReactions = recordsExternalReactions
        self.includedExternalReactions = includedExternalReactions
        self.countsPostsSeen = countsPostsSeen
        self.reactionBarOrientation = reactionBarOrientation
        self.notesClipboardOrigin = notesClipboardOrigin
    }
}

/// A reaction as a browser shows it.
package struct BrowserReaction: Codable, Sendable, Equatable {
    package var id: String
    package var title: String
    /// The reaction's emoji, or a dot when it has none. Earlier extensions drew this.
    package var symbol: String
    /// What a menu that shows text alone says for the reaction: its emoji and title when
    /// reactions are drawn as emoji, else its title.
    package var menuTitle: String
    /// What to draw in place of `symbol`, as a `data:` address: the reaction's icon as
    /// SVG, or its picture as PNG. Nil when its emoji is what is drawn.
    package var picture: String?

    package init(id: String, title: String, symbol: String, menuTitle: String, picture: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.menuTitle = menuTitle
        self.picture = picture
    }
}

/// The application's answer to a browser request.
package struct BrowserReply: Codable, Sendable, Equatable {
    package var ok: Bool
    /// The reactions to offer, in answer to `list-reactions` when the revision changed.
    package var reactions: [BrowserReaction]?
    /// What was stored, in answer to `save`: `image`, `file` (a video), `link` or `text`.
    /// In answer to `record-external-reaction` it is what the record kept, in the same
    /// words, or absent when the record already held what the reaction was given to.
    package var saved: String?
    /// How many items were moved to the Trash, in answer to `withdraw-external-reaction`.
    package var removed: Int?
    package var error: String?
    /// Current host revision and setting flags.
    package var state: HostState?

    package init(
        ok: Bool,
        reactions: [BrowserReaction]? = nil,
        saved: String? = nil,
        removed: Int? = nil,
        error: String? = nil,
        state: HostState? = nil
    ) {
        self.ok = ok
        self.reactions = reactions
        self.saved = saved
        self.removed = removed
        self.error = error
        self.state = state
    }

    package static func failure(_ error: BrowserRequestError) -> BrowserReply {
        BrowserReply(ok: false, error: error.message)
    }
}

package enum BrowserRequestError: Error, Equatable, Sendable {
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
    package var message: String {
        switch self {
        case .unreadable: "The request could not be read."
        // The older side is the one to update: an extension still loaded from before
        // the application was updated sends an earlier version.
        case .unsupportedVersion(let version):
            version < BrowserRequest.currentVersion
                ? "Request version \(version) is not supported. Update the browser extension."
                : "Request version \(version) is not supported. Update the application."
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

/// An image or video the application should fetch, and what to store when it cannot.
package struct BrowserMediaDownload: Sendable, Equatable {
    package let media: BrowserMedia
    package let url: URL
    /// The page the image or video was on.
    package let pageURL: URL?
    package let pageTitle: String?
    /// The external reaction whose CDN allowlist governs redirects, if this fetch is for one.
    package let externalReaction: ExternalReaction?

    package init(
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
    package var referrer: String? {
        ReferrerPolicy.referrer(for: url, from: pageURL)
    }

    /// The capture for a fetched video. `file` is one the application itself wrote:
    /// a request never names a file.
    package func capture(file: URL) -> Capture {
        Capture(content: .file(file), sourceURL: url, pageURL: pageURL, pageTitle: pageTitle)
    }

    /// The capture for a fetched image's bytes.
    package func capture(data: Data, typeIdentifier: String) -> Capture {
        Capture(
            content: .image(data, typeIdentifier: typeIdentifier),
            sourceURL: url,
            pageURL: pageURL,
            pageTitle: pageTitle
        )
    }

    /// The capture stored when the image or video cannot be fetched: a link to it.
    package var fallback: Capture {
        Capture(content: .link(url), pageURL: pageURL, pageTitle: pageTitle)
    }
}

/// An external reaction given or taken back, as a request reports it, once validated.
package struct ExternalReactionEvent: Sendable, Equatable {
    package let externalReaction: ExternalReaction
    package let subject: ExternalReaction.Subject
    /// What the subject is called.
    package let title: String?
    /// The page the reaction was given on, when that is not the subject's own page.
    package let pageURL: URL?
    package let pageTitle: String?
    /// The pictures and videos of the subject to keep copies of, each on the host the
    /// site serves it from, to be fetched as if from the subject's own page.
    package let media: [BrowserMediaDownload]
    /// The words of the subject, kept where no picture or video of it could be had.
    package let words: String?

    package init(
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
package enum BrowserCapturePlan: Sendable, Equatable {
    case capture(Capture)
    case download(BrowserMediaDownload)
}

/// A validated browser request ready for execution by the native messaging host.
package enum ValidatedBrowserRequest: Sendable, Equatable {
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
