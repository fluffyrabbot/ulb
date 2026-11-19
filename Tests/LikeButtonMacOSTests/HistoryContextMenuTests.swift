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
    /// reached over the cells above and below it for clicks.
    @Test func theMenuOfACellActsOnThatCellEvenAboveATallImage() async throws {
        let temporary = try TemporaryStore()
        let tall = temporary.directory.appending(path: "tall.png")
        try pngData(width: 90, height: 160).write(to: tall)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // Newest first, three to a row at this width: the note is the first cell of the
        // first row and the tall image the first cell of the second, directly below it.
        try temporary.store.save(Capture(content: .file(tall)), reaction: reactions[1], method: .drop, date: start)
        for (offset, text) in ["a filler", "another filler", "the note above"].enumerated() {
            try temporary.store.save(
                Capture(content: .text(text)), reaction: reactions[0], method: .clipboard,
                date: start.addingTimeInterval(Double(offset + 1) * 60)
            )
        }
        let history = History(store: temporary.store, reactions: reactions)
        #expect(history.items.map(\.payload).first == .text("the note above"))
        let tallImage = try #require(history.items.last)
        #expect(tallImage.payload == .image(fileName: temporary.store.fileURL(of: tallImage).lastPathComponent))
        #expect(tallImage.id.hasSuffix(" tall.png"))

        let hosting = NSHostingView(rootView: HistoryView(history: history))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520), styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        // The middle of the first cell's thumbnail: below the reaction bar, in window coordinates.
        let point = NSPoint(x: 130, y: 520 - 49 - 12 - 8 - 55)
        let menu = try contextMenu(of: hosting, in: window, at: point)
        let delete = try #require(menu.items.firstIndex { $0.title == "Move to Trash" })
        menu.performActionForItem(at: delete)

        let remaining = try temporary.store.items().map(\.payload)
        #expect(!remaining.contains(.text("the note above")))
        #expect(remaining.contains(tallImage.payload))
        // In the Trash, from where it can be put back.
        let trashed = try FileManager.default.contentsOfDirectory(atPath: temporary.directory.appending(path: "Trash").path(percentEncoded: false))
        #expect(trashed.count == 1 && trashed[0].hasSuffix(" the note above.txt"))
        #expect(remaining.count == 3)
    }
}
