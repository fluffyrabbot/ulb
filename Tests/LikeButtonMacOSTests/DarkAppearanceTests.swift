import AppKit
import SwiftUI
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// What is drawn differently in the dark appearance so that it can still be seen.
@MainActor
@Suite struct DarkAppearanceTests {
    private let dark = NSAppearance(named: .darkAqua)
    private let light = NSAppearance(named: .aqua)

    /// A picture 480 by 320: a box and a word in one colour, on nothing or on a filled
    /// sheet that leaves a margin of nothing around it.
    private func picture(lines: NSColor, sheet: NSColor? = nil, margin: CGFloat = 0) throws -> NSBitmapImageRep {
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        if let sheet {
            sheet.setFill()
            NSRect(x: margin, y: margin, width: 480 - 2 * margin, height: 320 - 2 * margin).fill()
        }
        lines.setStroke()
        let box = NSBezierPath(roundedRect: NSRect(x: 60, y: 70, width: 360, height: 180), xRadius: 12, yRadius: 12)
        box.lineWidth = 4
        box.stroke()
        ("A diagram" as NSString).draw(
            at: NSPoint(x: 150, y: 140), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 32), .foregroundColor: lines]
        )
        return representation
    }

    private func ink(lines: NSColor, sheet: NSColor? = nil, margin: CGFloat = 0) throws -> PictureInk {
        let image = try #require(try picture(lines: lines, sheet: sheet, margin: margin).cgImage)
        return try #require(PictureInk(image))
    }

    @Test func theInkOfAPictureIsHowMuchOfItIsDrawnAndHowLightThatIs() throws {
        let black = try ink(lines: .black)
        #expect(black.coverage > 0 && black.coverage < 0.2)
        #expect(black.luminance < 0.1)

        let white = try ink(lines: .white)
        #expect(abs(white.coverage - black.coverage) < 0.01)
        #expect(white.luminance > 0.9)

        let opaque = try ink(lines: .black, sheet: .white)
        #expect(opaque.coverage > 0.99)
        #expect(opaque.luminance > 0.8)

        // A picture of a window: a sheet with a margin of nothing, as its shadow leaves.
        let window = try ink(lines: .black, sheet: .white, margin: 30)
        #expect(window.coverage > ThumbnailBacking.greatestCoverage && window.coverage < 0.8)

        let nothing = try ink(lines: .clear)
        #expect(nothing.coverage == 0)
        #expect(nothing.luminance == 0)
    }

    @Test func linesOnNothingAreBackedOnlyInTheAppearanceTheyWouldBeLostIn() throws {
        let black = try ink(lines: .black)
        #expect(ThumbnailBacking(of: black, inDarkAppearance: true) == .light)
        #expect(ThumbnailBacking(of: black, inDarkAppearance: false) == nil)

        let white = try ink(lines: .white)
        #expect(ThumbnailBacking(of: white, inDarkAppearance: false) == .dark)
        #expect(ThumbnailBacking(of: white, inDarkAppearance: true) == nil)

        // Lines of a middling colour are seen on either.
        let blue = try ink(lines: .systemBlue)
        #expect(ThumbnailBacking(of: blue, inDarkAppearance: true) == nil)
        #expect(ThumbnailBacking(of: blue, inDarkAppearance: false) == nil)
    }

    @Test func aPictureThatFillsItsFrameOrNearlyIsLeftAsItIs() throws {
        for isDark in [true, false] {
            #expect(ThumbnailBacking(of: try ink(lines: .black, sheet: .white), inDarkAppearance: isDark) == nil)
            #expect(ThumbnailBacking(of: try ink(lines: .white, sheet: .black), inDarkAppearance: isDark) == nil)
            #expect(ThumbnailBacking(of: try ink(lines: .white, sheet: .black, margin: 30), inDarkAppearance: isDark) == nil)
            #expect(ThumbnailBacking(of: PictureInk(coverage: 0, luminance: 0), inDarkAppearance: isDark) == nil)
        }
        #expect(ThumbnailBacking(of: PictureInk(coverage: 0.59, luminance: 0.39), inDarkAppearance: true) == .light)
        #expect(ThumbnailBacking(of: PictureInk(coverage: 0.6, luminance: 0.39), inDarkAppearance: true) == nil)
        #expect(ThumbnailBacking(of: PictureInk(coverage: 0.59, luminance: 0.4), inDarkAppearance: true) == nil)
        #expect(ThumbnailBacking(of: PictureInk(coverage: 0.59, luminance: 0.71), inDarkAppearance: false) == .dark)
        #expect(ThumbnailBacking(of: PictureInk(coverage: 0.59, luminance: 0.7), inDarkAppearance: false) == nil)
    }

    /// A file's icon is made to be seen on anything, and is mostly nothing: measured,
    /// a dark one would be given a backing it has no use for.
    @Test func onlyAPicturesThumbnailIsMeasured() throws {
        let thumbnail = NSImage(size: NSSize(width: 480, height: 320))
        thumbnail.addRepresentation(try picture(lines: .black))
        #expect(ThumbnailView.ink(of: thumbnail, thumbnailOf: URL(fileURLWithPath: "/tmp/diagram.png")) != nil)
        #expect(ThumbnailView.ink(of: thumbnail, thumbnailOf: URL(fileURLWithPath: "/tmp/archive.zip")) == nil)
        #expect(ThumbnailView.ink(of: thumbnail, thumbnailOf: URL(fileURLWithPath: "/tmp/notes.txt")) == nil)
    }

    /// The part of a bitmap, from 0 to 1, whose pixels are drawn and as light as asked,
    /// taken on a coarse grid. The drawing has no window behind it, so where nothing is
    /// drawn it is see-through, which is neither light nor dark.
    private func part(of bitmap: NSBitmapImageRep, where isCounted: (CGFloat) -> Bool) -> Double {
        var counted = 0
        var all = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                all += 1
                let lightness = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                if color.alphaComponent > 0.9, isCounted(lightness) { counted += 1 }
            }
        }
        return all > 0 ? Double(counted) / Double(all) : 0
    }

    /// The history of a store holding one picture, drawn in an appearance.
    private func history(showing picture: NSBitmapImageRep, in appearance: NSAppearance?, named name: String) async throws -> NSBitmapImageRep {
        let temporary = try TemporaryStore()
        defer { withExtendedLifetime(temporary) {} }
        let file = temporary.directory.appending(path: "diagram.png")
        try #require(picture.representation(using: .png, properties: [:])).write(to: file)
        try temporary.store.save(Capture(content: .file(file)), reaction: Reaction.standard[1], method: .drop)
        let history = History(store: temporary.store)
        // Made beforehand, so the drawing does not depend on how long a thumbnail takes.
        for scale in [1.0, 2.0] {
            _ = await history.thumbnails.thumbnail(
                of: history.store.fileURL(of: history.items[0]), side: ThumbnailView.side, scale: scale
            )
        }
        return try await render(history, size: NSSize(width: 300, height: 260), appearance: appearance, named: name)
    }

    /// The report this guards against: a diagram in black on nothing, saved from a
    /// white page, was black on near-black in the dark appearance.
    @Test func inTheDarkAppearanceBlackLinesOnNothingAreDrawnOnPaper() async throws {
        let black = try picture(lines: .black)
        let inTheDark = try await history(showing: black, in: dark, named: "dark-black-lines")
        #expect(part(of: inTheDark) { $0 > 0.85 } > 0.3, "the picture has paper behind it")

        // In the light appearance the window is light already, and nothing is added:
        // no slate, and no paper that is not the window's own.
        let inTheLight = try await history(showing: black, in: light, named: "light-black-lines")
        #expect(part(of: inTheLight) { $0 < 0.3 } < 0.1)
    }

    @Test func inTheLightAppearanceWhiteLinesOnNothingAreDrawnOnSlate() async throws {
        let white = try picture(lines: .white)
        let inTheLight = try await history(showing: white, in: light, named: "light-white-lines")
        #expect(part(of: inTheLight) { $0 < 0.3 } > 0.3, "the picture has slate behind it")

        let inTheDark = try await history(showing: white, in: dark, named: "dark-white-lines")
        #expect(part(of: inTheDark) { $0 > 0.85 } < 0.1, "only the lines are light")
    }

    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// How light the drawing of a window is at a point of one of its views.
    private func lightness(of bitmap: NSBitmapImageRep, at point: NSPoint, of view: NSView, in window: NSWindow) throws -> CGFloat {
        let frame = try #require(window.contentView?.superview)
        let place = frame.convert(point, from: view)
        let scale = CGFloat(bitmap.pixelsWide) / frame.bounds.width
        let fromTop = frame.isFlipped ? place.y : frame.bounds.height - place.y
        let color = try #require(bitmap.colorAt(x: Int(place.x * scale), y: Int(fromTop * scale))?.usingColorSpace(.deviceRGB))
        return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
    }

    /// The report this guards against: a row lifted to be dragged was drawn in the
    /// window's colour, which in the dark appearance is darker than the rows it is
    /// lifted from, so it looked sunk among them.
    @Test func inTheDarkAppearanceARowBeingDraggedIsLighterThanTheRowsAtRest() async throws {
        let temporary = try TemporaryStore()
        defer { withExtendedLifetime(temporary) {} }
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let window = SettingsWindow(
            catalog: catalog,
            clickController: ClickController(preferences: preferences, captureController: CaptureController(store: temporary.store)),
            recordingController: RecordingController(settings: temporary.settings, preferences: preferences)
        ) { BrowserIntegration.Installation(browserNames: []) }
        window.appearance = dark
        window.pane = .reactions
        let content = try #require(window.contentView)
        var handles: [RowDragArea.TrackingView] = []
        for _ in 0..<40 where handles.count < catalog.reactions.count {
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            handles = views(RowDragArea.TrackingView.self, in: content).sorted {
                $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
            }
        }
        try #require(handles.count == catalog.reactions.count)

        // Held, and moved too little to pass another row: the row is lifted where it is.
        let lifted = handles[1]
        let start = lifted.convert(NSPoint(x: lifted.bounds.midX, y: lifted.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, _ travelled: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start.x, y: start.y - travelled), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        lifted.mouseDown(with: try mouse(.leftMouseDown, 0))
        lifted.mouseDragged(with: try mouse(.leftMouseDragged, 2))
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let bitmap = try render(window, named: "dark-reactions-dragging")
        lifted.mouseUp(with: try mouse(.leftMouseUp, 2))

        // Beside a handle, in the row's margin, there is the row's ground and nothing else.
        func ground(beside handle: RowDragArea.TrackingView) throws -> CGFloat {
            try lightness(of: bitmap, at: NSPoint(x: handle.bounds.minX - 4, y: handle.bounds.midY), of: handle, in: window)
        }
        let atRest = try ground(beside: handles[3])
        #expect(atRest < 0.3, "the window is drawn in the dark appearance")
        #expect(try ground(beside: lifted) > atRest + 0.03)
    }
}
