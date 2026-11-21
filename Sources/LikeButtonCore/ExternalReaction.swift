import Foundation

/// A reaction a person gives outside this application, with a site's own control: a
/// like on X, an upvote on Reddit, a star on GitHub. Unless the person has turned its
/// record off in the application, the browser extension reports each one, and it is
/// recorded as copies of what was reacted to, when copies can be had (see
/// `ExternalReaction.Copy`), or as a link to it, with when it was given.
///
/// Each is one gesture on one site, and is recorded apart from every other: a like is
/// not a bookmark, and neither is the same thing on another site. Each is filed under
/// a reaction of its own (see `Reaction.externalIdentifier`), which the button does
/// not hold and nothing is saved under by hand. Taking the reaction back on the site
/// withdraws the record.
public enum ExternalReaction: String, CaseIterable, Sendable {
    /// A like given to a post on X.
    case likeOnX = "x-like"
    /// A bookmark put on a post on X.
    case bookmarkOnX = "x-bookmark"
    /// A like given to a video on YouTube.
    case likeOnYouTube = "youtube-like"
    /// An upvote given to a post on Reddit.
    case upvoteOnReddit = "reddit-upvote"
    /// A post on Reddit saved to the person's own list there.
    case saveOnReddit = "reddit-save"
    /// A star given to a repository on GitHub.
    case starOnGitHub = "github-star"
    /// A like given to a post on Bluesky.
    case likeOnBluesky = "bluesky-like"
    /// A post on Bluesky put among the person's saved posts there.
    case saveOnBluesky = "bluesky-save"
    /// A pin on Pinterest saved to one of the person's boards there.
    case saveOnPinterest = "pinterest-save"

    /// A site reactions are given on.
    public enum Site: String, CaseIterable, Sendable {
        case x
        case youTube = "youtube"
        case reddit
        case gitHub = "github"
        case bluesky
        case pinterest

        /// What the site is called.
        public var name: String {
            switch self {
            case .x: "X"
            case .youTube: "YouTube"
            case .reddit: "Reddit"
            case .gitHub: "GitHub"
            case .bluesky: "Bluesky"
            case .pinterest: "Pinterest"
            }
        }
    }

    /// What a person does on a site to react: its control's own word for it.
    public enum Gesture: String, CaseIterable, Sendable {
        case like, bookmark, upvote, save, star

        /// What a site's reactions of this kind are called together, where their record
        /// is turned on or off under the site's name.
        public var recordTitle: String {
            switch self {
            case .like: "Likes"
            case .bookmark: "Bookmarks"
            case .upvote: "Upvotes"
            case .save: "Saves"
            case .star: "Stars"
            }
        }

        /// What has been done to a thing reacted to this way.
        var givenTitle: String {
            switch self {
            case .like: "Liked"
            case .bookmark: "Bookmarked"
            case .upvote: "Upvoted"
            case .save: "Saved"
            case .star: "Starred"
            }
        }
    }

    /// The site the reaction is given on. With the gesture it names the reaction, and
    /// the identifier is the two joined: `x-like`.
    public var site: Site {
        switch self {
        case .likeOnX, .bookmarkOnX: .x
        case .likeOnYouTube: .youTube
        case .upvoteOnReddit, .saveOnReddit: .reddit
        case .starOnGitHub: .gitHub
        case .likeOnBluesky, .saveOnBluesky: .bluesky
        case .saveOnPinterest: .pinterest
        }
    }

    public var gesture: Gesture {
        switch self {
        case .likeOnX, .likeOnYouTube, .likeOnBluesky: .like
        case .bookmarkOnX: .bookmark
        case .upvoteOnReddit: .upvote
        case .saveOnReddit, .saveOnBluesky, .saveOnPinterest: .save
        case .starOnGitHub: .star
        }
    }

    /// The external reactions given on a site, in the order their switches are in.
    public static func reactions(on site: Site) -> [ExternalReaction] {
        allCases.filter { $0.site == site }
    }

    /// The emoji of the reaction a store first files this under.
    public var emoji: String {
        switch self {
        case .likeOnX: "🤍"
        case .bookmarkOnX: "📑"
        case .likeOnYouTube: "▶️"
        case .upvoteOnReddit: "⬆️"
        case .saveOnReddit: "📥"
        case .starOnGitHub: "🌟"
        case .likeOnBluesky: "🩵"
        case .saveOnBluesky: "🦋"
        case .saveOnPinterest: "📍"
        }
    }

    /// The title of the reaction a store first files this under. A person may rename it.
    public var title: String {
        "\(gesture.givenTitle) on \(site.name)"
    }

    /// What the record of this is called where a person turns it on or off.
    public var recordTitle: String {
        "\(gesture.recordTitle) on \(site.name)"
    }

    /// The mark of the reaction a store first files this under: the site's own mark for
    /// the gesture a site is best known for, and for a second gesture the mark of the
    /// gesture, in the site's colour.
    public var icon: ReactionIcon {
        switch self {
        case .likeOnX: ReactionIcon(name: "brand-x", tint: .gray)
        case .bookmarkOnX: ReactionIcon(name: "bookmarks", tint: .gray)
        case .likeOnYouTube: ReactionIcon(name: "brand-youtube", tint: .red)
        case .upvoteOnReddit: ReactionIcon(name: "brand-reddit", tint: .orange)
        case .saveOnReddit: ReactionIcon(name: "bookmarks", tint: .orange)
        case .starOnGitHub: ReactionIcon(name: "brand-github", tint: .purple)
        case .likeOnBluesky: ReactionIcon(name: "brand-bluesky", tint: .blue)
        case .saveOnBluesky: ReactionIcon(name: "bookmarks", tint: .blue)
        case .saveOnPinterest: ReactionIcon(name: "brand-pinterest", tint: .pink)
        }
    }

    /// The most pictures and videos one record keeps of what it was given to: as many as
    /// X and Bluesky let one post show.
    public static let maximumCopyCount = 4

    /// Whether the record of this keeps the words of what it was given to, where it keeps
    /// no picture or video of it: a post is its words. A video on YouTube, a repository
    /// and a pin are not.
    public var keepsWords: Bool {
        switch site {
        case .x, .reddit, .bluesky: true
        case .youTube, .gitHub, .pinterest: false
        }
    }

    /// Returns `items` less external reaction records that were copied into a non-external reaction.
    ///
    /// A copy keeps the record's millisecond capture date and provenance, so the two match by
    /// external reaction, capture timestamp, and content identity.
    public static func withoutFiledRecords(_ items: [Item], isRecord: (Item) -> Bool) -> [Item] {
        func identity(of item: Item) -> String? {
            guard let external = item.provenance.externalReaction else { return nil }
            let content = switch item.payload {
            case .link(let url): url.absoluteString
            case .text(let text): text
            case .image, .file: item.provenance.sourceURL?.absoluteString ?? ""
            }
            return "\(external)\n\(ItemStore.milliseconds(of: item.captureDate))\n\(content)"
        }
        let filed = Set(items.filter { !isRecord($0) }.compactMap(identity))
        guard !filed.isEmpty else { return items }
        return items.filter { item in !(isRecord(item) && identity(of: item).map(filed.contains) == true) }
    }

    /// What a reaction was given to, as an address names it.
    public struct Subject: Sendable, Equatable {
        /// The address in the one form it is recorded in.
        public let address: URL
        /// What names the subject whatever form its address takes: on X, a post's number.
        public let key: String

        public init(address: URL, key: String) {
            self.address = address
            self.key = key
        }
    }

    /// A copy of what a reaction was given to, which its record keeps so that it outlasts
    /// the site's page: a picture or a video fetched from the site, or the words of a post.
    public enum Copy: Sendable, Equatable {
        /// A picture's bytes, and the address they were fetched from.
        case image(Data, typeIdentifier: String, address: URL)
        /// A video file the application itself wrote, and the address it was fetched from.
        case video(file: URL, address: URL)
        /// The words of a post, as its page shows them.
        case words(String)

        /// The capture that files this: titled as the subject is, on the subject's own page.
        func capture(of subject: Subject, titled title: String?) -> Capture {
            switch self {
            case .image(let data, let typeIdentifier, let address):
                Capture(content: .image(data, typeIdentifier: typeIdentifier), sourceURL: address, title: title, pageURL: subject.address)
            case .video(let file, let address):
                Capture(content: .file(file), sourceURL: address, title: title, pageURL: subject.address)
            case .words(let words):
                Capture(content: .text(words), title: title, pageURL: subject.address)
            }
        }
    }
}
