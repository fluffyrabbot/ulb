import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The history's context menu, reached as a right-click reaches it: by position.
@MainActor
@Suite struct HistoryContextMenuTests {
    private let reactions = Reaction.standard

    /// An opaque image of the given size, as PNG data.
    private func pngData(width: Int, height: Int) throws -> Data {
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        NSColor.blue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(representation.representation(using: .png, properties: [:]))
    }

    /// The context menu the history gives a right-click at a point in the window.
    private func contextMenu(of hosting: NSView, in window: NSWindow, at point: NSPoint) throws -> NSMenu {
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        var view = hosting.hitTest(hosting.convert(point, from: nil))
        while let current = view {
            if let menu = current.menu(for: event) {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
                return menu
            }
            view = current.superview
        }
        throw CocoaError(.featureUnsupported)
    }

    /// The report this guards against: the menu of one entry acted on the tall image below it.
    /// An image scaled to fill its thumbnail is drawn clipped, but a tall one still
    /// reached over the cells above and below it for clicks. What keeps it in is the
    /// cell's own shape for clicks (`ItemCell.body`): this fails without it.
    @Test func theMenuOfACellActsOnThatCellEvenAboveATallImage() async throws {
        let temporary = try TemporaryStore()
        let tall = temporary.directory.appending(path: "tall.png")
        try pngData(width: 90, height: 320).write(to: tall)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // Newest first, two to a row beside the sidebar at this width: the note is the
        // first cell of the first row and the tall image the first of the second.
        try temporary.store.save(Capture(content: .file(tall)), reaction: reactions[1], method: .drop, date: start)
        try temporary.store.save(Capture(content: .text("a filler")), reaction: reactions[0], method: .clipboard, date: start.addingTimeInterval(60))
        // Only the note has a page, so only its menu offers Open Page.
        try temporary.store.save(
            Capture(content: .text("the note above"), pageURL: URL(string: "https://example.com/note")),
            reaction: reactions[0], method: .clipboard, date: start.addingTimeInterval(120)
        )
        let history = History(store: temporary.store)
        #expect(history.items.map(\.payload).first == .text("the note above"))
        let tallImage = try #require(history.items.last)
        #expect(tallImage.payload == .image(fileName: temporary.store.fileURL(of: tallImage).lastPathComponent))
        #expect(tallImage.id.rawValue.hasSuffix(" tall.png"))
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: tallImage), side: ThumbnailView.side, scale: 2)

        // The window at its narrowest, where the grid beside the sidebar has two columns.
        let size = NSSize(width: 620, height: 520)
        let hosting = NSHostingView(rootView: HistoryView(history: history))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(history.columnCount == 2)

        // Down the first column of the grid, the first point with a cell's menu is the
        // top of the first cell; its thumbnail's middle is some 70 points below.
        let x = try #require(stride(from: 150.0, to: 400, by: 10).first { x in
            (try? contextMenu(of: hosting, in: window, at: NSPoint(x: x, y: size.height - 200)))?.items.contains { $0.title == "Move to Trash" } == true
        })
        let top = try #require(stride(from: size.height - 30, to: 0, by: -4).first { y in
            (try? contextMenu(of: hosting, in: window, at: NSPoint(x: x, y: y)))?.items.contains { $0.title == "Move to Trash" } == true
        })
        let point = NSPoint(x: x, y: top - 70)
        let menu = try contextMenu(of: hosting, in: window, at: point)
        #expect(menu.items.contains { $0.title == "Open Page" }, "the menu at the note's thumbnail is the note's")
        let trash = try #require(menu.items.firstIndex { $0.title == "Move to Trash" })
        menu.performActionForItem(at: trash)

        let remaining = try temporary.store.items().map(\.payload)
        #expect(!remaining.contains(.text("the note above")))
        #expect(remaining.contains(tallImage.payload))
        #expect(remaining.count == 2)
        // In the Trash, from where it can be put back.
        let trashed = try FileManager.default.contentsOfDirectory(atPath: temporary.directory.appending(path: "Trash").path(percentEncoded: false))
        #expect(trashed.count == 1 && trashed[0].hasSuffix(" the note above.txt"))
    }

    /// A window of the history as the tests draw it: laid out, never shown.
    private func window(of history: History, size: NSSize) async throws -> (NSWindow, NSView) {
        let hosting = NSHostingView(rootView: HistoryView(history: history))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (window, hosting)
    }

    @Test func moveToListsEveryReactionAndMovesTheCellsItem() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.save(Capture(content: .text("a note")), reaction: reactions[0], method: .clipboard)
        let history = History(store: temporary.store)
        let size = NSSize(width: 760, height: 520)
        let (window, hosting) = try await window(of: history, size: size)

        let point = try #require(stride(from: size.height - 30, to: 0, by: -4).lazy.map { NSPoint(x: 300, y: $0) }.first { point in
            (try? self.contextMenu(of: hosting, in: window, at: point))?.items.contains { $0.title == "Move To" } == true
        })
        let menu = try contextMenu(of: hosting, in: window, at: point)
        let moveTo = try #require(menu.items.first { $0.title == "Move To" }?.submenu)
        moveTo.delegate?.menuNeedsUpdate?(moveTo)
        moveTo.update()
        #expect(moveTo.items.map(\.title) == reactions.map(\.title))
        // The reaction the item is under already cannot be chosen.
        #expect(moveTo.items.map(\.isEnabled) == [false, true, true, true, true])
        moveTo.performActionForItem(at: 2)

        #expect(try temporary.store.items().map(\.reactionIdentifier) == [reactions[2].id])
        #expect(history.items.map(\.reactionIdentifier) == [reactions[2].id])
        #expect(history.selection == [history.items[0].id])
    }

    /// A record of a reaction given on a site is copied when it is filed, and its menu says so.
    @Test func theMenuOfARecordCopiesItToAReaction() async throws {
        let temporary = try TemporaryStore()
        let post = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        try temporary.store.record(.likeOnX, givenTo: post, title: "NASA on X")
        let history = History(store: temporary.store)
        let size = NSSize(width: 760, height: 520)
        let (window, hosting) = try await window(of: history, size: size)

        let point = try #require(stride(from: size.height - 30, to: 0, by: -4).lazy.map { NSPoint(x: 300, y: $0) }.first { point in
            (try? self.contextMenu(of: hosting, in: window, at: point))?.items.contains { $0.title == "Copy To" } == true
        })
        let menu = try contextMenu(of: hosting, in: window, at: point)
        #expect(!menu.items.contains { $0.title == "Move To" })
        let copyTo = try #require(menu.items.first { $0.title == "Copy To" }?.submenu)
        copyTo.delegate?.menuNeedsUpdate?(copyTo)
        copyTo.update()
        #expect(copyTo.items.map(\.title) == reactions.map(\.title))
        copyTo.performActionForItem(at: 1)

        #expect(Set(try temporary.store.items().map(\.reactionIdentifier)) == ["x-like", reactions[1].id])
    }

    @Test func reviewFromHereBeginsAReviewAtTheCellsItem() async throws {
        let temporary = try TemporaryStore()
        for (index, text) in ["older", "newer"].enumerated() {
            try temporary.store.save(
                Capture(content: .text(text)), reaction: reactions[0], method: .clipboard,
                date: Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 60)
            )
        }
        let history = History(store: temporary.store)
        let size = NSSize(width: 760, height: 520)
        let (window, hosting) = try await window(of: history, size: size)
        // A review begun any other way starts at the selected item, the older one here.
        history.select(history.visibleItems[1].id)

        // The first cell, of the newer item, is the one beside the sidebar.
        let point = try #require(stride(from: size.height - 30, to: 0, by: -4).lazy.map { NSPoint(x: 300, y: $0) }.first { point in
            (try? self.contextMenu(of: hosting, in: window, at: point))?.items.contains { $0.title == "Review from Here" } == true
        })
        let menu = try contextMenu(of: hosting, in: window, at: point)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Review from Here" }))

        #expect(history.isReviewing)
        #expect(history.reviewedItem?.payload == .text("newer"))
        #expect(history.reviewPosition?.place == 1)
    }
}
