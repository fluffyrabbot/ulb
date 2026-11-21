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

    /// What an address names, when that is something this reaction is given to; nil for
    /// any other address.
    public func subject(at address: URL) -> Subject? {
        guard let scheme = address.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = address.host()?.lowercased()
        else { return nil }
        let parts = address.pathComponents.filter { $0 != "/" }
        switch site {
        case .x: return Self.postOnX(host: host, parts: parts)
        case .youTube: return Self.videoOnYouTube(host: host, parts: parts, address: address)
        case .reddit: return Self.postOnReddit(host: host, parts: parts)
        case .gitHub: return Self.repositoryOnGitHub(host: host, parts: parts)
        case .bluesky: return Self.postOnBluesky(host: host, parts: parts)
        case .pinterest: return Self.pinOnPinterest(host: host, parts: parts)
        }
    }

    /// The address of a picture or video of what this was given to, when the address is
    /// on the host the site serves that from; nil for any other. The record keeps a copy
    /// fetched from there and from nowhere else.
    ///
    /// A video on YouTube or Bluesky, and one on Reddit, is streamed in pieces, and is
    /// no file to fetch; a repository on GitHub has no picture to keep.
    public func copy(of media: BrowserMedia, at address: URL) -> URL? {
        guard address.scheme?.lowercased() == "https", let host = address.host()?.lowercased() else { return nil }
        let path = address.path()
        let isKept = switch (site, media) {
        case (.x, .image): host == "pbs.twimg.com" && path.hasPrefix("/media/")
        case (.x, .video): host == "video.twimg.com"
        case (.bluesky, .image): host == "cdn.bsky.app" && path.hasPrefix("/img/")
        case (.reddit, .image): host == "i.redd.it"
        case (.pinterest, .image): host == "i.pinimg.com"
        case (.youTube, _), (.gitHub, _), (.bluesky, .video), (.reddit, .video), (.pinterest, .video): false
        }
        return isKept ? address : nil
    }

    /// A host without one of the prefixes some of a site's addresses lead with.
    private static func host(_ host: String, without prefixes: [String]) -> String {
        for prefix in prefixes where host.hasPrefix(prefix) {
            return String(host.dropFirst(prefix.count))
        }
        return host
    }

    private static func isWord(_ text: String, of count: ClosedRange<Int>, also allowed: Set<Character> = []) -> Bool {
        count.contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || allowed.contains($0)) }
    }

    // MARK: X

    /// The post an address on X names. An address names a post as `/author/status/number`,
    /// with anything after the number naming a part of it, such as one of its pictures;
    /// `/i/web/status/number` names a post without its author.
    static func postOnX(host: String, parts: [String]) -> Subject? {
        guard ["x.com", "twitter.com"].contains(self.host(host, without: ["www.", "mobile."])) else { return nil }
        var parts = parts
        if parts.count >= 2, parts[0] == "i", parts[1] == "web" { parts.remove(at: 1) }
        guard parts.count >= 3, parts[1] == "status" else { return nil }
        let author = parts[0]
        let number = parts[2]
        guard isWord(author, of: 1...15, also: ["_"]),
              (1...20).contains(number.count),
              number.allSatisfy({ $0.isASCII && $0.isNumber }),
              let canonical = URL(string: "https://x.com/\(author)/status/\(number)")
        else { return nil }
        return Subject(address: canonical, key: number)
    }

    // MARK: YouTube

    /// The video an address on YouTube names: `/watch?v=identifier`, the short forms
    /// `/shorts/`, `/live/` and `/embed/` with the identifier after them, and
    /// `youtu.be/identifier`. A video is the same one however it is shown.
    static func videoOnYouTube(host: String, parts: [String], address: URL) -> Subject? {
        let host = self.host(host, without: ["www.", "m.", "music."])
        let identifier: String?
        switch host {
        case "youtu.be":
            identifier = parts.first
        case "youtube.com", "youtube-nocookie.com":
            if parts.first == "watch" {
                identifier = URLComponents(url: address, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "v" }?.value
            } else if parts.count >= 2, ["shorts", "live", "embed"].contains(parts[0]) {
                identifier = parts[1]
            } else {
                identifier = nil
            }
        default:
            identifier = nil
        }
        guard let identifier, isWord(identifier, of: 6...20, also: ["_", "-"]),
              let canonical = URL(string: "https://www.youtube.com/watch?v=\(identifier)")
        else { return nil }
        return Subject(address: canonical, key: identifier)
    }

    // MARK: Reddit

    /// The post an address on Reddit names: `/r/community/comments/identifier`, with the
    /// words of its title after it and, after those, a comment under it, which is still
    /// that post; the same under `/user/name/`; `/comments/identifier` alone; and
    /// `redd.it/identifier`. The words of the title are kept, since they say what it is.
    static func postOnReddit(host: String, parts: [String]) -> Subject? {
        let host = self.host(host, without: ["www.", "old.", "new.", "np.", "sh."])
        var place: [String] = []
        var rest = parts[...]
        if host == "redd.it" {
            rest = (["comments"] + parts.prefix(1))[...]
        } else if host == "reddit.com" {
            if rest.count >= 2, ["r", "user", "u"].contains(rest[rest.startIndex]) {
                let kind = rest[rest.startIndex] == "r" ? "r" : "user"
                let name = rest[rest.startIndex + 1]
                guard isWord(name, of: 1...40, also: ["_", "-"]) else { return nil }
                place = [kind, name]
                rest = rest.dropFirst(2)
            }
        } else {
            return nil
        }
        guard rest.count >= 2, rest[rest.startIndex] == "comments" else { return nil }
        let identifier = rest[rest.startIndex + 1].lowercased()
        guard isWord(identifier, of: 1...12) else { return nil }
        var path = place + ["comments", identifier]
        if rest.count >= 3 {
            let words = rest[rest.startIndex + 2]
            if isWord(words, of: 1...120, also: ["_", "-"]) { path.append(words) }
        }
        guard let canonical = URL(string: "https://www.reddit.com/\(path.joined(separator: "/"))/") else { return nil }
        return Subject(address: canonical, key: identifier)
    }

    // MARK: GitHub

    /// The first parts of GitHub's own addresses, which no account is named by.
    private static let pagesOfGitHub: Set<String> = [
        "about", "account", "apps", "codespaces", "collections", "contact", "copilot", "customer-stories",
        "dashboard", "discussions", "enterprise", "events", "explore", "features", "issues", "join", "login",
        "logout", "marketplace", "new", "notifications", "organizations", "orgs", "pricing", "pulls", "readme",
        "search", "security", "sessions", "settings", "signup", "site", "sponsors", "stars", "team", "topics",
        "trending", "users", "watching",
    ]

    /// The repository an address on GitHub names: `/owner/name`, with anything after it
    /// naming a part of it. Names are told apart without regard to case, as GitHub does.
    static func repositoryOnGitHub(host: String, parts: [String]) -> Subject? {
        guard self.host(host, without: ["www."]) == "github.com", parts.count >= 2 else { return nil }
        let owner = parts[0]
        var name = parts[1]
        if name.hasSuffix(".git") { name.removeLast(4) }
        guard isWord(owner, of: 1...39, also: ["-"]), !pagesOfGitHub.contains(owner.lowercased()),
              isWord(name, of: 1...100, also: ["-", "_", "."]), name != ".", name != "..",
              let canonical = URL(string: "https://github.com/\(owner)/\(name)")
        else { return nil }
        return Subject(address: canonical, key: "\(owner)/\(name)".lowercased())
    }

    // MARK: Bluesky

    /// The post an address on Bluesky names: `/profile/author/post/key`, with anything
    /// after the key naming a list about it. The author is a handle or, where the
    /// address was written to outlast a change of handle, an identifier (`did:…`).
    static func postOnBluesky(host: String, parts: [String]) -> Subject? {
        guard host == "bsky.app", parts.count >= 4, parts[0] == "profile", parts[2] == "post" else { return nil }
        let author = parts[1]
        let key = parts[3]
        guard isWord(author, of: 1...253, also: [".", "-", ":"]), isWord(key, of: 1...64),
              let canonical = URL(string: "https://bsky.app/profile/\(author)/post/\(key)")
        else { return nil }
        return Subject(address: canonical, key: "\(author.lowercased())/\(key)")
    }

    // MARK: Pinterest

    /// What Pinterest's hosts end with after `pinterest.`: it serves each country from a
    /// host of its own.
    private static let endingsOfPinterest: Set<String> = [
        "com", "co.uk", "ca", "de", "fr", "es", "it", "jp", "com.au", "com.mx", "pt", "se", "ch", "at", "dk", "nz",
        "ie", "ph", "cl", "co.kr", "nl", "be",
    ]

    /// The pin an address on Pinterest names: `/pin/number`, where the number may come
    /// after words about the pin and two hyphens.
    static func pinOnPinterest(host: String, parts: [String]) -> Subject? {
        var labels = host.split(separator: ".").map(String.init)
        guard let position = labels.firstIndex(of: "pinterest"), position <= 1 else { return nil }
        labels.removeFirst(position + 1)
        guard endingsOfPinterest.contains(labels.joined(separator: ".")), parts.count >= 2, parts[0] == "pin" else { return nil }
        let number = parts[1].components(separatedBy: "--").last ?? parts[1]
        guard isWord(number, of: 1...64, also: ["_", "-"]),
              let canonical = URL(string: "https://www.pinterest.com/pin/\(number)/")
        else { return nil }
        return Subject(address: canonical, key: number)
    }
}

extension ItemStore {
    /// The reaction an external reaction is filed under, or nil while the store has none.
    public func reaction(holding external: ExternalReaction) -> Reaction? {
        reactions().first { $0.externalIdentifier == external.rawValue }
    }

    /// Makes the reaction an external reaction is filed under and returns it, or the one
    /// another process made meanwhile.
    ///
    /// The folder is made whole under `.incoming`, its record in it, and then moved into
    /// the root in one step, so no reader ever takes it for a reaction of the button. A
    /// browser starts a host for each request and two likes may come together, so one
    /// process at a time does this, as for making a store ready.
    func makeReaction(holding external: ExternalReaction) throws -> Reaction {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        return try withPreparationLock {
            let current = reactions()
            if let existing = current.first(where: { $0.externalIdentifier == external.rawValue }) { return existing }
            var identifier = external.rawValue
            var number = 2
            while current.contains(where: { $0.id == identifier }) {
                identifier = "\(external.rawValue)-\(number)"
                number += 1
            }
            let staging = incomingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            defer { try? fileManager.removeItem(at: staging) }
            // A title a person already gave a folder is left to that folder.
            for number in 1...100 {
                let title = number == 1 ? external.title : "\(external.title) \(number)"
                guard !current.contains(where: { Reaction.isSameTitle($0.title, title) }) else { continue }
                let reaction = Reaction(
                    id: identifier, emoji: external.emoji, title: title, icon: external.icon,
                    externalIdentifier: external.rawValue
                )
                let made = staging.appending(path: reaction.folderName, directoryHint: .isDirectory)
                try fileManager.createDirectory(at: made, withIntermediateDirectories: true)
                try writeRecord(of: reaction, in: made)
                do {
                    try fileManager.renameWithoutReplacing(made, to: folder(of: reaction))
                    return reaction
                } catch let error as POSIXError where error.code == .EEXIST {
                    try? fileManager.removeItem(at: made)
                    // A process that went on without the lock may have made it meanwhile:
                    // that folder is the one, and a second would be a reaction of the button.
                    if let existing = self.reaction(holding: external) { return existing }
                }
            }
            throw StoreError.nameTaken(external.title)
        }
    }

    /// Records that an external reaction was given, and returns the new items: none when
    /// the record already holds that subject, which is left as it is.
    ///
    /// The record is the copies of the subject that were had, each an item titled as the
    /// subject is, whose page is the subject's own, by which the record is found again.
    /// Without a copy it is a link to the subject, with the page it was given on.
    @discardableResult
    public func record(
        _ external: ExternalReaction,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        copies: [ExternalReaction.Copy] = [],
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> [Item] {
        let reaction = try reaction(holding: external) ?? makeReaction(holding: external)
        guard files(under: reaction, recording: subject, of: external).isEmpty else { return [] }
        let captures = copies.isEmpty
            ? [Capture(content: .link(subject.address), title: title, pageURL: pageURL, pageTitle: pageTitle)]
            : copies.map { $0.capture(of: subject, titled: title) }
        return try captures.map { capture in
            try save(
                capture, reaction: reaction, method: .externalReaction, externalReaction: external, application: application, date: date
            )
        }
    }

    /// Whether the record of an external reaction already holds a subject.
    public func isOnRecord(_ subject: ExternalReaction.Subject, of external: ExternalReaction) -> Bool {
        guard let reaction = reaction(holding: external) else { return false }
        return !files(under: reaction, recording: subject, of: external).isEmpty
    }

    /// Withdraws the record of an external reaction that was taken back: moves every
    /// record of its subject, among those filed under the external reaction, to the
    /// Trash. One moved to another reaction since is a save of the person's own and
    /// stays. Returns how many were moved.
    @discardableResult
    public func withdraw(_ external: ExternalReaction, from subject: ExternalReaction.Subject) throws -> Int {
        guard let reaction = reaction(holding: external) else { return 0 }
        let files = files(under: reaction, recording: subject, of: external)
        for file in files {
            _ = try moveToTrash(file)
        }
        return files.count
    }

    /// The files in a reaction's folder that are the record of a subject: the link files
    /// that link to it, in whatever form each writes its address, and the copies this
    /// external reaction recorded of it, whose page is the subject's.
    func files(under reaction: Reaction, recording subject: ExternalReaction.Subject, of external: ExternalReaction) -> [URL] {
        itemFiles(of: reaction).filter { file in
            if let link = LinkFile.url(in: file) { return external.subject(at: link)?.key == subject.key }
            guard let record = ExtendedAttribute.value(Self.recordAttributeName, of: file)
                      .flatMap({ try? Self.decoder.decode(Record.self, from: $0) }),
                  record.provenance.externalReaction == external.rawValue,
                  let page = record.provenance.pageURL
            else { return false }
            return external.subject(at: page)?.key == subject.key
        }
    }
}

extension ExternalReaction {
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
