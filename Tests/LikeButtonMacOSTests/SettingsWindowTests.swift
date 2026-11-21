import AppKit
import Observation
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// The Settings window: its panes, what each sets, and the keys that reach it.
@MainActor
@Suite struct SettingsWindowTests {
    /// A Settings window over a temporary store and temporary preferences, laid out
    /// but never shown, with what it was made of.
    private final class Fixture {
        let temporaryStore: TemporaryStore
        let preferences: Preferences
        let removePreferences: () -> Void
        let catalog: ReactionCatalog
        let clickController: ClickController
        let window: SettingsWindow

        @MainActor
        init() throws {
            temporaryStore = try TemporaryStore()
            try temporaryStore.store.prepareReactions()
            (preferences, removePreferences) = try temporaryPreferences()
            catalog = ReactionCatalog(store: temporaryStore.store, preferences: preferences)
            clickController = ClickController(
                preferences: preferences, captureController: CaptureController(store: temporaryStore.store)
            )
            window = SettingsWindow(catalog: catalog, clickController: clickController) {
                BrowserIntegration.Installation(browserNames: ["Google Chrome"])
            }
        }

        deinit {
            removePreferences()
        }
    }

    /// Waits until the window has taken up what changed, for as long as a person would.
    private func settle(_ window: NSWindow, until isSettled: () -> Bool = { false }) async throws {
        for _ in 0..<40 where !isSettled() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func keyDown(_ characters: String, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
        ))
    }

    @Test func theWindowHasAPaneForEachKindOfSettingAndIsTitledByTheOneShown() async throws {
        let fixture = try Fixture()
        let window = fixture.window
        #expect(window.toolbar?.items.map(\.label) == ["General", "Reactions", "Browser"])
        #expect(window.pane == .general)
        #expect(window.title == "General")
        let general = window.frame

        window.pane = .reactions
        #expect(window.title == "Reactions")
        // The reactions need more room than two choices do; the window grows at the
        // bottom and keeps its title bar and its width.
        #expect(window.frame.height > general.height)
        #expect(window.frame.maxY == general.maxY)
        #expect(window.frame.width == general.width)

        window.pane = .browser
        #expect(window.title == "Browser")
        #expect(window.frame.maxY == general.maxY)

        window.pane = .general
        #expect(window.frame == general)
        #expect(!window.styleMask.contains(.resizable))
    }

    @Test func theReactionsPaneIsAsTallAsItsReactions() async throws {
        let fixture = try Fixture()
        let window = fixture.window
        window.pane = .reactions
        try await settle(window)
        let before = window.frame

        fixture.catalog.addReaction()
        try await settle(window) { window.frame.height > before.height }
        #expect(window.frame.height > before.height)
        #expect(window.frame.maxY == before.maxY)

        let added = try #require(fixture.catalog.reactions.last)
        fixture.catalog.remove(added)
        try await settle(window) { window.frame.height == before.height }
        #expect(window.frame == before)
    }

    @Test func whatAClickDoesIsChosenInTheSettingsKeptAndToldToTheButton() throws {
        let fixture = try Fixture()
        let controller = fixture.clickController
        var told: [ClickAction] = []
        controller.clickActionDidChange = { told.append($0) }
        #expect(controller.clickAction == .showHistory)

        // The pane's menu follows the setting: reading it is observed.
        // The change is told on the thread that makes it, which is this one.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.clickAction } onChange: { changeCount += 1 }
        controller.clickAction = .saveClipboard

        #expect(changeCount == 1)
        #expect(told == [.saveClipboard])
        #expect(fixture.preferences.clickAction == .saveClipboard)
        #expect(controller.clickAction == .saveClipboard)
    }

    @Test func howReactionsAreDrawnIsTheCatalogsOwnSetting() throws {
        let fixture = try Fixture()
        fixture.catalog.symbolStyle = .icons
        #expect(fixture.preferences.symbolStyle == .icons)
    }

    @Test func registeringWithTheBrowsersSaysWhatCameOfIt() {
        let registered = BrowserRegistrationOutcome { BrowserIntegration.Installation(browserNames: ["Google Chrome", "Brave"]) }
        #expect(registered == .registered(["Google Chrome", "Brave"]))
        #expect(registered.message == "Registered with Google Chrome and Brave.")
        #expect(registered.isRegistered)

        let none = BrowserRegistrationOutcome { BrowserIntegration.Installation() }
        #expect(none == .noBrowserFound)
        #expect(none.message == "No supported browser was found.")
        #expect(!none.isRegistered)

        let failed = BrowserRegistrationOutcome { throw CocoaError(.fileNoSuchFile) }
        #expect(failed == .failed(CocoaError(.fileNoSuchFile).localizedDescription))
        #expect(failed.message.hasPrefix("The application could not be registered: "))
        #expect(!failed.isRegistered)
    }

    @Test func commandCommaOpensTheSettingsAndCommandWClosesAWindow() throws {
        #expect(ApplicationShortcut(try keyDown(",", modifiers: .command)) == .showSettings)
        #expect(ApplicationShortcut(try keyDown("w", modifiers: .command)) == .closeWindow)
        // Caps Lock is not part of a shortcut, and makes the letter a capital.
        #expect(ApplicationShortcut(try keyDown("W", modifiers: [.command, .capsLock])) == .closeWindow)

        #expect(ApplicationShortcut(try keyDown(",", modifiers: [])) == nil)
        #expect(ApplicationShortcut(try keyDown("w", modifiers: [.command, .shift])) == nil)
        #expect(ApplicationShortcut(try keyDown("w", modifiers: [.command, .option])) == nil)
        #expect(ApplicationShortcut(try keyDown("f", modifiers: .command)) == nil)
    }

    @Test func everyPaneIsDrawnInTheWindow() async throws {
        let fixture = try Fixture()
        for pane in SettingsPane.allCases {
            fixture.window.pane = pane
            try await settle(fixture.window)
            let bitmap = try render(fixture.window, named: "settings-\(pane.rawValue)")
            #expect(bitmap.pixelsWide >= Int(SettingsPane.width))
        }
    }
}
