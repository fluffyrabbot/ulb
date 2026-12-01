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

    @Test func theHostKeepsEachBrowsersLastContactWithoutPingPongAndTellsTheApplicationOnceAWhile() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let clock = Clock()
        let announcements = Announcements()
        let record = settings.browserContactRecorder(now: { clock.now }, onChange: { announcements.record() })

        record(chrome)
        #expect(settings.browserContacts()["Google Chrome"] == clock.now)
        let firstChrome = clock.now
        // The extension asks periodically; a contact a moment later from the same browser is not written again.
        clock.advance(10)
        record(chrome)
        #expect(settings.browserContacts()["Google Chrome"] == firstChrome)
        clock.advance(HostSettingsStore.browserContactRecordingInterval)
        record(chrome)
        let updatedChrome = clock.now
        #expect(settings.browserContacts()["Google Chrome"] == updatedChrome)
        // Another browser gets its own slot without clobbering Chrome's contact timestamp.
        clock.advance(1)
        record(brave)
        let firstBrave = clock.now
        #expect(settings.browserContacts()["Brave Browser"] == firstBrave)
        #expect(settings.browserContacts()["Google Chrome"] == updatedChrome)
        // Alternating between Chrome and Brave within the interval does not ping-pong announcements or writes.
        clock.advance(5)
        record(chrome)
        record(brave)
        #expect(announcements.total == 3)
        #expect(settings.browserContacts()["Google Chrome"] == updatedChrome)
        #expect(settings.browserContacts()["Brave Browser"] == firstBrave)
    }

    @Test func aHostResolvedToAnEnvironmentFileLeavesOtherSettingsAlone() throws {
        let (otherSettings, removeOther) = try temporaryHostSettings()
        defer { removeOther() }
        let (isolatedSettings, removeIsolated) = try temporaryHostSettings()
        defer { removeIsolated() }
        let resolved = HostSettingsStore.resolved(environment: [HostSettingsStore.environmentKey: isolatedSettings.file.path(percentEncoded: false)])
        let announcements = Announcements()
        let record = resolved.browserContactRecorder(onChange: { announcements.record() })
        record(chrome)
        #expect(otherSettings.browserContacts().isEmpty)
        #expect(isolatedSettings.browserContacts().keys.contains("Google Chrome"))
        #expect(announcements.total == 1)
    }

    @Test @MainActor func theConnectionIsSaidFromAllRecentlyActiveBrowsers() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let clock = Clock()
        let connection = BrowserConnection(settings: settings, now: { clock.now }) { BrowserIntegration.Installation() }
        #expect(!connection.isConnected)
        #expect(connection.connectionMessage == "The extension has not reached the application yet.")

        try settings.recordBrowserContact(chrome, at: clock.now)
        connection.contactDidChangeElsewhere()
        #expect(connection.isConnected)
        #expect(connection.connectionMessage == "The extension is connected in Google Chrome.")

        try settings.recordBrowserContact(brave, at: clock.now.addingTimeInterval(1))
        connection.contactDidChangeElsewhere()
        #expect(connection.isConnected)
        #expect(connection.connectionMessage == "The extension is connected in Brave Browser and Google Chrome.")

        clock.advance(BrowserConnection.connectedInterval + 2)
        #expect(!connection.isConnected)
        #expect(connection.connectionMessage.hasPrefix("The extension last reached the application from Brave Browser "))
    }

    @Test @MainActor func nextContactExpiryAdvancesToTheNextConnectedBrowser() throws {
        let (settings, cleanup) = try temporaryHostSettings()
        defer { cleanup() }
        let clock = Clock()
        let first = clock.now
        let second = first.addingTimeInterval(30)
        try settings.recordBrowserContact(chrome, at: first)
        try settings.recordBrowserContact(brave, at: second)
        let connection = BrowserConnection(settings: settings, now: { clock.now }) { BrowserIntegration.Installation() }

        #expect(connection.nextContactExpiry == first.addingTimeInterval(BrowserConnection.connectedInterval))
        clock.advance(BrowserConnection.connectedInterval)
        #expect(connection.nextContactExpiry == second.addingTimeInterval(BrowserConnection.connectedInterval))
        clock.advance(30)
        #expect(connection.nextContactExpiry == nil)
    }

    @Test @MainActor func inspectionReportsManifestsRemovedOutsideTheApplication() throws {
        let (settings, cleanup) = try temporaryHostSettings()
        defer { cleanup() }
        var status = BrowserIntegration.RegistrationStatus.registered(["Google Chrome"])
        let connection = BrowserConnection(settings: settings, registrationStatus: { status }) {
            BrowserIntegration.Installation()
        }
        connection.inspectRegistration()
        #expect(connection.registration == .registered(["Google Chrome"]))
        status = .notRegistered(["Google Chrome"])
        connection.inspectRegistration()
        #expect(connection.registration == .notRegistered)
        #expect(connection.registration?.isRegistered == false)
    }

    @Test @MainActor func theExtensionPointsToTheChromeWebStoreListing() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let connection = BrowserConnection(settings: settings) { BrowserIntegration.Installation() }
        #expect(
            BrowserConnection.storeListingAddress
                == URL(string: "https://chromewebstore.google.com/detail/ebolahjpimdoggellhhphincnkkgnfaj")
        )
        #expect(connection.installationMessage.contains("Chrome Web Store"))
    }

    @Test @MainActor func registeringAndUnregisteringSayWhichBrowsers() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let connection = BrowserConnection(
            settings: settings,
            unregister: { BrowserIntegration.Installation(browserNames: ["Google Chrome"]) },
            register: { BrowserIntegration.Installation(browserNames: ["Google Chrome"]) }
        )
        connection.registerWithBrowsers()
        #expect(connection.registration == .registered(["Google Chrome"]))
        connection.unregisterFromBrowsers()
        #expect(connection.registration == .unregistered(["Google Chrome"]))
        #expect(connection.registration?.isRegistered == false)

        let none = BrowserConnection(settings: settings) { BrowserIntegration.Installation(browserNames: []) }
        none.registerWithBrowsers()
        #expect(none.registration == .noBrowserFound)
    }

    @Test @MainActor func gettingStartedSaysEachStepAndDoneAnswersTheNotice() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let recording = RecordingController(settings: temporary.settings, preferences: preferences)
        let connection = BrowserConnection(settings: temporary.settings, registration: .registered(["Google Chrome"])) {
            BrowserIntegration.Installation()
        }
        let window = GettingStartedWindow(
            catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings), chooseReactions: {},
            connection: connection, recording: recording,
            storeLocation: StoreLocationController(directory: temporary.store.rootDirectory, setting: StoreLocationSetting(settings: temporary.settings))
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
