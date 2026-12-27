// SPDX-License-Identifier: MIT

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

    /// Suggested icon for a reaction when none was explicitly selected: matches
    /// `ReactionRegistry` by emoji first, then supplemental emoji/Fluent mappings,
    /// then registry/supplemental title words, falling back to `mood-smile`.
    public static func suggestion(emoji: String?, title: String) -> ReactionIcon {
        let plain = emoji?.replacingOccurrences(of: "\u{FE0F}", with: "")
        if let plain {
            if let registryMatch = registryByEmoji[plain] { return registryMatch }
            if let picture = FluentEmojiSet.byEmoji[plain] {
                return ReactionIcon(name: picture.name, tint: supplementalByEmoji[plain]?.tint ?? .brown)
            }
            if let match = supplementalByEmoji[plain] { return match }
        }
        let words = title.lowercased().split(whereSeparator: { !$0.isLetter })
        for word in words {
            let key = String(word)
            if let match = supplementalByWord[key] ?? registryByWord[key] { return match }
        }
        return ReactionIcon(name: "mood-smile", tint: .blue)
    }

    private static let registryByEmoji: [String: ReactionIcon] = {
        var map: [String: ReactionIcon] = [:]
        for entry in ReactionRegistry.entries {
            if let emoji = entry.reaction.emoji?.replacingOccurrences(of: "\u{FE0F}", with: ""), map[emoji] == nil {
                map[emoji] = entry.reaction.icon
            }
        }
        return map
    }()

    private static let registryByWord: [String: ReactionIcon] = {
        var map: [String: ReactionIcon] = [:]
        for entry in ReactionRegistry.entries {
            for word in entry.titleWords where map[word] == nil {
                map[word] = entry.reaction.icon
            }
        }
        return map
    }()

    /// Supplemental emoji variants not present as standalone `ReactionRegistry` entries.
    static let supplementalByEmoji: [String: ReactionIcon] = [
        "🌟": .init(name: "sparkles", tint: .yellow),
        "😄": .init(name: "mood-happy", tint: .yellow),
        "🎶": .init(name: "music", tint: .purple),
        "📷": .init(name: "camera", tint: .gray),
        "🍕": .init(name: "pizza", tint: .orange),
        "🧠": .init(name: "brain", tint: .pink),
        "💰": .init(name: "coin", tint: .yellow),
    ]

    /// Supplemental title-word synonyms complementing `ReactionRegistry` entry titles.
    static let supplementalByWord: [String: ReactionIcon] = [
        "later": .init(name: "bookmark", tint: .orange),
        "read": .init(name: "book", tint: .orange),
        "idea": .init(name: "bulb", tint: .yellow),
        "ideas": .init(name: "bulb", tint: .yellow),
        "recipe": .init(name: "tools-kitchen-2", tint: .orange),
        "food": .init(name: "tools-kitchen-2", tint: .orange),
        "work": .init(name: "briefcase", tint: .brown),
        "photo": .init(name: "camera", tint: .gray),
        "photos": .init(name: "camera", tint: .gray),
        "video": .init(name: "movie", tint: .indigo),
        "videos": .init(name: "movie", tint: .indigo),
        "shopping": .init(name: "shopping-cart", tint: .green),
        "buy": .init(name: "shopping-cart", tint: .green),
        "game": .init(name: "device-gamepad-2", tint: .purple),
    ]
}

/// Optional per-bucket folder layout applied strictly to new saves.
/// Non-flat layouts automatically enable bounded recursive reading for that bucket.
public enum BucketWriteLayout: String, Codable, Hashable, Sendable, CaseIterable {
    case flat = "flat"
    case yearMonth = "year-month"
    case bySite = "site"

    /// Whether buckets configured with this layout require bounded recursive scanning.
    public var requiresRecursiveRead: Bool { self != .flat }

    public var displayName: String {
        switch self {
        case .flat: "Flat (Default)"
        case .yearMonth: "Year-Month (YYYY-MM/)"
        case .bySite: "By Site (Site/)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .flat: "Flat"
        case .yearMonth: "YYYY-MM/"
        case .bySite: "Site/"
        }
    }

    /// Warning surfaced when enabling nested layouts on buckets that may be opened by older ULB builds.
    public var mixedVersionWarning: String? {
        switch self {
        case .flat:
            nil
        case .yearMonth, .bySite:
            "Older versions of Universal Like Button only read flat reaction folders and will not display newly nested items."
        }
    }
}

/// Optional per-bucket filename preset applied strictly to new saves.
public enum BucketNamingPreset: String, Codable, Hashable, Sendable, CaseIterable {
    case standard = "standard"
    case dateAndSiteID = "date-site-id"
    case preserveOriginalFileName = "preserve-original"

    public var displayName: String {
        switch self {
        case .standard: "Standard (Date + Title)"
        case .dateAndSiteID: "Date + Site + ID"
        case .preserveOriginalFileName: "Preserve Original Filename"
        }
    }

    public var shortLabel: String {
        switch self {
        case .standard: "Standard"
        case .dateAndSiteID: "Date + Site + ID"
        case .preserveOriginalFileName: "Original Filename"
        }
    }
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
    /// Whether removing this reaction must only detach ULB metadata files and never move
    /// the reaction's directory to the Trash (used for adopted or user-owned folders).
    public var isDetachOnly: Bool
    /// Whether this bucket is kept strictly for archive organization (visible in History, Search,
    /// Move menus, CLI, and MCP) without occupying one of the 9 pinned floating-button slots.
    public var isArchiveOnly: Bool
    /// Optional per-bucket folder write layout for new saves (default `.flat`).
    public var writeLayout: BucketWriteLayout
    /// Whether this bucket scans nested subdirectories when reading. Automatically enabled when
    /// a non-flat write layout is chosen and preserved when returning `writeLayout` to `.flat`
    /// while nested subdirectories still exist, so previously nested saves never disappear.
    public var readsRecursively: Bool
    /// Optional per-bucket filename preset for new saves (default `.standard`).
    public var namingPreset: BucketNamingPreset

    /// Whether the reaction holds the record of an external reaction. Such a reaction
    /// is not on the button, in a menu or in the browser, and nothing is moved into it.
    public var isExternal: Bool { externalIdentifier != nil }

    /// Shared button-membership projection across macOS floating button, browser menus/capture bar,
    /// and iOS Share Extension: non-external reactions pinned to the button (up to `maximumCount`).
    public var isPinnedToButton: Bool { !isExternal && !isArchiveOnly }

    public init(
        id: ReactionID, emoji: String?, title: String, icon: ReactionIcon, hasImage: Bool = false, folderName: String? = nil,
        externalIdentifier: String? = nil, isDetachOnly: Bool = false, isArchiveOnly: Bool = false,
        writeLayout: BucketWriteLayout = .flat, readsRecursively: Bool? = nil, namingPreset: BucketNamingPreset = .standard
    ) {
        self.id = id
        self.emoji = emoji
        self.title = title
        self.icon = icon
        self.hasImage = hasImage
        self.folderName = folderName ?? Self.folderName(emoji: emoji, title: title)
        self.externalIdentifier = externalIdentifier
        self.isDetachOnly = isDetachOnly
        self.isArchiveOnly = isArchiveOnly
        self.writeLayout = writeLayout
        self.readsRecursively = readsRecursively ?? writeLayout.requiresRecursiveRead
        self.namingPreset = namingPreset
    }

    private enum CodingKeys: String, CodingKey {
        case id, emoji, title, icon, hasImage, folderName, externalIdentifier
        case isDetachOnly, isArchiveOnly, writeLayout, readsRecursively, namingPreset
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ReactionID.self, forKey: .id)
        emoji = try container.decodeIfPresent(String.self, forKey: .emoji)
        title = try container.decode(String.self, forKey: .title)
        icon = try container.decode(ReactionIcon.self, forKey: .icon)
        hasImage = try container.decodeIfPresent(Bool.self, forKey: .hasImage) ?? false
        folderName = try container.decodeIfPresent(String.self, forKey: .folderName)
            ?? Self.folderName(emoji: emoji, title: title)
        externalIdentifier = try container.decodeIfPresent(String.self, forKey: .externalIdentifier)
        isDetachOnly = try container.decodeIfPresent(Bool.self, forKey: .isDetachOnly) ?? false
        isArchiveOnly = try container.decodeIfPresent(Bool.self, forKey: .isArchiveOnly) ?? false
        let decodedLayout = try container.decodeIfPresent(BucketWriteLayout.self, forKey: .writeLayout) ?? .flat
        writeLayout = decodedLayout
        readsRecursively = try container.decodeIfPresent(Bool.self, forKey: .readsRecursively) ?? decodedLayout.requiresRecursiveRead
        namingPreset = try container.decodeIfPresent(BucketNamingPreset.self, forKey: .namingPreset) ?? .standard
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
        emoji: String?, title: String, among reactions: [Reaction], excluding identifier: ReactionID? = nil,
        archiveOnly: Bool = false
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
        // The button holds up to `maximumCount` pinned reactions; archive-only buckets and
        // external reactions do not consume button slots.
        if identifier == nil, !archiveOnly, reactions.filter(\.isPinnedToButton).count >= Reaction.maximumCount {
            return .tooMany
        }
        return nil
    }
}
