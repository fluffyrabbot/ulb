import Foundation

/// One outline icon of the Tabler set.
public struct TablerIcon: Hashable, Identifiable, Sendable {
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
public enum TablerIconSet {
    /// The directory holding `tabler-icons.ttf`, `tabler-icons.json` and `LICENSE`.
    public static let directory = Bundle.module.url(forResource: "TablerIcons", withExtension: nil)!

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
        guard let data = try? Data(contentsOf: directory.appending(path: "tabler-icons.json")),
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

    /// Icons offered before any search: `first`, then those the application suggests for
    /// emoji and titles, then a few more for common reactions, each once.
    public static func suggested(first: String? = nil) -> [TablerIcon] {
        let names = [first].compactMap { $0 }
            + Reaction.standard.map(\.icon.name)
            + ReactionIcon.byEmoji.values.map(\.name).sorted()
            + ReactionIcon.byWord.values.map(\.name).sorted()
            + ["mood-smile", "mood-heart", "mood-crazy-happy", "mood-sick", "trophy", "gift", "flag", "check", "x", "question-mark", "alert-triangle", "clock", "calendar", "map-pin", "home", "user", "users", "message", "mail", "link", "photo", "file-text", "archive", "trash", "tag", "sparkles", "diamond", "crown", "sun", "moon", "cloud", "leaf", "paw", "coffee", "beer", "plant", "bolt", "target"]
        var seen = Set<String>()
        return names.compactMap { name in
            guard seen.insert(name).inserted else { return nil }
            return byName[name]
        }
    }

    /// The icons whose name or tags contain every word of `text`; all of them for no words.
    public static func search(_ text: String) -> [TablerIcon] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return catalog }
        return catalog.filter { icon in
            words.allSatisfy { icon.name.contains($0) || icon.tags.lowercased().contains($0) }
        }
    }

    static let outlines: TrueTypeOutlines? = (try? Data(contentsOf: directory.appending(path: "tabler-icons.ttf")))
        .flatMap(TrueTypeOutlines.init)

    /// A number as SVG writes it here: to two decimal places, and whole when it is.
    static func number(_ value: Double) -> String {
        // Rounded first, so no value near zero is written as a negative zero.
        let rounded = (value * 100).rounded() / 100
        let text = String(format: "%.2f", rounded == 0 ? 0 : rounded)
        return text.hasSuffix(".00") ? String(text.dropLast(3)) : text
    }

    /// The outline of an icon as SVG path data in a square of `side` units, with the
    /// origin at the top left; nil for a name the set does not have.
    ///
    /// The font draws each icon on the square between its descender and its ascender.
    public static func pathData(named name: String, side: Double = 24) -> String? {
        guard let outlines, let codePoint = codePoints[name], let glyph = outlines.glyph(of: codePoint),
              let segments = outlines.outline(ofGlyph: glyph), !segments.isEmpty
        else { return nil }
        let height = outlines.ascender - outlines.descender
        guard height > 0 else { return nil }
        // SVG's vertical axis points down.
        func text(_ point: TrueTypeOutlines.Point) -> String {
            let x = point.x * side / outlines.unitsPerEm
            let y = side - (point.y - outlines.descender) * side / height
            return "\(number(x)) \(number(y))"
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
        return commands
    }

    /// An icon as an SVG document of a square of `side` units, filled with a web colour.
    public static func svg(named name: String, fill: String, side: Double = 24) -> String? {
        guard let commands = pathData(named: name, side: side) else { return nil }
        let size = number(side)
        return #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \#(size) \#(size)" width="\#(size)" height="\#(size)"><path fill="\#(fill)" fill-rule="nonzero" d="\#(commands)"/></svg>"#
    }
}
