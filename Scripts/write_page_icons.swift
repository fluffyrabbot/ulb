// Writes the outlines of the Tabler icons the web page draws, taken from the
// application's copy of the font, as a JavaScript module.
// Usage: swift Scripts/write_page_icons.swift docs/tablerIconPaths.js
import CoreGraphics
import CoreText
import Foundation

/// Every icon the page draws: the reactions it offers, then its own interface.
let names = [
    "thumb-up", "heart", "star", "bookmark", "mood-happy", "mood-smile", "flame", "bulb", "pin",
    "confetti", "eye", "circle-check", "music", "rocket", "books", "plane", "camera", "pizza",
    "download", "photo", "movie", "link", "file", "file-text", "folder", "search", "plus", "trash",
    "x", "check", "puzzle", "external-link", "chevron-right", "lock", "cloud-off", "hand-move",
    "keyboard", "layout-grid", "brand-github", "brand-chrome", "plug-connected",
]

let resources = URL(fileURLWithPath: "Sources/LikeButtonMacOS/Resources/TablerIcons", isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "docs/tablerIconPaths.js")
let side: CGFloat = 24

struct Failure: Error, CustomStringConvertible { let description: String }

let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: resources.appending(path: "tabler-icons.json"))) as? [String: Any]
guard let entries = catalog?["icons"] as? [[Any]] else { throw Failure(description: "tabler-icons.json has no list of icons") }
var codePoints: [String: UInt32] = [:]
for entry in entries {
    if let name = entry.first as? String, let codePoint = entry.dropFirst().first as? Int { codePoints[name] = UInt32(codePoint) }
}

guard let provider = CGDataProvider(url: resources.appending(path: "tabler-icons.ttf") as CFURL), let graphicsFont = CGFont(provider) else {
    throw Failure(description: "tabler-icons.ttf cannot be read")
}
let font = CTFontCreateWithGraphicsFont(graphicsFont, side, nil, nil)

/// The outline of an icon as SVG path data, with the origin at the top left.
func pathData(named name: String) throws -> String {
    guard let codePoint = codePoints[name], let scalar = Unicode.Scalar(codePoint) else { throw Failure(description: "no icon named \(name)") }
    let characters = Array(String(Character(scalar)).utf16)
    var glyphs = [CGGlyph](repeating: 0, count: characters.count)
    guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count), glyphs[0] != 0,
          let glyphPath = CTFontCreatePathForGlyph(font, glyphs[0], nil) else { throw Failure(description: "no outline for \(name)") }
    // The font draws each icon on its em square between the descender and the ascender.
    let descent = CTFontGetDescent(font)
    let height = CTFontGetAscent(font) + descent
    let number = { (value: CGFloat) -> String in
        let text = String(format: "%.2f", value)
        return text.hasSuffix(".00") ? String(text.dropLast(3)) : text
    }
    // SVG's vertical axis points down.
    let point = { (point: CGPoint) in "\(number(point.x)) \(number(side - (point.y + descent) * side / height))" }
    var commands = ""
    glyphPath.applyWithBlock { element in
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
    return commands
}

var lines = [
    "// Outlines of the Tabler icons this page draws, each in a square of 24 units.",
    "// Written by Scripts/write_page_icons.swift from the application's copy of the font;",
    "// change the list of names there and run it again instead of editing this file.",
    "// Tabler Icons, MIT licence: https://tabler.io/icons",
    "export const tablerIconPaths = {",
]
for name in names { lines.append("  \"\(name)\": \"\(try pathData(named: name))\",") }
lines.append("};")
try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
try (lines.joined(separator: "\n") + "\n").write(to: destination, atomically: true, encoding: .utf8)
print("\(names.count) icons written to \(destination.path)")
