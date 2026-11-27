import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ReactionRatesTests {
    private let day = CalendarDay("2026-11-21")!

    @Test func aDayIsWrittenAndReadAsTheCalendarNamesIt() throws {
        #expect(day.description == "2026-11-21")
        #expect(CalendarDay("2026-11-21") == day)
        #expect(CalendarDay("2024-02-29")?.description == "2024-02-29")
        for refused in ["2026-02-29", "2026-13-01", "2026-11-1", "26-11-21", "2026-11-21T00:00", "", "２０２６-11-21"] {
            #expect(CalendarDay(refused) == nil, "\(refused)")
        }
        #expect(day.adding(days: 10).description == "2026-12-01")
        #expect(day.adding(days: -21).description == "2026-10-31")
        #expect(CalendarDay("2026-12-31")!.adding(days: 1).description == "2027-01-01")
        #expect(day < day.adding(days: 1))
    }

    @Test func countsAddUpByDayAndSiteAndNoneGoesBelowNothing() {
        var tally = ReactionRateTally()
        tally.add(SeenCount(day: day, site: .x, seen: 10, given: [.likeOnX: 2]))
        tally.add(SeenCount(day: day, site: .bluesky, seen: 4, given: [.likeOnBluesky: 1]))
        tally.add(SeenCount(day: day.adding(days: -1), site: .x, seen: 6))
        tally.add(SeenCount(day: day, site: .x, seen: 5, given: [.likeOnX: -1, .bookmarkOnX: 1]))
        // A reaction taken back that was given before the count began takes nothing away.
        tally.add(SeenCount(day: day, site: .bluesky, seen: 0, given: [.likeOnBluesky: -3]))
        // A reaction of another site is not counted on this one.
        tally.add(SeenCount(day: day, site: .x, seen: 0, given: [.upvoteOnReddit: 1]))

        #expect(tally.entries == [
            .init(day: day.adding(days: -1), site: .x, seen: 6),
            .init(day: day, site: .x, seen: 15, given: [.likeOnX: 1, .bookmarkOnX: 1]),
            .init(day: day, site: .bluesky, seen: 4),
        ])
        #expect(tally.firstDay == day.adding(days: -1))
    }

    @Test func aSummaryAddsTheDaysOfAWhileAndGivesEachReactionsRate() throws {
        let tally = ReactionRateTally(entries: [
            .init(day: day.adding(days: -8), site: .x, seen: 100, given: [.likeOnX: 50]),
            .init(day: day.adding(days: -1), site: .x, seen: 30, given: [.likeOnX: 3]),
            .init(day: day, site: .x, seen: 10, given: [.likeOnX: 1, .bookmarkOnX: 2]),
            .init(day: day, site: .reddit, seen: 0, given: [.upvoteOnReddit: 1]),
        ])
        let week = tally.summary(from: day.adding(days: -6), through: day)
        // A site with nothing seen has no rate, so it is left out.
        #expect(week.map(\.site) == [.x])
        let x = try #require(week.first)
        #expect(x.seen == 40)
        #expect(x.rate(of: .likeOnX) == 0.1)
        #expect(x.rate(of: .bookmarkOnX) == 0.05)
        #expect(x.reactions == [.likeOnX, .bookmarkOnX])
        #expect(SiteRates(site: .bluesky).rate(of: .likeOnBluesky) == nil)
        #expect(tally.summary(from: day.adding(days: 1), through: day.adding(days: 2)).isEmpty)
    }

    @Test func theFileKeepsOnlyCountsAndLeavesOutWhatThisVersionDoesNotKnow() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ReactionRatesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = ReactionRateFile(url: directory.appending(path: "rates/reaction-rates.json"))
        #expect(file.tally() == ReactionRateTally())

        try file.add(SeenCount(day: day, site: .x, seen: 3, given: [.likeOnX: 1]))
        try file.add(SeenCount(day: day, site: .x, seen: 2))
        #expect(file.tally().entries == [.init(day: day, site: .x, seen: 5, given: [.likeOnX: 1])])
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
        #expect(written["version"] as? Int == 1)
        let days = try #require(written["days"] as? [[String: Any]])
        #expect(days.count == 1)
        #expect(Set(days[0].keys) == ["day", "site", "seen", "given"])

        try Data(#"{"version":1,"days":[{"day":"2026-11-20","site":"mastodon","seen":4,"given":{}},{"day":"2026-11-20","site":"x","seen":4,"given":{"x-repost":2,"x-like":1}},{"day":"someday","site":"x","seen":1,"given":{}}]}"#.utf8)
            .write(to: file.url)
        #expect(file.tally().entries == [.init(day: day.adding(days: -1), site: .x, seen: 4, given: [.likeOnX: 1])])

        try file.removeAll()
        #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))
    }

    @Test func countsAddedFromManyThreadsAtOnceAreAllKept() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ReactionRatesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = ReactionRateFile(url: directory.appending(path: "reaction-rates.json"))
        let day = day
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            do {
                try file.add(SeenCount(day: day, site: .bluesky, seen: 1, given: [.likeOnBluesky: 1]))
            } catch {
                Issue.record(error)
            }
        }
        #expect(file.tally().entries == [.init(day: day, site: .bluesky, seen: 24, given: [.likeOnBluesky: 24])])
    }

    @Test func theEnvironmentNamesTheFileInPlaceOfTheSupportDirectory() {
        let directory = URL(fileURLWithPath: "/home/ada/.config", isDirectory: true)
        #expect(ReactionRateFile.located(in: directory, environment: [:]).url.path(percentEncoded: false)
            == "/home/ada/.config/com.memorysynchub.universal-like-button/reaction-rates.json")
        #expect(ReactionRateFile.located(in: directory, environment: [ReactionRateFile.environmentKey: "/tmp/counts.json"]).url.path(percentEncoded: false)
            == "/tmp/counts.json")
    }

    @Test func corruptFileThrowsOnAddWithoutOverwritingExistingBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ReactionRatesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = ReactionRateFile(url: directory.appending(path: "reaction-rates.json"))
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: file.url)

        #expect(throws: (any Error).self) {
            try file.add(SeenCount(day: day, site: .x, seen: 5, given: [.likeOnX: 1]))
        }
        #expect(try Data(contentsOf: file.url) == corrupt)
    }

    @Test func batchAdditionAddsAllEntriesUnderOneWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ReactionRatesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = ReactionRateFile(url: directory.appending(path: "reaction-rates.json"))

        try file.add([])
        #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))

        try file.add([
            SeenCount(day: day.adding(days: -1), site: .x, seen: 4, given: [.likeOnX: 1]),
            SeenCount(day: day, site: .bluesky, seen: 7, given: [.likeOnBluesky: 2]),
            SeenCount(day: day, site: .bluesky, seen: 3, given: [.likeOnBluesky: -1]),
        ])
        #expect(file.tally().entries == [
            .init(day: day.adding(days: -1), site: .x, seen: 4, given: [.likeOnX: 1]),
            .init(day: day, site: .bluesky, seen: 10, given: [.likeOnBluesky: 1]),
        ])
    }
}
