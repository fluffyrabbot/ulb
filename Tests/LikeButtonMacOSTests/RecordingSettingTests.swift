import AppKit
import Observation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

/// What is recorded of the reactions given on sites: the application's setting, which
/// its Settings window, its menu and the browser's switches, through the host, all
/// read and set.
@MainActor
@Suite struct RecordingSettingTests {
    /// The owner's decision of 20 November 2026: everything is recorded until a
    /// person says otherwise, and one switch is the way out of all of it.
    @Test func everythingIsRecordedUntilTurnedOffAndTheChoiceIsKept() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        #expect(preferences.recordingChoice == .everything)
        #expect(preferences.recordingChoice.recorded == everyExternalReaction())

        var choice = preferences.recordingChoice
        choice.setIncluded(.likeOnX, false)
        choice.setIncluded(.likeOnX, false)
        preferences.recordingChoice = choice
        #expect(preferences.recordingChoice.recorded == everyExternalReaction(but: .likeOnX))
        #expect(preferences.defaults.stringArray(forKey: Preferences.excludedExternalReactionsKey) == ["x-like"])
        #expect(Preferences(defaults: preferences.defaults).recordingChoice == choice)

        choice.setIncluded(.likeOnX, true)
        preferences.recordingChoice = choice
        #expect(preferences.recordingChoice == .everything)
    }

    @Test func theOneSwitchStopsEveryRecordAndLeavesEachOwnSwitchAsItWas() throws {
        var choice = RecordingChoice.everything
        choice.setIncluded(.bookmarkOnX, false)
        choice.isRecording = false
        #expect(choice.recorded == [])
        #expect(!choice.records(.likeOnX))
        #expect(choice.includes(.likeOnX))
        #expect(choice.included == everyExternalReaction(but: .bookmarkOnX))

        choice.isRecording = true
        #expect(choice.recorded == everyExternalReaction(but: .bookmarkOnX))
        #expect(!choice.records(.bookmarkOnX))
    }

    @Test func whatALaterVersionTurnedOffIsLeftAsItIs() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        preferences.defaults.set(["mastodon-favourite"], forKey: Preferences.excludedExternalReactionsKey)
        #expect(preferences.recordingChoice.recorded == everyExternalReaction())
        var choice = preferences.recordingChoice
        choice.setIncluded(.likeOnX, false)
        preferences.recordingChoice = choice
        #expect(preferences.defaults.stringArray(forKey: Preferences.excludedExternalReactionsKey) == ["mastodon-favourite", "x-like"])
        choice.setIncluded(.likeOnX, true)
        preferences.recordingChoice = choice
        #expect(preferences.defaults.stringArray(forKey: Preferences.excludedExternalReactionsKey) == ["mastodon-favourite"])
    }

    /// What was kept while nothing was recorded until turned on is not read: that
    /// setting said what to record, and this one what to leave out.
    @Test func theSettingFromBeforeEverythingWasRecordedIsNotRead() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        preferences.defaults.set([String](), forKey: "RecordedExternalReactions")
        #expect(preferences.recordingChoice == .everything)
    }

    @Test func theSettingsSwitchesFollowTheSettingWhoeverSetsIt() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = RecordingController(preferences: preferences)
        #expect(controller.isRecording)
        #expect(controller.includes(.likeOnX))

        // The change is told on the thread that makes it, which is this one.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.includes(.likeOnX) } onChange: { changeCount += 1 }
        controller.setIncluded(.likeOnX, false)
        #expect(changeCount == 1)
        #expect(!controller.includes(.likeOnX))
        #expect(preferences.recordingChoice.recorded == everyExternalReaction(but: .likeOnX))

        withObservationTracking { _ = controller.isRecording } onChange: { changeCount += 1 }
        controller.isRecording = false
        #expect(changeCount == 2)
        #expect(preferences.recordingChoice.recorded == [])
        #expect(preferences.recordingChoice.included == everyExternalReaction(but: .likeOnX))

        // The host, another process, turns it on again: the preferences are read again.
        withObservationTracking { _ = controller.isRecording } onChange: { changeCount += 1 }
        var choice = preferences.recordingChoice
        choice.isRecording = true
        preferences.recordingChoice = choice
        controller.settingsDidChangeElsewhere()
        #expect(changeCount == 3)
        #expect(controller.isRecording)
    }

    /// Everything being recorded unless turned off, a person is told so once, where
    /// the browser is connected, and given the way out beside it.
    @Test func theNoticeIsShownUntilItIsAnsweredOrTheSwitchItSpeaksOfIsUsed() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let kept = RecordingController(preferences: preferences)
        #expect(kept.showsNotice)
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = kept.showsNotice } onChange: { changeCount += 1 }
        kept.keepRecording()
        #expect(changeCount == 1)
        #expect(!kept.showsNotice)
        #expect(kept.isRecording)
        // It is answered for good, not for this launch.
        #expect(!RecordingController(preferences: Preferences(defaults: preferences.defaults)).showsNotice)

        let (others, removeOthers) = try temporaryPreferences()
        defer { removeOthers() }
        let declined = RecordingController(preferences: others)
        declined.isRecording = false
        #expect(!declined.showsNotice)
        #expect(others.recordingChoice.recorded == [])
        // A reaction's own switch is no answer: the notice speaks of the one over all.
        let (third, removeThird) = try temporaryPreferences()
        defer { removeThird() }
        let undecided = RecordingController(preferences: third)
        undecided.setIncluded(.likeOnX, false)
        #expect(undecided.showsNotice)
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
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil, itemsDidChange: { _ in }
        )
        let list = Data(#"{"version":1,"action":"list-reactions"}"#.utf8)
        let like = Data(#"{"version":1,"action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/NASA/status/1"}"#.utf8)
        #expect(await host.reply(to: list).recordedExternalReactions == everyIdentifier())

        // Turned off in the Settings window: the host started for the next like refuses it.
        RecordingController(preferences: preferences).setIncluded(.likeOnX, false)
        #expect(await host.reply(to: list).recordedExternalReactions == everyIdentifier(but: .likeOnX))
        #expect(await host.reply(to: like).error == BrowserRequestError.notRecorded.message)
        #expect(announcements.count == 0)

        // Turned on with the switch in the browser: the application's setting is what changes.
        let on = await host.reply(to: Data(
            #"{"version":1,"action":"set-external-reaction-recorded","externalReaction":"x-like","recorded":true}"#.utf8
        ))
        #expect(on.ok)
        #expect(on.recordedExternalReactions == everyIdentifier())
        #expect(preferences.recordingChoice == .everything)
        #expect(announcements.count == 1)
        #expect(await host.reply(to: like).saved == "link")

        // And so with the one switch over all of them.
        let stopped = await host.reply(to: Data(#"{"version":1,"action":"set-recording","recorded":false}"#.utf8))
        #expect(stopped.recordsExternalReactions == false)
        #expect(!preferences.recordingChoice.isRecording)
        #expect(announcements.count == 2)
    }

    /// Counts what a `@Sendable` closure is called for.
    private final class Announcements: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0

        func add() { lock.withLock { number += 1 } }
        var count: Int { lock.withLock { number } }
    }

    @Test func theMenuItemIsTheSwitchOverEveryRecordAndShowsHowItStands() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = RecordingController(preferences: preferences)
        let item = RecordingMenuItem(recording: controller)
        #expect(item.title == "Record Reactions Given on Sites")
        #expect(item.title == BrowserSettingsView.recordingTitle)
        #expect(item.state == .on)

        // Chosen, as the menu chooses it: nothing is recorded, and each one's own switch stands.
        let action = try #require(item.action)
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
        #expect(item.state == .off)
        #expect(!preferences.recordingChoice.isRecording)
        #expect(preferences.recordingChoice.included == ExternalReaction.allCases)
        // The way out was taken, so the notice that offers it has nothing left to ask.
        #expect(!controller.showsNotice)

        // Turned on again with the browser's switch: the item says so when the menu next opens.
        var choice = preferences.recordingChoice
        choice.isRecording = true
        preferences.recordingChoice = choice
        controller.settingsDidChangeElsewhere()
        #expect(item.state == .off)
        item.showSetting()
        #expect(item.state == .on)
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
        #expect(!controller.isRecording)
    }

    @Test func theBrowserPaneHasASwitchForEachGestureUnderItsSiteWithWhatIsKept() {
        #expect(ExternalReaction.Site.allCases.map(\.name) == ["X", "YouTube", "Reddit", "GitHub", "Bluesky", "Pinterest"])
        #expect(ExternalReaction.reactions(on: .x).map(\.gesture.recordTitle) == ["Likes", "Bookmarks"])
        #expect(ExternalReaction.reactions(on: .reddit).map(\.gesture.recordTitle) == ["Upvotes", "Saves"])
        #expect(ExternalReaction.reactions(on: .gitHub).map(\.gesture.recordTitle) == ["Stars"])
        // Every external reaction has a switch under one site, and no site is without one.
        #expect(ExternalReaction.Site.allCases.flatMap(ExternalReaction.reactions(on:)) == ExternalReaction.allCases)
        #expect(ExternalReaction.Site.allCases.allSatisfy { !ExternalReaction.reactions(on: $0).isEmpty })
        #expect(BrowserSettingsView.recordNote.contains("Nothing is recorded in a private window."))
        #expect(BrowserSettingsView.recordNote.contains("a copy of what you reacted to"))
        #expect(BrowserSettingsView.sitesTitle == "On Each Site")
        #expect(BrowserSettingsView.noticeText == "The likes, bookmarks, upvotes, saves, and stars you give on X, YouTube, Reddit, GitHub, Bluesky, and Pinterest are filed in the history as you give them. Turn that off here or in the menu bar at any time.")
    }
}

/// Every external reaction but those named: what is recorded with their switches off.
private func everyExternalReaction(but excluded: ExternalReaction...) -> [ExternalReaction] {
    ExternalReaction.allCases.filter { !excluded.contains($0) }
}

/// The same by identifier, in the order a reply lists them.
private func everyIdentifier(but excluded: ExternalReaction...) -> [String] {
    ExternalReaction.allCases.filter { !excluded.contains($0) }.map(\.rawValue).sorted()
}
