import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ButtonPositionTests {
    private let reactions = Reaction.standard
    /// Two screens side by side, the second to the left of the first at negative coordinates.
    private let screenFrames = [NSRect(x: 0, y: 0, width: 1512, height: 982), NSRect(x: -1080, y: -400, width: 1080, height: 1920)]

    private func temporaryPreferences() throws -> (Preferences, () -> Void) {
        let suiteName = "LikeButtonTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (Preferences(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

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

    @Test func aMovedButtonStartsWhereItWasLeft() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let first = ReactionPanel(reactions: reactions, preferences: preferences, screenFrames: screenFrames)
        // Placing the button at launch is not the person moving it.
        #expect(preferences.buttonOrigin == nil)
        let defaultOrigin = first.frame.origin

        first.setFrameOrigin(NSPoint(x: -600, y: 1200))
        #expect(preferences.buttonOrigin == NSPoint(x: -600, y: 1200))

        let second = ReactionPanel(reactions: reactions, preferences: preferences, screenFrames: screenFrames)
        #expect(second.frame.origin == NSPoint(x: -600, y: 1200))

        // With that screen gone, the button returns to its default position.
        let third = ReactionPanel(reactions: reactions, preferences: preferences, screenFrames: [screenFrames[0]])
        #expect(third.frame.origin == defaultOrigin)
    }

    @Test func aPanelWithoutPreferencesRecordsNothing() throws {
        let panel = ReactionPanel(reactions: reactions, screenFrames: screenFrames)
        panel.setFrameOrigin(NSPoint(x: 300, y: 300))
        #expect(panel.frame.origin == NSPoint(x: 300, y: 300))
    }
}
