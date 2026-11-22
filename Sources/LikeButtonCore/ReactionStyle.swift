import Foundation

/// What a set of reactions says of the person who chose it: a name for the kind of
/// button it is, and a few sentences of what it holds. It is made from the set alone,
/// so it is the same wherever the set is told, and changes when the button does.
public struct ReactionStyle: Equatable, Sendable {
    /// The name of the kind of button, for example "The Connoisseur".
    public let title: String
    /// What the button holds, a sentence to a line.
    public let lines: [String]

    public init(of set: ReactionSet) {
        var counts: [ReactionMeaning: Int] = [:]
        for entry in set.entries { counts[entry.meaning, default: 0] += 1 }
        func count(_ meaning: ReactionMeaning) -> Int { counts[meaning] ?? 0 }
        title = Self.title(entryCount: set.entries.count, customCount: set.customCount, count: count)
        lines = Self.lines(entryCount: set.entries.count, customCount: set.customCount, count: count)
    }

    /// The first of these that holds names the button. A meaning names it when more
    /// than half of the registry's entries on it have that meaning.
    private static func title(entryCount: Int, customCount: Int, count: (ReactionMeaning) -> Int) -> String {
        if entryCount == 0 { return customCount == 0 ? "The Blank Slate" : "The Original" }
        if customCount > entryCount { return "The Original" }
        let named: [(ReactionMeaning, String)] = [
            (.animal, "The Zookeeper"), (.astrology, "The Stargazer"), (.topic, "The Collector"),
            (.purpose, "The Planner"), (.verdict, "The Skeptic"), (.feeling, "The Open Book"),
        ]
        for (meaning, title) in named where count(meaning) * 2 > entryCount { return title }
        let approval = count(.approval)
        let disapproval = count(.disapproval)
        if disapproval > approval { return "The Critic" }
        if entryCount + customCount <= 2 { return "The Minimalist" }
        if approval >= 4 { return "The Connoisseur" }
        if approval >= 1, disapproval == 0 { return "The Enthusiast" }
        if approval >= 1 { return "The Judge" }
        return "The Generalist"
    }

    private static func lines(entryCount: Int, customCount: Int, count: (ReactionMeaning) -> Int) -> [String] {
        var lines: [String] = []
        if entryCount > 0 {
            let approval = count(.approval)
            let disapproval = count(.disapproval)
            let ways = approval == 1 ? "1 way" : "\(approval) ways"
            switch (approval > 0, disapproval > 0) {
            case (true, true): lines.append("\(ways) to say yes, \(disapproval) to say no.")
            case (true, false): lines.append("\(ways) to say yes and none to say no.")
            case (false, true): lines.append("No way to say yes, \(disapproval) to say no.")
            case (false, false): lines.append("No way to say yes or no.")
            }
            let others: [(ReactionMeaning, String, String)] = [
                (.feeling, "feeling", "feelings"), (.purpose, "purpose", "purposes"), (.verdict, "verdict", "verdicts"),
                (.topic, "topic", "topics"), (.animal, "animal", "animals"), (.astrology, "from astrology", "from astrology"),
            ]
            let parts = others.compactMap { meaning, one, many -> String? in
                let number = count(meaning)
                return number == 0 ? nil : "\(number) \(number == 1 ? one : many)"
            }
            if !parts.isEmpty { lines.append("Also \(list(parts)).") }
        }
        if customCount > 0 { lines.append("Plus \(customCount) made by hand.") }
        return lines
    }

    /// Parts as a sentence lists them: "A", "A and B", "A, B and C".
    private static func list(_ parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
    }
}

extension ReactionSet {
    /// The address of the web page that draws a set from its code, or nil while the
    /// page is not published. Until it is, no address of a set is offered.
    public static let publishedPageAddress: URL? = nil

    /// What comes before a set's code in the part of an address after `#`.
    static let addressFragmentPrefix = "set="

    /// The address a set is told by: the page's, with the set's code after `#`. That
    /// part of an address is not sent to the page's server, so the set is drawn by
    /// the reader's own browser and told to nobody else.
    public func address(onPageAt page: URL) -> URL {
        guard var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page }
        components.fragment = Self.addressFragmentPrefix + code
        return components.url ?? page
    }

    /// The set an address tells, or nil when it tells none.
    public init?(address: URL) {
        guard let fragment = URLComponents(url: address, resolvingAgainstBaseURL: false)?.fragment,
              fragment.hasPrefix(Self.addressFragmentPrefix)
        else { return nil }
        self.init(code: String(fragment.dropFirst(Self.addressFragmentPrefix.count)))
    }

    // MARK: - Offering a set to the application

    /// The scheme of the addresses the application answers. A page offers a set to
    /// the application by a link to such an address.
    public static let applicationScheme = "universal-like-button"
    /// What an address of the application that offers a set has for its host.
    static let applicationAddressHost = "set"

    /// The address that has the application offer this set to the person:
    /// `universal-like-button://set/1.0.1.2.3.4.5` for the standard set.
    public var applicationAddress: String {
        "\(Self.applicationScheme)://\(Self.applicationAddressHost)/\(code)"
    }

    /// The set an address of the application offers, or nil when it offers none.
    public init?(applicationAddress: URL) {
        guard let components = URLComponents(url: applicationAddress, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == Self.applicationScheme,
              components.host == Self.applicationAddressHost,
              components.path.hasPrefix("/")
        else { return nil }
        self.init(code: String(components.path.dropFirst()))
    }

    /// The longest text a set is looked for in, in characters: a code at its longest
    /// and an address before it.
    static let maximumTextLength = maximumCodeLength + 1024

    /// The set that text a person copied tells: a code by itself, the page's address
    /// with a code after `#`, or an address of the application. The space around it
    /// is left out. Nil when the text tells no set.
    public init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Self.maximumTextLength else { return nil }
        if let set = ReactionSet(code: text) {
            self = set
        } else if let address = URL(string: text), let set = ReactionSet(applicationAddress: address) ?? ReactionSet(address: address) {
            self = set
        } else {
            return nil
        }
    }
}
