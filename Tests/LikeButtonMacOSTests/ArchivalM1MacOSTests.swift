// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS
import Testing

/// M1 macOS UI & producer tests:
/// - `HistorySection.incomplete` filtering across permanently missing media and queued retries
/// - `History.remove` scrubbing matching `CaptureReceipt` entries
/// - `CaptureActivityView` live UUID resolution (`matched`, `ambiguous`, `movedOrRemoved`, summaries)
/// - `StorageCustodyView` presentation helpers
@MainActor
@Suite struct ArchivalM1MacOSTests {
    @Test func incompleteSectionSurfacesMissingMediaAndQueuedRetriesAndHasEmptyNotice() async throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let normal = try temporary.store.save(
            Capture(content: .text("Complete note")),
            reaction: like,
            method: .clipboard
        )
        let missing = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/missing")!), title: "Missing media"),
            reaction: like,
            method: .browserExtension
        )
        let fp = try temporary.store.placeholderFingerprint(of: missing)
        _ = try temporary.store.markMediaNotFetched(
            missing.id,
            reaction: like.id,
            fingerprint: fp,
            addresses: [URL(string: "https://cdn.example.com/missing.jpg")!]
        )
        let retrying = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/retrying")!), title: "Retrying media"),
            reaction: like,
            method: .browserExtension
        )

        let queue = PendingMediaQueue(file: temporary.directory.appending(path: "pending-media.json"))
        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)
        try queue.enqueue(PendingMediaJob(
            storePath: storePath,
            reactionIdentifier: like.id,
            placeholderItemIdentifier: retrying.id,
            placeholderFingerprint: nil,
            captureDateMilliseconds: retrying.captureDate.unixMilliseconds,
            method: .browserExtension,
            downloads: [.init(mediaRawValue: "image", url: URL(string: "https://cdn.example.com/retry.jpg")!)],
            enqueuedAtMilliseconds: Date().unixMilliseconds
        ))

        let history = History(store: temporary.store)
        history.pendingMediaQueueProvider = { _ in queue }
        history.reloadPendingMediaIDs()

        #expect(history.count(in: .all) == 3)
        #expect(history.count(in: .incomplete) == 2)

        history.section = .incomplete
        await history.waitUntilShown()
        let visibleIDs = Set(history.visibleItems.map(\.id))
        #expect(visibleIDs == [missing.id, retrying.id])
        #expect(!visibleIDs.contains(normal.id))

        history.searchText = "Retrying"
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [retrying.id])

        let notice = EmptySectionNotice(of: .incomplete) { _ in nil }
        #expect(notice.title == "No incomplete saves")
    }

    @Test func captureControllerLogsReceiptAndHistoryTrashScrubsIt() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        let receiptLog = CaptureReceiptLog(file: temporary.directory.appending(path: "capture-receipts.json"))
        let storePath = NativeMessagingHost.storePath(of: temporary.store.rootDirectory)

        let controller = CaptureController(store: temporary.store)
        controller.receiptLogProvider = { _ in receiptLog }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Private clipboard text that must not leak", forType: .string)

        let saved = await controller.save(
            contentsOf: pasteboard,
            reaction: like,
            method: .clipboard,
            application: nil
        ).value
        #expect(saved.count == 1)

        let beforeTrash = receiptLog.receipts(storeID: temporary.store.identity, sessionKey: storePath)
        #expect(beforeTrash.count == 1)
        #expect(beforeTrash[0].outcome == .saved)
        #expect(beforeTrash[0].method == .clipboard)

        let raw = try String(contentsOf: receiptLog.file, encoding: .utf8)
        #expect(!raw.contains("Private clipboard text"))

        let history = History(store: temporary.store)
        history.receiptLogProvider = { _ in receiptLog }
        await history.waitUntilShown()
        try await history.remove(saved)

        let afterTrash = receiptLog.receipts(storeID: temporary.store.identity, sessionKey: storePath)
        #expect(afterTrash.isEmpty)
    }

    @Test func captureActivityResolvesMatchedAmbiguousMovedAndSummaryReceipts() throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let itemA = try temporary.store.save(Capture(content: .text("Alpha"), title: "Alpha Note"), reaction: like, method: .drop)
        let itemB = try temporary.store.save(Capture(content: .text("Beta"), title: "Beta Note"), reaction: like, method: .drop)
        let uuidA = try #require(temporary.store.itemUUID(of: itemA))
        let missingUUID = UUID()

        let matchedReceipt = CaptureReceipt(
            method: .drop, reactionID: like.id, itemUUIDs: [uuidA], itemKind: "text", itemCount: 1, outcome: .saved
        )
        #expect(CaptureActivityView.resolve(matchedReceipt, itemsByUUID: [uuidA: [itemA]]) == .matched(itemA))

        #expect(
            CaptureActivityView.resolve(matchedReceipt, itemsByUUID: [uuidA: [itemA, itemB]])
                == .ambiguous(count: 2, first: itemA)
        )

        let movedReceipt = CaptureReceipt(
            method: .drop, reactionID: like.id, itemUUIDs: [missingUUID], itemKind: "text", itemCount: 1, outcome: .saved
        )
        let movedResolution = CaptureActivityView.resolve(movedReceipt, itemsByUUID: [uuidA: [itemA]])
        #expect(movedResolution == .movedOrRemoved)
        #expect(CaptureActivityView.primaryLine(for: movedReceipt, resolution: movedResolution, reactionTitle: like.title) == "Moved or removed")

        let importReceipt = CaptureReceipt(
            method: .archiveImport, reactionID: like.id, itemKind: "archive", itemCount: 14, outcome: .importedSummary, skippedCount: 3
        )
        #expect(
            CaptureActivityView.primaryLine(for: importReceipt, resolution: .none, reactionTitle: like.title)
                == "Imported 14 items (3 already saved)"
        )
    }

    @Test func storageCustodyViewHelpersDistinguishRevealablePathsAndKeychain() {
        let keychain = CustodyLocation(
            id: "kc", label: "Keychain", path: "com.memorysynchub.universal-like-button.discord-webhooks",
            custodyClass: .durableConfiguration, exists: true
        )
        #expect(!StorageCustodyView.canReveal(keychain))
        #expect(StorageCustodyView.sizeDescription(for: keychain) == "macOS Keychain")

        let missingFile = CustodyLocation(
            id: "missing", label: "Missing", path: "/tmp/does-not-exist.json",
            custodyClass: .durableConfiguration, exists: false
        )
        #expect(!StorageCustodyView.canReveal(missingFile))
        #expect(StorageCustodyView.sizeDescription(for: missingFile) == "Not created yet")

        let folder = CustodyLocation(
            id: "store", label: "Archive", path: "/Users/test/Universal Like Button",
            custodyClass: .canonicalDurable, exists: true, byteCount: 2048, itemCount: 5
        )
        #expect(StorageCustodyView.canReveal(folder))
        #expect(StorageCustodyView.sizeDescription(for: folder).contains("5 entries"))
    }

    @Test func menuBarCaptureActivityItemIsHiddenWhenIdleAndShowsRetryCountWhenActive() {
        let idle = MenuBarItem.captureActivityMenuState(retryingCount: 0)
        #expect(idle.isHidden)

        let active = MenuBarItem.captureActivityMenuState(retryingCount: 2)
        #expect(!active.isHidden)
        #expect(active.title == "Capture Activity (2 retrying)…")
    }
}
