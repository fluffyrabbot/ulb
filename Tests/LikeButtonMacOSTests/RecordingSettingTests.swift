import AppKit
import Observation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

/// Which external reactions are recorded: the application's setting, which its
/// Settings window and the browser's switch, through the host, both read and set.
@MainActor
@Suite struct RecordingSettingTests {
    @Test func nothingIsRecordedUntilItIsTurnedOnAndTheChoiceIsKept() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        #expect(preferences.recordedExternalReactions == [])

        preferences.setRecorded(.likeOnX, true)
        preferences.setRecorded(.likeOnX, true)
        #expect(preferences.recordedExternalReactions == [.likeOnX])
        #expect(preferences.defaults.stringArray(forKey: Preferences.recordedExternalReactionsKey) == ["x-like"])
        #expect(Preferences(defaults: preferences.defaults).recordedExternalReactions == [.likeOnX])

        preferences.setRecorded(.likeOnX, false)
        #expect(preferences.recordedExternalReactions == [])
    }

    @Test func whatALaterVersionTurnedOnIsLeftAsItIs() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        preferences.defaults.set(["youtube-like"], forKey: Preferences.recordedExternalReactionsKey)
        #expect(preferences.recordedExternalReactions == [])
        preferences.setRecorded(.likeOnX, true)
        #expect(preferences.defaults.stringArray(forKey: Preferences.recordedExternalReactionsKey) == ["x-like", "youtube-like"])
        preferences.setRecorded(.likeOnX, false)
        #expect(preferences.defaults.stringArray(forKey: Preferences.recordedExternalReactionsKey) == ["youtube-like"])
    }

    @Test func theSettingsSwitchFollowsTheSettingWhoeverSetsIt() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = RecordingController(preferences: preferences)
        #expect(!controller.isRecorded(.likeOnX))

        // The change is told on the thread that makes it, which is this one.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.isRecorded(.likeOnX) } onChange: { changeCount += 1 }
        controller.setRecorded(.likeOnX, true)
        #expect(changeCount == 1)
        #expect(controller.isRecorded(.likeOnX))
        #expect(preferences.recordedExternalReactions == [.likeOnX])

        // The host, another process, turns it off: the preferences are read again.
        withObservationTracking { _ = controller.isRecorded(.likeOnX) } onChange: { changeCount += 1 }
        preferences.setRecorded(.likeOnX, false)
        controller.settingsDidChangeElsewhere()
        #expect(changeCount == 2)
        #expect(!controller.isRecorded(.likeOnX))
    }

    @Test func theHostReadsAndSetsTheApplicationsSettingAndSaysWhenItSetIt() async throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let temporary = try TemporaryStore()
        nonisolated(unsafe) let defaults = preferences.defaults
        let announcements = Announcements()
        let host = NativeMessagingHost(
            store: temporary.store, symbolStyle: { .emoji },
            recording: .ofApplication(defaults: { defaults }, settingsDidChange: { announcements.add() }),
            downloader: MediaDownloader(fetch: { _ in nil }), application: nil, itemsDidChange: { _ in }
        )
        let list = Data(#"{"version":1,"action":"list-reactions"}"#.utf8)
        let like = Data(#"{"version":1,"action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/NASA/status/1"}"#.utf8)
        #expect(await host.reply(to: list).recordedExternalReactions == [])
        #expect(await host.reply(to: like).error == BrowserRequestError.notRecorded.message)

        // Turned on in the Settings window: the host started for the next like records it.
        RecordingController(preferences: preferences).setRecorded(.likeOnX, true)
        #expect(await host.reply(to: list).recordedExternalReactions == ["x-like"])
        #expect(await host.reply(to: like).saved == "link")
        #expect(announcements.count == 0)

        // Turned off with the switch in the browser: the application's setting is what changes.
        let off = await host.reply(to: Data(
            #"{"version":1,"action":"set-external-reaction-recorded","externalReaction":"x-like","recorded":false}"#.utf8
        ))
        #expect(off.ok)
        #expect(off.recordedExternalReactions == [])
        #expect(preferences.recordedExternalReactions == [])
        #expect(announcements.count == 1)
    }

    /// Counts what a `@Sendable` closure is called for.
    private final class Announcements: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0

        func add() { lock.withLock { number += 1 } }
        var count: Int { lock.withLock { number } }
    }

    @Test func theBrowserPaneHasASwitchForEachRecordWithWhatItKeeps() {
        #expect(ExternalReaction.allCases.map(\.recordTitle) == ["Likes on X"])
        #expect(BrowserSettingsView.recordNote.contains("Nothing is recorded in a private window."))
    }
}
