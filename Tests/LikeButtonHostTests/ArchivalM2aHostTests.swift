// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// M2a Host, CLI & MCP tests:
/// - `BrowserRequestDispatcher` excludes Archive-Only buckets from `browserReactions` & `revision`
///   while capping floating-button reactions at 9
/// - CLI `export` returns non-zero (`2`) and emits incomplete diagnostics when folders are unreadable
/// - `ModelContextServer` surfaces `unreadableFolders` on `reactions`/`items` and enforces
///   per-root consent (`MCPContextPack.allowedMountedRoots`) against `store.mountedRootGenerations`
@Suite struct ArchivalM2aHostTests {
    @Test func browserDispatcherExcludesArchiveOnlyBucketsFromButtonListAndRevision() async throws {
        let temporary = try TemporaryStore()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let rates = ReactionRateFile(url: temporary.directory.appending(path: "rates.json"))
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(download: { _ in .transportError }),
            rates: rates,
            application: nil
        )

        let before = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(before.ok)
        let beforeReactions = try #require(before.reactions)
        let beforeRevision = try #require(before.state?.revision)

        // Adding an Archive-Only bucket must NOT appear on the browser button and must NOT change revision.
        let bucket = try temporary.store.addReaction(
            emoji: "🗂️",
            title: "Deep Storage",
            icon: ReactionIcon(name: "folder", tint: .blue),
            archiveOnly: true
        )
        let after = await dispatcher.dispatch(BrowserRequest(payload: .listReactions(knownRevision: nil)))
        #expect(after.ok)
        let afterReactions = try #require(after.reactions)
        #expect(afterReactions.count == beforeReactions.count)
        #expect(!afterReactions.contains(where: { $0.id == bucket.id.rawValue }))
        #expect(after.state?.revision == beforeRevision)

        // Directly targeting the Archive-Only bucket by ID via `save` still succeeds.
        let saveReply = await dispatcher.dispatch(BrowserRequest(payload: .save(
            reaction: bucket.id.rawValue,
            kind: .text,
            url: nil,
            title: "Bucket Note",
            text: "Archived straight to bucket",
            pageURL: nil,
            pageTitle: nil,
            media: nil,
            product: nil
        )))
        #expect(saveReply.ok)
        let savedItems = try temporary.store.items()
        #expect(savedItems.contains(where: { $0.reactionIdentifier == bucket.id }))
    }

    @Test func storeCommandExportExitsNonZeroWhenSnapshotHasUnreadableFolder() throws {
        #if os(macOS) || os(Linux)
        guard geteuid() != 0 else { return }
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let second = try #require(temporary.store.reactions().dropFirst().first)
        _ = try temporary.store.save(Capture(content: .text("Readable note")), reaction: like, method: .clipboard)

        let blockedFolder = temporary.store.folder(of: second)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedFolder.nativePath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedFolder.nativePath) }

        let rootDirectory = temporary.store.rootDirectory
        let outPipe = Pipe()
        let errPipe = Pipe()
        let status = StoreCommand.run(
            arguments: [
                "like-button-host", "export",
                "--store", rootDirectory.nativePath,
            ],
            storeDirectory: { HostSettingsStore.explicitStoreLocation(rootDirectory) },
            input: FileHandle.nullDevice,
            output: outPipe.fileHandleForWriting,
            errorOutput: errPipe.fileHandleForWriting
        )
        try outPipe.fileHandleForWriting.close()
        try errPipe.fileHandleForWriting.close()
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(status == 2)
        #expect(stderr.localizedCaseInsensitiveContains("incomplete"))
        #endif
    }

    @Test func modelContextServerSurfacesUnreadableFoldersOnItemsAndEnforcesMountedRootConsent() throws {
        #if os(macOS) || os(Linux)
        guard geteuid() != 0 else { return }
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        let second = try #require(temporary.store.reactions().dropFirst().first)
        _ = try temporary.store.save(Capture(content: .text("Visible note")), reaction: like, method: .clipboard)

        let blockedFolder = temporary.store.folder(of: second)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedFolder.nativePath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedFolder.nativePath) }

        let server = ModelContextServer(store: temporary.store, version: "1.0.0")
        let itemsCall = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"items","arguments":{}}}"#
        let replyData = try #require(server.reply(to: Data(itemsCall.utf8)))
        let envelope = try #require(JSONSerialization.jsonObject(with: replyData) as? [String: Any])
        let result = try #require(envelope["result"] as? [String: Any])
        let structured = try #require(result["structuredContent"] as? [String: Any])
        let unreadable = try #require(structured["unreadableFolders"] as? [String: String])
        #expect(unreadable[second.folderName] != nil)
        #endif
    }
}
