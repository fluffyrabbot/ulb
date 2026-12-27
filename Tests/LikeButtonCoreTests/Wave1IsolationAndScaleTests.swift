// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct Wave1IsolationAndScaleTests {
    @Test func rootIOExecutorRetireShutsDownIsolatedWorkersWithoutLeaking() throws {
        let baseline = RootIOExecutor.shared.activeIsolatedWorkerCount
        let ids = (0..<6).map { _ in RootBindingID.generate() }
        for id in ids {
            let value = try RootIOExecutor.shared.perform(for: id) { 42 }
            #expect(value == 42)
        }
        #expect(RootIOExecutor.shared.activeIsolatedWorkerCount >= baseline + ids.count)

        for id in ids {
            RootIOExecutor.shared.retire(bindingID: id)
        }
        #expect(RootIOExecutor.shared.activeIsolatedWorkerCount <= baseline)

        // Re-using a binding ID after retirement spawns a fresh worker cleanly.
        let recreated = try RootIOExecutor.shared.perform(for: ids[0]) { 99 }
        #expect(recreated == 99)
        RootIOExecutor.shared.retire(bindingID: ids[0])
        #expect(RootIOExecutor.shared.activeIsolatedWorkerCount <= baseline)
    }

    @Test func hungMountedWorkerNeverStallsPrimaryReadsOrSharedLocalFileWorker() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let saved = try temporary.store.save(
            Capture(content: .text("Primary stays responsive"), title: "Responsive"),
            reaction: like,
            method: .clipboard
        )

        let stalledBindingID = RootBindingID.generate()
        let healthyBindingID = RootBindingID.generate()
        let gate = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        defer {
            gate.signal()
            _ = finished.wait(timeout: .now() + 2.0)
            RootIOExecutor.shared.retire(bindingID: stalledBindingID)
            RootIOExecutor.shared.retire(bindingID: healthyBindingID)
        }

        // Hold the mounted root's isolated worker lane blocked until AFTER primary & sibling reads finish.
        DispatchQueue.global(qos: .utility).async {
            _ = try? RootIOExecutor.shared.perform(for: stalledBindingID, deadline: 10.0) {
                started.signal()
                _ = gate.wait(timeout: .now() + 10.0)
                return true
            }
            finished.signal()
        }
        #expect(started.wait(timeout: .now() + 5.0) == .success)

        let snapshot = temporary.store.snapshot(preparing: false)
        let siblingValue = try RootIOExecutor.shared.perform(for: healthyBindingID, deadline: 5.0) { 7 }

        // The stalled worker must STILL be blocked right now, proving neither primary nor sibling waited on it.
        #expect(finished.wait(timeout: .now()) == .timedOut)
        #expect(snapshot.items.map(\.id) == [saved.id])
        #expect(siblingValue == 7)
    }

    @Test func directItemLookupMatchesSnapshotScopeDepthPackageAndVolumeRules() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]

        // 1. Primary flat reaction rejects nested subfolder file; recursive reaction accepts nested
        //    file within depth limit and rejects files inside bundle/package directories.
        let flatNestedDir = temporary.store.folder(of: like).appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: flatNestedDir, withIntermediateDirectories: true)
        try Data("hidden from flat".utf8).write(to: flatNestedDir.appending(path: "secret.txt"))
        let flatNestedID = ItemLocator.primary(
            reactionFolder: like.folderName,
            relativeComponents: ["nested", "secret.txt"]
        ).itemID
        #expect(temporary.store.item(id: flatNestedID) == nil)

        try temporary.store.setWriteLayout(.yearMonth, of: love.id)
        let recursiveFolder = temporary.store.folder(of: love)
        let okDir = recursiveFolder.appending(path: "2026-12", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: okDir, withIntermediateDirectories: true)
        try Data("ok nested".utf8).write(to: okDir.appending(path: "note.txt"))
        let pkgDir = recursiveFolder.appending(path: "Bundle.rtfd", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        try Data("inside package".utf8).write(to: pkgDir.appending(path: "TXT.rtf"))

        let okPrimaryID = ItemLocator.primary(
            reactionFolder: love.folderName,
            relativeComponents: ["2026-12", "note.txt"]
        ).itemID
        let insidePkgID = ItemLocator.primary(
            reactionFolder: love.folderName,
            relativeComponents: ["Bundle.rtfd", "TXT.rtf"]
        ).itemID
        let pkgRootID = ItemLocator.primary(
            reactionFolder: love.folderName,
            relativeComponents: ["Bundle.rtfd"]
        ).itemID
        #expect(temporary.store.item(id: okPrimaryID) != nil)
        #expect(temporary.store.item(id: pkgRootID) != nil)
        #expect(temporary.store.item(id: insidePkgID) == nil)

        // 2. Mounted library projections enforce scope (`.subdirectory`, `.topLevelFilesOnly`),
        //    `maxDepth`, and `expectedVolumeIdentity` identically to `snapshot()`.
        let libraryRoot = temporary.directory.appending(path: "ExternalLibrary", directoryHint: .isDirectory)
        let allowedSub = libraryRoot.appending(path: "Allowed", directoryHint: .isDirectory)
        let allowedDeep = allowedSub.appending(path: "L1/L2", directoryHint: .isDirectory)
        let forbiddenSub = libraryRoot.appending(path: "Private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: allowedDeep, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: forbiddenSub, withIntermediateDirectories: true)

        try Data("top".utf8).write(to: libraryRoot.appending(path: "top.txt"))
        try Data("in allowed".utf8).write(to: allowedSub.appending(path: "in.txt"))
        try Data("depth1".utf8).write(to: allowedSub.appending(path: "L1/d1.txt"))
        try Data("depth2".utf8).write(to: allowedDeep.appending(path: "d2.txt"))
        try Data("forbidden".utf8).write(to: forbiddenSub.appending(path: "secret.txt"))

        let bindingID = RootBindingID.generate()
        defer { RootIOExecutor.shared.retire(bindingID: bindingID) }
        let actualVolume = PhysicalVolumeIdentity.of(libraryRoot)
        let binding = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: like.id,
            rootDirectory: libraryRoot,
            capabilities: .readOnlyLibrary,
            maxDepth: 1,
            expectedVolumeIdentity: actualVolume,
            projections: [
                LibraryProjection(scope: .topLevelFilesOnly, reactionID: like.id),
                LibraryProjection(scope: .subdirectory(relativeComponents: ["Allowed"]), reactionID: love.id),
            ]
        )
        let mountedStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [binding]
        )

        let topID = ItemLocator.mounted(
            reactionFolder: like.folderName, bindingID: bindingID, relativeComponents: ["top.txt"]
        ).itemID
        let topNestedInLikeID = ItemLocator.mounted(
            reactionFolder: like.folderName, bindingID: bindingID, relativeComponents: ["Allowed", "in.txt"]
        ).itemID
        let allowedInLoveID = ItemLocator.mounted(
            reactionFolder: love.folderName, bindingID: bindingID, relativeComponents: ["Allowed", "in.txt"]
        ).itemID
        let depth1InLoveID = ItemLocator.mounted(
            reactionFolder: love.folderName, bindingID: bindingID, relativeComponents: ["Allowed", "L1", "d1.txt"]
        ).itemID
        let depth2TooDeepID = ItemLocator.mounted(
            reactionFolder: love.folderName, bindingID: bindingID, relativeComponents: ["Allowed", "L1", "L2", "d2.txt"]
        ).itemID
        let forbiddenInLoveID = ItemLocator.mounted(
            reactionFolder: love.folderName, bindingID: bindingID, relativeComponents: ["Private", "secret.txt"]
        ).itemID

        let snapshotIDs = Set(mountedStore.snapshot(preparing: false).items.map(\.id))
        #expect(snapshotIDs.contains(topID))
        #expect(snapshotIDs.contains(allowedInLoveID))
        #expect(snapshotIDs.contains(depth1InLoveID))
        #expect(!snapshotIDs.contains(topNestedInLikeID))
        #expect(!snapshotIDs.contains(depth2TooDeepID))
        #expect(!snapshotIDs.contains(forbiddenInLoveID))

        #expect(mountedStore.item(id: topID) != nil)
        #expect(mountedStore.item(id: allowedInLoveID) != nil)
        #expect(mountedStore.item(id: depth1InLoveID) != nil)
        #expect(mountedStore.item(id: topNestedInLikeID) == nil)
        #expect(mountedStore.item(id: depth2TooDeepID) == nil)
        #expect(mountedStore.item(id: forbiddenInLoveID) == nil)

        // Volume identity mismatch fails closed in `item(id:)` just like `snapshot()`.
        let mismatchedVolume = PhysicalVolumeIdentity.local(volumeUUID: "00000000-0000-0000-0000-000000000000")
        let replacedBinding = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: like.id,
            rootDirectory: libraryRoot,
            capabilities: .readOnlyLibrary,
            maxDepth: 1,
            expectedVolumeIdentity: mismatchedVolume,
            projections: binding.projections
        )
        let replacedStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [replacedBinding]
        )
        #expect(replacedStore.item(id: topID) == nil)
        #expect(replacedStore.item(id: allowedInLoveID) == nil)
    }

    @Test func persistedMountedCatalogPartitionsRoundTripDeterministicallyAndPruneOnGenerationChange() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        _ = try temporary.store.save(
            Capture(content: .text("Primary note"), title: "Primary"),
            reaction: like,
            method: .clipboard
        )
        let libraryRoot = temporary.directory.appending(path: "MountedLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        for index in 0..<8 {
            try Data("Mounted item \(index)".utf8).write(to: libraryRoot.appending(path: "doc-\(index).txt"))
        }

        let bindingID = RootBindingID.generate()
        defer { RootIOExecutor.shared.retire(bindingID: bindingID) }
        let bindingV1 = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: like.id,
            rootDirectory: libraryRoot,
            capabilities: .readOnlyLibrary
        )

        let cacheDirA = temporary.directory.appending(path: "catalog-a", directoryHint: .isDirectory)
        let cacheDirB = temporary.directory.appending(path: "catalog-b", directoryHint: .isDirectory)
        let storeA = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: cacheDirA,
            mountedRoots: [bindingV1]
        )
        let storeB = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: cacheDirB,
            mountedRoots: [bindingV1]
        )

        let snapA = storeA.snapshot(preparing: false)
        let snapB = storeB.snapshot(preparing: false)
        #expect(snapA == snapB)
        #expect(snapA.items.count == 9)
        storeA.snapshotCache.flushPersistence()
        storeB.snapshotCache.flushPersistence()

        // Verify deterministic binary segment serialization across independent runs.
        let storePath = StoreLocation.comparablePath(of: temporary.store.rootDirectory.resolvingSymlinksInPath())
        let loaded = try #require(StoreCatalogCache.load(from: cacheDirA, expectedStorePath: storePath))
        let mountedKeys = loaded.entries.keys.filter { $0.partition == bindingV1.partitionKey }
        #expect(mountedKeys.count == 8)

        let filesA = try FileManager.default.contentsOfDirectory(atPath: cacheDirA.nativePath).sorted()
        let filesB = try FileManager.default.contentsOfDirectory(atPath: cacheDirB.nativePath).sorted()
        #expect(filesA == filesB)
        for name in filesA {
            let bytesA = try Data(contentsOf: cacheDirA.appending(path: name))
            let bytesB = try Data(contentsOf: cacheDirB.appending(path: name))
            #expect(bytesA == bytesB, "Segment \(name) was not serialized deterministically")
        }

        // Cold restart loads mounted partition directly from disk cache and matches exactly.
        let coldReader = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: cacheDirA,
            mountedRoots: [bindingV1]
        )
        #expect(coldReader.snapshot(preparing: false) == snapA)

        // Generation bump prunes stale gen-1 mounted partition entries from cache & disk.
        let bindingV2 = MountedRootBinding(
            bindingID: bindingID,
            generation: 2,
            reactionID: like.id,
            rootDirectory: libraryRoot,
            capabilities: .readOnlyLibrary
        )
        let upgradedReader = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: cacheDirA,
            mountedRoots: [bindingV2]
        )
        _ = upgradedReader.snapshot(preparing: false)
        upgradedReader.snapshotCache.flushPersistence()
        let loadedAfterUpgrade = try #require(StoreCatalogCache.load(from: cacheDirA, expectedStorePath: storePath))
        #expect(!loadedAfterUpgrade.entries.keys.contains { $0.partition == bindingV1.partitionKey })
        #expect(loadedAfterUpgrade.entries.keys.filter { $0.partition == bindingV2.partitionKey }.count == 8)
    }

    @Test func shareStoragePreFiltersByRawDigestWithoutCorruptingEqualLengthDistinctFiles() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let payloadA = Data(repeating: 0x41, count: 4096)
        let payloadB = Data(repeating: 0x42, count: 4096)

        let a1 = try temporary.store.save(
            Capture(content: .text(String(decoding: payloadA, as: UTF8.self)), title: "A1"),
            reaction: like, method: .clipboard
        )
        let a2 = try temporary.store.save(
            Capture(content: .text(String(decoding: payloadA, as: UTF8.self)), title: "A2"),
            reaction: like, method: .clipboard
        )
        let b1 = try temporary.store.save(
            Capture(content: .text(String(decoding: payloadB, as: UTF8.self)), title: "B1"),
            reaction: like, method: .clipboard
        )

        let report = try temporary.store.shareStorage(of: [a1, a2, b1])
        if report.isSupported {
            #expect(report.sharedFileCount + report.alreadySharedFileCount == 1)
        }
        #expect(try Data(contentsOf: temporary.store.fileURL(of: a1)) == payloadA)
        #expect(try Data(contentsOf: temporary.store.fileURL(of: a2)) == payloadA)
        #expect(try Data(contentsOf: temporary.store.fileURL(of: b1)) == payloadB)
    }

    @Test func benchmarkMixedPrimaryAndMountedScaleGate() throws {
        let configuredCount = ProcessInfo.processInfo.environment["LIKE_BUTTON_MIXED_SCALE_COUNT"].flatMap(Int.init)
        let totalItems = max(400, configuredCount ?? 1_200)
        let primaryCount = totalItems / 2
        let mountedEach = (totalItems - primaryCount) / 2

        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let haha = Reaction.standard[2]
        try temporary.store.setWriteLayout(.yearMonth, of: love.id)

        // Populate primary flat + recursive items directly for fast fixture setup.
        let likeFolder = temporary.store.folder(of: like)
        let loveMonthFolder = temporary.store.folder(of: love).appending(path: "2026-12", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: likeFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: loveMonthFolder, withIntermediateDirectories: true)

        for i in 0..<primaryCount {
            let marker = (i % 50 == 0) ? " scale_needle" : ""
            let body = Data("Primary archive item \(i)\(marker)".utf8)
            if i % 2 == 0 {
                try body.write(to: likeFolder.appending(path: "p-\(i).txt"))
            } else {
                try body.write(to: loveMonthFolder.appending(path: "r-\(i).txt"))
            }
        }

        // Populate 2 mounted read-only libraries.
        let lib1 = temporary.directory.appending(path: "MountedAlpha", directoryHint: .isDirectory)
        let lib2 = temporary.directory.appending(path: "MountedBeta", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lib1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lib2, withIntermediateDirectories: true)

        for i in 0..<mountedEach {
            let marker = (i % 50 == 0) ? " scale_needle" : ""
            try Data("Mounted alpha \(i)\(marker)".utf8).write(to: lib1.appending(path: "a-\(i).txt"))
            try Data("Mounted beta \(i)\(marker)".utf8).write(to: lib2.appending(path: "b-\(i).txt"))
        }

        let binding1 = MountedRootBinding(
            bindingID: RootBindingID.generate(),
            generation: 1,
            reactionID: like.id,
            rootDirectory: lib1,
            capabilities: .readOnlyLibrary
        )
        let binding2 = MountedRootBinding(
            bindingID: RootBindingID.generate(),
            generation: 1,
            reactionID: haha.id,
            rootDirectory: lib2,
            capabilities: .readOnlyLibrary
        )
        defer {
            RootIOExecutor.shared.retire(bindingID: binding1.bindingID)
            RootIOExecutor.shared.retire(bindingID: binding2.bindingID)
        }

        let cacheDir = temporary.directory.appending(path: "mixed-scale.catalog", directoryHint: .isDirectory)
        let clock = ContinuousClock()

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: cacheDir,
            mountedRoots: [binding1, binding2]
        )
        let coldStart = clock.now
        let cold = store.snapshot(preparing: false)
        let coldMs = Double((clock.now - coldStart).components.seconds) * 1000
            + Double((clock.now - coldStart).components.attoseconds) / 1e15
        #expect(cold.items.count == primaryCount + mountedEach * 2)
        store.snapshotCache.flushPersistence()

        // Persisted cold restart across primary + mounted partitions.
        let restarted = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: cacheDir,
            mountedRoots: [binding1, binding2]
        )
        let persistedStart = clock.now
        let persisted = restarted.snapshot(preparing: false)
        let persistedMs = Double((clock.now - persistedStart).components.seconds) * 1000
            + Double((clock.now - persistedStart).components.attoseconds) / 1e15
        #expect(persisted.items.count == cold.items.count)

        // Warm in-memory snapshot.
        let warmStart = clock.now
        let warm = restarted.snapshot(preparing: false)
        let warmMs = Double((clock.now - warmStart).components.seconds) * 1000
            + Double((clock.now - warmStart).components.attoseconds) / 1e15
        #expect(warm.items.count == cold.items.count)

        // Indexed query across primary + mounted items.
        let queryService = QueryService(store: restarted)
        let q1Start = clock.now
        let q1 = queryService.execute(ItemQuery(words: ["scale_needle"]), in: warm)
        let q1Ms = Double((clock.now - q1Start).components.seconds) * 1000
            + Double((clock.now - q1Start).components.attoseconds) / 1e15
        let q2Start = clock.now
        let q2 = queryService.execute(ItemQuery(words: ["scale_needle"]), in: warm, ranking: .relevance)
        let q2Ms = Double((clock.now - q2Start).components.seconds) * 1000
            + Double((clock.now - q2Start).components.attoseconds) / 1e15
        #expect(q1.totalCount == q2.totalCount)
        #expect(q1.totalCount > 0)

        print(String(
            format: "[BENCHMARK-MIXED] items=%d coldMs=%.2f persistedColdMs=%.2f warmMs=%.2f firstQueryMs=%.2f warmQueryMs=%.2f",
            warm.items.count, coldMs, persistedMs, warmMs, q1Ms, q2Ms
        ))
    }
}
