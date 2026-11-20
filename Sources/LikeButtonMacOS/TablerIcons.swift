import AppKit
import CoreText
import LikeButtonCore

/// One outline icon of the Tabler set.
struct TablerIcon: Hashable, Identifiable, Sendable {
    let name: String
    /// Where the icon is in the Tabler font.
    let codePoint: UInt32
    let category: String
    /// Words describing the icon, separated by spaces, which a search also looks through.
    let tags: String
    var id: String { name }
}

/// The Tabler icons (tabler.io, MIT licence), drawn from the Tabler font bundled with the
/// application: as images in the application, and as SVG pictures for the browser.
enum TablerIcons {
    private struct CatalogFile: Decodable {
        let version: String
        /// Each icon as `[name, code point, category, tags]`.
        let icons: [[CatalogValue]]
    }

    private enum CatalogValue: Decodable {
        case text(String)
        case number(UInt32)
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(UInt32.self) { self = .number(number) } else { self = .text(try container.decode(String.self)) }
        }
        var text: String { if case .text(let text) = self { text } else { "" } }
        var number: UInt32 { if case .number(let number) = self { number } else { 0 } }
    }

    private static let directory = TablerIconSet.directory

    /// Every icon, in the order of their names.
    static let catalog: [TablerIcon] = {
        guard let data = try? Data(contentsOf: directory.appending(path: "tabler-icons.json")),
              let file = try? JSONDecoder().decode(CatalogFile.self, from: data)
        else { return [] }
        return file.icons.compactMap { values in
            guard values.count == 4 else { return nil }
            return TablerIcon(name: values[0].text, codePoint: values[1].number, category: values[2].text, tags: values[3].text)
        }
    }()

    static let byName: [String: TablerIcon] = Dictionary(catalog.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

    // A CGFont is immutable once made.
    nonisolated(unsafe) private static let graphicsFont: CGFont? = {
        guard let provider = CGDataProvider(url: directory.appending(path: "tabler-icons.ttf") as CFURL) else { return nil }
        return CGFont(provider)
    }()

    /// The font at a size, whose em square is the icon's square.
    static func font(size: CGFloat) -> CTFont? {
        graphicsFont.map { CTFontCreateWithGraphicsFont($0, size, nil, nil) }
    }

    /// Icons offered before any search: `first`, then those the application suggests for
    /// emoji and titles, then a few more for common reactions, each once.
    static func suggested(first: String? = nil) -> [TablerIcon] {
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
    static func search(_ text: String) -> [TablerIcon] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return catalog }
        return catalog.filter { icon in
            words.allSatisfy { icon.name.contains($0) || icon.tags.lowercased().contains($0) }
        }
    }

    /// The outline of an icon in a square of `side` points, with the origin at the
    /// bottom left; nil for a name the set does not have.
    static func path(named name: String, side: CGFloat) -> CGPath? {
        guard let icon = byName[name], let font = font(size: side), let scalar = Unicode.Scalar(icon.codePoint) else { return nil }
        let characters = Array(String(Character(scalar)).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count), glyphs[0] != 0 else { return nil }
        guard let glyphPath = CTFontCreatePathForGlyph(font, glyphs[0], nil) else { return nil }
        // The font draws each icon on its em square between the descender and the ascender.
        var transform = CGAffineTransform(translationX: 0, y: CTFontGetDescent(font))
        let height = CTFontGetAscent(font) + CTFontGetDescent(font)
        if height > 0 { transform = transform.concatenating(CGAffineTransform(scaleX: 1, y: side / height)) }
        return glyphPath.copy(using: &transform)
    }

    /// An icon drawn in a colour, filling a square of `side` points. A dynamic system
    /// colour follows the appearance, since the image is drawn whenever it is shown.
    static func image(named name: String, color: NSColor, side: CGFloat) -> NSImage? {
        guard let path = path(named: name, side: side) else { return nil }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.setFillColor(color.cgColor)
            context.fillPath()
            return true
        }
        image.accessibilityDescription = name
        return image
    }

    /// An icon as an SVG document of a square of `side` units, filled with a web colour.
    static func svg(named name: String, fill: String, side: CGFloat = 24) -> String? {
        guard let path = path(named: name, side: side) else { return nil }
        var commands = ""
        let number = { (value: CGFloat) in String(format: "%.2f", value).replacingOccurrences(of: ".00", with: "") }
        // SVG's vertical axis points down.
        let point = { (point: CGPoint) in "\(number(point.x)) \(number(side - point.y))" }
        path.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: commands += "M\(point(points[0]))"
            case .addLineToPoint: commands += "L\(point(points[0]))"
            case .addQuadCurveToPoint: commands += "Q\(point(points[0])) \(point(points[1]))"
            case .addCurveToPoint: commands += "C\(point(points[0])) \(point(points[1])) \(point(points[2]))"
            case .closeSubpath: commands += "Z"
            @unknown default: break
            }
        }
        let size = number(side)
        return #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \#(size) \#(size)" width="\#(size)" height="\#(size)"><path fill="\#(fill)" fill-rule="nonzero" d="\#(commands)"/></svg>"#
    }
}

extension ReactionTint {
    /// The system colour the tint names.
    var color: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .mint: .systemMint
        case .teal: .systemTeal
        case .cyan: .systemCyan
        case .blue: .systemBlue
        case .indigo: .systemIndigo
        case .purple: .systemPurple
        case .pink: .systemPink
        case .brown: .systemBrown
        case .gray: .systemGray
        }
    }
}
