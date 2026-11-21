import Foundation

extension ExternalReaction {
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
