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
        #expect(connection.connectionMessage == "No extension has contacted the app yet.")

        try settings.recordBrowserContact(chrome, at: clock.now)
        connection.contactDidChangeElsewhere()
        #expect(connection.isConnected)
        #expect(connection.connectionMessage == "Recent extension contact from Google Chrome.")

        try settings.recordBrowserContact(brave, at: clock.now.addingTimeInterval(1))
        connection.contactDidChangeElsewhere()
        #expect(connection.isConnected)
        #expect(connection.connectionMessage == "Recent extension contact from Brave Browser and Google Chrome.")

        clock.advance(BrowserConnection.connectedInterval + 2)
        #expect(!connection.isConnected)
        #expect(connection.connectionMessage.hasPrefix("An extension last contacted the app from Brave Browser "))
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
        #expect(connection.registration == .notRegistered(["Google Chrome"]))
        #expect(connection.registration?.canUnregister == false)
    }

    @Test @MainActor func anUnpublishedListingIsIndependentOfTheAllowedExtensionOrigins() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let connection = BrowserConnection(settings: settings) { BrowserIntegration.Installation() }
        #expect(BrowserIntegration.allowedExtensionIdentifiers() == [
            "jbjfjeoghdlmejoehppmpbckijpiheoj", "ebolahjpimdoggellhhphincnkkgnfaj"
        ])
        #expect(BrowserConnection.storeListingAddress == nil)
        #expect(connection.installationMessage.contains("save locally"))
        #expect(connection.installationMessage.contains("Safari"))
        #expect(!connection.installationMessage.contains("Developer mode"))
        #expect(BrowserConnection.safariInstructions.contains("Safari → Settings → Extensions"))
        #expect(BrowserConnection.safariExtensionBundleIdentifier == "com.memorysynchub.universal-like-button.safari-extension")
    }

    @Test @MainActor func openSafariSettingsUsesExtensionIdentifierAndReportsFallbackError() async throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        var requestedIdentifiers: [String] = []
        let failing = BrowserConnection(
            settings: settings,
            openSafariPreferences: { identifier, completion in
                requestedIdentifiers.append(identifier)
                completion(CocoaError(.featureUnsupported))
            },
            register: { BrowserIntegration.Installation() }
        )
        failing.openSafariSettings()
        #expect(requestedIdentifiers == [BrowserConnection.safariExtensionBundleIdentifier])
        for _ in 0..<20 where failing.safariSettingsError == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(failing.safariSettingsError == BrowserConnection.safariSettingsFallbackMessage)
        #expect(failing.safariSettingsError?.contains("Safari → Settings → Extensions") == true)

        let succeeding = BrowserConnection(
            settings: settings,
            openSafariPreferences: { identifier, completion in
                requestedIdentifiers.append(identifier)
                completion(nil)
            },
            register: { BrowserIntegration.Installation() }
        )
        succeeding.openSafariSettings()
        #expect(succeeding.safariSettingsError == nil)
        #expect(requestedIdentifiers.count == 2)
    }

    @Test @MainActor func registrationDoesNotImplyContactOrExpireWhenTheContactDoes() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let clock = Clock()
        let connection = BrowserConnection(
            settings: settings, registration: .notRegistered(["Google Chrome"]), now: { clock.now },
            unregister: { BrowserIntegration.Installation(browserNames: ["Google Chrome"]) },
            register: { BrowserIntegration.Installation(browserNames: ["Google Chrome"]) }
        )
        connection.registerWithBrowsers(for: .notRegistered(["Google Chrome"]))
        #expect(connection.registration == .registered(["Google Chrome"]))
        #expect(!connection.isConnected)
        try settings.recordBrowserContact(chrome, at: clock.now)
        connection.contactDidChangeElsewhere()
        #expect(connection.isConnected)
        clock.advance(BrowserConnection.connectedInterval)
        #expect(!connection.isConnected)
        #expect(connection.registration == .registered(["Google Chrome"]))
        connection.unregisterFromBrowsers(for: .registered(["Google Chrome"]))
        #expect(connection.registration == .notRegistered(["Google Chrome"]))
        #expect(connection.registration?.canUnregister == false)

        let none = BrowserConnection(settings: settings, registration: .notRegistered(["Brave"])) {
            BrowserIntegration.Installation()
        }
        none.registerWithBrowsers(for: .notRegistered(["Brave"]))
        #expect(none.registration == .noBrowserFound)
    }

    @Test @MainActor func registeringFromAStaleWindowCannotSwitchAnExistingCopyOrUnregisterIt() throws {
        let (settings, cleanup) = try temporaryHostSettings()
        defer { cleanup() }
        let initial = BrowserIntegration.RegistrationStatus.partiallyRegistered(registered: ["Brave"], unregistered: ["Chromium"])
        let other = BrowserIntegration.RegistrationStatus.registeredElsewhere(
            browsers: ["Brave"], paths: ["/other/app"], allMissingOnDisk: false
        )
        var status = initial
        var writes = 0
        let connection = BrowserConnection(
            settings: settings, registrationStatus: { status },
            repair: { paths in
                #expect(paths == ["/third/app"])
                writes += 1
                status = initial
                return BrowserIntegration.Installation(browserNames: ["Brave"])
            },
            unregister: {
                writes += 1
                return BrowserIntegration.Installation()
            },
            register: {
                writes += 1
                status = .registered(["Brave", "Chromium"])
                return BrowserIntegration.Installation(browserNames: ["Brave", "Chromium"])
            }
        )
        connection.inspectRegistration()
        #expect(connection.registration == initial)
        status = other
        connection.registerWithBrowsers(for: initial)
        connection.unregisterFromBrowsers(for: initial)
        connection.unregisterFromBrowsers(for: other)
        #expect(writes == 0)
        #expect(connection.registration == other)
        #expect(connection.registration?.action == .useThisCopy)
        status = .registeredElsewhere(browsers: ["Brave"], paths: ["/third/app"], allMissingOnDisk: false)
        connection.registerWithBrowsers(for: other)
        #expect(writes == 0)
        #expect(connection.registration?.otherPaths == ["/third/app"])
        connection.registerWithBrowsers(for: status)
        #expect(writes == 1)
        #expect(connection.registration == initial)
        connection.registerWithBrowsers(for: initial)
        #expect(writes == 2)
        #expect(connection.registration == .registered(["Brave", "Chromium"]))
    }

    @Test @MainActor func retryRepairsOnlyStaleRegistrationsAndRereadsEvenAfterFailure() throws {
        let (settings, cleanup) = try temporaryHostSettings()
        defer { cleanup() }
        var status = BrowserIntegration.RegistrationStatus.registeredElsewhere(
            browsers: ["Brave"], paths: ["/missing/app"], allMissingOnDisk: true
        )
        var attempts = 0
        let connection = BrowserConnection(
            settings: settings, registrationStatus: { status },
            repair: { paths in
                #expect(paths.isEmpty)
                attempts += 1
                if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
                status = .partiallyRegistered(registered: ["Brave"], unregistered: ["Chromium"])
                return BrowserIntegration.Installation(browserNames: ["Brave"])
            },
            register: {
                Issue.record("Repair must never install every manifest")
                return BrowserIntegration.Installation()
            }
        )
        connection.inspectRegistration()
        connection.registerWithBrowsers(for: status)
        #expect(connection.registrationError?.contains(CocoaError(.fileWriteNoPermission).localizedDescription) == true)
        #expect(connection.registration?.action == .retry)
        status = .outdatedOrigins(["Brave"])
        connection.inspectRegistration()
        connection.registerWithBrowsers(for: status)
        #expect(attempts == 2)
        #expect(connection.registration == .partiallyRegistered(registered: ["Brave"], unregistered: ["Chromium"]))
        #expect(connection.registrationError == nil)
    }

    @Test @MainActor func returnInGettingStartedLeavesTheRecordingNoticeUnanswered() async throws {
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
        let visibleHeight = NSScreen.main?.visibleFrame.height ?? 800
        #expect(content.fittingSize.height == GettingStartedView.contentHeight(visibleHeight: visibleHeight))
        #expect(window.frame.height <= visibleHeight)
        for height: CGFloat in [620, 700, 793, 900] {
            #expect(GettingStartedView.contentHeight(visibleHeight: height) + 40 <= height)
        }
        #expect(content.fittingSize.width == GettingStartedView.width)
        #expect(recording.showsNotice)

        // Stepping through every page with Return advances to Done and leaves the notice unanswered.
        #expect(window.state.page == .setup)
        try pressKey("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.state.page == .browser)
        try pressKey("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.state.page == .finish)
        try pressKey("\r", keyCode: 36, in: window)
        #expect(recording.showsNotice)
        #expect(!preferences.hasAnsweredRecordingNotice)
        #expect(recording.isRecording)
    }
}
