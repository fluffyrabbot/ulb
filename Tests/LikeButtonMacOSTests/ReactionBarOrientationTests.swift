import Foundation
import Observation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

/// The unified pointer capture bar configuration: shared across macOS Settings and
/// browser extension via `HostSettingsStore`, apart from the desktop floating button.
@MainActor
@Suite struct ReactionBarOrientationTests {
    private final class Announcements: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        func add() { lock.withLock { number += 1 } }
        var count: Int { lock.withLock { number } }
    }

    @Test func captureBarDefaultsAreIndependentOfDesktopButtonOrientation() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let (settings, removeSettings) = try temporaryHostSettings()
        defer { removeSettings() }
        #expect(settings.read().captureBar == .default)
        preferences.buttonOrientation = .vertical
        #expect(settings.read().captureBar.orientation == .horizontal)

        try settings.mutate {
            $0.captureBar.orientation = .vertical
            $0.captureBar.setAvailability(.contentOnly)
        }
        #expect(HostSettingsStore(file: settings.file).read().captureBar.orientation == .vertical)
        #expect(HostSettingsStore(file: settings.file).read().captureBar.availability == .contentOnly)
        preferences.buttonOrientation = .horizontal
        #expect(settings.read().captureBar.orientation == .vertical)
        for malformed in [#"{"captureBar":{"orientation":"diagonal"}}"#, #"{"captureBar":{"orientation":""}}"#, #"{"captureBar":2}"#] {
            try Data(malformed.utf8).write(to: settings.file)
            #expect(settings.read().captureBar.orientation == .horizontal, "\(malformed)")
        }
    }

    @Test func hostReadsAndUpdatesCaptureBarConfigurationAndAnnouncesChanges() async throws {
        let temporary = try TemporaryStore()
        let announcements = Announcements()
        let host = NativeMessagingHost(
            store: temporary.store,
            settings: temporary.settings,
            symbolStyle: { .emoji },
            settingsDidChange: { announcements.add() },
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil, itemsDidChange: { _ in }
        )
        let list = Data(#"{"version":2,"action":"list-reactions"}"#.utf8)
        #expect(await host.reply(to: list).state?.captureBar == .default)

        // Chosen in the Settings window: the next reply reflects it without host announcement.
        let controller = CaptureBarController(settings: temporary.settings)
        controller.orientation = .vertical
        controller.availability = .contentOnly
        let listedAfterDesktop = await host.reply(to: list)
        #expect(listedAfterDesktop.state?.captureBar.orientation == .vertical)
        #expect(listedAfterDesktop.state?.captureBar.availability == .contentOnly)
        #expect(announcements.count == 0)

        // Chosen in the browser: the unified setting changes and announces to the app.
        let updated = await host.reply(to: Data(
            #"{"version":2,"action":"set-capture-bar-configuration","captureBar":{"orientation":"horizontal","hostRule":{"host":"example.com","policy":"excluded"}}}"#.utf8
        ))
        #expect(updated.ok)
        #expect(updated.state?.captureBar.orientation == .horizontal)
        #expect(updated.state?.captureBar.availability == .contentOnly)
        #expect(updated.state?.captureBar.hostRules == ["example.com": .excluded])
        #expect(temporary.settings.read().captureBar.orientation == .horizontal)
        #expect(announcements.count == 1)
    }

    @Test func captureBarControllerObservesExternalHostSettingsChanges() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let controller = CaptureBarController(settings: settings)

        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.configuration } onChange: { changeCount += 1 }
        try HostSettingsStore(file: settings.file).mutate {
            $0.captureBar.orientation = .vertical
            $0.captureBar.setHostPolicy(.excluded, for: "figma.com")
        }
        controller.settingDidChangeElsewhere()
        #expect(changeCount == 1)
        #expect(controller.orientation == .vertical)
        #expect(controller.hostRules == ["figma.com": .excluded])
    }
}
