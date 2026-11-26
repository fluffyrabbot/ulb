import AppKit
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// The Rates pane: the switch of the count of posts seen, and what the counts come to.
@MainActor
@Suite struct RatesSettingsTests {
    private let today = CalendarDay("2026-11-21")!

    /// A file of counts in a directory of the test's own, with the directory's removal.
    private func ratesFile() -> (ReactionRateFile, () -> Void) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "RatesSettingsTests-\(UUID().uuidString)")
        return (ReactionRateFile(url: directory.appending(path: "reaction-rates.json")), { try? FileManager.default.removeItem(at: directory) })
    }

    @Test func theCountIsOffUntilTurnedOnAndTheHostReadsWhatThePaneSets() throws {
        let (settings, removeSettings) = try temporaryHostSettings()
        defer { removeSettings() }
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let recording = RecordingController(settings: settings, preferences: preferences)
        #expect(recording.countsPostsSeen == false)
        #expect(settings.read().recordingChoice == .everything)

        recording.countsPostsSeen = true
        #expect(settings.read().recordingChoice.countsPostsSeen)
        // The record is a choice apart, and stays as it was.
        #expect(settings.read().recordingChoice.recorded == ExternalReaction.allCases)
        #expect(settings.read().recordingChoice.countsPostsSeen)

        try settings.mutate { $0.recordingChoice.countsPostsSeen = false }
        recording.settingsDidChangeElsewhere()
        #expect(recording.countsPostsSeen == false)
    }

    @Test func eachPeriodAddsUpItsDaysAndTheChartHasADayToAPoint() throws {
        let (file, remove) = ratesFile()
        defer { remove() }
        try file.add(SeenCount(day: today, site: .x, seen: 40, given: [.likeOnX: 2, .bookmarkOnX: 1]))
        try file.add(SeenCount(day: today.adding(days: -3), site: .x, seen: 60, given: [.likeOnX: 3]))
        try file.add(SeenCount(day: today.adding(days: -3), site: .reddit, seen: 20, given: [.upvoteOnReddit: 5]))
        try file.add(SeenCount(day: today.adding(days: -40), site: .bluesky, seen: 10, given: [.likeOnBluesky: 1]))
        let today = today
        let rates = ReactionRateModel(file: file, today: { today })

        #expect(rates.summary(of: .today).map(\.site) == [.x])
        let week = rates.summary(of: .week)
        #expect(week.map(\.site) == [.x, .reddit])
        #expect(week.first?.seen == 100)
        #expect(week.first?.rate(of: .likeOnX) == 0.05)
        #expect(rates.summary(of: .all).map(\.site) == [.x, .reddit, .bluesky])
        #expect(rates.daily(days: 30).map(\.id) == ["2026-11-18 x", "2026-11-18 reddit", "2026-11-21 x"])
        #expect(rates.daily(days: 30).last?.rate == 0.05)

        // What the host adds is read again when the pane asks.
        try file.add(SeenCount(day: today, site: .bluesky, seen: 5))
        rates.reload()
        #expect(rates.summary(of: .today).map(\.site) == [.x, .bluesky])

        rates.removeAll()
        #expect(rates.summary(of: .all).isEmpty)
        #expect(rates.tally.firstDay == nil)
    }

    @Test func aRateIsWrittenAsAShareOfThePostsSeen() {
        let x = SiteRates(site: .x, seen: 1_250, given: [.likeOnX: 44])
        #expect(RatesSettingsView.line(.likeOnX, in: x) == "44 of 1,250 · 3.5%")
        #expect(RatesSettingsView.line(.bookmarkOnX, in: x) == "0 of 1,250 · 0.0%")
        #expect(RatesSettingsView.percentage(0.25) == "25%")
        #expect(RatesSettingsView.line(.likeOnX, in: SiteRates(site: .x)) == "0 of 0 · –")
        #expect(RatesSettingsView.countingNote.contains("X, Bluesky and Reddit"))
        #expect(RatesSettingsView.keptNote.contains("not which posts were seen"))
    }

    @Test func thePaneShowsEachSitesReactionsWithTheirRates() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let (file, removeFile) = ratesFile()
        defer { removeFile() }
        let day = CalendarDay(Date())
        for (offset, seen, likes) in [(0, 120, 6), (-1, 300, 9), (-2, 80, 4), (-4, 200, 3)] {
            try file.add(SeenCount(day: day.adding(days: offset), site: .x, seen: seen, given: [.likeOnX: likes, .bookmarkOnX: 1]))
            try file.add(SeenCount(day: day.adding(days: offset), site: .bluesky, seen: seen / 4, given: [.likeOnBluesky: likes / 2]))
        }
        let recording = RecordingController(settings: temporary.settings, preferences: preferences)
        recording.countsPostsSeen = true
        let rates = ReactionRateModel(file: file)
        /// A Settings window showing the Rates pane over the counts given, laid out.
        func ratesWindow(_ rates: ReactionRateModel) async throws -> SettingsWindow {
            let window = SettingsWindow(
                catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings),
                clickController: ClickController(preferences: preferences, captureController: CaptureController(store: temporary.store)),
                recordingController: recording,
                rates: rates
            ) { BrowserIntegration.Installation(browserNames: []) }
            window.pane = .rates
            let content = try #require(window.contentView)
            for _ in 0..<20 {
                content.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
            return window
        }
        let (emptyFile, removeEmptyFile) = ratesFile()
        defer { removeEmptyFile() }
        let nothingCounted = try await ratesWindow(ReactionRateModel(file: emptyFile)).frame
        let window = try await ratesWindow(rates)
        let content = try #require(window.contentView)
        // A row to each site and to each of its reactions, and the chart: taller than the pane with nothing counted.
        #expect(window.frame.height > nothingCounted.height + 200, "\(window.frame.height) against \(nothingCounted.height)")
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appending(path: "rates-pane.png"))
        }
        // What the rows say for the week: 700 posts seen on X, 22 of them liked; 175 on Bluesky, 10 liked.
        let week = rates.summary(of: .week)
        #expect(week.map { site in site.reactions.map { RatesSettingsView.line($0, in: site) } } == [
            ["22 of 700 · 3.1%", "4 of 700 · 0.6%"],
            ["10 of 175 · 5.7%", "0 of 175 · 0.0%"],
        ])
        #expect(Set(rates.daily(days: 30).map(\.day)).count == 4)
    }
}
