import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct SiteCheckTests {
    private let day = CalendarDay("2026-12-01")!

    @Test func daysWithPostsButNoControlCountFromTheStart() {
        var record = SiteCheckRecord()
        record.note(.post, on: day)
        record.note(.post, on: day)
        record.note(.post, on: day.adding(days: 1))
        #expect(record.notFound == nil)
        record.note(.post, on: day.adding(days: 3))
        #expect(record.notFound == SiteNotFound.Evidence(since: day, postsFound: true))
    }

    @Test func daysWithNothingCountOnlyAfterAControlWasFound() {
        var neverFound = SiteCheckRecord()
        for offset in 0..<10 { neverFound.note(.nothing, on: day.adding(days: offset)) }
        // Someone signed out, or only on pages without posts, has had nothing to find.
        #expect(neverFound.notFound == nil)

        var found = SiteCheckRecord()
        found.note(.control, on: day)
        found.note(.nothing, on: day.adding(days: 1))
        found.note(.nothing, on: day.adding(days: 2))
        #expect(found.notFound == nil)
        found.note(.nothing, on: day.adding(days: 4))
        #expect(found.notFound == SiteNotFound.Evidence(since: day.adding(days: 1), postsFound: false))
    }

    @Test func aDayWithPostsIsNotCountedTwice() {
        var record = SiteCheckRecord()
        record.note(.control, on: day)
        record.note(.nothing, on: day.adding(days: 1))
        record.note(.post, on: day.adding(days: 1))
        record.note(.nothing, on: day.adding(days: 1))
        record.note(.post, on: day.adding(days: 2))
        #expect(record.postDays == [day.adding(days: 1), day.adding(days: 2)])
        #expect(record.emptyDays.isEmpty)
        #expect(record.countedDays.count == 2)
        #expect(record.notFound == nil)
    }

    @Test func aControlFoundClearsTheDaysBeforeItAndALaterCheckOfThemChangesNothing() {
        var record = SiteCheckRecord()
        for offset in 0..<5 { record.note(.post, on: day.adding(days: offset)) }
        #expect(record.notFound != nil)
        record.note(.control, on: day.adding(days: 5))
        #expect(record.notFound == nil)
        #expect(record.countedDays.isEmpty)
        // A check of the same day that found less, reported after the control, is no news.
        record.note(.post, on: day.adding(days: 5))
        record.note(.post, on: day.adding(days: 2))
        #expect(record.countedDays.isEmpty)
        #expect(record.lastFound == day.adding(days: 5))
    }

    @Test func theSitesNotFoundAreThoseAskedAboutInTheirOrder() {
        var broken = SiteCheckRecord()
        for offset in 0..<3 { broken.note(.post, on: day.adding(days: offset)) }
        var working = SiteCheckRecord()
        working.note(.control, on: day)
        let records: [ExternalReaction.Site: SiteCheckRecord] = [.pinterest: broken, .x: broken, .reddit: working]
        #expect(SiteNotFound.among([.x, .reddit, .pinterest], in: records).map(\.site) == [.x, .pinterest])
        #expect(SiteNotFound.among([.reddit, .gitHub], in: records).isEmpty)
    }

    @Test func theFileKeepsDaysAloneAndLeavesOutWhatThisVersionDoesNotKnow() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SiteCheckTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = SiteCheckFile(url: directory.appending(path: "site-checks.json"))
        #expect(file.records().isEmpty)

        #expect(try file.note(.control, on: .x, day: day))
        #expect(try file.note(.post, on: .x, day: day) == false)
        for offset in 1...3 { try file.note(.post, on: .x, day: day.adding(days: offset)) }
        try file.note(.nothing, on: .youTube, day: day)

        let records = file.records()
        #expect(records[.x] == SiteCheckRecord(
            lastFound: day, postDays: [day.adding(days: 1), day.adding(days: 2), day.adding(days: 3)]
        ))
        #expect(records[.youTube] == SiteCheckRecord(emptyDays: [day]))
        #expect(file.sitesNotFound(among: [.x, .youTube]) == [
            SiteNotFound(site: .x, evidence: .init(since: day.adding(days: 1), postsFound: true)),
        ])

        let written = try String(contentsOf: file.url, encoding: .utf8)
        #expect(!written.contains("http"))

        // A site or a day a later version writes is skipped, and the rest still read.
        let later = #"{"version":1,"sites":[{"site":"mastodon","postDays":[],"emptyDays":[]},{"site":"x","lastFound":"someday","postDays":["2026-12-02","2026-13-40"],"emptyDays":[]}]}"#
        try Data(later.utf8).write(to: file.url)
        #expect(file.records() == [.x: SiteCheckRecord(postDays: [day.adding(days: 1)])])
    }
}
