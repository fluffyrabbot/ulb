// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import Testing
@testable import LikeButtonHost

@Suite("Archival Campaign M4 CLI Export Filters")
struct ArchivalM4HostTests {
    private func runExport(_ arguments: [String], storeDirectory: URL) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = Pipe()
        let code = StoreCommand.run(
            arguments: arguments,
            storeDirectory: { (storeDirectory, false) },
            input: inPipe.fileHandleForReading,
            output: outPipe.fileHandleForWriting,
            errorOutput: errPipe.fileHandleForWriting
        )
        try outPipe.fileHandleForWriting.close()
        try errPipe.fileHandleForWriting.close()
        try inPipe.fileHandleForWriting.close()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (code, out, err)
    }

    private func jsonLines(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    @Test("CLI export supports --incomplete, --link-only, canonical --site aliases, and rejects --manifest + filters")
    func cliExportFiltersSupportIncompleteLinkOnlyAndCanonicalSiteAliases() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ulb-m4-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ItemStore(rootDirectory: dir, enableCatalogCache: false)
        let reaction = try #require(try store.prepareReactions().first)

        let xURL = URL(string: "https://x.com/alice/status/101")!
        _ = try store.save(
            Capture(content: .link(xURL), sourceURL: xURL, title: "Complete X Post"),
            reaction: reaction,
            method: .browserExtension
        )

        let twitterURL = URL(string: "https://mobile.twitter.com/bob/status/202")!
        let incompleteItem = try store.save(
            Capture(content: .link(twitterURL), sourceURL: twitterURL, title: "Incomplete Tweet"),
            reaction: reaction,
            method: .browserExtension
        )
        let fp = try store.placeholderFingerprint(of: incompleteItem)
        _ = try store.markMediaNotFetched(
            incompleteItem.id,
            reaction: reaction.id,
            fingerprint: fp,
            addresses: [URL(string: "https://pbs.twimg.com/media/missing202.jpg")!]
        )

        let ytURL = URL(string: "https://youtu.be/abc123XYZ00")!
        _ = try store.save(
            Capture(content: .link(ytURL), sourceURL: ytURL, title: "Short YouTube Link"),
            reaction: reaction,
            method: .browserExtension
        )

        _ = try store.save(
            Capture(content: .text("Local plain text note"), title: "Note"),
            reaction: reaction,
            method: .clipboard
        )

        // 1. --link-only excludes the .txt note and keeps all 3 links.
        let linkOnly = try runExport(
            ["like-button-host", "export", "--link-only", "--store", dir.path],
            storeDirectory: dir
        )
        #expect(linkOnly.exitCode == 0)
        #expect(jsonLines(linkOnly.stdout).count == 3)

        // 2. --site twitter.com matches BOTH x.com and mobile.twitter.com via canonical aliases.
        let twitterAlias = try runExport(
            ["like-button-host", "export", "--site", "twitter.com", "--store", dir.path],
            storeDirectory: dir
        )
        #expect(twitterAlias.exitCode == 0)
        #expect(jsonLines(twitterAlias.stdout).count == 2)

        // 3. --incomplete exports only the item with mediaNotFetched.
        let incomplete = try runExport(
            ["like-button-host", "export", "--incomplete", "--store", dir.path],
            storeDirectory: dir
        )
        #expect(incomplete.exitCode == 0)
        let incompleteRows = jsonLines(incomplete.stdout)
        #expect(incompleteRows.count == 1)
        #expect(incompleteRows[0].contains("Incomplete Tweet"))

        // 4. Combined --site youtube.com --link-only matches the youtu.be link.
        let combined = try runExport(
            ["like-button-host", "export", "--site", "youtube.com", "--link-only", "--store", dir.path],
            storeDirectory: dir
        )
        #expect(combined.exitCode == 0)
        let combinedRows = jsonLines(combined.stdout)
        #expect(combinedRows.count == 1)
        #expect(combinedRows[0].contains("youtu.be/abc123XYZ00"))

        // 5. Rejects incompatible --manifest + --incomplete combination with exit code 64.
        let invalidCombo = try runExport(
            ["like-button-host", "export", "--manifest", "--incomplete", "--store", dir.path],
            storeDirectory: dir
        )
        #expect(invalidCombo.exitCode == 64)
    }
}
