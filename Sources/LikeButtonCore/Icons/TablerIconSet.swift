// SPDX-License-Identifier: MIT

import Foundation

/// One outline icon of the Tabler set.
public struct TablerIcon: VectorIcon {
    public let name: String
    /// Where the icon is in the Tabler font.
    public let codePoint: UInt32
    public let category: String
    /// Words describing the icon, separated by spaces, which a search also looks through.
    public let tags: String
    public var id: String { name }

    public init(name: String, codePoint: UInt32, category: String, tags: String) {
        self.name = name
        self.codePoint = codePoint
        self.category = category
        self.tags = tags
    }
}

/// The Tabler icons (tabler.io, MIT licence) as they come with the application: an
/// outline font, a catalog of each icon's name and place in the font, and the licence.
///
/// An icon is drawn here as SVG, from the font's own outlines, which needs nothing of
/// the platform; that is the picture a browser is sent.
public enum TablerIconSet: VectorIconSet {
    /// The directory holding `tabler-icons.ttf`, `tabler-icons.json` and `LICENSE`, if bundled.
    public static let directory: URL? = Bundle.module.url(forResource: "TablerIcons", withExtension: nil)

    private struct Catalog: Decodable {
        /// Each icon as `[name, code point, category, tags]`.
        struct Entry: Decodable {
            let icon: TablerIcon

            init(from decoder: any Decoder) throws {
                var values = try decoder.unkeyedContainer()
                let name = try values.decode(String.self)
                let codePoint = try values.decode(UInt32.self)
                let category = try values.decode(String.self)
                let tags = try values.decode(String.self)
                icon = TablerIcon(name: name, codePoint: codePoint, category: category, tags: tags)
            }
        }

        let icons: [Entry]
    }

    /// Every icon in the catalog, in the order listed by `tabler-icons.json`.
    public static let catalog: [TablerIcon] = {
        guard let directory,
              let data = try? Data(contentsOf: directory.appending(path: "tabler-icons.json")),
              let parsed = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return [] }
        return parsed.icons.map(\.icon)
    }()

    /// Every icon in the catalog keyed by name.
    public static let byName: [String: TablerIcon] = Dictionary(
        catalog.map { ($0.name, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    /// The character the font draws each icon for, by the icon's name.
    static let codePoints: [String: UInt32] = byName.mapValues(\.codePoint)

    /// Icons offered before any search: `first`, then standard reaction icons, common
    /// registry icons, supplemental suggestion icons, and common general-purpose symbols.
    public static func suggested(first: String? = nil) -> [TablerIcon] {
        let names = [first].compactMap { $0 }
            + Reaction.standard.map(\.icon.name)
            + ReactionRegistry.entries.filter(\.isCommon).map(\.reaction.icon.name)
            + ReactionIcon.supplementalByEmoji.values.map(\.name).sorted()
            + ReactionIcon.supplementalByWord.values.map(\.name).sorted()
            + ["mood-smile", "mood-heart", "mood-crazy-happy", "mood-sick", "trophy", "gift", "flag", "check", "x", "question-mark", "alert-triangle", "clock", "calendar", "map-pin", "home", "user", "users", "message", "mail", "link", "photo", "file-text", "archive", "trash", "tag", "sparkles", "diamond", "crown", "sun", "moon", "cloud", "leaf", "paw", "coffee", "beer", "plant", "bolt", "target"]
        var seen = Set<String>()
        return names.compactMap { name in
            guard seen.insert(name).inserted else { return nil }
            return byName[name]
        }
    }

    private static let searchIndex = VectorIconSearchIndex(catalog)

    /// The icons whose name or tags contain every word of `text`; all of them for no words.
    public static func search(_ text: String) -> [TablerIcon] {
        searchIndex.search(text)
    }

    static let outlines: TrueTypeOutlines? = directory.flatMap {
        try? Data(contentsOf: $0.appending(path: "tabler-icons.ttf"), options: .mappedIfSafe)
    }.flatMap(TrueTypeOutlines.init)

    private struct PathCacheKey: Hashable {
        let name: String
        let sideBits: UInt64
    }

    private final class PathDataCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [PathCacheKey: String] = [:]

        func get(_ key: PathCacheKey) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return entries[key]
        }

        func set(_ value: String, for key: PathCacheKey) {
            lock.lock()
            defer { lock.unlock() }
            entries[key] = value
        }
    }

    private static let pathDataCache = PathDataCache()

    /// A number as SVG writes it here: to two decimal places, and whole when it is.
    static func number(_ value: Double) -> String {
        SVGFormat.number(value)
    }

    /// The outline of an icon as SVG path data in a square of `side` units, with the
    /// origin at the top left; nil for a name the set does not have.
    ///
    /// The font draws each icon on the square between its descender and its ascender.
    public static func pathData(named name: String, side: Double = 24) -> String? {
        let cacheKey = PathCacheKey(name: name, sideBits: side.bitPattern)
        if let cached = pathDataCache.get(cacheKey) { return cached }
        guard let outlines, let codePoint = codePoints[name], let glyph = outlines.glyph(of: codePoint),
              let segments = outlines.outline(ofGlyph: glyph), !segments.isEmpty
        else { return nil }
        let height = outlines.ascender - outlines.descender
        guard height > 0 else { return nil }
        // SVG's vertical axis points down.
        func text(_ point: TrueTypeOutlines.Point) -> String {
            let x = point.x * side / outlines.unitsPerEm
            let y = side - (point.y - outlines.descender) * side / height
            return "\(SVGFormat.number(x)) \(SVGFormat.number(y))"
        }
        var commands = ""
        for segment in segments {
            switch segment {
            case .move(let point): commands += "M\(text(point))"
            case .line(let point): commands += "L\(text(point))"
            case .curve(let control, let point): commands += "Q\(text(control)) \(text(point))"
            case .close: commands += "Z"
            }
        }
        pathDataCache.set(commands, for: cacheKey)
        return commands
    }

    /// An icon as an SVG document of a square of `side` units, filled with a web colour.
    public static func svg(named name: String, fill: String, side: Double = 24) -> String? {
        guard let commands = pathData(named: name, side: side) else { return nil }
        let size = SVGFormat.number(side)
        return SVGFormat.document(
            viewBox: "0 0 \(size) \(size)",
            side: side,
            paths: [(fillRule: "nonzero", pathData: commands)],
            fill: fill
        )
    }
}
