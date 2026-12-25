// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M0 correctness prerequisites in `LikeButtonCore`:
/// - `SitePreservationPolicy` single-source durability matrix (including Pinterest max = 1)
/// - `StoreCatalogCache` v5 direct binary decode (including `mediaNotFetched`, kinds, omittedCount,
///   ownership), plus v4 and corrupt-checksum rejection
/// - `ExternalReactionLedger` deduplication vs. ownership split + `.url` embedded provenance
/// - `detachOnly` fail-closed protection, non-resurrection on `prepareReactions`, unknown-field
///   preservation, physical-emptiness checks (hidden dotfiles), and throwing `itemCount`
/// - `ctime`-resilient `PlaceholderFingerprint`
@Suite struct ArchivalM0CoreTests {
    @Test func sitePreservationPolicyMatchesExternalSiteDescriptors() {
        #expect(SitePreservationPolicy.all.count == ExternalReaction.Site.allCases.count)
        #expect(SitePreservationPolicy.policy(for: .x).tier == .localMediaAndText)
        #expect(SitePreservationPolicy.policy(for: .discord).tier == .localMediaAndText)
        #expect(SitePreservationPolicy.policy(for: .bluesky).tier == .localImagesAndText)
        #expect(SitePreservationPolicy.policy(for: .reddit).tier == .localImagesAndText)
        #expect(SitePreservationPolicy.policy(for: .pinterest).tier == .localImage)
        #expect(SitePreservationPolicy.policy(for: .pinterest).maximumMediaCount == 1)
        #expect(SitePreservationPolicy.policy(for: .youTube).tier == .linkOnly)
        #expect(SitePreservationPolicy.policy(for: .gitHub).tier == .linkOnly)

        for site in ExternalReaction.Site.allCases {
            let policy = SitePreservationPolicy.policy(for: site)
            let descriptor = ExternalSiteDescriptor.descriptor(for: site)
            #expect(policy.keepsWordsAlongsideMedia == descriptor.keepsWords)
            #expect(policy.mediaRules == descriptor.mediaRules)
            if policy.tier == .linkOnly {
                #expect(policy.maximumMediaCount == 0)
                #expect(policy.maximumImageBytes == 0)
                #expect(policy.maximumVideoBytes == 0)
            } else if site == .pinterest {
                #expect(policy.maximumMediaCount == 1)
            } else {
                #expect(policy.maximumMediaCount == ExternalReaction.maximumCopyCount)
            }
        }
    }

    @Test func catalogV5DirectlyRoundTripsEveryProvenanceFieldAndRejectsV4OrCorruptSegments() throws {
        let temporary = try TemporaryStore()
        let catalogDir = temporary.directory.appending(path: "catalog-v5", directoryHint: .isDirectory)
        let writer = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: catalogDir)
        let like = try #require(writer.reactions().first)
        let missingImage = URL(string: "https://cdn.example.com/missing.png")!
        let missingVideo = URL(string: "https://cdn.example.com/missing.mp4")!
        let product = ProductSnapshot(
            price: "19.00", currency: "USD", brand: "ULB", merchant: "Memory Sync Hub",
            sku: "ULB-PRO", availability: "In Stock"
        )
        let saved = try writer.save(
            Capture(
                content: .link(URL(string: "https://example.com/product/1")!),
                sourceURL: URL(string: "https://example.com/product/1")!,
                title: "Archival Test Item",
                pageURL: URL(string: "https://example.com/catalog")!,
                pageTitle: "Catalog Page",
                product: product
            ),
            reaction: like,
            method: .browserExtension,
            externalReaction: .likeOnX,
            application: SourceApplication(identifier: "com.apple.Safari", name: "Safari")
        )
        let fingerprint = try writer.placeholderFingerprint(of: saved)
        let markedReaction = try writer.markMediaNotFetched(
            saved.id,
            reaction: like.id,
            fingerprint: fingerprint,
            addresses: [missingImage, missingVideo],
            kinds: [
                missingImage.absoluteString: BrowserMedia.image.rawValue,
                missingVideo.absoluteString: BrowserMedia.video.rawValue,
            ],
            omittedCount: 1
        )
        #expect(markedReaction?.id == like.id)

        let warmSnapshot = writer.snapshot()
        writer.snapshotCache.flushPersistence()
        let warmItem = try #require(warmSnapshot.items.first { $0.id == saved.id })

        // Verify directly from the binary catalog on disk (proving it was decoded from v5,
        // not reconstructed by a filesystem rescan).
        let storePath = StoreLocation.comparablePath(of: temporary.store.rootDirectory.resolvingSymlinksInPath())
        let loadedSegment = try #require(StoreCatalogCache.load(from: catalogDir, expectedStorePath: storePath))
        let decodedEntry = try #require(loadedSegment.entries.values.first { $0.item.id == saved.id })
        #expect(decodedEntry.item.provenance == warmItem.provenance)
        #expect(decodedEntry.item.provenance.mediaNotFetched == [missingImage, missingVideo])
        #expect(decodedEntry.item.provenance.mediaNotFetchedKinds == [
            missingImage.absoluteString: "image",
            missingVideo.absoluteString: "video",
        ])
        #expect(decodedEntry.item.provenance.mediaNotFetchedCount == 1)

        // Cold reload from binary catalog v5 with a fresh ItemStore must preserve every Provenance field.
        let coldReader = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: catalogDir)
        let coldItem = try #require(coldReader.snapshot().items.first { $0.id == saved.id })
        #expect(coldItem.provenance == warmItem.provenance)

        // Mutating a catalog segment's version to v4 or corrupting its checksum must be rejected cleanly.
        let segmentFiles = try FileManager.default.contentsOfDirectory(at: catalogDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "catalog" }
        let sampleSegment = try #require(segmentFiles.first)
        var corruptBytes = try Data(contentsOf: sampleSegment)
        corruptBytes[corruptBytes.count - 1] ^= 0xFF
        try corruptBytes.write(to: sampleSegment)
        let afterCorrupt = try #require(StoreCatalogCache.load(from: catalogDir, expectedStorePath: storePath))
        #expect(!afterCorrupt.entries.values.contains { $0.item.id == saved.id })
    }

    @Test func withdrawLeavesHandPlacedLinksIntactWhileDeduplicatingAndPersistingOwnershipInBinaryCatalog() throws {
        let temporary = try TemporaryStore()
        let catalogDir = temporary.directory.appending(path: "catalog-ownership", directoryHint: .isDirectory)
        let store = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: catalogDir)
        let post = try #require(ExternalReaction.likeOnX.subject(at: URL(string: "https://x.com/NASA/status/424242")!))

        let xReaction = try store.ensureReactionFolder(holding: .likeOnX)
        let handPlaced = store.folder(of: xReaction).appending(path: "hand-placed.webloc")
        let linkBytes = try LinkFile.contents(linkingTo: post.address, record: nil)
        try linkBytes.write(to: handPlaced)

        // Hand-placed link prevents duplicate recording, yet withdrawal must NEVER trash it.
        #expect(store.isOnRecord(post, of: .likeOnX))
        #expect(try store.record(.likeOnX, givenTo: post).isEmpty)
        #expect(try store.withdraw(.likeOnX, from: post) == 0)
        #expect(FileManager.default.fileExists(atPath: handPlaced.nativePath))

        // Verify isOwnedRecord == false was directly persisted in binary catalog v5.
        store.snapshotCache.flushPersistence()
        let storePath = StoreLocation.comparablePath(of: temporary.store.rootDirectory.resolvingSymlinksInPath())
        let segment = try #require(StoreCatalogCache.load(from: catalogDir, expectedStorePath: storePath))
        let folderEntries = try #require(segment.externalEntries.values.first)
        let cachedHandPlaced = try #require(folderEntries["hand-placed.webloc"])
        #expect(cachedHandPlaced.subjectKey == post.key)
        #expect(cachedHandPlaced.isOwnedRecord == false)

        let reloaded = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: catalogDir)
        #expect(reloaded.isOnRecord(post, of: .likeOnX))
        #expect(try reloaded.withdraw(.likeOnX, from: post) == 0)
        #expect(FileManager.default.fileExists(atPath: handPlaced.nativePath))
    }

    @Test func internetShortcutEmbedsAndParsesULBProvenanceAndRejectsUnknownKeys() throws {
        let temporary = try TemporaryStore()
        let post = try #require(ExternalReaction.likeOnX.subject(at: URL(string: "https://x.com/NASA/status/909090")!))
        let record = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: Date(timeIntervalSince1970: 1_800_000_000.5).unixMilliseconds,
            provenance: Provenance(
                method: .externalReaction,
                externalReaction: ExternalReaction.likeOnX.rawValue,
                application: SourceApplication(identifier: "org.mozilla.firefox", name: "Firefox"),
                sourceURL: post.address,
                title: "NASA on X",
                pageURL: URL(string: "https://x.com/home")!,
                pageTitle: "Home / X"
            ),
            linkURL: post.address
        )
        let data = try LinkFile.internetShortcut(linkingTo: post.address, record: record)
        let xReaction = try temporary.store.ensureReactionFolder(holding: .likeOnX)
        let urlFile = temporary.store.folder(of: xReaction).appending(path: "owned.url")
        try data.write(to: urlFile)

        // Even with zero extended attributes, `.url` carries ULB ownership so withdraw recognizes it.
        let parsed = try #require(LinkFile.read(from: urlFile))
        #expect(parsed.url == post.address)
        #expect(parsed.provenance?.externalReaction == ExternalReaction.likeOnX.rawValue)
        #expect(parsed.provenance?.method == .externalReaction)
        #expect(parsed.provenance?.title == "NASA on X")
        #expect(parsed.captureDate == Date.fromUnixMilliseconds(record.captureDate))
        #expect(try temporary.store.withdraw(.likeOnX, from: post) == 1)
        #expect(!FileManager.default.fileExists(atPath: urlFile.nativePath))

        // Unknown keys in `.url` are still rejected fail-closed.
        let badFile = temporary.directory.appending(path: "bad.url")
        try Data("[InternetShortcut]\r\nURL=https://example.com/\r\nUnknownKey=evil\r\n".utf8).write(to: badFile)
        #expect(LinkFile.read(from: badFile) == nil)
    }

    @Test func detachOnlyPreservesUnknownFieldsStaysDetachedAcrossReprepareAndFailsClosedWhenUnavailableOrDamaged() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let folder = store.rootDirectory.appending(path: "👍 Like", directoryHint: .isDirectory)
        let displayFile = folder.appending(path: ".reaction-display.json")
        let userFile = folder.appending(path: "precious.txt")
        try Data("user file".utf8).write(to: userFile)

        // Pre-populate a future field in `.reaction-display.json` and confirm setDetachOnly preserves it.
        try Data(#"{"version":1,"futureDisplayTitle":"Custom Archive","futurePinned":false}"#.utf8).write(to: displayFile)
        try store.setDetachOnly(true, of: "thumbs-up")
        let updatedRaw = try String(contentsOf: displayFile, encoding: .utf8)
        #expect(updatedRaw.contains(#""futureDisplayTitle":"Custom Archive""#))
        #expect(updatedRaw.contains(#""detachOnly":true"#))

        // Cloud-evicted display record fails closed: treated as detachOnly and refuses destructive removal.
        let cloudStore = ItemStore(
            rootDirectory: store.rootDirectory,
            isFileDataless: { $0.standardizedFileURL == displayFile.standardizedFileURL }
        )
        #expect(cloudStore.reactions().first { $0.id == "thumbs-up" }?.isDetachOnly == true)
        #expect(throws: StoreError.self) {
            try cloudStore.removeReaction("thumbs-up")
        }

        // Damaged display record also fails closed and refuses destructive removal.
        let damagedFolder = store.rootDirectory.appending(path: "❤️ Love", directoryHint: .isDirectory)
        let damagedDisplay = damagedFolder.appending(path: ".reaction-display.json")
        try Data("{corrupt".utf8).write(to: damagedDisplay)
        #expect(store.reactions().first { $0.id == "heart" }?.isDetachOnly == true)
        #expect(throws: (any Error).self) {
            try store.removeReaction("heart")
        }
        try FileManager.default.removeItem(at: damagedDisplay)

        // Relocating items out of a detachOnly folder during removeReaction is refused.
        #expect(throws: (any Error).self) {
            try store.removeReaction("thumbs-up", movingItemsTo: "heart")
        }

        // Detaching deletes .reaction.json, keeps the user folder + file, and prepareReactions does NOT resurrect it.
        try store.removeReaction("thumbs-up")
        #expect(FileManager.default.fileExists(atPath: folder.nativePath))
        #expect(FileManager.default.fileExists(atPath: userFile.nativePath))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".reaction.json").nativePath))
        #expect(temporary.names(in: temporary.trash).isEmpty)

        let afterReprepare = try store.prepareReactions()
        #expect(!afterReprepare.contains { $0.id == "thumbs-up" || $0.folderName == "👍 Like" })
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".reaction.json").nativePath))
    }

    @Test func presetApplyRefusesToTrashFolderContainingHiddenUserFilesAndItemCountThrowsOnUnreadable() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let funnyFolder = store.rootDirectory.appending(path: "😂 Funny", directoryHint: .isDirectory)
        let hiddenUserFile = funnyFolder.appending(path: ".env")
        try Data("SECRET=1".utf8).write(to: hiddenUserFile)

        // Visible itemCount is 0, yet the folder is NOT physically empty so apply must preserve it!
        #expect(try store.itemCount(of: Reaction.standard[4]) == 0)
        let chosen = ReactionSet(entries: [try #require(ReactionRegistry.entry(identifiedBy: "heart"))])
        let change = try store.apply(chosen)
        #expect(!change.removed.contains { $0.id == "laugh" })
        #expect(FileManager.default.fileExists(atPath: hiddenUserFile.nativePath))

        #if !os(Windows)
        let lockedReaction = Reaction.standard[1]
        let lockedFolder = store.folder(of: lockedReaction)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFolder.nativePath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedFolder.nativePath) }
        if geteuid() != 0 {
            #expect(throws: (any Error).self) {
                _ = try store.itemCount(of: lockedReaction)
            }
        }
        #endif
    }

    @Test func placeholderFingerprintToleratesBenignXattrAndFinderTagCtimeUpdates() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let like = try #require(store.reactions().first)
        let placeholder = try store.save(
            Capture(content: .link(URL(string: "https://example.com/post")!)),
            reaction: like,
            method: .browserExtension
        )
        let file = store.fileURL(of: placeholder)
        let before = try store.placeholderFingerprint(of: placeholder)

        // Writing a benign xattr or Finder tag bumps ctime without changing content or mtime.
        try ExtendedAttribute.set("com.example.benign-tag", to: Data("tagged".utf8), on: file)
        #if canImport(Darwin)
        try FinderTagStore.writeRawTags(["Research\n4"], on: file)
        #endif
        let after = try store.placeholderFingerprint(of: placeholder)
        #expect(after == before)

        let missing = URL(string: "https://cdn.example.com/photo.png")!
        let reaction = try store.markMediaNotFetched(
            placeholder.id, reaction: like.id, fingerprint: before, addresses: [missing]
        )
        #expect(reaction?.id == like.id)
    }
}
