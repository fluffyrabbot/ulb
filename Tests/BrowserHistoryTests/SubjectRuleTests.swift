// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import Testing
@testable import BrowserHistory

@Suite struct SubjectRuleTests {
    /// A Bluesky post visited under its author's handle is the post an archive names by DID.
    @Test func aVisitedBlueskyPostIsThePostUnderEveryNameOfItsAuthor() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.database(HistoryFixture.chromium + """
            UPDATE urls SET url='https://bsky.app/profile/alice.bsky.social/post/3k2abc' WHERE id=1;
            """)
        _ = try fixture.archive.importSnapshot(from: source, profileLabel: "home")
        let byDID = try #require(Visit.subject(for: "https://bsky.app/profile/did:plc:abc123/post/3k2abc"))
        #expect(try fixture.archive.visits(subject: byDID).count == 2)
    }

    /// An index kept under an earlier rule holds keys this one never makes: it is read
    /// again from the archive's files.
    @Test func anIndexKeptUnderAnEarlierRuleIsReadAgain() throws {
        let fixture = HistoryFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.database(HistoryFixture.chromium + """
            UPDATE urls SET url='https://bsky.app/profile/alice.bsky.social/post/3k2abc' WHERE id=1;
            """)
        _ = try fixture.archive.importSnapshot(from: source, profileLabel: "home")
        let subject = try #require(Visit.subject(for: "https://bsky.app/profile/alice.bsky.social/post/3k2abc"))
        #expect(try fixture.archive.visits(subject: subject).count == 2)

        try Database(path: fixture.archive.indexFile.path).execute("""
            UPDATE visits SET subject='site:bluesky:alice.bsky.social/3k2abc' WHERE subject IS NOT NULL;
            PRAGMA user_version = 1;
            """)
        #expect(try fixture.archive.visits(subject: subject).count == 2)
    }
}
