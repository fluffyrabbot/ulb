import Foundation

/// The Tabler icons (tabler.io, MIT licence) as they come with the application: an
/// outline font, a catalog of each icon's name and place in the font, and the licence.
///
/// An icon is drawn here as SVG, from the font's own outlines, which needs nothing of
/// the platform; that is the picture a browser is sent.
public enum TablerIconSet {
    /// The directory holding `tabler-icons.ttf`, `tabler-icons.json` and `LICENSE`.
    public static let directory = Bundle.module.url(forResource: "TablerIcons", withExtension: nil)!

    private struct Catalog: Decodable {
        /// Each icon as `[name, code point, category, tags]`, of which the first two are read.
        struct Entry: Decodable {
            let name: String
            let codePoint: UInt32

            init(from decoder: any Decoder) throws {
                var values = try decoder.unkeyedContainer()
                name = try values.decode(String.self)
                codePoint = try values.decode(UInt32.self)
            }
        }

        let icons: [Entry]
    }

    /// The character the font draws each icon for, by the icon's name.
    static let codePoints: [String: UInt32] = {
        guard let data = try? Data(contentsOf: directory.appending(path: "tabler-icons.json")),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return [:] }
        return Dictionary(catalog.icons.map { ($0.name, $0.codePoint) }, uniquingKeysWith: { first, _ in first })
    }()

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
