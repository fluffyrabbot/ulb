import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ClickActionTests {
    private let reactions = Reaction.standard

    /// User defaults no other test or application shares, removed when the test ends.
    private final class TemporaryDefaults {
        let suiteName = "LikeButtonTests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suiteName))
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    /// A click controller over a temporary store and clipboard, recording what it shows.
    private final class Fixture {
        let temporaryStore: TemporaryStore
        let temporaryDefaults: TemporaryDefaults
        let pasteboard: NSPasteboard
        let controller: ClickController
        var reactionsShownInHistory: [Reaction] = []
        var outcomes: [ClipboardSaveOutcome] = []

        @MainActor
        init(clipboard: String = "a note") throws {
            temporaryStore = try TemporaryStore()
            temporaryDefaults = try TemporaryDefaults()
            pasteboard = temporaryPasteboard([(.string, Data(clipboard.utf8))])
            controller = ClickController(
                preferences: Preferences(defaults: temporaryDefaults.defaults),
                captureController: CaptureController(store: temporaryStore.store),
                pasteboard: pasteboard
            )
            controller.showHistory = { [unowned self] reaction in reactionsShownInHistory.append(reaction) }
            controller.showClipboardSaveOutcome = { [unowned self] outcome, _ in outcomes.append(outcome) }
        }

        deinit {
            pasteboard.releaseGlobally()
        }
    }

    @Test func aClickOpensTheHistoryUnlessThePersonChoseOtherwise() throws {
        let temporary = try TemporaryDefaults()
        let preferences = Preferences(defaults: temporary.defaults)
        #expect(preferences.clickAction == .showHistory)

        temporary.defaults.set("something-else", forKey: Preferences.clickActionKey)
        #expect(preferences.clickAction == .showHistory)

        preferences.clickAction = .saveClipboard
        #expect(Preferences(defaults: temporary.defaults).clickAction == .saveClipboard)
        #expect(temporary.defaults.string(forKey: Preferences.clickActionKey) == "save-clipboard")

        preferences.clickAction = .showHistory
        #expect(Preferences(defaults: temporary.defaults).clickAction == .showHistory)
    }

    @Test func everyClickActionHasItsOwnMenuTitleAndToolTip() {
        #expect(Set(ClickAction.allCases.map(\.menuTitle)).count == ClickAction.allCases.count)
        #expect(Set(ClickAction.allCases.map(\.buttonToolTip)).count == ClickAction.allCases.count)
        #expect(ClickAction.showHistory.buttonToolTip.contains("open its history"))
        #expect(ClickAction.saveClipboard.buttonToolTip.contains("clipboard"))
    }

    /// The report this guards against: clicks on the button wrote the clipboard to the history.
    @Test func byDefaultADoubleClickOpensTheHistoryAtThatReactionAndStoresNothing() throws {
        let fixture = try Fixture()
        let view = ReactionDropView(reactions: reactions)
        view.clickHandler = { fixture.controller.click(on: $0) }
        view.expand()
        let location = NSPoint(x: ReactionDropView.cellSize * 3.5, y: ReactionDropView.cellSize / 2)

        for _ in 0..<2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
        }

        #expect(fixture.reactionsShownInHistory == [reactions[3], reactions[3]])
        #expect(fixture.outcomes.isEmpty)
        #expect(try fixture.temporaryStore.store.items().isEmpty)
    }

    @Test func whenChosenADoubleClickSavesTheClipboardOnce() throws {
        let fixture = try Fixture()
        fixture.controller.preferences.clickAction = .saveClipboard

        fixture.controller.click(on: reactions[3])
        fixture.controller.click(on: reactions[3])

        #expect(fixture.outcomes == [.saved, .alreadySaved])
        #expect(fixture.reactionsShownInHistory.isEmpty)
        let items = try fixture.temporaryStore.store.items()
        #expect(items.count == 1)
        #expect(items.first?.payload == .text("a note"))
        #expect(items.first?.reactionIdentifier == reactions[3].id)
        #expect(items.first?.provenance.method == .clipboard)
    }

    @Test func theSettingIsReadAtEachClick() throws {
        let fixture = try Fixture()
        fixture.controller.click(on: reactions[0])
        fixture.controller.preferences.clickAction = .saveClipboard
        fixture.controller.click(on: reactions[0])
        fixture.controller.preferences.clickAction = .showHistory
        fixture.controller.click(on: reactions[2])

        #expect(fixture.reactionsShownInHistory == [reactions[0], reactions[2]])
        #expect(fixture.outcomes == [.saved])
        #expect(try fixture.temporaryStore.store.items().count == 1)
    }
}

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
