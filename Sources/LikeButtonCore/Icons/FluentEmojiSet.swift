// SPDX-License-Identifier: MIT

import Foundation

/// One picture of Fluent UI Emoji in its High Contrast style: an emoji drawn in one
/// colour, as the shapes it fills.
public struct FluentEmojiIcon: VectorIcon {
    /// A step of a shape's outline, in the picture's square with the origin at the top left.
    public enum Segment: Hashable, Sendable {
        case move(x: Double, y: Double)
        case line(x: Double, y: Double)
        /// A cubic curve to a point, by its two control points.
        case curve(firstControlX: Double, firstControlY: Double, secondControlX: Double, secondControlY: Double, x: Double, y: Double)
        case close
    }

    /// One filled shape of a picture.
    public struct Shape: Hashable, Sendable {
        /// Whether the shape is filled by the even-odd rule, and not by the nonzero one.
        public let isEvenOdd: Bool
        /// The outline as SVG path data of absolute `M`, `L`, `C` and `Z` commands.
        public let pathData: String

        /// The outline as its steps; nil for path data that is not written so.
        public let segments: [Segment]?

        public init(isEvenOdd: Bool, pathData: String) {
            self.isEvenOdd = isEvenOdd
            self.pathData = pathData
            self.segments = Self.parseSegments(from: pathData)
        }

        private static func parseSegments(from pathData: String) -> [Segment]? {
            var segments: [Segment] = []
            var words = pathData.split(separator: " ")[...]
            func numbers(_ count: Int) -> [Double]? {
                guard words.count >= count else { return nil }
                let values = words.prefix(count).compactMap { Double($0) }
                words = words.dropFirst(count)
                return values.count == count ? values : nil
            }
            while let command = words.first {
                words = words.dropFirst()
                switch command {
                case "M":
                    guard let point = numbers(2) else { return nil }
                    segments.append(.move(x: point[0], y: point[1]))
                case "L":
                    guard let point = numbers(2) else { return nil }
                    segments.append(.line(x: point[0], y: point[1]))
                case "C":
                    guard let points = numbers(6) else { return nil }
                    segments.append(.curve(
                        firstControlX: points[0], firstControlY: points[1],
                        secondControlX: points[2], secondControlY: points[3], x: points[4], y: points[5]
                    ))
                case "Z":
                    segments.append(.close)
                default:
                    return nil
                }
            }
            return segments
        }
    }

    /// The name the picture is asked for by, for example `"fluent-fox"`.
    public let name: String
    /// The emoji it is the picture of, without the selector of its coloured form.
    public let emoji: String
    /// Words describing the picture, separated by spaces, which a search also looks through.
    public let tags: String
    public let shapes: [Shape]
    public var id: String { name }
}

/// The pictures of Fluent UI Emoji (github.com/microsoft/fluentui-emoji, MIT licence)
/// that come with the application: the animals, in the High Contrast style, for the
/// reactions the Tabler set has no icon of.
public enum FluentEmojiSet: VectorIconSet {
    /// The directory holding `fluent-emoji.json` and `LICENSE`, if bundled.
    public static let directory: URL? = Bundle.module.url(forResource: "FluentEmoji", withExtension: nil)

    /// What every picture's name begins with, which no Tabler icon's does.
    public static let namePrefix = "fluent-"

    private struct Catalog: Decodable {
        /// Each picture as `[name, emoji, tags, shapes]`, and each shape as `[even-odd, path data]`.
        struct Entry: Decodable {
            let icon: FluentEmojiIcon

            init(from decoder: any Decoder) throws {
                var values = try decoder.unkeyedContainer()
                let name = try values.decode(String.self)
                let emoji = try values.decode(String.self)
                let tags = try values.decode(String.self)
                var shapes: [FluentEmojiIcon.Shape] = []
                var list = try values.nestedUnkeyedContainer()
                while !list.isAtEnd {
                    var shape = try list.nestedUnkeyedContainer()
                    let isEvenOdd = try shape.decode(Bool.self)
                    shapes.append(FluentEmojiIcon.Shape(isEvenOdd: isEvenOdd, pathData: try shape.decode(String.self)))
                }
                icon = FluentEmojiIcon(name: name, emoji: emoji, tags: tags, shapes: shapes)
            }
        }

        let commit: String
        let side: Double
        let icons: [Entry]
    }

    private static let parsed: Catalog? = directory.flatMap {
        try? Data(contentsOf: $0.appending(path: "fluent-emoji.json"))
    }.flatMap { try? JSONDecoder().decode(Catalog.self, from: $0) }

    /// Every picture, in the order listed by `fluent-emoji.json`.
    public static let catalog: [FluentEmojiIcon] = parsed?.icons.map(\.icon) ?? []

    /// The commit of the source the pictures were taken at.
    public static let commit = parsed?.commit ?? ""

    /// The side of the square every picture is drawn in, in the units of its shapes.
    public static let side = parsed?.side ?? 32

    /// How much of that side is left empty around a picture when it is drawn: enough
    /// that no outline, which may reach a hair past the square, is cut at the edge.
    /// A picture then stands as large beside a Tabler icon as its lighter line allows.
    public static let margin = 0.5

    /// Every picture keyed by name.
    public static let byName: [String: FluentEmojiIcon] = Dictionary(
        catalog.map { ($0.name, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    /// Every picture keyed by the emoji it is of, without the selector of its coloured form.
    public static let byEmoji: [String: FluentEmojiIcon] = Dictionary(
        catalog.map { ($0.emoji, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private static let searchIndex = VectorIconSearchIndex(catalog)

    /// The pictures whose name or tags contain every word of `text`; all of them for no words.
    public static func search(_ text: String) -> [FluentEmojiIcon] {
        searchIndex.search(text)
    }

    /// A picture as an SVG document of a square of `side` units, filled with a web
    /// colour; nil for a name the set does not have.
    public static func svg(named name: String, fill: String, side: Double = 24) -> String? {
        guard let icon = byName[name] else { return nil }
        let origin = SVGFormat.number(-margin)
        let extent = SVGFormat.number(Self.side + 2 * margin)
        let paths = icon.shapes.map { (fillRule: $0.isEvenOdd ? "evenodd" : "nonzero", pathData: $0.pathData) }
        return SVGFormat.document(
            viewBox: "\(origin) \(origin) \(extent) \(extent)",
            side: side,
            paths: paths,
            fill: fill
        )
    }
}
