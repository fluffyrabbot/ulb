import Foundation
import Observation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

/// The orientation of the reaction bar in the browser: the application's setting, chosen
/// apart from the button's, which the host reads and sets.
@MainActor
@Suite struct ReactionBarOrientationTests {
    private final class Announcements: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        func add() { lock.withLock { number += 1 } }
        var count: Int { lock.withLock { number } }
    }

    @Test func theBarIsARowUntilChosenAndApartFromTheButton() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        #expect(preferences.reactionBarOrientation == .horizontal)
        preferences.buttonOrientation = .vertical
        #expect(preferences.reactionBarOrientation == .horizontal)

        preferences.reactionBarOrientation = .vertical
        #expect(Preferences(defaults: preferences.defaults).reactionBarOrientation == .vertical)
        #expect(preferences.defaults.string(forKey: Preferences.reactionBarOrientationKey) == "vertical")
        preferences.buttonOrientation = .horizontal
        #expect(preferences.reactionBarOrientation == .vertical)
        for malformed in ["diagonal", "", 2] as [Any] {
            preferences.defaults.set(malformed, forKey: Preferences.reactionBarOrientationKey)
            #expect(preferences.reactionBarOrientation == .horizontal, "\(malformed)")
        }
    }

    @Test func theHostReadsAndSetsTheApplicationsChoiceAndSaysWhenItSetIt() async throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let temporary = try TemporaryStore()
        nonisolated(unsafe) let defaults = preferences.defaults
        let announcements = Announcements()
        let host = NativeMessagingHost(
            store: temporary.store, symbolStyle: { .emoji },
            recording: .ofApplication(defaults: { defaults }, settingsDidChange: {}),
            reactionBar: .ofApplication(defaults: { defaults }, settingsDidChange: { announcements.add() }),
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil, itemsDidChange: { _ in }
        )
        let list = Data(#"{"version":1,"action":"list-reactions"}"#.utf8)
        #expect(await host.reply(to: list).reactionBarOrientation == .horizontal)

        // Chosen in the Settings window: the next reply says it, and nothing is announced.
        let controller = OrientationController.reactionBar(preferences)
        controller.orientation = .vertical
        #expect(await host.reply(to: list).reactionBarOrientation == .vertical)
        #expect(announcements.count == 0)

        // Chosen in the browser: the application's setting is what changes, and it is told.
        let row = await host.reply(to: Data(#"{"version":1,"action":"set-reaction-bar-orientation","orientation":"horizontal"}"#.utf8))
        #expect(row.ok)
        #expect(row.reactionBarOrientation == .horizontal)
        #expect(preferences.reactionBarOrientation == .horizontal)
        #expect(announcements.count == 1)
        // The button's own is left as it was.
        #expect(preferences.buttonOrientation == .horizontal)
    }

    @Test func theSettingsChoiceIsToldWhenTheHostChangedIt() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = OrientationController.reactionBar(preferences)
        var told: [Orientation] = []
        controller.orientationDidChange = { told.append($0) }

        // The host is another process: it sets the preferences, and the application reads them again.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.orientation } onChange: { changeCount += 1 }
        Preferences(defaults: preferences.defaults).reactionBarOrientation = .vertical
        controller.orientationDidChangeElsewhere()
        #expect(changeCount == 1)
        #expect(controller.orientation == .vertical)
        // What the host changed is not the person choosing here.
        #expect(told.isEmpty)
    }
}
