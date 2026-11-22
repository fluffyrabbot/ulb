import AppKit
import Foundation
import Testing
import LikeButtonCore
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
    @Test func theStyleIsAPreferenceAndDecidesEachFace() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, preferences: preferences)
        var changes = 0
        catalog.observe { changes += 1 }
        let love = try #require(catalog.reaction("heart"))
        #expect(catalog.symbolStyle == .emoji)
        #expect(catalog.face(of: love) == .emoji("❤️"))
        #expect(catalog.menuTitle(of: love) == "❤️ Love")

        catalog.symbolStyle = .icons
        #expect(changes == 1)
        #expect(Preferences(defaults: preferences.defaults).symbolStyle == .icons)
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
        let catalog = ReactionCatalog(store: temporary.store)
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
        let catalog = ReactionCatalog(store: temporary.store)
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
        let catalog = ReactionCatalog(store: temporary.store)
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

    @Test func aReactionMadeInTheFinderAppearsOnReloadWithItsCount() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store)
        var changes = 0
        catalog.observe { changes += 1 }
        let folder = temporary.store.rootDirectory.appending(path: "🎵 Music", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: folder.appending(path: "song.txt"))
        catalog.reload()
        #expect(changes == 1)
        #expect(catalog.reactions.last?.id == "music")
        #expect(catalog.itemCounts["music"] == 1)
        // Reading the same folders again is no change.
        catalog.reload()
        #expect(changes == 1)
    }

    @Test func theButtonFollowsTheReactionsAndKeepsItsFirstCellInPlace() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store)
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
}
