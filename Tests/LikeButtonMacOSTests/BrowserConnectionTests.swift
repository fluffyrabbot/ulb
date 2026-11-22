import AppKit
import Foundation
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// Counts the announcements a recorder makes.
private final class Announcements: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.withLock { count += 1 } }
    var total: Int { lock.withLock { count } }
}

/// A clock a test moves by hand.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

@Suite struct BrowserConnectionTests {
    private let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
    private let brave = SourceApplication(identifier: "com.brave.Browser", name: "Brave Browser")

    @Test func theHostKeepsTheLastContactAndTellsTheApplicationOnceAWhile() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let defaults = preferences.defaults
        nonisolated(unsafe) let unsafeDefaults = defaults
        let clock = Clock()
        let announcements = Announcements()
        let record = BrowserContact.recorder(
            defaults: { unsafeDefaults }, environment: [:], now: { clock.now }, announce: { announcements.record() }
        )

        record(chrome)
        #expect(preferences.lastBrowserContact == BrowserContact(date: clock.now, browserName: "Google Chrome"))
        let first = clock.now
        // The extension asks once a minute; a contact a moment later is not written again.
        clock.advance(10)
        record(chrome)
        #expect(preferences.lastBrowserContact?.date == first)
        clock.advance(BrowserContact.recordingInterval)
        record(chrome)
        #expect(preferences.lastBrowserContact?.date == clock.now)
        // Another browser is written at once.
        clock.advance(1)
        record(brave)
        #expect(preferences.lastBrowserContact == BrowserContact(date: clock.now, browserName: "Brave Browser"))
        #expect(announcements.total == 3)
    }

    @Test func aHostWhoseSettingsTheEnvironmentReplacesLeavesThePreferencesAlone() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        nonisolated(unsafe) let defaults = preferences.defaults
        let announcements = Announcements()
        let record = BrowserContact.recorder(
            defaults: { defaults }, environment: [RecordingSetting.environmentKey: "/tmp/settings.json"],
            announce: { announcements.record() }
        )
        record(chrome)
        #expect(preferences.lastBrowserContact == nil)
        #expect(announcements.total == 0)
    }

    @Test @MainActor func theConnectionIsSaidFromTheLastContact() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let clock = Clock()
        let connection = BrowserConnection(preferences: preferences, now: { clock.now }) { BrowserIntegration.Installation() }
        #expect(!connection.isConnected)
        #expect(connection.connectionMessage == "The extension has not reached the application yet.")

        preferences.lastBrowserContact = BrowserContact(date: clock.now, browserName: "Google Chrome")
        connection.contactDidChangeElsewhere()
        #expect(connection.isConnected)
        #expect(connection.connectionMessage == "The extension is connected in Google Chrome.")

        clock.advance(BrowserConnection.connectedInterval + 1)
        #expect(!connection.isConnected)
        #expect(connection.connectionMessage.hasPrefix("The extension last reached the application from Google Chrome "))
    }

    @Test @MainActor func theExtensionIsLoadedUnpackedUntilTheStoreHasIt() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let connection = BrowserConnection(preferences: preferences) { BrowserIntegration.Installation() }
        #expect(BrowserConnection.storeListingAddress == nil)
        #expect(connection.installationMessage.contains("Load unpacked"))
    }

    @Test @MainActor func registeringSaysWhichBrowsers() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let connection = BrowserConnection(preferences: preferences) { BrowserIntegration.Installation(browserNames: ["Google Chrome"]) }
        connection.registerWithBrowsers()
        #expect(connection.registration == .registered(["Google Chrome"]))
        let none = BrowserConnection(preferences: preferences) { BrowserIntegration.Installation(browserNames: []) }
        none.registerWithBrowsers()
        #expect(none.registration == .noBrowserFound)
    }

    @Test @MainActor func gettingStartedSaysEachStepAndDoneAnswersTheNotice() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let recording = RecordingController(preferences: preferences)
        let connection = BrowserConnection(preferences: preferences, registration: .registered(["Google Chrome"])) {
            BrowserIntegration.Installation()
        }
        let window = GettingStartedWindow(
            catalog: ReactionCatalog(store: temporary.store, preferences: preferences), chooseReactions: {},
            connection: connection, recording: recording,
            storeLocation: StoreLocationController(directory: temporary.store.rootDirectory) {}
        )
        defer { window.close() }
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(window.title == "Getting Started")
        #expect(content.fittingSize.height > 300)
        #expect(content.fittingSize.width == GettingStartedView.width)
        #expect(recording.showsNotice)

        // Done is the default button: Return presses it.
        try pressKey("\r", keyCode: 36, in: window)
        #expect(!recording.showsNotice)
        #expect(recording.isRecording)
    }
}
