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
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        #expect(settings.read().recordingChoice == .everything)
        #expect(settings.read().recordingChoice.recorded == everyExternalReaction())

        try settings.mutate {
            $0.recordingChoice.setIncluded(.likeOnX, false)
            $0.recordingChoice.setIncluded(.likeOnX, false)
        }
        #expect(settings.read().recordingChoice.recorded == everyExternalReaction(but: .likeOnX))
        #expect(settings.read().excludedExternalReactions == ["x-like"])
        #expect(HostSettingsStore(file: settings.file).read().recordingChoice == settings.read().recordingChoice)

        try settings.mutate { $0.recordingChoice.setIncluded(.likeOnX, true) }
        #expect(settings.read().recordingChoice == .everything)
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
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        try Data(#"{"version":99,"recordsExternalReactions":true,"excludedExternalReactions":["mastodon-favourite"]}"#.utf8)
            .write(to: settings.file)
        #expect(settings.read().recordingChoice.recorded == everyExternalReaction())
        try settings.mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        #expect(settings.read().excludedExternalReactions == ["mastodon-favourite", "x-like"])
        try settings.mutate { $0.recordingChoice.setIncluded(.likeOnX, true) }
        #expect(settings.read().excludedExternalReactions == ["mastodon-favourite"])
    }

    /// What was kept while nothing was recorded until turned on is not read: that
    /// setting said what to record, and this one what to leave out. Upgrading from
    /// before v5 keeps Discord saves excluded until explicitly opted in.
    @Test func theSettingFromBeforeEverythingWasRecordedIsNotRead() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        try Data(#"{"version":1,"recordedExternalReactions":[]}"#.utf8).write(to: settings.file)
        #expect(settings.read().recordingChoice == RecordingChoice(isRecording: true, excludedIdentifiers: ["discord-save"]))
    }

    @Test func theSettingsSwitchesFollowTheSettingWhoeverSetsIt() throws {
        let (settings, remove) = try temporaryHostSettings()
        defer { remove() }
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let controller = RecordingController(settings: settings, preferences: preferences)
        #expect(controller.isRecording)
        #expect(controller.includes(.likeOnX))

        // The change is told on the thread that makes it, which is this one.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.includes(.likeOnX) } onChange: { changeCount += 1 }
        controller.setIncluded(.likeOnX, false)
        #expect(changeCount == 1)
        #expect(!controller.includes(.likeOnX))
        #expect(settings.read().recordingChoice.recorded == everyExternalReaction(but: .likeOnX))

        withObservationTracking { _ = controller.isRecording } onChange: { changeCount += 1 }
        controller.isRecording = false
        #expect(changeCount == 2)
        #expect(settings.read().recordingChoice.recorded == [])
        #expect(settings.read().recordingChoice.included == everyExternalReaction(but: .likeOnX))

        // The host, another process, turns it on again: the settings file is read again.
        withObservationTracking { _ = controller.isRecording } onChange: { changeCount += 1 }
        try settings.mutate { $0.recordsExternalReactions = true }
        controller.settingsDidChangeElsewhere()
        #expect(changeCount == 3)
        #expect(controller.isRecording)
    }

    /// Everything being recorded unless turned off, a person is told so once, where
    /// the browser is connected, and given the way out beside it.
    @Test func theNoticeIsShownUntilItIsAnsweredOrTheSwitchItSpeaksOfIsUsed() throws {
        let (settings, removeSettings) = try temporaryHostSettings()
        defer { removeSettings() }
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let kept = RecordingController(settings: settings, preferences: preferences)
        #expect(kept.showsNotice)
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = kept.showsNotice } onChange: { changeCount += 1 }
        kept.keepRecording()
        #expect(changeCount == 1)
        #expect(!kept.showsNotice)
        #expect(kept.isRecording)
        // It is answered for good, not for this launch.
        #expect(!RecordingController(settings: settings, preferences: Preferences(defaults: preferences.defaults)).showsNotice)

        let (otherSettings, removeOtherSettings) = try temporaryHostSettings()
        defer { removeOtherSettings() }
        let (others, removeOthers) = try temporaryPreferences()
        defer { removeOthers() }
        let declined = RecordingController(settings: otherSettings, preferences: others)
        declined.isRecording = false
        #expect(!declined.showsNotice)
        #expect(otherSettings.read().recordingChoice.recorded == [])
        // A reaction's own switch is no answer: the notice speaks of the one over all.
        let (thirdSettings, removeThirdSettings) = try temporaryHostSettings()
        defer { removeThirdSettings() }
        let (third, removeThird) = try temporaryPreferences()
        defer { removeThird() }
        let undecided = RecordingController(settings: thirdSettings, preferences: third)
        undecided.setIncluded(.likeOnX, false)
        #expect(undecided.showsNotice)
    }

    @Test func theHostReadsAndSetsTheApplicationsSettingAndSaysWhenItSetIt() async throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let temporary = try TemporaryStore()
        let announcements = Announcements()
        let host = NativeMessagingHost(
            store: temporary.store, settings: temporary.settings, symbolStyle: { .emoji },
            settingsDidChange: { announcements.add() },
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil, itemsDidChange: { _ in }
        )
        let list = Data(#"{"version":2,"action":"list-reactions"}"#.utf8)
        let like = Data(#"{"version":2,"action":"record-external-reaction","externalReaction":"x-like","url":"https://x.com/NASA/status/1"}"#.utf8)
        #expect(await host.reply(to: list).state?.recordedExternalReactions == everyIdentifier())

        // Turned off in the Settings window: the host started for the next like refuses it.
        RecordingController(settings: temporary.settings, preferences: preferences).setIncluded(.likeOnX, false)
        #expect(await host.reply(to: list).state?.recordedExternalReactions == everyIdentifier(but: .likeOnX))
        #expect(await host.reply(to: like).error == BrowserRequestError.notRecorded.message)
        #expect(announcements.count == 0)

        // Turned on with the switch in the browser: the unified setting is what changes.
        let on = await host.reply(to: Data(
            #"{"version":2,"action":"set-external-reaction-recorded","externalReaction":"x-like","recorded":true}"#.utf8
        ))
        #expect(on.ok)
        #expect(on.state?.recordedExternalReactions == everyIdentifier())
        #expect(temporary.settings.read().recordingChoice == .everything)
        #expect(announcements.count == 1)
        #expect(await host.reply(to: like).saved == "link")

        // And so with the one switch over all of them.
        let stopped = await host.reply(to: Data(#"{"version":2,"action":"set-recording","recorded":false}"#.utf8))
        #expect(stopped.state?.recordsExternalReactions == false)
        #expect(!temporary.settings.read().recordingChoice.isRecording)
        #expect(announcements.count == 2)
    }

    /// Counts what a `@Sendable` closure is called for.
    private final class Announcements: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0

        func add() { lock.withLock { number += 1 } }
        var count: Int { lock.withLock { number } }
    }

    @Test func aFailedWriteDoesNotAcknowledgeOrReplaceARecordingChoice() throws {
        let (settings, removeSettings) = try temporaryHostSettings()
        defer { removeSettings() }
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = RecordingController(settings: settings, preferences: preferences)
        let malformed = Data("{broken".utf8)
        try malformed.write(to: settings.file)
        controller.isRecording = false
        #expect(controller.recordingError != nil)
        #expect(!preferences.hasAnsweredRecordingNotice)
        #expect(try Data(contentsOf: settings.file) == malformed)
        try Data("{}".utf8).write(to: settings.file)
        controller.isRecording = false
        #expect(controller.recordingError == nil)
        #expect(preferences.hasAnsweredRecordingNotice)
        #expect(!settings.read().recordsExternalReactions)
    }

    @Test func theMenuItemIsTheSwitchOverEveryRecordAndShowsHowItStands() throws {
        let (settings, removeSettings) = try temporaryHostSettings()
        defer { removeSettings() }
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = RecordingController(settings: settings, preferences: preferences)
        let item = RecordingMenuItem(recording: controller)
        #expect(item.title == "Record Reactions Given on Sites")
        #expect(item.title == BrowserSettingsView.recordingTitle)
        #expect(item.state == .on)

        // Chosen, as the menu chooses it: nothing is recorded, and each one's own switch stands.
        let action = try #require(item.action)
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
        #expect(item.state == .off)
        #expect(!settings.read().recordingChoice.isRecording)
        #expect(settings.read().recordingChoice.included == ExternalReaction.allCases)
        // The way out was taken, so the notice that offers it has nothing left to ask.
        #expect(!controller.showsNotice)

        // Turned on again with the browser's switch: the item says so when the menu next opens.
        try settings.mutate { $0.recordsExternalReactions = true }
        controller.settingsDidChangeElsewhere()
        #expect(item.state == .off)
        item.showSetting()
        #expect(item.state == .on)
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
        #expect(!controller.isRecording)
    }

    @Test func theBrowserPaneHasASwitchForEachGestureUnderItsSiteWithWhatIsKept() {
        #expect(ExternalReaction.Site.allCases.map(\.name) == ["X", "YouTube", "Reddit", "GitHub", "Bluesky", "Pinterest", "Discord"])
        #expect(ExternalReaction.reactions(on: .x).map(\.gesture.recordTitle) == ["Likes", "Bookmarks"])
        #expect(ExternalReaction.reactions(on: .reddit).map(\.gesture.recordTitle) == ["Upvotes", "Saves"])
        #expect(ExternalReaction.reactions(on: .gitHub).map(\.gesture.recordTitle) == ["Stars"])
        // Every external reaction has a switch under one site, and no site is without one.
        #expect(ExternalReaction.Site.allCases.flatMap(ExternalReaction.reactions(on:)) == ExternalReaction.allCases)
        #expect(ExternalReaction.Site.allCases.allSatisfy { !ExternalReaction.reactions(on: $0).isEmpty })
        #expect(BrowserSettingsView.recordNote.contains("Nothing is recorded in a private window."))
        #expect(BrowserSettingsView.recordNote.contains("a copy of what you reacted to"))
        #expect(BrowserSettingsView.sitesTitle == "On Each Site")
        let text = BrowserSettingsView.noticeText(for: .everything)
        for site in ExternalReaction.Site.allCases { #expect(text.contains(site.name)) }
        for gesture in ExternalReaction.Gesture.allCases { #expect(text.contains(gesture.recordTitle.lowercased())) }
        let pins = BrowserSettingsView.noticeText(for: .recording(only: [.saveOnPinterest]))
        #expect(pins == "With the browser extension, History keeps your saves on Pinterest.")
    }

    /// Said as the extension's popup says it (`siteNotFoundText` in protocol.js).
    @Test func aSiteNotFoundIsSaidByWhatItsChecksFoundAndSinceWhen() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let changed = "The site may have changed, so reactions given there may not be recorded."
        let buttons = SiteNotFound.Evidence(since: try #require(CalendarDay("2026-12-08")), postsFound: true)
        #expect(BrowserSettingsView.notFoundCaption(buttons, calendar: calendar, locale: Locale(identifier: "en_GB"))
            == "Buttons not found since 8 Dec. \(changed)")
        let posts = SiteNotFound.Evidence(since: try #require(CalendarDay("2026-12-01")), postsFound: false)
        #expect(BrowserSettingsView.notFoundCaption(posts, calendar: calendar, locale: Locale(identifier: "en_US"))
            == "Posts not found since Dec 1. \(changed)")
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
