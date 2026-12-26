// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M2a Core foundation tests:
/// - Typed `ItemLocator` parsing/building/rejection across primary & mounted roots
/// - Centralized `RootAuthorization` immutability on `.readOnlyLibrary` (zero xattrs, throws on move/remove/restore, skips repair & share-storage, allows copy-out)
/// - `CanonicalCollisionDetector` & `PhysicalVolumeIdentity` / `PhysicalFileVersion`
/// - Partitioned `SnapshotEntryCache` (`reconcilePartition` preserves non-current roots, `replaceAll` preserves mounted partitions, `invalidatePartition`)
/// - `RootIOExecutor` isolation and refusal under primary `StoreLock`
/// - `StoreLocation.prepareExportDirectory` rejecting overlapping mounted protected roots
/// - `MCPContextPack` explicit per-root consent & legacy JSON fail-closed default
/// - `StoreIndexing` coverage-aware default skipping legacy pruning on partial scans
/// - Unlimited Archive-Only buckets & shared `Reaction.isPinnedToButton` projection
@Suite struct ArchivalM2aCoreTests {
    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    @Test func itemLocatorParsesBuildsAndRejectsMalformedOrTraversalIdentifiers() throws {
        let flat = try #require(ItemLocator(rawValue: "❤️ Love/photo.png"))
        #expect(flat == .primary(reactionFolder: "❤️ Love", relativeComponents: ["photo.png"]))
        #expect(!flat.isMounted)
        #expect(flat.bindingID == nil)
        #expect(flat.fileName == "photo.png")
        #expect(flat.itemID == ItemID("❤️ Love/photo.png"))

        let nested = try #require(ItemLocator(rawValue: "❤️ Love/2026/05/photo.png"))
        #expect(nested == .primary(reactionFolder: "❤️ Love", relativeComponents: ["2026", "05", "photo.png"]))
        #expect(nested.relativePath == "2026/05/photo.png")

        let bindingID = try #require(RootBindingID(rawValue: "abc123def456"))
        let mounted = try #require(ItemLocator(rawValue: "❤️ Love/.mount/abc123def456/2026/clip.mp4"))
        #expect(mounted == .mounted(reactionFolder: "❤️ Love", bindingID: bindingID, relativeComponents: ["2026", "clip.mp4"]))
        #expect(mounted.isMounted)
        #expect(mounted.bindingID == bindingID)
        #expect(mounted.fileName == "clip.mp4")
        #expect(mounted.itemID == ItemID("❤️ Love/.mount/abc123def456/2026/clip.mp4"))

        // Reject invalid binding IDs, traversal, dot-prefixed segments, empty segments, and malformed mounts.
        #expect(RootBindingID(rawValue: "ABC123DEF456") == nil) // uppercase rejected
        #expect(RootBindingID(rawValue: "short") == nil)
        #expect(RootBindingID(rawValue: "abc123-ef456") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love/../secret.txt") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love/.hidden/file.png") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love/.mount/bad/file.png") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love/.mount/abc123def456") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love/.mount/abc123def456/.secret.png") == nil)
        #expect(ItemLocator(rawValue: "❤️ Love//file.png") == nil)
    }

    @Test func readOnlyLibraryEnforcesZeroWriteImmutabilityWhileAllowingCopyOut() throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        let libraryRoot = temporary.directory.appending(path: "AdoptedLibrary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let libraryFile = libraryRoot.appending(path: "ref.png", directoryHint: .notDirectory)
        try Self.minimalPNG.write(to: libraryFile)

        let beforeStat = try #require(SnapshotEntryCache.FileStat.of(libraryFile))
        let bindingID = RootBindingID.generate()
        let binding = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: like.id,
            rootDirectory: libraryRoot,
            capabilities: .readOnlyLibrary
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [binding]
        )

        let mountedItemID = ItemLocator.mounted(
            reactionFolder: like.folderName,
            bindingID: bindingID,
            relativeComponents: ["ref.png"]
        ).itemID
        let mountedItem = Item(
            id: mountedItemID,
            reactionIdentifier: like.id,
            payload: .image(fileName: "ref.png"),
            provenance: Provenance(method: nil),
            captureDate: Date()
        )

        #expect(store.capabilities(for: mountedItemID) == .readOnlyLibrary)
        #expect(store.fileURL(of: mountedItem).standardizedFileURL == libraryFile.standardizedFileURL)

        // ensureItemUUID must return nil and write zero extended attributes.
        #expect(store.ensureItemUUID(for: mountedItem) == nil)
        #expect(StoreCodec.readRecord(of: libraryFile) == nil)

        // move, remove, and restore must all throw RootOperationError.readOnlyRoot.
        let otherReaction = try #require(temporary.store.reactions().last)
        #expect(throws: RootOperationError.readOnlyRoot(bindingID: bindingID, operation: "move items")) {
            _ = try store.move(mountedItem, to: otherReaction.id)
        }
        #expect(throws: RootOperationError.readOnlyRoot(bindingID: bindingID, operation: "trash items")) {
            _ = try store.remove(mountedItem)
        }
        #expect(throws: RootOperationError.readOnlyRoot(bindingID: bindingID, operation: "restore items")) {
            _ = try store.restore(mountedItem, from: libraryFile)
        }

        // repairImageProvenance & shareStorage must skip read-only library items without mutating them.
        let repairReport = try store.repairImageProvenance(for: [mountedItemID])
        #expect(repairReport.repairedCount == 0)
        #expect(repairReport.failedCount == 0)

        let duplicateInPrimary = try store.save(
            Capture(content: .image(Self.minimalPNG, typeIdentifier: "public.png"), title: "Primary Copy"),
            reaction: like,
            method: .drop
        )
        let shareReport = try store.shareStorage(of: [mountedItem, duplicateInPrimary])
        #expect(shareReport.sharedFileCount == 0)

        // Copying OUT of a read-only library root into a primary folder must succeed with zero writes to source.
        let copied = try store.copy(mountedItem, to: otherReaction.id)
        #expect(!ItemLocator(itemID: copied.id)!.isMounted)
        #expect(FileManager.default.fileExists(atPath: store.fileURL(of: copied).nativePath))

        let afterStat = try #require(SnapshotEntryCache.FileStat.of(libraryFile))
        #expect(afterStat.fingerprint == beforeStat.fingerprint)
        #expect(StoreCodec.readRecord(of: libraryFile) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: libraryRoot.nativePath) == ["ref.png"])
    }

    @Test func canonicalCollisionDetectorAndPhysicalFileVersionWorkAsSpecified() throws {
        var detector = CanonicalCollisionDetector<String>()
        let a = ItemID("❤️ Love/Photo.PNG")
        let b = ItemID("❤️ Love/photo.png")
        let c = ItemID("❤️ Love/unique.png")
        detector.insert(id: a, value: "upper")
        detector.insert(id: b, value: "lower")
        detector.insert(id: c, value: "only")
        let result = detector.finalize()
        #expect(result.ambiguousIDs == [a, b])
        #expect(Array(result.unique.keys) == [c])

        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: "sample.txt")
        try Data("hello".utf8).write(to: file)
        let v1 = try #require(PhysicalFileVersion.of(file))
        let v2 = try #require(PhysicalFileVersion.of(file))
        #expect(v1 == v2)
        #expect(v1.matchesContentIdentity(of: v2))
    }

    @Test func snapshotEntryCachePartitionsIsolateAndPreserveNonCurrentMountedRoots() throws {
        let cache = SnapshotEntryCache()
        let reactionID = ReactionID("heart")
        let bindingA = RootBindingID.generate()
        let bindingB = RootBindingID.generate()
        let partitionA: RootPartitionKey = .mounted(bindingID: bindingA, generation: 1)
        let partitionB: RootPartitionKey = .mounted(bindingID: bindingB, generation: 1)

        func makeEntry(_ id: String) -> SnapshotEntryCache.Entry {
            SnapshotEntryCache.Entry(
                fingerprint: .init(deviceID: 1, inode: Int64(id.hashValue), fileSize: 10, mtimeNs: 1, ctimeNs: 1),
                isDataless: false,
                item: Item(id: ItemID(id), reactionIdentifier: reactionID, payload: .text("x"), provenance: Provenance(method: nil), captureDate: Date()),
                fileSize: 10,
                modificationDate: Date()
            )
        }

        let primaryKey = SnapshotEntryCache.Key(partition: .primary, reactionID: reactionID, folderName: "❤️ Love", fileName: "p.txt")
        let mountedKeyA1 = SnapshotEntryCache.Key(partition: partitionA, reactionID: reactionID, folderName: "❤️ Love", fileName: "a1.txt")
        let mountedKeyA2 = SnapshotEntryCache.Key(partition: partitionA, reactionID: reactionID, folderName: "❤️ Love", fileName: "a2.txt")
        let mountedKeyB = SnapshotEntryCache.Key(partition: partitionB, reactionID: reactionID, folderName: "❤️ Love", fileName: "b.txt")

        let (rev0, _) = cache.snapshotEntries()
        cache.replaceAll(with: [primaryKey: makeEntry("❤️ Love/p.txt")], from: rev0)

        let (rev1, _) = cache.snapshotEntries()
        cache.reconcilePartition(
            partitionA,
            coverage: .current,
            updates: [
                mountedKeyA1: makeEntry("❤️ Love/.mount/\(bindingA.rawValue)/a1.txt"),
                mountedKeyA2: makeEntry("❤️ Love/.mount/\(bindingA.rawValue)/a2.txt"),
            ],
            from: rev1
        )
        let (rev2, _) = cache.snapshotEntries()
        cache.reconcilePartition(
            partitionB,
            coverage: .current,
            updates: [mountedKeyB: makeEntry("❤️ Love/.mount/\(bindingB.rawValue)/b.txt")],
            from: rev2
        )

        // Updating primary with replaceAll must preserve mounted partitions A and B.
        let (rev3, _) = cache.snapshotEntries()
        cache.replaceAll(with: [:], from: rev3)
        let (rev4, afterPrimaryClear) = cache.snapshotEntries()
        #expect(afterPrimaryClear[primaryKey] == nil)
        #expect(afterPrimaryClear[mountedKeyA1] != nil)
        #expect(afterPrimaryClear[mountedKeyA2] != nil)
        #expect(afterPrimaryClear[mountedKeyB] != nil)

        // Non-current (offline/unavailable) reconcile must NEVER prune cached entries for partitionA.
        cache.reconcilePartition(partitionA, coverage: .unavailable, updates: [:], from: rev4)
        let (rev5, afterOffline) = cache.snapshotEntries()
        #expect(afterOffline[mountedKeyA1] != nil)
        #expect(afterOffline[mountedKeyA2] != nil)

        // Current reconcile prunes removed entries in partitionA only, leaving partitionB intact.
        cache.reconcilePartition(
            partitionA,
            coverage: .current,
            updates: [mountedKeyA1: makeEntry("❤️ Love/.mount/\(bindingA.rawValue)/a1.txt")],
            from: rev5
        )
        let (_, afterCurrent) = cache.snapshotEntries()
        #expect(afterCurrent[mountedKeyA1] != nil)
        #expect(afterCurrent[mountedKeyA2] == nil)
        #expect(afterCurrent[mountedKeyB] != nil)

        // invalidatePartition clears only bindingA.
        cache.invalidatePartition(bindingID: bindingA)
        let (_, afterInvalidate) = cache.snapshotEntries()
        #expect(afterInvalidate[mountedKeyA1] == nil)
        #expect(afterInvalidate[mountedKeyB] != nil)
    }

    @Test func rootIOExecutorRefusesForeignRootIOWhenPrimaryStoreLockIsHeld() throws {
        let temporary = try TemporaryStore()
        let lock = StoreLock(rootDirectory: temporary.store.rootDirectory)
        let bindingID = RootBindingID.generate()

        // Without holding primary lock, isolated root I/O succeeds.
        let outsideResult = try RootIOExecutor.shared.perform(for: bindingID) { 42 }
        #expect(outsideResult == 42)

        // While holding primary lock, foreign root I/O must fail fast without risking lock inversion.
        #expect(!StoreLock.isHoldingPrimaryLockOnCurrentThread)
        let thrown: Bool = try lock.withLock {
            #expect(StoreLock.isHoldingPrimaryLockOnCurrentThread)
            do {
                _ = try RootIOExecutor.shared.perform(for: bindingID) { 99 }
                return false
            } catch let error as RootOperationError {
                if case .rootUnavailable(let id, _) = error, id == bindingID {
                    return true
                }
                return false
            }
        }
        #expect(thrown)
        #expect(!StoreLock.isHoldingPrimaryLockOnCurrentThread)
    }

    @Test func exportDirectoryRejectsOverlappingMountedProtectedRoots() throws {
        let temporary = try TemporaryStore()
        let libraryRoot = temporary.directory.appending(path: "ExternalLibrary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let nestedInsideLibrary = libraryRoot.appending(path: "ExportHere", directoryHint: .isDirectory)
        let safeExport = temporary.directory.appending(path: "SafeExport", directoryHint: .isDirectory)

        #expect(throws: CocoaError.self) {
            try StoreLocation.prepareExportDirectory(
                nestedInsideLibrary,
                outside: temporary.store.rootDirectory,
                additionalProtectedRoots: [libraryRoot]
            )
        }
        #expect(throws: CocoaError.self) {
            try StoreLocation.prepareExportDirectory(
                temporary.directory,
                outside: temporary.store.rootDirectory,
                additionalProtectedRoots: [libraryRoot]
            )
        }
        try StoreLocation.prepareExportDirectory(
            safeExport,
            outside: temporary.store.rootDirectory,
            additionalProtectedRoots: [libraryRoot]
        )
        #expect(FileManager.default.fileExists(atPath: safeExport.nativePath))
    }

    @Test func mcpContextPackRequiresExplicitPerRootConsentAndDefaultsLegacyJSONToEmpty() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let reactionID = ReactionID("heart")
        let bindingID = try #require(RootBindingID(rawValue: "mnt123456789"))

        // Legacy JSON without `allowedMountedRoots` decodes safely with empty consent list.
        let legacyJSON = """
        {
          "id": "\(UUID().uuidString)",
          "name": "research",
          "title": "Research",
          "allowedReactionIDs": ["heart"],
          "storeID": "\(storeID.rawValue)"
        }
        """
        let legacyPack = try JSONDecoder().decode(MCPContextPack.self, from: Data(legacyJSON.utf8))
        #expect(legacyPack.allowedMountedRoots.isEmpty)

        let primaryItem = Item(
            id: ItemID("❤️ Love/note.txt"),
            reactionIdentifier: reactionID,
            payload: .text("primary note"),
            provenance: Provenance(method: nil),
            captureDate: Date()
        )
        let mountedItem = Item(
            id: ItemID("❤️ Love/.mount/\(bindingID.rawValue)/note.txt"),
            reactionIdentifier: reactionID,
            payload: .text("mounted note"),
            provenance: Provenance(method: nil),
            captureDate: Date()
        )

        #expect(legacyPack.allows(primaryItem, rootBindingGenerations: [bindingID: 1]))
        #expect(!legacyPack.allows(mountedItem, rootBindingGenerations: [bindingID: 1]))

        // Explicit consent for generation 1 allows generation 1 ONLY, rejecting generation 2 (rebind).
        let consentedPack = MCPContextPack(
            name: "research",
            title: "Research",
            allowedReactionIDs: [reactionID],
            storeID: storeID,
            allowedMountedRoots: [
                MountedRootConsent(
                    storeID: storeID,
                    reactionID: reactionID,
                    bindingID: bindingID,
                    bindingGeneration: 1
                ),
            ]
        )
        #expect(consentedPack.allows(mountedItem, rootBindingGenerations: [bindingID: 1]))
        #expect(!consentedPack.allows(mountedItem, rootBindingGenerations: [bindingID: 2]))
        #expect(!consentedPack.allows(mountedItem, rootBindingGenerations: [:]))
    }

    @Test func storeIndexingCoverageAwareDefaultSkipsLegacyPruningWhenAnyRootIsIncomplete() async throws {
        final class RecordingIndexer: StoreIndexing, @unchecked Sendable {
            var legacyCalls = 0
            func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws { legacyCalls += 1 }
            func pause() async {}
            func resume() async {}
            func stop() async {}
        }

        let temporary = try TemporaryStore()
        let snapshot = temporary.store.snapshot()
        let indexer = RecordingIndexer()

        // Incomplete root coverage skips legacy full-prune update.
        try await indexer.update(
            snapshot,
            of: temporary.store,
            rootCoverages: [
                .primaryCurrent,
                RootCoverage(bindingID: RootBindingID.generate(), bindingGeneration: 1, kind: .library, status: .unavailable),
            ],
            explicitRemovals: []
        )
        #expect(indexer.legacyCalls == 0)

        // All roots current delegates normally.
        try await indexer.update(snapshot, of: temporary.store, rootCoverages: [.primaryCurrent], explicitRemovals: [])
        #expect(indexer.legacyCalls == 1)
    }

    @Test func archiveOnlyBucketsAreUnlimitedAndDecoupledFromNineSlotButtonCap() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store

        // Fill all 9 pinned button slots first.
        let defaultIcon = ReactionIcon(name: "sparkles", tint: ReactionTint.allCases[0])
        while store.reactions().filter(\.isPinnedToButton).count < Reaction.maximumCount {
            let n = store.reactions().count + 1
            _ = try store.addReaction(emoji: "✨", title: "Slot \(n)", icon: defaultIcon)
        }
        #expect(store.reactions().filter(\.isPinnedToButton).count == Reaction.maximumCount)

        // Adding a 10th pinned reaction must fail with .tooMany.
        #expect(throws: ReactionProblem.tooMany) {
            _ = try store.addReaction(emoji: "🎯", title: "Tenth Pinned", icon: defaultIcon)
        }

        // Adding Archive-Only buckets past 9 succeeds without cap and persists unknown .reaction-display.json fields.
        let bucketIcon = ReactionIcon(name: "folder", tint: ReactionTint.allCases[1])
        let bucket1 = try store.addReaction(emoji: "🗂️", title: "Comics Archive", icon: bucketIcon, archiveOnly: true)
        let bucket2 = try store.addReaction(emoji: "🗂️", title: "Receipts Vault", icon: bucketIcon, archiveOnly: true)
        #expect(bucket1.isArchiveOnly)
        #expect(!bucket1.isPinnedToButton)
        #expect(bucket2.isArchiveOnly)
        #expect(store.reactions().count == Reaction.maximumCount + 2)

        // Inject an unknown field into bucket1's .reaction-display.json and toggle archiveOnly -> pin -> archiveOnly.
        let displayURL = store.folder(of: bucket1).appending(path: ".reaction-display.json")
        var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: displayURL)) as? [String: Any])
        raw["futureCustomKey"] = "keep-me"
        try JSONSerialization.data(withJSONObject: raw).write(to: displayURL)

        // Cannot pin bucket1 while 9 pinned reactions are already full.
        #expect(throws: ReactionProblem.tooMany) {
            try store.setArchiveOnly(false, of: bucket1.id)
        }

        // Unpinning one pinned reaction frees a slot so bucket1 can be pinned, preserving unknown JSON keys.
        let firstPinned = try #require(store.reactions().first { $0.isPinnedToButton })
        try store.setArchiveOnly(true, of: firstPinned.id)
        try store.setArchiveOnly(false, of: bucket1.id)
        let reloaded = store.reactions()
        #expect(reloaded.first { $0.id == firstPinned.id }?.isArchiveOnly == true)
        #expect(reloaded.first { $0.id == bucket1.id }?.isArchiveOnly == false)

        let preserved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: displayURL)) as? [String: Any])
        #expect(preserved["futureCustomKey"] as? String == "keep-me")

        // ReactionSetChange preserves archive-only buckets untouched.
        let change = ReactionSetChange(
            applying: ReactionSet(entries: [ReactionRegistry.entries[0]]),
            to: reloaded,
            itemCount: { _ in 0 }
        )
        #expect(!change.removed.contains { $0.isArchiveOnly })
        #expect(change.order.contains(firstPinned.id))
        #expect(change.order.contains(bucket2.id))
    }
}
