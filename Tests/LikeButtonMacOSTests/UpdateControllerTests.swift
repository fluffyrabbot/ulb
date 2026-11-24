import Foundation
import Testing
@testable import LikeButtonMacOS

private final class StubUpdateDriver: UpdateDriver {
    var canCheckForUpdates = false
    var automaticallyChecksForUpdates = false
    var automaticallyDownloadsUpdates = false
    var pendingUpdateVersion: String?
    var onStateChange: (() -> Void)?

    var startCalls = 0
    var checkCalls = 0
    var startError: (any Error)?

    func start() throws {
        startCalls += 1
        if let startError { throw startError }
        canCheckForUpdates = true
        automaticallyChecksForUpdates = true
    }

    func checkForUpdates() {
        checkCalls += 1
    }

    func simulateGentleReminder(version: String?) {
        pendingUpdateVersion = version
        onStateChange?()
    }
}

@MainActor
@Suite struct UpdateControllerTests {
    private static let validPublicKey = Data(repeating: 0x2A, count: 32).base64EncodedString()

    @Test func configurationRejectsMissingUnexpandedNonHTTPSAndMalformedPublicKeys() {
        #expect(UpdateConfiguration.validFeedURL(from: nil) == nil)
        #expect(UpdateConfiguration.validFeedURL(from: "") == nil)
        #expect(UpdateConfiguration.validFeedURL(from: "   ") == nil)
        #expect(UpdateConfiguration.validFeedURL(from: "$(SPARKLE_FEED_URL)") == nil)
        #expect(UpdateConfiguration.validFeedURL(from: "http://example.com/appcast.xml") == nil)
        #expect(UpdateConfiguration.validFeedURL(from: "https:///appcast.xml") == nil)
        #expect(
            UpdateConfiguration.validFeedURL(from: "  https://example.com/ulb/appcast.xml  ")?.absoluteString
                == "https://example.com/ulb/appcast.xml"
        )

        #expect(UpdateConfiguration.validPublicEDKey(from: nil) == nil)
        #expect(UpdateConfiguration.validPublicEDKey(from: "") == nil)
        #expect(UpdateConfiguration.validPublicEDKey(from: "$(SPARKLE_PUBLIC_ED_KEY)") == nil)
        #expect(UpdateConfiguration.validPublicEDKey(from: "not-base64!") == nil)
        #expect(UpdateConfiguration.validPublicEDKey(from: Data(repeating: 1, count: 31).base64EncodedString()) == nil)
        #expect(UpdateConfiguration.validPublicEDKey(from: Self.validPublicKey) == Self.validPublicKey)

        let partial = UpdateConfiguration(feedURL: URL(string: "https://example.com/appcast.xml"), publicEDKey: nil)
        #expect(!partial.isConfigured)

        let complete = UpdateConfiguration(feedURL: URL(string: "https://example.com/appcast.xml"), publicEDKey: Self.validPublicKey)
        #expect(complete.isConfigured)
    }

    @Test func unconfiguredControllerNeverStartsDriverAndReportsNotConfigured() {
        let driver = StubUpdateDriver()
        let config = UpdateConfiguration(feedURL: nil, publicEDKey: nil)
        let controller = UpdateController(configuration: config, driver: driver)

        #expect(!controller.isConfigured)
        controller.startIfConfigured()
        #expect(driver.startCalls == 0)
        #expect(!controller.isStarted)
        #expect(!controller.canCheckForUpdates)
        #expect(!controller.automaticallyChecksForUpdates)
        controller.automaticallyChecksForUpdates = true
        #expect(!driver.automaticallyChecksForUpdates)
        controller.checkForUpdates()
        #expect(driver.checkCalls == 0)
        #expect(controller.statusNote == "Not configured in this build.")
    }

    @Test func configuredControllerStartsIdempotentlyChecksAndReflectsGentleReminders() {
        let driver = StubUpdateDriver()
        let config = UpdateConfiguration(
            feedURL: URL(string: "https://example.com/appcast.xml"),
            publicEDKey: Self.validPublicKey,
            currentVersion: "0.1.0",
            currentBuild: "1"
        )
        let controller = UpdateController(configuration: config, driver: driver)
        var reminderNotifications = 0
        controller.onReminderChange = { reminderNotifications += 1 }

        #expect(controller.isConfigured)
        controller.startIfConfigured()
        controller.startIfConfigured()
        #expect(driver.startCalls == 1)
        #expect(controller.isStarted)
        #expect(controller.canCheckForUpdates)
        #expect(controller.automaticallyChecksForUpdates)
        #expect(controller.menuItemTitle == "Check for Updates…")
        #expect(controller.statusItemToolTip == "Universal Like Button")
        #expect(controller.settingsRowTitle == "Check for updates")
        #expect(controller.settingsActionTitle == "Check Now")
        #expect(controller.statusNote == "Version 0.1.0 (1)")

        controller.automaticallyChecksForUpdates = false
        #expect(!driver.automaticallyChecksForUpdates)
        #expect(!controller.automaticallyChecksForUpdates)

        controller.checkForUpdates()
        #expect(driver.checkCalls == 1)

        driver.simulateGentleReminder(version: "0.2.0")
        #expect(reminderNotifications == 1)
        #expect(controller.pendingUpdateVersion == "0.2.0")
        #expect(controller.menuItemTitle == "Update Available (0.2.0)…")
        #expect(controller.statusItemToolTip == "Universal Like Button — Update Available (0.2.0)")
        #expect(controller.settingsRowTitle == "Update available")
        #expect(controller.settingsActionTitle == "Install Update…")
        #expect(controller.statusNote == "Version 0.2.0 is ready to install.")

        driver.simulateGentleReminder(version: nil)
        #expect(reminderNotifications == 2)
        #expect(controller.pendingUpdateVersion == nil)
        #expect(controller.menuItemTitle == "Check for Updates…")
        #expect(controller.statusNote == "Version 0.1.0 (1)")
    }

    @Test func startErrorSurfacesInStatusNoteAndKeepsCheckingDisabled() {
        let driver = StubUpdateDriver()
        driver.startError = CocoaError(.fileReadUnknown)
        let config = UpdateConfiguration(feedURL: URL(string: "https://example.com/appcast.xml"), publicEDKey: Self.validPublicKey)
        let controller = UpdateController(configuration: config, driver: driver)

        controller.startIfConfigured()
        #expect(driver.startCalls == 1)
        #expect(!controller.isStarted)
        #expect(!controller.canCheckForUpdates)
        #expect(controller.startErrorMessage != nil)
        #expect(controller.statusNote.hasPrefix("Updater could not start: "))
    }
}
