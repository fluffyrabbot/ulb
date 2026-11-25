import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ApplicationWindowsTests {
    @Test func buttonVisibilityDefaultsToTrueAndPersistsAcrossToggles() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        #expect(preferences.isButtonVisible == true)

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        defer { parts.stop() }
        let windows = ApplicationWindows(parts: parts)

        windows.installPanel(contextMenu: nil)
        #expect(windows.isButtonVisible == true)

        windows.toggleButton()
        #expect(windows.isButtonVisible == false)
        #expect(preferences.isButtonVisible == false)
        #expect(Preferences(defaults: preferences.defaults).isButtonVisible == false)

        // A fresh ApplicationWindows created with persisted false keeps the button hidden.
        let relaunched = ApplicationWindows(parts: parts)
        relaunched.installPanel(contextMenu: nil)
        #expect(relaunched.isButtonVisible == false)

        relaunched.toggleButton()
        #expect(relaunched.isButtonVisible == true)
        #expect(preferences.isButtonVisible == true)
    }

    @Test func firstLaunchShowsGettingStartedWithoutHijackingWithReactionPicker() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        defer { parts.stop() }
        let windows = ApplicationWindows(parts: parts)

        windows.showGettingStartedAtFirstLaunch(registeringBrowsers: false)
        #expect(preferences.hasShownGettingStarted == true)
        #expect(windows.gettingStartedWindow?.isVisible == true)
        #expect(windows.reactionPickerWindow == nil)
        windows.gettingStartedWindow?.close()
    }
}
