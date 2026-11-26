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

        windows.showGettingStartedAtFirstLaunch()
        #expect(preferences.hasShownGettingStarted == true)
        #expect(windows.gettingStartedWindow?.isVisible == true)
        #expect(windows.reactionPickerWindow == nil)
        windows.gettingStartedWindow?.close()
    }

    @Test func switchStoreRebindsPartsInProcessWithoutRelaunch() async throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let firstLike = try #require(first.store.reactions().first)
        _ = try first.store.save(Capture(content: .text("in first store")), reaction: firstLike, method: .drop)
        let secondLike = try #require(second.store.reactions().first)
        _ = try second.store.save(Capture(content: .text("in second store")), reaction: secondLike, method: .drop)

        let parts = ApplicationParts(
            storeDirectory: first.store.rootDirectory,
            settings: first.settings,
            preferences: preferences
        )
        defer { parts.stop() }
        parts.history.reload()
        #expect(parts.history.items.map(\.payload) == [.text("in first store")])

        parts.switchStore(to: second.store.rootDirectory)
        #expect(parts.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.storeLocation.directory == second.store.rootDirectory)
        #expect(parts.catalog.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.captureController.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.history.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.history.items.map(\.payload) == [.text("in second store")])
    }
}
