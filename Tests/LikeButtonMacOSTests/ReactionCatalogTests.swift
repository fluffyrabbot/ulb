import AppKit
import Foundation
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// The Tabler icons bundled with the application.
@Suite struct TablerIconsTests {
    @Test func everyIconInTheCatalogIsInTheFont() throws {
        #expect(TablerIconSet.catalog.count > 5000)
        let missing = TablerIconSet.catalog.filter { TablerIcons.path(named: $0.name, side: 24) == nil }.map(\.name)
        #expect(missing.isEmpty, "\(missing.prefix(10))")
    }

    @Test func anIconFillsItsSquare() throws {
        let path = try #require(TablerIcons.path(named: "square", side: 24))
        let box = path.boundingBox
        // Tabler draws on a 24 unit grid with a 2 unit stroke, inset by 2 units.
        #expect(box.minX > 0 && box.minX < 4)
        #expect(box.minY > 0 && box.minY < 4)
        #expect(box.maxX > 20 && box.maxX < 24)
        #expect(box.maxY > 20 && box.maxY < 24)
    }
}

/// The reactions as the application shows and edits them.
@MainActor
@Suite struct ReactionCatalogTests {
    /// Context Packs kept in memory, with every list saved.
    private final class RecordingContextPacks: ContextPackProviding, @unchecked Sendable {
        let isAvailable = true
        private(set) var packs: [MCPContextPack]
        private(set) var saves = 0
        init(_ packs: [MCPContextPack]) { self.packs = packs }
        func contextPacks() -> [MCPContextPack] { packs }
        func saveContextPacks(_ packs: [MCPContextPack]) throws {
            self.packs = packs
            saves += 1
        }
    }

    @Test func aRemovedReactionLeavesThisStoresContextPacksAndNoOthers() throws {
        let temporary = try TemporaryStore()
        let packs = RecordingContextPacks([
            MCPContextPack(
                name: "assistant", title: "Assistant", allowedReactionIDs: ["heart", "star"],
                storePath: temporary.store.rootDirectory.path(percentEncoded: false)
            ),
            MCPContextPack(name: "elsewhere", title: "Elsewhere", allowedReactionIDs: ["heart"], storePath: "/another/store"),
        ])
        let catalog = ReactionCatalog(
            session: StoreSession(store: temporary.store, indexing: NoOpStoreIndexer()), settings: temporary.settings,
            contextPacks: packs
        )
        catalog.remove(try #require(catalog.reaction("heart")))
        #expect(catalog.lastProblem == nil)
        #expect(packs.packs.map(\.allowedReactionIDs) == [["star"], ["heart"]])

        // Removing a reaction no pack shares changes nothing.
        catalog.remove(try #require(catalog.reaction("bookmark")))
        #expect(packs.saves == 1)
    }

    @Test func theStyleIsAPreferenceAndDecidesEachFace() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        var changes = 0
        catalog.observe { changes += 1 }
        let love = try #require(catalog.reaction("heart"))
        #expect(catalog.symbolStyle == .emoji)
        #expect(catalog.face(of: love) == .emoji("❤️"))
        #expect(catalog.menuTitle(of: love) == "❤️ Love")

        catalog.symbolStyle = .icons
        #expect(changes == 1)
        #expect(HostSettingsStore(file: temporary.settings.file).read().symbolStyle == .icons)
        #expect(catalog.face(of: love) == .icon(ReactionIcon(name: "heart", tint: .red)))
        #expect(catalog.menuTitle(of: love) == "Love")

        // A picture is drawn in either style.
        catalog.setPicture(of: love, imageData: imageData(.png))
        #expect(catalog.lastProblem == nil)
        let pictured = try #require(catalog.reaction("heart"))
        #expect(catalog.face(of: pictured) == .picture(temporary.store.imageFile(of: pictured)))
        catalog.symbolStyle = .emoji
        #expect(catalog.face(of: pictured) == .picture(temporary.store.imageFile(of: pictured)))
        // Without an emoji, the icon is drawn even as emoji.
        var plain = pictured
        plain.emoji = nil
        plain.hasImage = false
        #expect(catalog.face(of: plain) == .icon(plain.icon))
    }

    @Test func addedReactionsGetTitlesNoOtherHasAndTheEditorStopsAtNine() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        #expect(catalog.addReaction()?.title == "New Reaction")
        #expect(catalog.addReaction()?.title == "New Reaction 2")
        #expect(catalog.reactions.count == 7)
        catalog.addReaction()
        catalog.addReaction()
        #expect(catalog.reactions.count == Reaction.maximumCount)
        #expect(catalog.addReaction() == nil)
        #expect(catalog.lastProblem == ReactionProblem.tooMany.message)
    }

    @Test func aListsDragReordersTheReactions() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        // Dragging the fourth and fifth to the top, as SwiftUI reports it.
        catalog.move(fromOffsets: IndexSet([3, 4]), toOffset: 0)
        #expect(catalog.reactions.map(\.id) == ["bookmark", "laugh", "thumbs-up", "heart", "star"])
        // Dragging the first below the third.
        catalog.move(fromOffsets: IndexSet([0]), toOffset: 3)
        #expect(catalog.reactions.map(\.id) == ["laugh", "thumbs-up", "bookmark", "heart", "star"])
        #expect(temporary.store.reactions().map(\.id) == catalog.reactions.map(\.id))
    }

    @Test func aFailedEditSaysWhyAndChangesNothing() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        var love = try #require(catalog.reaction("heart"))
        love.title = "like"
        catalog.update(love)
        #expect(catalog.lastProblem == "Like is already a reaction. Try another name.")
        #expect(catalog.reaction("heart")?.title == "Love")
        love.title = "Adore"
        catalog.update(love)
        #expect(catalog.lastProblem == nil)
        #expect(catalog.reaction("heart")?.folderName == "❤️ Adore")
    }

    @Test func aReactionMadeInTheFinderAppearsWithItsCountWhenTheStoreIsRead() async throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog)
        await history.waitUntilShown()
        var changes = 0
        catalog.observe { changes += 1 }
        let folder = temporary.store.rootDirectory.appending(path: "🎵 Music", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: folder.appending(path: "song.txt"))
        // What the application does when the store's folder changes.
        history.session.requestReload(preparing: true)
        await history.waitUntilShown()
        #expect(changes == 1)
        #expect(catalog.reactions.last?.id == "music")
        #expect(catalog.itemCounts["music"] == 1)
        // Reading the same folders again, as after an edit, is no change.
        catalog.reload()
        #expect(changes == 1)
    }

    @Test func theButtonFollowsTheReactionsAndKeepsItsFirstCellInPlace() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let side = ReactionDropView.cellSize
        let panel = ReactionPanel(reactions: catalog.buttonReactions, screenFrames: [screen], mainVisibleFrame: screen)
        panel.move(buttonTo: NSPoint(x: 200, y: 300))
        catalog.addReaction()
        panel.show(catalog.buttonReactions)
        #expect(panel.frame == NSRect(x: 200, y: 300, width: side * 6, height: side))
        #expect(panel.dropView.reactions.map(\.id) == catalog.reactions.map(\.id))
        catalog.remove(catalog.reactions[0])
        catalog.remove(catalog.reactions[0])
        panel.show(catalog.buttonReactions)
        #expect(panel.frame.width == side * 4)
        #expect(panel.dropView.reactionIndex(at: NSPoint(x: side * 0.5, y: 10)) == 0)

        // Opening leftward, the window grows and shrinks on the left of the first cell.
        panel.move(buttonTo: NSPoint(x: 1512 - side, y: 300))
        #expect(panel.frame == NSRect(x: 1512 - side * 4, y: 300, width: side * 4, height: side))
        catalog.addReaction()
        panel.show(catalog.buttonReactions)
        #expect(panel.frame == NSRect(x: 1512 - side * 5, y: 300, width: side * 5, height: side))
        #expect(panel.buttonOrigin == NSPoint(x: 1512 - side, y: 300))
        // One reaction more and a button that fitted on the right no longer does.
        panel.move(buttonTo: NSPoint(x: 1512 - side * 5, y: 300))
        #expect(panel.dropView.openingDirection == .rightward)
        catalog.addReaction()
        panel.show(catalog.buttonReactions)
        #expect(panel.dropView.openingDirection == .leftward)
        #expect(panel.buttonOrigin == NSPoint(x: 1512 - side * 5, y: 300))
    }

    @Test func itemOnlySnapshotPreservesCachedArtworkWhileReactionChangesInvalidateIt() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let love = try #require(catalog.reaction("heart"))
        catalog.setPicture(of: love, imageData: imageData(.png))
        let pictured = try #require(catalog.reaction("heart"))
        let pictureURL = temporary.store.imageFile(of: pictured)

        let cachedBefore = ReactionArtwork.image(of: .picture(pictureURL), side: 28)
        let saved = try temporary.store.save(Capture(content: .text("item")), reaction: pictured, method: .drop)
        catalog.apply(StoreSnapshot(reactions: catalog.reactions + catalog.externalReactions, groups: catalog.groups, items: [saved]), counts: [saved.reactionIdentifier: 1])

        let afterItemOnly = ReactionArtwork.image(of: .picture(pictureURL), side: 28)
        #expect(afterItemOnly === cachedBefore)
        #expect(catalog.itemCounts[pictured.id] == 1)

        var renamedLove = pictured
        renamedLove.title = "Adore"
        catalog.apply(StoreSnapshot(reactions: [renamedLove] + catalog.reactions.dropFirst(), groups: catalog.groups, items: [saved]), counts: [saved.reactionIdentifier: 1])
        let afterReactionChange = ReactionArtwork.image(of: .picture(pictureURL), side: 28)
        #expect(afterReactionChange !== cachedBefore)
    }
}

/// The pictures of Fluent UI Emoji as the application draws them.
@MainActor
@Suite struct FluentEmojiIconsTests {
    @Test func everyPictureIsDrawnWithinItsSquareAndLeavesAMargin() throws {
        for icon in FluentEmojiSet.catalog {
            let paths = try #require(FluentEmojiIcons.paths(named: icon.name, side: 24), "\(icon.name)")
            #expect(paths.count == icon.shapes.count)
            let box = paths.map(\.path.boundingBoxOfPath).reduce(CGRect.null) { $0.union($1) }
            #expect(box.minX >= 0.2 && box.minY >= 0.2 && box.maxX <= 23.8 && box.maxY <= 23.8, "\(icon.name) \(box)")
            // No picture is a speck: each fills most of what is left.
            #expect(max(box.width, box.height) > 15, "\(icon.name) \(box)")
        }
        #expect(FluentEmojiIcons.paths(named: "fox", side: 24) == nil)
    }

    @Test func aPictureIsDrawnTheRightWayUpInItsColour() throws {
        // The panda's ears are at the top of its picture, and its face has holes for the eyes.
        let image = try #require(FluentEmojiIcons.image(named: "fluent-panda", color: .systemRed, side: 64))
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        NSGraphicsContext.restoreGraphicsState()
        func inked(rows: Range<Int>) -> Int {
            var count = 0
            for y in rows { for x in 0..<64 where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { count += 1 } }
            return count
        }
        let whole = inked(rows: 0..<64)
        // Neither empty nor a filled square: lines, with the eyes and the face open.
        #expect(whole > 300 && whole < 2600, "\(whole)")
        let pixel = try #require((0..<64).lazy.compactMap { bitmap.colorAt(x: 32, y: $0) }.first { $0.alphaComponent > 0.9 })
        #expect(pixel.redComponent > 0.8 && pixel.blueComponent < 0.4)
        #expect(image.accessibilityDescription == "fluent-panda")
    }

    @Test func anIconOfEitherSetIsDrawnByItsName() {
        #expect(ReactionArtwork.image(ofIconNamed: "heart", color: .systemRed, side: 24) != nil)
        #expect(ReactionArtwork.image(ofIconNamed: "fluent-fox", color: .systemOrange, side: 24) != nil)
        #expect(ReactionArtwork.image(ofIconNamed: "no-such-icon", color: .systemRed, side: 24) == nil)
    }

    @Test func iconAndPictureArtworkIsCachedAndInvalidatedWhenChanged() throws {
        let firstIcon = try #require(ReactionArtwork.image(ofIconNamed: "heart", color: .systemRed, side: 28))
        let secondIcon = try #require(ReactionArtwork.image(ofIconNamed: "heart", color: .systemRed, side: 28))
        #expect(firstIcon === secondIcon)

        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: "custom.png")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try png.write(to: file)

        let cachedOne = ReactionArtwork.image(of: .picture(file), side: 28)
        let cachedTwo = ReactionArtwork.image(of: .picture(file), side: 28)
        #expect(cachedOne === cachedTwo)

        ReactionArtwork.invalidatePictures()
        let afterInvalidation = ReactionArtwork.image(of: .picture(file), side: 28)
        #expect(afterInvalidation !== cachedOne)
    }

    @Test func theAnimalsStandBesideTablersIconsInTheChoosingOfReactions() throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        catalog.symbolStyle = .icons
        let picker = ReactionPicker(catalog: catalog)
        picker.take(try #require(ReactionTemplate.template(identifiedBy: "animals")))
        picker.searchText = "animal"
        let window = ReactionPickerWindow(picker: picker)
        defer { window.close() }
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        _ = try render(window, named: "reaction-picker-animals-icons")
        window.appearance = NSAppearance(named: .darkAqua)
        content.layoutSubtreeIfNeeded()
        _ = try render(window, named: "reaction-picker-animals-icons-dark")
    }
}
