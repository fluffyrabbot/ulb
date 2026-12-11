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

    @Test func openingLeftwardTheCollapsedButtonIsItsLastCellAndTheFacesRunFromTheRight() throws {
        let view = ReactionDropView(reactions: reactions)
        view.openingDirection = .leftward
        let collapsed = try render(view, named: "button-collapsed-leftward")
        for index in reactions.indices {
            #expect((bodyAlpha(of: collapsed, cell: index) > 0.9) == (index == reactions.count - 1))
        }
        view.expand()
        let expanded = try render(view, named: "button-expanded-leftward")
        for index in reactions.indices {
            #expect(bodyAlpha(of: expanded, cell: index) > 0.9)
        }
    }

    @Test func inAColumnOpeningDownwardTheCollapsedButtonIsItsTopCellAndTheFacesRunDown() throws {
        let view = ReactionDropView(reactions: reactions)
        view.frame = NSRect(origin: .zero, size: ReactionDropView.expandedSize(reactionCount: reactions.count, orientation: .vertical))
        view.openingDirection = .downward
        /// The opacity just inside the left edge of a cell, at its middle, clear of the symbol.
        func edgeAlpha(of bitmap: NSBitmapImageRep, cell index: Int) -> CGFloat {
            let scale = CGFloat(bitmap.pixelsWide) / ReactionDropView.cellSize
            let cell = view.cellRect(at: index)
            // The bitmap's rows run down from the top; the view's coordinates rise.
            return bitmap.colorAt(x: Int(4 * scale), y: bitmap.pixelsHigh - Int(cell.midY * scale))?.alphaComponent ?? -1
        }
        let collapsed = try render(view, named: "button-collapsed-downward")
        #expect(view.cellRect(at: 0).maxY == view.bounds.maxY)
        for index in reactions.indices {
            #expect((edgeAlpha(of: collapsed, cell: index) > 0.9) == (index == 0))
        }
        view.expand()
        let expanded = try render(view, named: "button-expanded-downward")
        for index in reactions.indices {
            #expect(edgeAlpha(of: expanded, cell: index) > 0.9)
        }
    }

    /// How many pixels in a cell of the button are the green of the mark that confirms a save.
    private func greenPixelCount(in bitmap: NSBitmapImageRep, cell index: Int) -> Int {
        let scale = CGFloat(bitmap.pixelsWide) / (ReactionDropView.cellSize * CGFloat(reactions.count))
        var count = 0
        for x in Int(ReactionDropView.cellSize * CGFloat(index) * scale)..<Int(ReactionDropView.cellSize * CGFloat(index + 1) * scale) {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.9 else { continue }
                if color.greenComponent > 0.6 && color.redComponent < 0.45 && color.blueComponent < 0.5 { count += 1 }
            }
        }
        return count
    }

    @Test func aSaveIsConfirmedByACheckMarkOnItsReactionsCellAlone() throws {
        let view = ReactionDropView(reactions: reactions)
        view.showConfirmation(for: reactions[1])
        #expect(view.isExpanded && view.confirmedIndex == 1)
        let bitmap = try render(view, named: "button-confirmed")
        // The mark is a disc 18 points across, so some hundreds of pixels of green.
        #expect(greenPixelCount(in: bitmap, cell: 1) > 150)
        for index in reactions.indices where index != 1 {
            #expect(greenPixelCount(in: bitmap, cell: index) == 0)
        }
    }

    @Test func aReactionsNameIsDrawnOnABodyAsWideAsItNeeds() throws {
        let label = ReactionNameLabel()
        label.name = "Read Later"
        let body = try #require(label.contentView)
        #expect(body.frame.size == ReactionNameLabel.size(of: "Read Later"))
        let bitmap = try render(body, named: "button-name-label")
        // Opaque in the middle, where the name is, and clear at the corners its round ends leave.
        #expect((bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.9)
        #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
        // The name itself: pixels darker than the body, across the whole width the name
        // needs. Cut short, as it once was to "Read L…", it would be narrower.
        var darkColumns: [Int] = []
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.9 else { continue }
                if color.brightnessComponent < 0.5 {
                    darkColumns.append(x)
                    break
                }
            }
        }
        let scale = CGFloat(bitmap.pixelsWide) / body.frame.width
        let nameWidth = ("Read Later" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
        let drawnWidth = CGFloat((darkColumns.last ?? 0) - (darkColumns.first ?? 0)) / scale
        #expect(drawnWidth > nameWidth * 0.9 && drawnWidth <= nameWidth + 2)
    }

    /// Draws a history in an offscreen window of the given size, once every image and
    /// file thumbnail it shows has been made, so the drawing does not depend on timing.
    private func renderHistory(_ history: History, width: CGFloat = 960, height: CGFloat = 520, named name: String) async throws -> NSBitmapImageRep {
        for item in history.visibleItems {
            if case .image = item.payload {
                _ = await history.thumbnails.thumbnail(of: history.store.fileURL(of: item), side: ThumbnailView.side, scale: 2)
            }
        }
        let hosting = NSHostingView(rootView: HistoryView(history: history))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // The items' side asks for the shown items again when it appears.
        await history.waitUntilShown()
        try await Task.sleep(for: .milliseconds(300))
        return try render(hosting, named: name)
    }

    /// How many pixels of a bitmap are the pure red of the test image, counted on a coarse grid.
    private func redPixelCount(in bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                // Quick Look's thumbnail is colour managed, so the red is not exactly pure.
                if color.redComponent > 0.75 && color.greenComponent < 0.35 && color.blueComponent < 0.35 { count += 1 }
            }
        }
        return count
    }

    /// How many pixels of a bitmap are the system red the heart icon is tinted with.
    private func tintRedPixelCount(in bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.9 else { continue }
                if color.redComponent > 0.8 && color.greenComponent < 0.4 && color.blueComponent < 0.4 { count += 1 }
            }
        }
        return count
    }

    @Test func drawnAsIconsTheButtonShowsEachTintedIcon() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let view = ReactionDropView(reactions: catalog.buttonReactions)
        view.expand()
        view.setAppearance(faces: Dictionary(uniqueKeysWithValues: catalog.buttonReactions.map { ($0.id, catalog.face(of: $0)) }), destinations: [:])
        let emoji = try render(view, named: "button-emoji")
        catalog.symbolStyle = .icons
        view.setAppearance(faces: Dictionary(uniqueKeysWithValues: catalog.buttonReactions.map { ($0.id, catalog.face(of: $0)) }), destinations: [:])
        let icons = try render(view, named: "button-icons")
        // The red heart icon is drawn in the second cell, and nowhere as emoji would be.
        #expect(tintRedPixelCount(in: icons) > 20)
        #expect(emoji.pixelsWide == icons.pixelsWide)
    }

    @Test func theReactionsPaneRendersInEitherStyleAtThePanesWidth() async throws {
        let temporary = try storeWithAnImageAndAText()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        for style in SymbolStyle.allCases {
            catalog.symbolStyle = style
            let hosting = NSHostingView(rootView: ReactionsView(catalog: catalog))
            let size = NSSize(width: SettingsPane.width, height: hosting.fittingSize.height)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let bitmap = try render(hosting, named: "reactions-\(style.rawValue)")
            #expect(hosting.fittingSize.width == SettingsPane.width)
            if style == .icons { #expect(tintRedPixelCount(in: bitmap) > 20) }
        }
    }

    @Test func theSymbolPickerFitsItsPopoverOnEveryPage() async throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        // The picker opens on the emoji page when reactions are drawn as emoji, else on icons.
        for style in SymbolStyle.allCases {
            catalog.symbolStyle = style
            let picker = SymbolPicker(catalog: catalog, reactionIdentifier: "heart")
            let hosting = NSHostingView(rootView: picker)
            let size = hosting.fittingSize
            #expect(size.width <= 360, "\(style)")
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let bitmap = try render(hosting, named: "symbol-picker-\(style.rawValue)")
            if style == .icons { #expect(tintRedPixelCount(in: bitmap) > 20) }
        }
    }

    @Test func emptyHistoryRendersItsSidebarAndSaysThereIsNothingYet() async throws {
        let temporary = try TemporaryStore()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.visibleGroups.isEmpty)
        #expect(Reaction.standard.allSatisfy { history.count(in: .reaction($0.id)) == 0 })
        let bitmap = try await renderHistory(history, named: "history-empty")
        #expect(redPixelCount(in: bitmap) == 0)
    }

    /// The sidebar on its own: inside the split view it is drawn on a translucent
    /// material, which a drawing without a screen leaves blank.
    @Test func sidebarListsEveryReactionAndTheKindsInTheStoreWithTheirCounts() async throws {
        let temporary = try storeWithAnImageAndAText()
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let hosting = NSHostingView(rootView: HistorySidebar(history: history).frame(width: 220, height: 480))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        _ = try render(hosting, named: "history-sidebar")
        #expect(history.count(in: .reaction(reactions[1].id)) == 1)
        #expect(history.count(in: .kind(.images)) == 1)
        #expect(HistorySidebar.kinds(shownWith: { history.count(in: .kind($0)) }, section: history.section) == [.images, .text])
    }

    @Test func historyShowsStoredItems() async throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "photo.png")
        try imageData(.png).write(to: photo)
        let application = SourceApplication(identifier: "com.apple.Safari", name: "Safari")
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

        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.items.count == 3)
        #expect(history.items(in: .reaction(reactions[3].id)).map(\.payload) == [.link(URL(string: "https://example.com/article")!)])
        #expect(history.items(in: .reaction(reactions[4].id)).isEmpty)
        #expect(history.reaction(of: history.items[0])?.id == reactions[0].id)
        #expect(history.visibleGroups.map(\.items.count) == [3])

        let bitmap = try await renderHistory(history, named: "history")
        #expect(redPixelCount(in: bitmap) > 100, "the image's thumbnail is drawn")

        try await history.remove(history.items[0])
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

    @Test func historyShowsOnlyTheChosenSection() async throws {
        let temporary = try storeWithAnImageAndAText()

        let images = History(store: temporary.store)
        images.section = .reaction(reactions[1].id)
        await images.waitUntilShown()
        #expect(images.visibleItems.count == 1)
        #expect(images.visibleItems.first?.id.rawValue.hasSuffix(" photo.png") == true)
        #expect(redPixelCount(in: try await renderHistory(images, named: "history-chosen-reaction")) > 100)

        let text = History(store: temporary.store)
        text.section = .kind(.text)
        await text.waitUntilShown()
        #expect(text.visibleItems.map(\.payload) == [.text("A sentence worth keeping.")])
        #expect(redPixelCount(in: try await renderHistory(text, named: "history-chosen-kind")) == 0)

        let nothing = History(store: temporary.store)
        nothing.section = .reaction(reactions[4].id)
        await nothing.waitUntilShown()
        #expect(nothing.visibleItems.isEmpty)
        // The heading's emoji may show a few red pixels; a thumbnail shows over a hundred.
        #expect(redPixelCount(in: try await renderHistory(nothing, named: "history-empty-reaction")) < 10)
    }

    @Test func aSearchWithNoMatchShowsNoItemAndANarrowWindowStillDrawsOneColumn() async throws {
        let temporary = try storeWithAnImageAndAText()
        let history = History(store: temporary.store)
        history.searchText = "nothing like this"
        await history.waitUntilShown()
        #expect(history.visibleItems.isEmpty)
        #expect(redPixelCount(in: try await renderHistory(history, named: "history-no-match")) == 0)
        history.searchText = ""
        await history.waitUntilShown()
        #expect(redPixelCount(in: try await renderHistory(history, width: 620, named: "history-narrow")) > 100)
        #expect(HistoryContent.columnCount(width: 150) == 1)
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
