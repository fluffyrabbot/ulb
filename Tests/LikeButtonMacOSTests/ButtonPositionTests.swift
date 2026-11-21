import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ButtonPositionTests {
    private let reactions = Reaction.standard
    /// Two screens side by side, the second to the left of the first at negative coordinates.
    private let screenFrames = [NSRect(x: 0, y: 0, width: 1512, height: 982), NSRect(x: -1080, y: -400, width: 1080, height: 1920)]


    @Test func theSavedOriginIsReadBackAndAnythingElseIsNoOrigin() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        #expect(preferences.buttonOrigin == nil)

        preferences.buttonOrigin = NSPoint(x: -640.5, y: 320)
        #expect(Preferences(defaults: preferences.defaults).buttonOrigin == NSPoint(x: -640.5, y: 320))

        // The origin of the screen is a real position, so a malformed value must not read as it.
        for malformed in ["{10, 20}", [1.0], [1.0, 2.0, 3.0], ["a", "b"], [Double.nan, 0.0], 7] as [Any] {
            preferences.defaults.set(malformed, forKey: Preferences.buttonOriginKey)
            #expect(preferences.buttonOrigin == nil, "\(malformed)")
        }

        preferences.buttonOrigin = .zero
        #expect(preferences.buttonOrigin == .zero)
        preferences.buttonOrigin = nil
        #expect(preferences.defaults.object(forKey: Preferences.buttonOriginKey) == nil)
    }

    @Test func aPositionIsReachableWhenHalfTheFirstCellIsOnAScreen() {
        let side = ReactionDropView.cellSize
        let reachable = { ReactionPanel.isReachable(origin: $0, screenFrames: self.screenFrames) }
        #expect(reachable(NSPoint(x: 700, y: 400)))
        #expect(reachable(NSPoint(x: -600, y: 1200)))
        // The rest of the expanded button may hang off the edge; only the first cell counts.
        #expect(reachable(NSPoint(x: 1512 - side, y: 0)))
        #expect(reachable(NSPoint(x: 1512 - side / 2, y: 0)))
        #expect(!reachable(NSPoint(x: 1512 - side / 2 + 1, y: 0)))
        #expect(!reachable(NSPoint(x: 700, y: 982 - side / 2 + 1)))
        // A screen that is no longer connected.
        #expect(!reachable(NSPoint(x: 2500, y: 400)))
        #expect(!ReactionPanel.isReachable(origin: NSPoint(x: 700, y: 400), screenFrames: []))
    }

    /// A panel on the two screens, whose main screen is the first.
    private func panel(_ preferences: Preferences? = nil, screenFrames: [NSRect]? = nil) -> ReactionPanel {
        ReactionPanel(
            reactions: reactions, preferences: preferences, screenFrames: screenFrames ?? self.screenFrames,
            mainVisibleFrame: self.screenFrames[0]
        )
    }

    @Test func aMovedButtonStartsWhereItWasLeft() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let first = panel(preferences)
        // Placing the button at launch is not the person moving it.
        #expect(preferences.buttonOrigin == nil)
        let defaultOrigin = first.buttonOrigin
        #expect(defaultOrigin == ReactionPanel.defaultButtonOrigin(mainVisibleFrame: screenFrames[0]))

        first.move(buttonTo: NSPoint(x: -600, y: 1200))
        #expect(preferences.buttonOrigin == NSPoint(x: -600, y: 1200))

        let second = panel(preferences)
        #expect(second.buttonOrigin == NSPoint(x: -600, y: 1200))
        #expect(second.frame.origin == NSPoint(x: -600, y: 1200), "with room on the right the window starts at the button")

        // With that screen gone, the button returns to its default position.
        let third = panel(preferences, screenFrames: [screenFrames[0]])
        #expect(third.buttonOrigin == defaultOrigin)
    }

    @Test func aPanelWithoutPreferencesRecordsNothing() throws {
        let panel = panel()
        panel.move(buttonTo: NSPoint(x: 300, y: 300))
        #expect(panel.buttonOrigin == NSPoint(x: 300, y: 300))
    }

    @Test func theButtonOpensLeftwardOnlyWhereItsCellsFitOnTheLeftAndNotOnTheRight() {
        let side = ReactionDropView.cellSize
        let opensLeftward = { (x: CGFloat, count: Int) in
            ReactionPanel.opensLeftward(buttonOrigin: NSPoint(x: x, y: 400), reactionCount: count, screenFrames: self.screenFrames)
        }
        #expect(!opensLeftward(700, 5))
        // The last place its five cells fit to the right of the first, and the one after.
        #expect(!opensLeftward(1512 - 5 * side, 5))
        #expect(opensLeftward(1512 - 5 * side + 1, 5))
        #expect(opensLeftward(1512 - side, 5))
        // Half off the right edge it is still on that screen, and opens into it.
        #expect(opensLeftward(1512 - side / 2, 5))
        // By the right edge of the left screen the cells would cross to the other; they stay on their own.
        #expect(opensLeftward(-side, 5))
        // A button wider than its screen has room on neither side and opens to the right.
        let narrow = [NSRect(x: 0, y: 0, width: 4 * side, height: 982)]
        #expect(!ReactionPanel.opensLeftward(buttonOrigin: NSPoint(x: 3 * side, y: 400), reactionCount: 9, screenFrames: narrow))
        // On no screen at all.
        #expect(!opensLeftward(5000, 5))
        #expect(!ReactionPanel.opensLeftward(buttonOrigin: NSPoint(x: 700, y: 400), reactionCount: 5, screenFrames: []))
    }

    @Test func byTheRightEdgeTheWindowLiesToTheLeftOfTheButtonAndItsCellsRunLeftward() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let side = ReactionDropView.cellSize
        let panel = panel(preferences)

        // Never moved, the button is by the right edge of the main screen and opens into it.
        #expect(panel.dropView.opensLeftward)
        #expect(panel.frame.maxX == panel.buttonOrigin.x + side)
        #expect(panel.frame.maxX <= screenFrames[0].maxX)
        #expect(panel.dropView.cellRect(at: 0).minX == side * 4)
        #expect(panel.dropView.cellRect(at: 4).minX == 0)
        // Collapsed, only the first cell answers, and it is the rightmost.
        #expect(panel.dropView.reactionIndex(at: NSPoint(x: side * 4.5, y: 10)) == 0)
        #expect(panel.dropView.reactionIndex(at: NSPoint(x: side * 0.5, y: 10)) == nil)
        panel.dropView.expand()
        #expect(panel.dropView.reactionIndex(at: NSPoint(x: side * 0.5, y: 10)) == 4)
        #expect(panel.dropView.reactionIndex(at: NSPoint(x: side * 3.5, y: 10)) == 1)

        // Dragged while open, the button is not turned under the pointer: the window
        // moves as it is, and the place of its first cell is what is kept.
        panel.setFrameOrigin(NSPoint(x: 400, y: 300))
        #expect(panel.dropView.opensLeftward)
        #expect(preferences.buttonOrigin == NSPoint(x: 400 + side * 4, y: 300))
    }

    @Test func aDragOverACellShowsItsReactionsNameAboveItAndLeavingShowsNone() {
        let side = ReactionDropView.cellSize
        let panel = panel()
        panel.move(buttonTo: NSPoint(x: 700, y: 400))
        #expect(panel.shownName == nil)
        let pasteboard = temporaryPasteboard([(.string, Data("hello".utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(pasteboard: pasteboard, location: NSPoint(x: side * 0.5, y: side / 2))

        _ = panel.dropView.draggingEntered(drag)
        #expect(panel.shownName == "Like")
        drag.draggingLocation.x = side * 3.5
        _ = panel.dropView.draggingUpdated(drag)
        #expect(panel.shownName == "Read Later")
        // Centred over the fourth cell, a gap above the button.
        let label = panel.nameLabelFrame
        #expect(abs(label.midX - (700 + side * 3.5)) <= 0.5, "to the nearest whole point")
        #expect(label.minY == 400 + side + ReactionNameLabel.gap)
        #expect(label.size == ReactionNameLabel.size(of: "Read Later"))

        panel.dropView.draggingExited(drag)
        #expect(panel.shownName == nil)

        // Opening leftward, the fourth reaction is the second cell from the left.
        panel.move(buttonTo: NSPoint(x: 1512 - side, y: 400))
        _ = panel.dropView.draggingEntered(drag)
        drag.draggingLocation.x = side * 1.5
        _ = panel.dropView.draggingUpdated(drag)
        #expect(panel.shownName == "Read Later")
        #expect(abs(panel.nameLabelFrame.midX - (panel.frame.minX + side * 1.5)) <= 0.5)
        // A drop names nothing more: the cell is marked instead.
        panel.dropView.dropHandler = { _, _, _ in true }
        #expect(panel.dropView.performDragOperation(drag))
        #expect(panel.shownName == nil)
    }

    @Test func aNameGoesBelowACellAtTheTopOfItsScreenAndStaysOnTheScreenSideways() {
        let screen = screenFrames[0]
        let side = ReactionDropView.cellSize
        let size = ReactionNameLabel.size(of: "Read Later")
        #expect(size.height == ReactionNameLabel.height)
        #expect(size.width > 60 && size.width < 120)
        #expect(ReactionNameLabel.size(of: String(repeating: "long ", count: 40)).width == ReactionNameLabel.maximumWidth)
        #expect(ReactionNameLabel.size(of: "").width == ReactionNameLabel.height, "never narrower than it is tall")

        let cell = { (x: CGFloat, y: CGFloat) in NSRect(x: x, y: y, width: side, height: side) }
        let origin = { (cell: NSRect) in ReactionNameLabel.origin(ofLabelSized: size, naming: cell, on: screen) }
        #expect(origin(cell(700, 400)) == NSPoint(x: (700 + side / 2 - size.width / 2).rounded(), y: 400 + side + ReactionNameLabel.gap))
        // No room above: below.
        #expect(origin(cell(700, screen.maxY - side)).y == screen.maxY - side - ReactionNameLabel.gap - size.height)
        // By either side of the screen it is moved in.
        #expect(origin(cell(0, 400)).x == ReactionNameLabel.screenMargin)
        #expect(origin(cell(screen.maxX - side, 400)).x == screen.maxX - ReactionNameLabel.screenMargin - size.width)
    }

    @Test func aCollapsedButtonTurnsWhereItIsPutAndKeepsItsFirstCellInPlace() async throws {
        let side = ReactionDropView.cellSize
        let panel = panel()
        #expect(panel.dropView.opensLeftward)
        let origin = NSPoint(x: 400 + side * 4, y: 300)

        // Moved as a window, collapsed: the first cell is where the window put it.
        panel.setFrameOrigin(NSPoint(x: 400, y: 300))
        #expect(panel.buttonOrigin == origin)
        #expect(!panel.dropView.opensLeftward)
        #expect(panel.frame.origin == origin)

        // Left open by the right edge, it turns when it collapses.
        panel.dropView.expand()
        panel.setFrameOrigin(NSPoint(x: 1512 - side, y: 300))
        #expect(!panel.dropView.opensLeftward)
        panel.dropView.collapse()
        // Other tests share the main thread, so the collapse is waited out, not timed.
        for _ in 0..<200 where !panel.dropView.isCollapsed { try await Task.sleep(for: .milliseconds(50)) }
        #expect(panel.dropView.isCollapsed)
        #expect(panel.dropView.opensLeftward)
        #expect(panel.buttonOrigin == NSPoint(x: 1512 - side, y: 300))
        #expect(panel.frame.maxX == 1512)
    }
}
