// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M0-tail and M1 Core tests:
/// - Archive-imported external records deduplicate without granting live un-like withdrawal authority
/// - `Item.hasIncompleteMedia` reflects both missing URLs and token-free Discord omitted counts
/// - `CaptureReceipt` error classification and privacy-safe JSON projection
/// - `StoreCatalogCache.clearCache` safely clears only disposable catalog cache segments
@Suite struct ArchivalM1CoreTests {
    @Test func archiveImportedExternalRecordsDeduplicateWithoutGrantingLiveWithdrawAuthority() throws {
        let temporary = try TemporaryStore()
        let subjectURL = URL(string: "https://x.com/ada/status/999000111")!
        let subject = try #require(ExternalReaction.likeOnX.subject(at: subjectURL))

        let imported = try temporary.store.record(
            .likeOnX,
            givenTo: subject,
            title: "Historical imported like",
            method: .archiveImport
        )
        #expect(imported.count == 1)

        // Same-session hot cache: deduplicates live re-like, yet refuses live withdrawal.
        #expect(temporary.store.isOnRecord(subject, of: .likeOnX))
        let duplicate = try temporary.store.record(.likeOnX, givenTo: subject, title: "Duplicate live like")
        #expect(duplicate.isEmpty)
        let withdrawnHot = try temporary.store.withdraw(.likeOnX, from: subject)
        #expect(withdrawnHot == 0)
        #expect(try temporary.store.items().count == 1)

        // Cold store reopen (fresh scan without in-memory cache): same guarantee holds.
        let reopened = ItemStore(rootDirectory: temporary.store.rootDirectory)
        #expect(reopened.isOnRecord(subject, of: .likeOnX))
        let withdrawnCold = try reopened.withdraw(.likeOnX, from: subject)
        #expect(withdrawnCold == 0)
        #expect(try reopened.items().count == 1)
    }

    @Test func itemHasIncompleteMediaDetectsMissingAddressesAndTokenFreeOmittedCount() throws {
        let temporary = try TemporaryStore()
        let reaction = try #require(temporary.store.reactions().first)
        let normal = try temporary.store.save(
            Capture(content: .text("Complete note")),
            reaction: reaction,
            method: .clipboard
        )
        #expect(!normal.hasIncompleteMedia)

        let missingAddressItem = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/post")!)),
            reaction: reaction,
            method: .browserExtension
        )
        let fp1 = try temporary.store.placeholderFingerprint(of: missingAddressItem)
        _ = try temporary.store.markMediaNotFetched(
            missingAddressItem.id,
            reaction: reaction.id,
            fingerprint: fp1,
            addresses: [URL(string: "https://cdn.example.com/1.png")!],
            kinds: ["https://cdn.example.com/1.png": "image"]
        )

        let omittedCountItem = try temporary.store.save(
            Capture(content: .text("Discord note")),
            reaction: reaction,
            method: .externalReaction,
            externalReaction: .saveOnDiscord
        )
        let fp2 = try temporary.store.placeholderFingerprint(of: omittedCountItem)
        _ = try temporary.store.markMediaNotFetched(
            omittedCountItem.id,
            reaction: reaction.id,
            fingerprint: fp2,
            addresses: [],
            omittedCount: 2
        )

        let items = try temporary.store.items()
        let reloadedNormal = try #require(items.first { $0.id == normal.id })
        let reloadedMissing = try #require(items.first { $0.id == missingAddressItem.id })
        let reloadedOmitted = try #require(items.first { $0.id == omittedCountItem.id })
        #expect(!reloadedNormal.hasIncompleteMedia)
        #expect(reloadedMissing.hasIncompleteMedia)
        #expect(reloadedOmitted.hasIncompleteMedia)
        #expect(reloadedOmitted.provenance.mediaNotFetched == nil)
        #expect(reloadedOmitted.provenance.mediaNotFetchedCount == 2)
    }

    @Test func captureReceiptErrorClassificationAndPrivacyProjection() throws {
        #expect(CaptureReceipt.ErrorCategory.classify(POSIXError(.EACCES)) == .permissionDenied)
        #expect(CaptureReceipt.ErrorCategory.classify(POSIXError(.ENOSPC)) == .storageFull)
        #expect(CaptureReceipt.ErrorCategory.classify(POSIXError(.ENOENT)) == .storeMissing)
        #expect(CaptureReceipt.ErrorCategory.classify(StoreError.beingMoved) == .storeBeingMoved)
        #expect(CaptureReceipt.ErrorCategory.classify(CocoaError(.fileWriteNoPermission)) == .permissionDenied)

        let receipt = CaptureReceipt(
            method: .clipboard,
            reactionID: ReactionID("heart"),
            itemUUIDs: [UUID()],
            itemKind: "text",
            itemCount: 1,
            byteCount: 128,
            outcome: .saved
        )
        let encoded = try JSONEncoder().encode(receipt)
        let jsonObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(jsonObject["fileName"] == nil)
        #expect(jsonObject["path"] == nil)
        #expect(jsonObject["url"] == nil)
        #expect(jsonObject["title"] == nil)
        #expect(jsonObject["errorMessage"] == nil)
        let decoded = try JSONDecoder().decode(CaptureReceipt.self, from: encoded)
        #expect(decoded == receipt)
    }

    @Test func preservationTierTitlesAreNonEmptyAndDistinct() {
        let allTiers: [PreservationTier] = [.localMediaAndText, .localImagesAndText, .localImage, .linkOnly]
        let titles = Set(allTiers.map(\.title))
        #expect(titles.count == allTiers.count)
        for tier in allTiers {
            #expect(!tier.title.isEmpty)
        }
    }

    @Test func storeCatalogCacheClearCacheDeletesOnlyCacheDirectory() throws {
        let temporary = try TemporaryStore()
        let fakeCacheRoot = temporary.directory.appending(path: "caches", directoryHint: .isDirectory)
        let reaction = try #require(temporary.store.reactions().first)
        let item = try temporary.store.save(Capture(content: .text("Keep me")), reaction: reaction, method: .drop)

        let storePath = StoreLocation.comparablePath(of: temporary.store.rootDirectory.resolvingSymlinksInPath())
        let digest = StoreCatalogCache.storeDigest(for: storePath)
        let cacheDir = StoreCatalogCache.defaultDirectory().appending(path: "\(digest).v3", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let marker = cacheDir.appending(path: "0.catalog")
        try Data([1, 2, 3]).write(to: marker)
        #expect(FileManager.default.fileExists(atPath: marker.nativePath))

        let cleared = StoreCatalogCache.clearCache(for: temporary.store.rootDirectory)
        #expect(cleared)
        #expect(!FileManager.default.fileExists(atPath: cacheDir.nativePath))
        #expect(FileManager.default.fileExists(atPath: temporary.store.fileURL(of: item).nativePath))
        _ = fakeCacheRoot
    }
}
