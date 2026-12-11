// SPDX-License-Identifier: MIT

import ArchiveQuery
import BrowserHistory
import Foundation
import LikeButtonCore
import Testing

@Suite struct ActivityQueryTests {
    @Test func relatedSavesRemainFilesAndVisitsRemainNavigations() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = ItemStore(rootDirectory: fixture.root.appending(path: "saves"), enableCatalogCache: false)
        let reaction = try #require(store.prepareReactions().first)
        let address = try #require(URL(string: "https://example.org/page"))
        let saved = try store.save(Capture(content: .link(address), title: "Reference"), reaction: reaction,
                                   method: .drop, date: Date(timeIntervalSince1970: 1700300001))
        let excerpt = try store.save(Capture(content: .text("Excerpt"), pageURL: address), reaction: reaction,
                                     method: .clipboard, date: Date(timeIntervalSince1970: 1700300000))
        let unrelated = try store.save(Capture(content: .text("Other")), reaction: reaction,
                                       method: .drop, date: Date(timeIntervalSince1970: 1700299999))
        let source = try fixture.database(HistoryFixture.chromium)
        _ = try fixture.archive.importSnapshot(from: source, profileLabel: "Home")
        let snapshot = store.snapshot()
        #expect(Set(snapshot.items.map(\.id)) == [saved.id, excerpt.id, unrelated.id])
        let subject = SubjectKey(of: saved)
        let summary = try #require(try fixture.archive.summary(for: subject))
        #expect(summary.count == 2)
        #expect(summary.lastMicroseconds - summary.firstMicroseconds == 1)
        var query = try ActivityQuery(snapshot: snapshot, archive: fixture.archive, subject: subject)
        let all = try query.nextPage()
        #expect(all.count == 4)
        guard case .saved(let first) = all.first, case .saved(let last) = all.last,
              case .visited(let visit, let related) = all[1] else {
            Issue.record("Expected a save, two visits and a captured excerpt")
            return
        }
        #expect(first.id == saved.id)
        #expect(last.id == excerpt.id)
        #expect(visit.address == "https://example.org/page?utm_source=test")
        #expect(related.sameSubject == [saved.id])
        #expect(related.capturedFromPage == [excerpt.id])
        var paged = try ActivityQuery(snapshot: snapshot, archive: fixture.archive, subject: subject)
        for event in all { #expect(try paged.nextPage(limit: 1) == [event]) }
        #expect(try paged.nextPage().isEmpty)
        var search = try ActivityQuery(snapshot: snapshot, archive: fixture.archive, search: "cafe")
        #expect(try search.nextPage() == Array(all[1...2]))
        #expect(try store.items().count == 3)
    }

    @Test func refusesToMixStoresAndArchiveRevisions() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.database(HistoryFixture.chromium)
        let store = ItemStore(rootDirectory: fixture.root.appending(path: "saves"), enableCatalogCache: false)
        try store.prepareReactions()
        let nested = try VisitArchive(directory: store.rootDirectory.appending(path: "visits"))
        #expect(throws: HistoryError.reactionFolder) {
            try nested.importSnapshot(from: source, profileLabel: "Home")
        }
        #expect(!FileManager.default.fileExists(atPath: nested.directory.path))
        _ = try fixture.archive.importSnapshot(from: source, profileLabel: "Home")
        var query = try ActivityQuery(snapshot: store.snapshot(), archive: fixture.archive)
        #expect(try query.nextPage(limit: 1).count == 1)
        let more = try fixture.database(HistoryFixture.chromium + "INSERT INTO visits VALUES(5,1,13344773600000003,1);")
        _ = try fixture.archive.importSnapshot(from: more, profileLabel: "Home")
        #expect(throws: HistoryError.archiveChanged) { try query.nextPage() }
    }

    @Test func stableTiesAndNamedSubjects() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.database(HistoryFixture.chromium + """
            UPDATE urls SET url='https://github.com/example/project' WHERE id=1;
            UPDATE visits SET visit_time=13344773600000000;
            """)
        _ = try fixture.archive.importSnapshot(from: source, profileLabel: "home")
        let page = try #require(Visit.subject(for: "https://github.com/example/project"))
        guard case .named(.gitHub, _) = page else {
            Issue.record("Expected a repository subject")
            return
        }
        let issue = try #require(Visit.subject(for: "https://github.com/example/project/issues/1"))
        #expect(try fixture.archive.visits(subject: issue).isEmpty)
        #expect(Visit.subject(for: "https://user:password@example.org/") == nil)
        let save = Item(id: "Saved/Link", reactionIdentifier: "saved",
                        payload: .link(try #require(URL(string: "https://github.com/example/project"))),
                        provenance: Provenance(method: .drop), captureDate: Date(timeIntervalSince1970: 1700300000))
        var query = try ActivityQuery(snapshot: StoreSnapshot(reactions: [], groups: [], items: [save]),
                                      archive: fixture.archive, subject: page)
        #expect(try query.nextPage(limit: 1) == [.saved(save)])
        for id: Int64 in [9_007_199_254_740_993, 2] {
            let row = try #require(query.nextPage(limit: 1).first)
            guard case .visited(let visit, let links) = row else {
                Issue.record("Expected a visit")
                return
            }
            #expect(visit.nativeID == id)
            #expect(links.sameSubject == [save.id])
        }
        #expect(try query.nextPage().isEmpty)
    }
}
