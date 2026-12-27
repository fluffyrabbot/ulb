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

    @Test func everyClickActionHasItsOwnTitleAndToolTip() {
        #expect(Set(ClickAction.allCases.map(\.title)).count == ClickAction.allCases.count)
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

    @Test func whenChosenADoubleClickSavesTheClipboardOnce() async throws {
        let fixture = try Fixture()
        fixture.controller.preferences.clickAction = .saveClipboard

        fixture.controller.click(on: reactions[3])
        fixture.controller.click(on: reactions[3])
        await fixture.controller.captureController.waitForPendingSaves()

        #expect(fixture.outcomes == [.saved, .alreadySaved])
        #expect(fixture.reactionsShownInHistory.isEmpty)
        let items = try fixture.temporaryStore.store.items()
        #expect(items.count == 1)
        #expect(items.first?.payload == .text("a note"))
        #expect(items.first?.reactionIdentifier == reactions[3].id)
        #expect(items.first?.provenance.method == .clipboard)
    }

    @Test func theSettingIsReadAtEachClick() async throws {
        let fixture = try Fixture()
        fixture.controller.click(on: reactions[0])
        fixture.controller.preferences.clickAction = .saveClipboard
        fixture.controller.click(on: reactions[0])
        fixture.controller.preferences.clickAction = .showHistory
        fixture.controller.click(on: reactions[2])
        await fixture.controller.captureController.waitForPendingSaves()

        #expect(fixture.reactionsShownInHistory == [reactions[0], reactions[2]])
        #expect(fixture.outcomes == [.saved])
        #expect(try fixture.temporaryStore.store.items().count == 1)
    }
}
