import AppKit
import ImageIO
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

@Suite struct ApplicationHostTests {
    /// The outlines the core reads from the font itself must be the ones the system
    /// draws from it: the same steps, at the same points, for every icon of the set.
    @Test func everyIconsOutlineReadFromTheFontIsTheOneTheSystemDraws() throws {
        let outlines = try #require(TablerIconSet.outlines)
        let side = 24.0
        let height = outlines.ascender - outlines.descender
        #expect(TablerIconSet.catalog.count > 5000)
        var differing: [String] = []
        for icon in TablerIconSet.catalog {
            guard let system = TablerIcons.path(named: icon.name, side: side),
                  let glyph = outlines.glyph(of: icon.codePoint),
                  let segments = outlines.outline(ofGlyph: glyph)
            else {
                differing.append("\(icon.name): not drawn by both")
                continue
            }
            var expected: [(kind: String, points: [CGPoint])] = []
            system.applyWithBlock { element in
                let points = element.pointee.points
                switch element.pointee.type {
                case .moveToPoint: expected.append(("move", [points[0]]))
                case .addLineToPoint: expected.append(("line", [points[0]]))
                case .addQuadCurveToPoint: expected.append(("curve", [points[0], points[1]]))
                case .addCurveToPoint: expected.append(("cubic", [points[0], points[1], points[2]]))
                case .closeSubpath: expected.append(("close", []))
                @unknown default: expected.append(("unknown", []))
                }
            }
            func placed(_ point: TrueTypeOutlines.Point) -> CGPoint {
                CGPoint(x: point.x * side / outlines.unitsPerEm, y: (point.y - outlines.descender) * side / height)
            }
            let read: [(kind: String, points: [CGPoint])] = segments.map { segment in
                switch segment {
                case .move(let point): ("move", [placed(point)])
                case .line(let point): ("line", [placed(point)])
                case .curve(let control, let point): ("curve", [placed(control), placed(point)])
                case .close: ("close", [])
                }
            }
            let isSame = expected.count == read.count && zip(expected, read).allSatisfy { one, other in
                one.kind == other.kind && zip(one.points, other.points).allSatisfy {
                    abs($0.x - $1.x) < 0.001 && abs($0.y - $1.y) < 0.001
                }
            }
            if !isSame { differing.append("\(icon.name): \(expected.count) steps drawn, \(read.count) read") }
        }
        #expect(differing.isEmpty, "\(differing.count) icons differ, among them \(differing.prefix(5))")
    }

    @Test func theApplicationsHostSendsAPictureAtTheSizeTheBrowserDrawsIt() async throws {
        let temporary = try TemporaryStore()
        // As the application stores a picture: a PNG 128 pixels square.
        let large = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let encoded = try #require(large.tiffRepresentation)
        let stored = try #require(ReactionArtwork.pictureData(from: encoded))
        try temporary.store.setImage(stored, of: "star")
        let star = try #require(temporary.store.reactions().first { $0.id == "star" })

        let host = NativeMessagingHost(
            store: temporary.store, symbolStyle: { .icons }, recording: .file(temporary.directory.appending(path: "settings.json")),
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil, itemsDidChange: { _ in },
            picture: { ReactionArtwork.pictureData(from: $0, side: NativeMessagingHost.browserPictureSide) }
        )
        let picture = try #require(host.browserReactions().first { $0.id == star.id.rawValue }?.picture)
        let prefix = "data:image/png;base64,"
        #expect(picture.hasPrefix(prefix))
        let data = try #require(Data(base64Encoded: String(picture.dropFirst(prefix.count))))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 64 && image.height == 64)
    }
}
