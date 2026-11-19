import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// Draws views into bitmaps without a screen. Set `LIKE_BUTTON_RENDER_DIRECTORY`
/// to also write each bitmap there as a PNG for inspection.
@MainActor
@Suite struct RenderingTests {
    private let reactions = Reaction.standard

    private func render(_ view: NSView, named name: String) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        return bitmap
    }

    /// The opacity at the middle of a cell's lower edge, inside the button body and clear of the symbol.
    private func bodyAlpha(of bitmap: NSBitmapImageRep, cell index: Int) -> CGFloat {
        let scale = CGFloat(bitmap.pixelsWide) / (ReactionDropView.cellSize * CGFloat(reactions.count))
        let x = Int(ReactionDropView.cellSize * (CGFloat(index) + 0.5) * scale)
        let y = bitmap.pixelsHigh - Int(4 * scale)
        return bitmap.colorAt(x: x, y: y)?.alphaComponent ?? -1
    }

    @Test func collapsedButtonLeavesTheOtherCellsTransparent() throws {
        let view = ReactionDropView(reactions: reactions)
        let bitmap = try render(view, named: "button-collapsed")
        #expect(bodyAlpha(of: bitmap, cell: 0) > 0.9)
        for index in 1..<reactions.count {
            #expect(bodyAlpha(of: bitmap, cell: index) == 0)
        }
    }

    @Test func expandedButtonDrawsEveryCell() throws {
        let view = ReactionDropView(reactions: reactions)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(
            pasteboard: pasteboard,
            location: NSPoint(x: ReactionDropView.cellSize * 2.5, y: ReactionDropView.cellSize / 2)
        )
        view.expand()
        _ = view.draggingUpdated(drag)
        let bitmap = try render(view, named: "button-expanded")
        for index in reactions.indices {
            #expect(bodyAlpha(of: bitmap, cell: index) > 0.9)
        }
    }

    /// The distance in points from the top of a rendered history to the reaction bar:
    /// the first row, scanning down the bar's first segment, that differs from the background.
    private func reactionBarOffset(in bitmap: NSBitmapImageRep, height: CGFloat) throws -> CGFloat {
        let x = bitmap.pixelsWide * 14 / 100
        let background = try #require(bitmap.colorAt(x: x, y: 0))
        let row = (0..<bitmap.pixelsHigh).first { bitmap.colorAt(x: x, y: $0) != background }
        return CGFloat(try #require(row)) * height / CGFloat(bitmap.pixelsHigh)
    }

    @Test func reactionBarStaysAtTheTopOfAnEmptyHistory() throws {
        let temporary = try TemporaryStore()
        let history = History(store: temporary.store, reactions: reactions)
        let hosting = NSHostingView(rootView: HistoryView(history: history))
        hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 520)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try render(hosting, named: "history-empty")
        #expect(try reactionBarOffset(in: bitmap, height: 520) < 20)
    }

    @Test func historyShowsStoredItems() throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "photo.png")
        try imageData(.png).write(to: photo)
        let application = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        // Explicit dates fix the order: the image is the oldest item and the text the newest.
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try temporary.store.save(
            Capture(content: .file(photo)), reaction: reactions[1], method: .drop, application: application, date: start
        )
        try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/article")!), title: "An article"),
            reaction: reactions[3], method: .drop, application: application, date: start.addingTimeInterval(60)
        )
        try temporary.store.save(
            Capture(content: .text("A sentence worth keeping.")), reaction: reactions[0], method: .clipboard,
            date: start.addingTimeInterval(120)
        )

        let history = History(store: temporary.store, reactions: reactions)
        #expect(history.items.count == 3)
        #expect(history.items(withReaction: reactions[3].id).map(\.payload) == [.link(URL(string: "https://example.com/article")!)])
        #expect(history.items(withReaction: reactions[4].id).isEmpty)
        #expect(history.symbol(of: history.items[0]) == reactions[0].symbol)

        let hosting = NSHostingView(rootView: HistoryView(history: history))
        hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try render(hosting, named: "history")
        // The image item is the oldest, so its thumbnail is in the third cell of the first row.
        let thumbnail = try #require(bitmap.colorAt(x: bitmap.pixelsWide * 5 / 6, y: bitmap.pixelsHigh * 3 / 10))
        #expect(thumbnail.redComponent > 0.8 && thumbnail.greenComponent < 0.2)

        try history.remove(history.items[0])
        #expect(history.items.count == 2)
    }

    /// A store holding one red image under the second reaction and one text under the first.
    private func storeWithAnImageAndAText() throws -> TemporaryStore {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "photo.png")
        try imageData(.png).write(to: photo)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try temporary.store.save(Capture(content: .file(photo)), reaction: reactions[1], method: .drop, date: start)
        try temporary.store.save(
            Capture(content: .text("A sentence worth keeping.")), reaction: reactions[0], method: .clipboard,
            date: start.addingTimeInterval(60)
        )
        return temporary
    }

    /// The colour in the middle of the first cell's thumbnail in a rendered 760 by 420 history.
    private func firstThumbnailColor(of history: History, named name: String) throws -> NSColor {
        let hosting = NSHostingView(rootView: HistoryView(history: history))
        hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 420)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try render(hosting, named: name)
        return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 6, y: bitmap.pixelsHigh * 3 / 10))
    }

    @Test func historyShowsOnlyTheSelectedReaction() throws {
        let temporary = try storeWithAnImageAndAText()
        let isRed = { (color: NSColor) in color.redComponent > 0.8 && color.greenComponent < 0.2 }

        // Every item: the newer text is first, so the first cell is not the image.
        let everything = History(store: temporary.store, reactions: reactions)
        #expect(everything.visibleItems.count == 2)
        #expect(!isRed(try firstThumbnailColor(of: everything, named: "history-all")))

        // The image's reaction: the image is the only item, so it is first.
        let images = History(store: temporary.store, reactions: reactions)
        images.selectedReactionIdentifier = reactions[1].id
        #expect(images.visibleItems.count == 1)
        #expect(images.visibleItems.first?.id.hasSuffix(" photo.png") == true)
        #expect(isRed(try firstThumbnailColor(of: images, named: "history-selected-reaction")))

        // A reaction with nothing under it shows no item at all.
        let nothing = History(store: temporary.store, reactions: reactions)
        nothing.selectedReactionIdentifier = reactions[4].id
        #expect(nothing.visibleItems.isEmpty)
        #expect(!isRed(try firstThumbnailColor(of: nothing, named: "history-empty-reaction")))
    }

    @Test func aVideoIsToldFromOtherFilesByItsName() {
        for name in ["video.mp4", "video.mov", "video.webm", "video.mkv", "Clip.MP4", "holiday.m4v"] {
            #expect(History.isVideo(fileName: name), "\(name)")
        }
        for name in ["notes.txt", "report.pdf", "photo.png", "song.mp3", "mp4", "video", ""] {
            #expect(!History.isVideo(fileName: name), "\(name)")
        }
    }
}
