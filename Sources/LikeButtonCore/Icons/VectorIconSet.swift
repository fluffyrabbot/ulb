// SPDX-License-Identifier: MIT

import Foundation

/// A named vector icon searchable by keywords and renderable to SVG.
public protocol VectorIcon: Hashable, Identifiable, Sendable where ID == String {
    var name: String { get }
    var tags: String { get }
}

/// A catalog of named vector icons supporting keyword search and SVG rendering.
public protocol VectorIconSet {
    associatedtype Icon: VectorIcon
    static var catalog: [Icon] { get }
    static var byName: [String: Icon] { get }
    static func search(_ text: String) -> [Icon]
    static func svg(named name: String, fill: String, side: Double) -> String?
}

/// Pre-indexed case-insensitive keyword search shared by icon catalogs.
package struct VectorIconSearchIndex<Icon: VectorIcon>: Sendable {
    private let catalog: [Icon]
    private let entries: [(icon: Icon, loweredName: String, loweredTags: String)]

    package init(_ catalog: [Icon]) {
        self.catalog = catalog
        self.entries = catalog.map { ($0, $0.name.lowercased(), $0.tags.lowercased()) }
    }

    package func search(_ text: String) -> [Icon] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return catalog }
        return entries.compactMap { entry in
            words.allSatisfy { entry.loweredName.contains($0) || entry.loweredTags.contains($0) } ? entry.icon : nil
        }
    }
}

/// Shared SVG formatting and attribute escaping helpers.
package enum SVGFormat {
    /// A number as SVG writes it here: to two decimal places, and whole when it is.
    package static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        let text = String(format: "%.2f", rounded == 0 ? 0 : rounded)
        return text.hasSuffix(".00") ? String(text.dropLast(3)) : text
    }

    /// Escapes XML attribute special characters to prevent malformed SVG attributes.
    package static func escapeAttribute(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count)
        for character in value {
            switch character {
            case "&": escaped += "&amp;"
            case "\"": escaped += "&quot;"
            case "'": escaped += "&#39;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    package static func document(
        viewBox: String,
        side: Double,
        paths: [(fillRule: String, pathData: String)],
        fill: String
    ) -> String {
        let size = number(side)
        let safeFill = escapeAttribute(fill)
        let safeViewBox = escapeAttribute(viewBox)
        let renderedPaths = paths.map { path in
            let safeRule = escapeAttribute(path.fillRule)
            let safeData = escapeAttribute(path.pathData)
            return #"<path fill="\#(safeFill)" fill-rule="\#(safeRule)" d="\#(safeData)"/>"#
        }.joined()
        return #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="\#(safeViewBox)" width="\#(size)" height="\#(size)">\#(renderedPaths)</svg>"#
    }
}

/// The icons a reaction may be drawn as: Tabler's, and the pictures of Fluent UI Emoji
/// for the animals Tabler has none of.
public enum ReactionIconSet {
    /// An icon of either set, as a person choosing one is shown it.
    public struct Icon: Hashable, Identifiable, Sendable {
        public let name: String
        public var id: String { name }
    }

    /// Whether either set has an icon of this name.
    public static func contains(_ name: String) -> Bool {
        TablerIconSet.byName[name] != nil || FluentEmojiSet.byName[name] != nil
    }

    /// An icon as an SVG document of a square of `side` units, filled with a web
    /// colour; nil for a name neither set has.
    public static func svg(named name: String, fill: String, side: Double = 24) -> String? {
        TablerIconSet.svg(named: name, fill: fill, side: side) ?? FluentEmojiSet.svg(named: name, fill: fill, side: side)
    }

    /// Icons offered before any search: `first`, then those Tabler suggests, each once.
    public static func suggested(first: String? = nil) -> [Icon] {
        let own = first.flatMap { FluentEmojiSet.byName[$0] }.map { [Icon(name: $0.name)] } ?? []
        return own + TablerIconSet.suggested(first: first).map { Icon(name: $0.name) }
    }

    /// The icons whose name or tags contain every word of `text`, Tabler's first; all
    /// of both sets for no words.
    public static func search(_ text: String) -> [Icon] {
        TablerIconSet.search(text).map { Icon(name: $0.name) } + FluentEmojiSet.search(text).map { Icon(name: $0.name) }
    }
}
