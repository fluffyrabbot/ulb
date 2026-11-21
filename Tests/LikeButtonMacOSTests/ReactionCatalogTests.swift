import AppKit
import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The Tabler icons bundled with the application.
@Suite struct TablerIconsTests {
    @Test func everyIconInTheCatalogIsInTheFont() throws {
        #expect(TablerIcons.catalog.count > 5000)
        let missing = TablerIcons.catalog.filter { TablerIcons.path(named: $0.name, side: 24) == nil }.map(\.name)
        #expect(missing.isEmpty, "\(missing.prefix(10))")
    }

    @Test func everyIconTheApplicationSuggestsExists() {
        let suggested = Reaction.standard.map(\.icon.name)
            + ReactionIcon.byEmoji.values.map(\.name)
            + ReactionIcon.byWord.values.map(\.name)
            + ["mood-smile"]
        for name in suggested {
            #expect(TablerIcons.byName[name] != nil, "\(name)")
        }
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

    @Test func theSuggestedIconsLeadWithTheCurrentOneAndAreEachListedOnce() {
        let suggested = TablerIcons.suggested(first: "rocket").map(\.name)
        #expect(suggested.first == "rocket")
        #expect(suggested.dropFirst().prefix(5) == ["thumb-up", "heart", "star", "bookmark", "mood-happy"])
        #expect(Set(suggested).count == suggested.count)
        #expect(suggested.count > 40)
    }

    @Test func aSearchNeedsEveryWordInTheNameOrTags() {
        let hearts = TablerIcons.search("heart")
        #expect(hearts.contains { $0.name == "heart" })
        #expect(TablerIcons.search("HEART broken").contains { $0.name == "heart-broken" })
        #expect(TablerIcons.search("").count == TablerIcons.catalog.count)
        #expect(TablerIcons.search("zzzz-no-such-icon").isEmpty)
    }

    @Test func anSVGIsOneFilledPathInItsViewBox() throws {
        let svg = try #require(TablerIcons.svg(named: "heart", fill: "#FF3B30"))
        #expect(svg.hasPrefix(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24""#))
        #expect(svg.contains(##"<path fill="#FF3B30""##))
        #expect(svg.hasSuffix("Z\"/></svg>"))
        #expect(TablerIcons.svg(named: "no-such-icon", fill: "#000000") == nil)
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
        #expect(!panel.dropView.opensLeftward)
        catalog.addReaction()
        panel.show(catalog.buttonReactions)
        #expect(panel.dropView.opensLeftward)
        #expect(panel.buttonOrigin == NSPoint(x: 1512 - side * 5, y: 300))
    }
}
