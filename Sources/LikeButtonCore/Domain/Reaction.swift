import Foundation

/// A colour a reaction's icon is drawn in: one of the system's named colours, so it
/// suits light and dark appearances alike.
public enum ReactionTint: String, Codable, CaseIterable, Hashable, Sendable {
    case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray

    /// The colour as a web colour, for pictures drawn outside the application: the
    /// system colour's light-appearance value.
    public var hexadecimal: String {
        switch self {
        case .red: "#FF3B30"
        case .orange: "#FF9500"
        case .yellow: "#FFCC00"
        case .green: "#34C759"
        case .mint: "#00C7BE"
        case .teal: "#30B0C7"
        case .cyan: "#32ADE6"
        case .blue: "#007AFF"
        case .indigo: "#5856D6"
        case .purple: "#AF52DE"
        case .pink: "#FF2D55"
        case .brown: "#A2845E"
        case .gray: "#8E8E93"
        }
    }
}

/// The Tabler icon a reaction shows when reactions are drawn as icons, and its colour.
public struct ReactionIcon: Codable, Hashable, Sendable {
    /// The icon's name in the Tabler set, for example `heart`.
    public var name: String
    public var tint: ReactionTint

    public init(name: String, tint: ReactionTint) {
        self.name = name
        self.tint = tint
    }

    /// The icon a reaction gets when none was chosen: the picture of its emoji if the
    /// application has one, else an icon matching its emoji, else one matching a word
    /// of its title, else a smiling face.
    public static func suggestion(emoji: String?, title: String) -> ReactionIcon {
        let plain = emoji?.replacingOccurrences(of: "\u{FE0F}", with: "")
        if let plain, let picture = FluentEmojiSet.byEmoji[plain] {
            return ReactionIcon(name: picture.name, tint: byEmoji[plain]?.tint ?? .brown)
        }
        if let plain, let match = byEmoji[plain] { return match }
        let words = title.lowercased().split(whereSeparator: { !$0.isLetter })
        for word in words {
            if let match = byWord[String(word)] { return match }
        }
        return ReactionIcon(name: "mood-smile", tint: .blue)
    }

    /// Emoji, without variation selectors, and the icon drawn for each.
    public static let byEmoji: [String: ReactionIcon] = [
        "👍": .init(name: "thumb-up", tint: .blue),
        "👎": .init(name: "thumb-down", tint: .gray),
        "❤": .init(name: "heart", tint: .red),
        "⭐": .init(name: "star", tint: .yellow),
        "🌟": .init(name: "sparkles", tint: .yellow),
        "🔖": .init(name: "bookmark", tint: .orange),
        "😂": .init(name: "mood-happy", tint: .yellow),
        "😄": .init(name: "mood-happy", tint: .yellow),
        "🙂": .init(name: "mood-smile", tint: .yellow),
        "😢": .init(name: "mood-sad", tint: .blue),
        "😮": .init(name: "mood-surprised", tint: .orange),
        "🔥": .init(name: "flame", tint: .orange),
        "💡": .init(name: "bulb", tint: .yellow),
        "📌": .init(name: "pin", tint: .red),
        "🎉": .init(name: "confetti", tint: .pink),
        "👀": .init(name: "eye", tint: .indigo),
        "✅": .init(name: "circle-check", tint: .green),
        "🎵": .init(name: "music", tint: .purple),
        "🎶": .init(name: "music", tint: .purple),
        "📷": .init(name: "camera", tint: .gray),
        "🍕": .init(name: "pizza", tint: .orange),
        "🐱": .init(name: "cat", tint: .brown),
        "🐶": .init(name: "dog", tint: .brown),
        "🚀": .init(name: "rocket", tint: .indigo),
        "🧠": .init(name: "brain", tint: .pink),
        "📚": .init(name: "books", tint: .brown),
        "💰": .init(name: "coin", tint: .yellow),
        "🛒": .init(name: "shopping-cart", tint: .green),
        "✈": .init(name: "plane", tint: .cyan),
        "🎮": .init(name: "device-gamepad-2", tint: .purple),
    ]

    /// Words of a title and the icon drawn for each.
    public static let byWord: [String: ReactionIcon] = [
        "like": .init(name: "thumb-up", tint: .blue),
        "love": .init(name: "heart", tint: .red),
        "favorite": .init(name: "star", tint: .yellow),
        "later": .init(name: "bookmark", tint: .orange),
        "read": .init(name: "book", tint: .orange),
        "funny": .init(name: "mood-happy", tint: .yellow),
        "music": .init(name: "music", tint: .purple),
        "idea": .init(name: "bulb", tint: .yellow),
        "ideas": .init(name: "bulb", tint: .yellow),
        "recipe": .init(name: "tools-kitchen-2", tint: .orange),
        "recipes": .init(name: "tools-kitchen-2", tint: .orange),
        "food": .init(name: "tools-kitchen-2", tint: .orange),
        "work": .init(name: "briefcase", tint: .brown),
        "travel": .init(name: "plane", tint: .cyan),
        "art": .init(name: "palette", tint: .pink),
        "photo": .init(name: "camera", tint: .gray),
        "photos": .init(name: "camera", tint: .gray),
        "video": .init(name: "movie", tint: .indigo),
        "videos": .init(name: "movie", tint: .indigo),
        "shopping": .init(name: "shopping-cart", tint: .green),
        "buy": .init(name: "shopping-cart", tint: .green),
        "news": .init(name: "news", tint: .gray),
        "code": .init(name: "code", tint: .indigo),
        "game": .init(name: "device-gamepad-2", tint: .purple),
        "games": .init(name: "device-gamepad-2", tint: .purple),
    ]
}

/// A kind of reaction a person can attach to a captured item.
///
/// The reaction is also the category under which the item is filed: each reaction is a
/// folder of the store, named by its emoji and its title, as in `❤️ Love`, or by its
/// title alone when it has no emoji. Its identifier and icon are recorded on the folder.
public struct Reaction: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier stored with the folder, for example `"heart"`. It survives
    /// renaming, so a browser's menus and an announcement from another process still
    /// name the same reaction.
    public let id: ReactionID
    /// The emoji drawn for the reaction, or nil when it has none.
    public var emoji: String?
    /// The name shown in menus and filters.
    public var title: String
    public var icon: ReactionIcon
    /// Whether the reaction's folder holds a picture drawn in place of emoji and icon.
    public var hasImage: Bool
    /// The name of the reaction's folder in the store.
    public var folderName: String
    /// The external reaction this one holds the record of, by its identifier (see
    /// `ExternalReaction`), or nil for a reaction of the button. It is kept as it was
    /// read, so one a later version records is not taken for a reaction of the button.
    public var externalIdentifier: String?

    /// Whether the reaction holds the record of an external reaction. Such a reaction
    /// is not on the button, in a menu or in the browser, and nothing is moved into it.
    public var isExternal: Bool { externalIdentifier != nil }

    public init(
        id: ReactionID, emoji: String?, title: String, icon: ReactionIcon, hasImage: Bool = false, folderName: String? = nil,
        externalIdentifier: String? = nil
    ) {
        self.id = id
        self.emoji = emoji
        self.title = title
        self.icon = icon
        self.hasImage = hasImage
        self.folderName = folderName ?? Self.folderName(emoji: emoji, title: title)
        self.externalIdentifier = externalIdentifier
    }

    /// The folder name a reaction with this emoji and title is given, in the Unicode
    /// form names are written in.
    public static func folderName(emoji: String?, title: String) -> String {
        PortableFileName.composed(emoji.map { "\($0) \(title)" } ?? title)
    }

    /// Whether two titles are one: the same letters, whatever their case and whichever
    /// Unicode form an accented letter is in.
    public static func isSameTitle(_ one: String, _ other: String) -> Bool {
        PortableFileName.composed(one).caseInsensitiveCompare(PortableFileName.composed(other)) == .orderedSame
    }

    /// The emoji and title a folder's name stands for: a leading emoji followed by
    /// a space is the emoji, and the rest is the title.
    public static func parse(folderName name: String) -> (emoji: String?, title: String) {
        guard let first = name.first, isEmoji(first) else { return (nil, name) }
        let rest = name.dropFirst()
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard rest.first?.isWhitespace == true, !title.isEmpty else { return (nil, name) }
        return (String(first), title)
    }

    /// Whether a character is an emoji, and not a digit or symbol that only can be one.
    public static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first, first.properties.isEmoji else { return false }
        return first.properties.isEmojiPresentation || scalars.count > 1
    }

    /// Whether a string is exactly one emoji.
    public static func isSingleEmoji(_ string: String) -> Bool {
        string.count == 1 && isEmoji(string.first!)
    }

    /// The most reactions the button holds.
    public static let maximumCount = 9
    /// The longest title a reaction may have, in characters.
    public static let maximumTitleLength = 40

    /// The reactions a new store starts with. The first one is the default used by the
    /// clipboard hotkey.
    public static let standard: [Reaction] = [
        Reaction(id: "thumbs-up", emoji: "👍", title: "Like", icon: .init(name: "thumb-up", tint: .blue)),
        Reaction(id: "heart", emoji: "❤️", title: "Love", icon: .init(name: "heart", tint: .red)),
        Reaction(id: "star", emoji: "⭐️", title: "Favorite", icon: .init(name: "star", tint: .yellow)),
        Reaction(id: "bookmark", emoji: "🔖", title: "Read Later", icon: .init(name: "bookmark", tint: .orange)),
        Reaction(id: "laugh", emoji: "😂", title: "Funny", icon: .init(name: "mood-happy", tint: .yellow)),
    ]
}

/// What makes a reaction's emoji or title unacceptable.
public enum ReactionProblem: Error, Equatable, Sendable {
    case emptyTitle
    case titleTooLong
    /// The title starts or ends with a dot, or holds a character a folder name cannot
    /// on some platform (see `PortableFileName`).
    case forbiddenCharacter
    /// The reaction's folder would have a name Windows keeps for a device.
    case deviceName(String)
    case duplicateTitle(String)
    case notOneEmoji
    case tooMany

    public var message: String {
        switch self {
        case .emptyTitle: "A reaction needs a name."
        case .titleTooLong: "Use at most \(Reaction.maximumTitleLength) characters."
        case .forbiddenCharacter: #"A name cannot start or end with a dot, or contain / \ : * ? " < > |."#
        case .deviceName(let name): "A folder cannot be named \(name) on Windows. Try another name."
        case .duplicateTitle(let title): "\(title) is already a reaction. Try another name."
        case .notOneEmoji: "Choose exactly one emoji."
        case .tooMany: "The button holds at most \(Reaction.maximumCount) reactions."
        }
    }

    /// The first problem with giving a reaction this emoji and title among `reactions`,
    /// or nil when there is none. The reaction `excluding` names is the one being
    /// edited, so its own title is no duplicate. The title it already has is taken as
    /// it is: a folder named by hand may hold what the application would not write,
    /// and its reaction can still be given another emoji or icon.
    public static func of(
        emoji: String?, title: String, among reactions: [Reaction], excluding identifier: ReactionID? = nil
    ) -> ReactionProblem? {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .emptyTitle }
        let edited = reactions.first { $0.id == identifier }
        if edited?.title != trimmed {
            if trimmed.count > Reaction.maximumTitleLength { return .titleTooLong }
            if trimmed.hasPrefix(".") || trimmed.hasSuffix(".") || trimmed.contains(where: PortableFileName.isForbidden) {
                return .forbiddenCharacter
            }
        }
        if let emoji, !Reaction.isSingleEmoji(emoji) { return .notOneEmoji }
        if edited?.title != trimmed || edited?.emoji != emoji {
            let folderName = Reaction.folderName(emoji: emoji, title: trimmed)
            if PortableFileName.isDeviceName(folderName) { return .deviceName(folderName) }
        }
        let others = reactions.filter { $0.id != identifier }
        if let existing = others.first(where: { Reaction.isSameTitle($0.title, trimmed) }) {
            return .duplicateTitle(existing.title)
        }
        // The button holds the reactions that are its own; an external one takes no place.
        if identifier == nil, reactions.filter({ !$0.isExternal }).count >= Reaction.maximumCount { return .tooMany }
        return nil
    }
}
