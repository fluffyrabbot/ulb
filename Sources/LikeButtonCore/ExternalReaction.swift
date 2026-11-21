import Foundation

/// A reaction a person gives outside this application, with a site's own control: a
/// like on X, a bookmark on X. Unless the person has turned its record off in the
/// application, the browser extension reports each one, and it is recorded as a link
/// to what was reacted to, with when it was given and on which page.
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

    /// A site reactions are given on.
    public enum Site: String, CaseIterable, Sendable {
        case x

        /// What the site is called.
        public var name: String {
            switch self {
            case .x: "X"
            }
        }
    }

    /// What a person does on a site to react: its control's own word for it.
    public enum Gesture: String, CaseIterable, Sendable {
        case like, bookmark

        /// What a site's reactions of this kind are called together, where their record
        /// is turned on or off under the site's name.
        public var recordTitle: String {
            switch self {
            case .like: "Likes"
            case .bookmark: "Bookmarks"
            }
        }

        /// What has been done to a thing reacted to this way.
        var givenTitle: String {
            switch self {
            case .like: "Liked"
            case .bookmark: "Bookmarked"
            }
        }
    }

    /// The site the reaction is given on. With the gesture it names the reaction, and
    /// the identifier is the two joined: `x-like`.
    public var site: Site {
        switch self {
        case .likeOnX, .bookmarkOnX: .x
        }
    }

    public var gesture: Gesture {
        switch self {
        case .likeOnX: .like
        case .bookmarkOnX: .bookmark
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

    public var icon: ReactionIcon {
        switch self {
        case .likeOnX: ReactionIcon(name: "brand-x", tint: .gray)
        case .bookmarkOnX: ReactionIcon(name: "bookmarks", tint: .gray)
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
        switch site {
        case .x: Self.postOnX(at: address)
        }
    }

    /// The hosts X serves posts from, without the `www.` or `mobile.` some addresses lead with.
    private static let hostsOfX: Set<String> = ["x.com", "twitter.com"]

    /// The post an address on X names. An address names a post as `/author/status/number`,
    /// with anything after the number naming a part of it, such as one of its pictures;
    /// `/i/web/status/number` names a post without its author.
    static func postOnX(at address: URL) -> Subject? {
        guard let scheme = address.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = address.host()?.lowercased()
        else { return nil }
        for prefix in ["www.", "mobile."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
        }
        guard hostsOfX.contains(host) else { return nil }
        var parts = address.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, parts[0] == "i", parts[1] == "web" { parts.remove(at: 1) }
        guard parts.count >= 3, parts[1] == "status" else { return nil }
        let author = parts[0]
        let number = parts[2]
        guard (1...15).contains(author.count),
              author.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              (1...20).contains(number.count),
              number.allSatisfy({ $0.isASCII && $0.isNumber }),
              let canonical = URL(string: "https://x.com/\(author)/status/\(number)")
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

    /// Records that an external reaction was given: files a link to its subject, titled
    /// as given, with the page it was given on. Returns the new item, or nil when the
    /// record already holds a link to that subject, which is left as it is.
    @discardableResult
    public func record(
        _ external: ExternalReaction,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item? {
        let reaction = try reaction(holding: external) ?? makeReaction(holding: external)
        guard files(under: reaction, linkingTo: subject, of: external).isEmpty else { return nil }
        let capture = Capture(content: .link(subject.address), title: title, pageURL: pageURL, pageTitle: pageTitle)
        return try save(
            capture, reaction: reaction, method: .externalReaction, externalReaction: external, application: application, date: date
        )
    }

    /// Withdraws the record of an external reaction that was taken back: moves every
    /// link to its subject, among those filed under the external reaction, to the Trash.
    /// A link moved to another reaction since is a save of the person's own and stays.
    /// Returns how many were moved.
    @discardableResult
    public func withdraw(_ external: ExternalReaction, from subject: ExternalReaction.Subject) throws -> Int {
        guard let reaction = reaction(holding: external) else { return 0 }
        let files = files(under: reaction, linkingTo: subject, of: external)
        for file in files {
            _ = try moveToTrash(file)
        }
        return files.count
    }

    /// The link files in a reaction's folder that link to a subject, in whatever form
    /// each writes its address.
    func files(under reaction: Reaction, linkingTo subject: ExternalReaction.Subject, of external: ExternalReaction) -> [URL] {
        itemFiles(of: reaction).filter { file in
            LinkFile.url(in: file).flatMap { external.subject(at: $0) }?.key == subject.key
        }
    }
}
