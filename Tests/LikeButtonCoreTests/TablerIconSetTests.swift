import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct TablerIconSetTests {
    typealias Point = TrueTypeOutlines.Point

    @Test func everyIconOfTheCatalogHasAnOutlineInTheFont() throws {
        #expect(TablerIconSet.codePoints.count > 5000)
        let outlines = try #require(TablerIconSet.outlines)
        #expect(outlines.unitsPerEm == 1000)
        let missing = TablerIconSet.codePoints.keys.filter { TablerIconSet.pathData(named: $0) == nil }.sorted()
        #expect(missing.isEmpty, "\(missing.count) icons have no outline, among them \(missing.prefix(5))")
        #expect(TablerIconSet.pathData(named: "no-such-icon") == nil)
        #expect(TablerIconSet.svg(named: "no-such-icon", fill: "#000000") == nil)
    }

    @Test func everyIconTheApplicationSuggestsExists() {
        let suggested = Reaction.standard.map(\.icon.name)
            + ReactionIcon.supplementalByEmoji.values.map(\.name)
            + ReactionIcon.supplementalByWord.values.map(\.name)
            + ["mood-smile"]
        for name in suggested {
            #expect(TablerIconSet.byName[name] != nil, "\(name)")
        }
    }

    @Test func theSuggestedIconsLeadWithTheCurrentOneAndAreEachListedOnce() {
        let suggested = TablerIconSet.suggested(first: "rocket").map(\.name)
        #expect(suggested.first == "rocket")
        #expect(suggested.dropFirst().prefix(5) == ["thumb-up", "heart", "star", "bookmark", "mood-happy"])
        #expect(Set(suggested).count == suggested.count)
        #expect(suggested.count > 40)
    }

    @Test func aSearchNeedsEveryWordInTheNameOrTags() {
        let hearts = TablerIconSet.search("heart")
        #expect(hearts.contains { $0.name == "heart" })
        #expect(TablerIconSet.search("HEART broken").contains { $0.name == "heart-broken" })
        #expect(TablerIconSet.search("").count == TablerIconSet.catalog.count)
        #expect(TablerIconSet.search("zzzz-no-such-icon").isEmpty)
    }

    /// The page's copy of some outlines is generated from the font's tables by
    /// `like-button-host generate-page-assets` so it matches `TablerIconSet` on every platform.
    @Test func outlinesReadFromTheFontAreTheOnesAMacDraws() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/tablerIconPaths.js")
        let source = try String(contentsOf: file, encoding: .utf8)
        var compared = 0
        for line in source.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: /\s*"([a-z0-9-]+)": "([^"]+)",/) else { continue }
            let name = String(match.1)
            #expect(TablerIconSet.pathData(named: name) == String(match.2), "\(name)")
            compared += 1
        }
        #expect(compared > 30)
    }

    @Test func anIconIsAnSVGDocumentOfOneFilledPath() throws {
        let svg = try #require(TablerIconSet.svg(named: "heart", fill: "#FF3B30"))
        let path = try #require(TablerIconSet.pathData(named: "heart"))
        #expect(svg == ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><path fill="#FF3B30" fill-rule="nonzero" d="\##(path)"/></svg>"##)
        #expect(path.hasPrefix("M") && path.hasSuffix("Z"))
        // Every number is inside the square the icon is drawn on, give or take its line's width.
        let numberCharacters = Set("0123456789.-")
        let numbers = path.split(whereSeparator: { !numberCharacters.contains($0) }).compactMap { Double($0) }
        #expect(numbers.count > 8)
        #expect(numbers.allSatisfy { $0 > -1 && $0 < 25 })
        // At another size the same outline is scaled.
        let large = try #require(TablerIconSet.svg(named: "heart", fill: "#FF3B30", side: 48))
        #expect(large.contains(#"viewBox="0 0 48 48""#))
    }

    @Test func numbersAreWrittenToTwoPlacesAndWholeWhenTheyAre() {
        #expect(TablerIconSet.number(12) == "12")
        #expect(TablerIconSet.number(12.004) == "12")
        #expect(TablerIconSet.number(12.5) == "12.50")
        #expect(TablerIconSet.number(0.126) == "0.13")
        #expect(TablerIconSet.number(-3.25) == "-3.25")
        #expect(TablerIconSet.number(-0.001) == "0")
        #expect(TablerIconSet.number(100) == "100")
    }

    @Test func aContourStartsAtAPointOnTheCurveAndPassesBetweenTwoControlPoints() {
        func on(_ x: Double, _ y: Double) -> (point: Point, isOnCurve: Bool) { (Point(x: x, y: y), true) }
        func off(_ x: Double, _ y: Double) -> (point: Point, isOnCurve: Bool) { (Point(x: x, y: y), false) }

        // Straight sides only.
        #expect(TrueTypeOutlines.segments(ofContour: [on(0, 0), on(10, 0), on(10, 10)]) == [
            .move(Point(x: 0, y: 0)), .line(Point(x: 10, y: 0)), .line(Point(x: 10, y: 10)), .close,
        ])
        // A control point between two points on the curve, and one that leads back to the start.
        #expect(TrueTypeOutlines.segments(ofContour: [on(0, 0), off(5, 5), on(10, 0), off(5, -5)]) == [
            .move(Point(x: 0, y: 0)),
            .curve(control: Point(x: 5, y: 5), to: Point(x: 10, y: 0)),
            .curve(control: Point(x: 5, y: -5), to: Point(x: 0, y: 0)),
            .close,
        ])
        // Two control points in a row: the curve passes through their middle.
        #expect(TrueTypeOutlines.segments(ofContour: [on(0, 0), off(0, 10), off(10, 10), on(10, 0)]) == [
            .move(Point(x: 0, y: 0)),
            .curve(control: Point(x: 0, y: 10), to: Point(x: 5, y: 10)),
            .curve(control: Point(x: 10, y: 10), to: Point(x: 10, y: 0)),
            .close,
        ])
        // A contour that begins off the curve starts at its last point when that is on it…
        #expect(TrueTypeOutlines.segments(ofContour: [off(5, 5), on(10, 0), on(0, 0)]) == [
            .move(Point(x: 0, y: 0)),
            .curve(control: Point(x: 5, y: 5), to: Point(x: 10, y: 0)),
            .close,
        ])
        // …and otherwise at the middle of its last and first.
        #expect(TrueTypeOutlines.segments(ofContour: [off(0, 10), off(10, 10), off(10, 0), off(0, 0)]) == [
            .move(Point(x: 0, y: 5)),
            .curve(control: Point(x: 0, y: 10), to: Point(x: 5, y: 10)),
            .curve(control: Point(x: 10, y: 10), to: Point(x: 10, y: 5)),
            .curve(control: Point(x: 10, y: 0), to: Point(x: 5, y: 0)),
            .curve(control: Point(x: 0, y: 0), to: Point(x: 0, y: 5)),
            .close,
        ])
        #expect(TrueTypeOutlines.segments(ofContour: []).isEmpty)
    }

    @Test func whatIsNotAFontOrIsCutShortReadsAsNoFont() throws {
        #expect(TrueTypeOutlines(Data()) == nil)
        #expect(TrueTypeOutlines(Data("not a font at all, only some text".utf8)) == nil)
        let directory = try #require(TablerIconSet.directory)
        let font = try Data(contentsOf: directory.appending(path: "tabler-icons.ttf"))
        #expect(TrueTypeOutlines(font.prefix(200)) == nil)
        // A font cut off in its outlines still opens; the glyphs past the cut read as none.
        let cut = try #require(TrueTypeOutlines(font.prefix(font.count / 2)))
        let whole = try #require(TrueTypeOutlines(font))
        let glyphs = TablerIconSet.codePoints.values.compactMap { whole.glyph(of: $0) }
        #expect(glyphs.count == TablerIconSet.codePoints.count)
        #expect(glyphs.contains { cut.outline(ofGlyph: $0) == nil })
        #expect(whole.glyph(of: 0x41) == nil)
        #expect(whole.outline(ofGlyph: -1) == nil)
        #expect(whole.outline(ofGlyph: 1_000_000) == nil)
    }
}
