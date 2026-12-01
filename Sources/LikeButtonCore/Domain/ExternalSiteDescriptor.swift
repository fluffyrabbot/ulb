// SPDX-License-Identifier: MIT

import Foundation

/// Declarative site specification governing subject canonicalization, copy CDN hosts, and word retention.
public struct ExternalSiteDescriptor: Sendable {
    public struct MediaRule: Sendable, Equatable {
        public let media: BrowserMedia
        public let host: String
        public let pathPrefix: String?

        public init(media: BrowserMedia, host: String, pathPrefix: String? = nil) {
            self.media = media
            self.host = host
            self.pathPrefix = pathPrefix
        }

        func matches(media: BrowserMedia, host: String, path: String) -> Bool {
            guard self.media == media, self.host == host else { return false }
            if let pathPrefix { return path.hasPrefix(pathPrefix) }
            return true
        }
    }

    public let site: ExternalReaction.Site
    public let name: String
    public let keepsWords: Bool
    public let mediaRules: [MediaRule]
    let parseSubject: @Sendable (String, [String], URL) -> ExternalReaction.Subject?

    private static let bySite: [ExternalReaction.Site: ExternalSiteDescriptor] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.site, $0) }
    )

    public static func descriptor(for site: ExternalReaction.Site) -> ExternalSiteDescriptor {
        bySite[site]!
    }

    /// What Pinterest's hosts end with after `pinterest.`: it serves each country from a
    /// host of its own.
    static let endingsOfPinterest: Set<String> = [
        "com", "co.uk", "ca", "de", "fr", "es", "it", "jp", "com.au", "com.mx", "pt", "se", "ch", "at", "dk", "nz",
        "ie", "ph", "cl", "co.kr", "nl", "be",
    ]

    /// The first parts of GitHub's own addresses, which no account is named by.
    private static let pagesOfGitHub: Set<String> = [
        "about", "account", "apps", "codespaces", "collections", "contact", "copilot", "customer-stories",
        "dashboard", "discussions", "enterprise", "events", "explore", "features", "issues", "join", "login",
        "logout", "marketplace", "new", "notifications", "organizations", "orgs", "pricing", "pulls", "readme",
        "search", "security", "sessions", "settings", "signup", "site", "sponsors", "stars", "team", "topics",
        "trending", "users", "watching",
    ]

    public static let all: [ExternalSiteDescriptor] = [
        ExternalSiteDescriptor(
            site: .x,
            name: "X",
            keepsWords: true,
            mediaRules: [
                MediaRule(media: .image, host: "pbs.twimg.com", pathPrefix: "/media/"),
                MediaRule(media: .video, host: "video.twimg.com"),
            ],
            parseSubject: { host, parts, _ in postOnX(host: host, parts: parts) }
        ),
        ExternalSiteDescriptor(
            site: .youTube,
            name: "YouTube",
            keepsWords: false,
            mediaRules: [],
            parseSubject: { host, parts, address in videoOnYouTube(host: host, parts: parts, address: address) }
        ),
        ExternalSiteDescriptor(
            site: .reddit,
            name: "Reddit",
            keepsWords: true,
            mediaRules: [
                MediaRule(media: .image, host: "i.redd.it"),
            ],
            parseSubject: { host, parts, _ in postOnReddit(host: host, parts: parts) }
        ),
        ExternalSiteDescriptor(
            site: .gitHub,
            name: "GitHub",
            keepsWords: false,
            mediaRules: [],
            parseSubject: { host, parts, _ in repositoryOnGitHub(host: host, parts: parts) }
        ),
        ExternalSiteDescriptor(
            site: .bluesky,
            name: "Bluesky",
            keepsWords: true,
            mediaRules: [
                MediaRule(media: .image, host: "cdn.bsky.app", pathPrefix: "/img/"),
            ],
            parseSubject: { host, parts, _ in postOnBluesky(host: host, parts: parts) }
        ),
        ExternalSiteDescriptor(
            site: .pinterest,
            name: "Pinterest",
            keepsWords: false,
            mediaRules: [
                MediaRule(media: .image, host: "i.pinimg.com"),
            ],
            parseSubject: { host, parts, _ in pinOnPinterest(host: host, parts: parts) }
        ),
        ExternalSiteDescriptor(
            site: .discord,
            name: "Discord",
            keepsWords: true,
            mediaRules: [
                MediaRule(media: .image, host: "cdn.discordapp.com", pathPrefix: "/attachments/"),
                MediaRule(media: .video, host: "cdn.discordapp.com", pathPrefix: "/attachments/"),
                MediaRule(media: .image, host: "media.discordapp.net", pathPrefix: "/attachments/"),
                MediaRule(media: .video, host: "media.discordapp.net", pathPrefix: "/attachments/"),
            ],
            parseSubject: { _, _, address in DiscordAddress.message(from: address)?.subject }
        ),
    ]

    private static func isWord(_ text: String, of count: ClosedRange<Int>, also allowed: Set<Character> = []) -> Bool {
        count.contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || allowed.contains($0)) }
    }

    // MARK: Site Subject Parsers

    static func postOnX(host: String, parts: [String]) -> ExternalReaction.Subject? {
        guard ["x.com", "twitter.com"].contains(WebURL.host(host, withoutPrefixes: ["www.", "mobile."])) else { return nil }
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
        return ExternalReaction.Subject(address: canonical, key: number)
    }

    static func videoOnYouTube(host: String, parts: [String], address: URL) -> ExternalReaction.Subject? {
        let host = WebURL.host(host, withoutPrefixes: ["www.", "m.", "music."])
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
        return ExternalReaction.Subject(address: canonical, key: identifier)
    }

    static func postOnReddit(host: String, parts: [String]) -> ExternalReaction.Subject? {
        let host = WebURL.host(host, withoutPrefixes: ["www.", "old.", "new.", "np.", "sh."])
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
        return ExternalReaction.Subject(address: canonical, key: identifier)
    }

    static func repositoryOnGitHub(host: String, parts: [String]) -> ExternalReaction.Subject? {
        guard WebURL.normalizeSiteHost(host) == "github.com", parts.count >= 2 else { return nil }
        let owner = parts[0]
        var name = parts[1]
        if name.hasSuffix(".git") { name.removeLast(4) }
        guard isWord(owner, of: 1...39, also: ["-"]), !pagesOfGitHub.contains(owner.lowercased()),
              isWord(name, of: 1...100, also: ["-", "_", "."]), name != ".", name != "..",
              let canonical = URL(string: "https://github.com/\(owner)/\(name)")
        else { return nil }
        return ExternalReaction.Subject(address: canonical, key: "\(owner)/\(name)".lowercased())
    }

    static func postOnBluesky(host: String, parts: [String]) -> ExternalReaction.Subject? {
        guard host == "bsky.app", parts.count >= 4, parts[0] == "profile", parts[2] == "post" else { return nil }
        let author = parts[1]
        let key = parts[3]
        guard isWord(author, of: 1...253, also: [".", "-", ":"]), isWord(key, of: 1...64),
              let canonical = URL(string: "https://bsky.app/profile/\(author)/post/\(key)")
        else { return nil }
        let repository = if author.prefix(4).lowercased() == "did:" {
            "did:" + author.dropFirst(4)
        } else {
            author.lowercased()
        }
        return ExternalReaction.Subject(address: canonical, key: "\(repository)/\(key)")
    }

    static func pinOnPinterest(host: String, parts: [String]) -> ExternalReaction.Subject? {
        var labels = host.split(separator: ".").map(String.init)
        guard let position = labels.firstIndex(of: "pinterest"), position <= 1 else { return nil }
        labels.removeFirst(position + 1)
        guard endingsOfPinterest.contains(labels.joined(separator: ".")), parts.count >= 2, parts[0] == "pin" else { return nil }
        let number = parts[1].components(separatedBy: "--").last ?? parts[1]
        guard isWord(number, of: 1...64, also: ["_", "-"]),
              let canonical = URL(string: "https://www.pinterest.com/pin/\(number)/")
        else { return nil }
        return ExternalReaction.Subject(address: canonical, key: number)
    }
}

extension ExternalReaction {
    /// What an address names, when that is something this reaction is given to; nil for
    /// any other address.
    public func subject(at address: URL) -> Subject? {
        guard let web = WebURL(address) else { return nil }
        let parts = address.pathComponents.filter { $0 != "/" }
        return ExternalSiteDescriptor.descriptor(for: site).parseSubject(web.host, parts, address)
    }

    /// The address of a picture or video of what this was given to, when the address is
    /// on the host the site serves that from; nil for any other.
    public func copy(of media: BrowserMedia, at address: URL) -> URL? {
        guard let web = WebURL(address), web.scheme == "https" else { return nil }
        let path = address.path()
        let rules = ExternalSiteDescriptor.descriptor(for: site).mediaRules
        return rules.contains { $0.matches(media: media, host: web.host, path: path) } ? address : nil
    }
}
