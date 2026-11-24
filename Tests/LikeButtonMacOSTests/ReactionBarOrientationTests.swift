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
        let (settings, removeSettings) = try temporaryHostSettings()
        defer { removeSettings() }
        #expect(settings.read().reactionBarOrientation == .horizontal)
        preferences.buttonOrientation = .vertical
        #expect(settings.read().reactionBarOrientation == .horizontal)

        try settings.mutate { $0.reactionBarOrientation = .vertical }
        #expect(HostSettingsStore(file: settings.file).read().reactionBarOrientation == .vertical)
        preferences.buttonOrientation = .horizontal
        #expect(settings.read().reactionBarOrientation == .vertical)
        for malformed in [#"{"reactionBarOrientation":"diagonal"}"#, #"{"reactionBarOrientation":""}"#, #"{"reactionBarOrientation":2}"#] {
            try Data(malformed.utf8).write(to: settings.file)
            #expect(settings.read().reactionBarOrientation == .horizontal, "\(malformed)")
        }
    }

    @Test func theHostReadsAndSetsTheApplicationsChoiceAndSaysWhenItSetIt() async throws {
        let temporary = try TemporaryStore()
        let announcements = Announcements()
        let host = NativeMessagingHost(
            store: temporary.store, symbolStyle: { .emoji },
            recording: temporary.settings.recordingSetting(),
            reactionBar: temporary.settings.reactionBarSetting(onChange: { announcements.add() }),
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil, itemsDidChange: { _ in }
        )
        let list = Data(#"{"version":2,"action":"list-reactions"}"#.utf8)
        #expect(await host.reply(to: list).state?.reactionBarOrientation == .horizontal)

        // Chosen in the Settings window: the next reply says it, and nothing is announced.
        let controller = OrientationController.reactionBar(temporary.settings)
        controller.orientation = .vertical
        #expect(await host.reply(to: list).state?.reactionBarOrientation == .vertical)
        #expect(announcements.count == 0)

        // Chosen in the browser: the unified setting is what changes, and it is told.
        let row = await host.reply(to: Data(#"{"version":2,"action":"set-reaction-bar-orientation","orientation":"horizontal"}"#.utf8))
        #expect(row.ok)
        #expect(row.state?.reactionBarOrientation == .horizontal)
        #expect(temporary.settings.read().reactionBarOrientation == .horizontal)
        #expect(announcements.count == 1)
    }

    @Test func theSettingsChoiceIsToldWhenTheHostChangedIt() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let controller = OrientationController.reactionBar(settings)
        var told: [Orientation] = []
        controller.orientationDidChange = { told.append($0) }

        // The host is another process: it sets the file, and the application reads it again.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.orientation } onChange: { changeCount += 1 }
        try HostSettingsStore(file: settings.file).mutate { $0.reactionBarOrientation = .vertical }
        controller.orientationDidChangeElsewhere()
        #expect(changeCount == 1)
        #expect(controller.orientation == .vertical)
        // What the host changed is not the person choosing here.
        #expect(told.isEmpty)
    }
}
