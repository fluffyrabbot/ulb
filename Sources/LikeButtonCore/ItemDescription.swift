import Foundation

/// An item as programs outside the application read it: an export's line, or what the
/// Model Context Protocol server answers with.
///
/// It says in one plain record what the history knows of the item and its file, so a
/// reader needs neither the file's extended attributes, which most programs never see
/// and which are lost on upload, in an archive or in many synchronised folders, nor a
/// link file's format. Fields with nothing to say are left out.
public struct ItemDescription: Codable, Sendable, Equatable {
    /// The reaction an item is under.
    public struct ReactionName: Codable, Sendable, Equatable {
        public var identifier: String
        public var title: String
        public var emoji: String?
        /// Whether the reaction holds the record of a reaction given on a site with its
        /// own control, rather than being one of the button's.
        public var isExternal: Bool

        public init(_ reaction: Reaction) {
            identifier = reaction.id
            title = reaction.title
            emoji = reaction.emoji
            isExternal = reaction.isExternal
        }
    }

    /// The item's path relative to the store's root: its reaction's folder and its file name.
    public var id: String
    /// The item's file, as a path in the platform's own form.
    public var file: String
    public var reaction: ReactionName
    /// What one item of its kind is called (see `ItemKind.name`).
    public var kind: String
    /// When the item was saved, in ISO 8601 with milliseconds, in UTC.
    public var captureDate: String
    /// How the item was saved (see `Provenance.Method`), when that is on record.
    public var method: String?
    /// The reaction given on a site that the item is the record of (see `ExternalReaction`).
    public var externalReaction: String?
    public var applicationName: String?
    public var applicationIdentifier: String?
    public var title: String?
    /// The web address of the content itself, for example of an image.
    public var sourceURL: String?
    /// The web address of the page the content was on.
    public var pageURL: String?
    public var pageTitle: String?
    /// The site the item came from (see `Item.site`).
    public var site: String?
    /// The address a link leads to.
    public var url: String?
    /// The text of a text item, whole or up to the limit it was described with.
    public var text: String?
    /// Present, and true, when `text` stops short of the item's text.
    public var isTextShortened: Bool?
    /// The size of the item's file in bytes; not given for a folder.
    public var fileSize: Int?

    /// Describes an item under one of the store's reactions.
    ///
    /// - Parameter textLimit: the most characters of a text item's text given, or nil
    ///   for all of it.
    public init(item: Item, reaction: Reaction, store: ItemStore, fileSize: Int?, textLimit: Int? = nil) {
        id = item.id
        file = store.fileURL(of: item).nativePath
        self.reaction = ReactionName(reaction)
        kind = ItemKind(of: item).name
        captureDate = Self.text(of: item.captureDate)
        method = item.provenance.method?.rawValue
        externalReaction = item.provenance.externalReaction
        applicationName = item.provenance.application?.name
        applicationIdentifier = item.provenance.application?.identifier
        title = item.provenance.title
        sourceURL = item.provenance.sourceURL?.absoluteString
        pageURL = item.provenance.pageURL?.absoluteString
        pageTitle = item.provenance.pageTitle
        site = item.site
        switch item.payload {
        case .link(let address):
            url = address.absoluteString
        case .text(let whole):
            if let textLimit, whole.count > textLimit {
                text = String(whole.prefix(textLimit))
                isTextShortened = true
            } else {
                text = whole
            }
        case .image, .file:
            break
        }
        self.fileSize = fileSize
    }

    /// A date as a description gives it: ISO 8601 with milliseconds, in UTC.
    public static func text(of date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// Which items a search of the history asks for. Every condition given must hold.
public struct ItemQuery: Sendable, Equatable {
    /// Words each of which an item's searchable text holds, whatever their case and
    /// accents (see `Item.searchableText`), as the history's search finds them.
    public var words: [String]
    public var reactionIdentifier: String?
    public var kind: ItemKind?
    /// The site an item came from (see `Item.site`), with or without a leading `www.`.
    public var site: String?
    /// The earliest moment an item may have been saved at.
    public var earliestDate: Date?
    /// The moment before which an item must have been saved.
    public var dateLimit: Date?

    public init(
        words: [String] = [],
        reactionIdentifier: String? = nil,
        kind: ItemKind? = nil,
        site: String? = nil,
        earliestDate: Date? = nil,
        dateLimit: Date? = nil
    ) {
        self.words = words
        self.reactionIdentifier = reactionIdentifier
        self.kind = kind
        self.site = site
        self.earliestDate = earliestDate
        self.dateLimit = dateLimit
    }

    /// The items of a snapshot that the query asks for, newest first.
    ///
    /// Asked of no reaction, the record of a reaction given on a site that was copied
    /// under a reaction of the button is given once, as the copy, as All Items in the
    /// history shows it.
    public func items(of snapshot: StoreSnapshot) -> [Item] {
        let candidates: [Item]
        if let reactionIdentifier {
            candidates = snapshot.items.filter { $0.reactionIdentifier == reactionIdentifier }
        } else {
            let external = Set(snapshot.reactions.filter(\.isExternal).map(\.id))
            candidates = ExternalReaction.withoutFiledRecords(snapshot.items) { external.contains($0.reactionIdentifier) }
        }
        let site = site.map { name in
            let lowered = name.lowercased()
            return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
        }
        return candidates.filter { item in
            if let kind, ItemKind(of: item) != kind { return false }
            if let site, item.site != site { return false }
            if let earliestDate, item.captureDate < earliestDate { return false }
            if let dateLimit, item.captureDate >= dateLimit { return false }
            guard !words.isEmpty else { return true }
            let text = item.searchableText
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// The whole store written as JSON Lines: one item's description to a line, newest first.
public enum ItemExport {
    /// Writes a description of every item in the store, each file once, to `output`.
    /// Returns how many items were written.
    @discardableResult
    public static func write(_ store: ItemStore, to output: FileHandle) throws -> Int {
        let snapshot = store.snapshot()
        var count = 0
        for line in lines(of: snapshot, store: store) {
            try output.write(contentsOf: line)
            count += 1
        }
        return count
    }

    /// The lines of an export of a snapshot, each ending in a line feed.
    public static func lines(of snapshot: StoreSnapshot, store: ItemStore) -> [Data] {
        let reactions = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return snapshot.items.compactMap { item in
            guard let reaction = reactions[item.reactionIdentifier] else { return nil }
            let description = ItemDescription(item: item, reaction: reaction, store: store, fileSize: snapshot.fileSizes[item.id])
            guard var line = try? encoder.encode(description) else { return nil }
            line.append(0x0A)
            return line
        }
    }

    /// Keys in order and no slash escaped, so a line reads the same each time and its
    /// addresses as they are.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
