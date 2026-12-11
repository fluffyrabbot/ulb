// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import Testing
@testable import BrowserHistory

struct HistoryFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    var archive: VisitArchive {
        VisitArchive(directory: root.appending(path: "history"), cache: root.appending(path: "index"))
    }

    func database(_ sql: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: UUID().uuidString)
        try Database(path: url.path).execute(sql)
        return url
    }

    static let chromium = """
        CREATE TABLE urls(id INTEGER PRIMARY KEY,url,title,visit_count,last_visit_time);
        CREATE TABLE visits(id INTEGER PRIMARY KEY,url,visit_time,transition);
        INSERT INTO urls VALUES(1,'https://example.org/page?utm_source=test','Café',2,0),(2,'chrome://settings',NULL,1,0);
        INSERT INTO visits VALUES(9007199254740993,1,13344773600000001,7),(2,1,13344773600000002,3),(3,2,13344773600000003,1);
        """
}

@Suite struct VisitArchiveTests {
    @Test func oneCacheBeforeAndAfterFolderCreation() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let path = fixture.root.path.replacingOccurrences(of: "/var/", with: "/private/var/", options: .anchored) + "/history"
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let first = VisitArchive(directory: directory, cache: fixture.root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reopened = VisitArchive(directory: directory, cache: fixture.root)
        #expect(first.indexFile == reopened.indexFile)
        #expect(first.indexFile == VisitArchive(directory: fixture.archive.directory, cache: fixture.root).indexFile)
    }

    @Test func familiesAndExactTimes() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archive = fixture.archive
        let chrome = try fixture.database(HistoryFixture.chromium)
        let original = try Data(contentsOf: chrome)
        let first = try archive.importSnapshot(from: chrome, profileLabel: "  Ｗork  Profile ")
        #expect(first.profile.key == "browser-profile/v1:chromium:work profile")
        #expect(first.inserted == 2)
        #expect(try Data(contentsOf: chrome) == original)
        #expect(try archive.importSnapshot(from: chrome, profileLabel: "work profile").duplicate)
        #expect(throws: HistoryError.duplicateProfile) {
            try archive.importSnapshot(from: chrome, profileLabel: "Home")
        }
        let firefox = try fixture.database("""
            CREATE TABLE moz_places(id INTEGER PRIMARY KEY,url,title,visit_count,last_visit_date);
            CREATE TABLE moz_historyvisits(id INTEGER PRIMARY KEY,place_id,visit_date,visit_type);
            INSERT INTO moz_places VALUES(1,'https://example.org/page','Other',1,0);
            INSERT INTO moz_historyvisits VALUES(2,1,1700300000000002,5);
            """)
        let safari = try fixture.database("""
            CREATE TABLE history_items(id INTEGER PRIMARY KEY,url,domain_expansion,visit_count);
            CREATE TABLE history_visits(id INTEGER PRIMARY KEY,history_item,visit_time,title);
            INSERT INTO history_items VALUES(1,'https://example.org/page',NULL,1),(2,'file:///private',NULL,1);
            INSERT INTO history_visits VALUES(2,1,721992800.000002,'Safari'),(3,2,1,NULL);
            """)
        #expect(try archive.importSnapshot(from: firefox, profileLabel: "Work Profile").profile.family == .firefox)
        #expect(try archive.importSnapshot(from: safari, profileLabel: "Work Profile").profile.family == .safari)
        let visits = try archive.visits()
        #expect(visits.map(\.unixMicroseconds) == [1700300000000002,1700300000000002,1700300000000002,1700300000000001])
        #expect(visits.map(\.kind) == [nil,5,3,7])
        #expect(visits.last?.nativeID == 9_007_199_254_740_993)
        #expect(try archive.visits(search: "CAFE").count == 2)
        #expect(try archive.visits(after: visits[0].position, limit: 2) == Array(visits[1...2]))
        let subject = SubjectKey.address("https://example.org/page")
        #expect(try archive.summary(for: subject)?.count == 4)
        #expect(try archive.visits(subject: subject) == visits)
        try FileManager.default.removeItem(at: archive.indexFile)
        #expect(try fixture.archive.visits() == visits)
    }

    @Test func overlappingSnapshotsAndConflictRollback() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archive = fixture.archive
        let first = try fixture.database(HistoryFixture.chromium)
        _ = try archive.importSnapshot(from: first, profileLabel: "home")
        let second = try fixture.database(HistoryFixture.chromium + """
            UPDATE urls SET title='Updated' WHERE id=1;
            INSERT INTO visits VALUES(4,1,13344773600000009,7);
            """)
        let report = try archive.importSnapshot(from: second, profileLabel: "Home")
        #expect(report.inserted == 1 && report.reused == 2)
        #expect(try archive.visits(search: "updated").count == 3)
        let other = try fixture.database(HistoryFixture.chromium + "UPDATE urls SET title='Other';")
        #expect(try archive.importSnapshot(from: other, profileLabel: "Other").inserted == 2)
        let before = try archive.visits()
        let conflict = try fixture.database(HistoryFixture.chromium + """
            INSERT INTO visits VALUES(1,1,13344773600000000,1);
            UPDATE visits SET transition=4 WHERE id=2;
            """)
        #expect(throws: HistoryError.conflictingVisit) {
            try archive.importSnapshot(from: conflict, profileLabel: "Home")
        }
        #expect(try archive.visits() == before)
        try FileManager.default.removeItem(at: archive.indexFile)
        #expect(try archive.visits() == before)
        let files = try FileManager.default.contentsOfDirectory(at: archive.directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        #expect(files.count == 3)
        try FileManager.default.removeItem(at: files[1])
        #expect(try archive.visits().count == 4)
        #expect(try archive.visits(search: "Updated").isEmpty)
        try Data("incomplete".utf8).write(to: files[0])
        #expect(throws: HistoryError.invalidArchive) { try archive.visits() }
    }

    @Test func concurrentImportsAndRecoveryFromPublicationBeforeIndexCommit() async throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archive = fixture.archive
        let file = try fixture.database(HistoryFixture.chromium)
        async let first = archive.importSnapshot(from: file, profileLabel: "Home")
        async let second = archive.importSnapshot(from: file, profileLabel: "Home")
        let reports = try await [first, second]
        #expect(reports.filter(\.duplicate).count == 1)
        #expect(reports.map(\.inserted).reduce(0, +) == 2)
        let previousIndex = try Data(contentsOf: archive.indexFile)
        let update = try fixture.database(HistoryFixture.chromium + "INSERT INTO visits VALUES(5,1,13344773600000010,7);")
        _ = try archive.importSnapshot(from: update, profileLabel: "Home")
        // The archive rename completed but the cache still contains the preceding transaction.
        try previousIndex.write(to: archive.indexFile, options: .atomic)
        #expect(try archive.visits().map(\.nativeID) == [5,2,9_007_199_254_740_993])
        #expect(try archive.importSnapshot(from: update, profileLabel: "Home").duplicate)
    }

    @Test func rejectsInvalidInputsWithoutPublishingRows() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let archive = fixture.archive
        for sql in [
            "CREATE TABLE unrelated(id);",
            HistoryFixture.chromium + "UPDATE visits SET visit_time='invalid' WHERE id=2;",
            HistoryFixture.chromium + "UPDATE visits SET visit_time=0 WHERE id=2;",
            HistoryFixture.chromium + "UPDATE visits SET url=17 WHERE id=2;",
            HistoryFixture.chromium + "UPDATE urls SET title=zeroblob(3);",
            HistoryFixture.chromium + "UPDATE urls SET url=printf('%070000d',0);",
        ] {
            let file = try fixture.database(sql)
            #expect(throws: HistoryError.self) { try archive.importSnapshot(from: file, profileLabel: "Test") }
        }
        let source = try fixture.database(HistoryFixture.chromium)
        #expect(throws: HistoryError.invalidProfile) { try archive.importSnapshot(from: source, profileLabel: "  ") }
        let link = fixture.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: (any Error).self) { try archive.importSnapshot(from: link, profileLabel: "Test") }
        #expect(try archive.visits().isEmpty)
    }
}
