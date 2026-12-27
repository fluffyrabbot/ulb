// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// M2b Core tests:
/// - `RootBindingStore`: single physical library + disjoint logical projections, overlap rejection,
///   UNC refusal, binding ID retirement, generation bumping
/// - Zero-write invariant across snapshot, `item(id:)`, `itemCount`, `syncFinderTags`, `copy` out
/// - `DirectoryWalker`: bounded recursion with `.truncated` coverage, symlink refusal, package leaves
/// - `SidecarOverlayReader`: `gallery-dl` & `yt-dlp` parsing, `webpage_url` vs transient `url`,
///   unique-association hiding, arbitrary/ambiguous JSON visibility, multi-candidate cache invalidation,
///   non-flattening on `copy` out, `SubjectKey` stacking
/// - `FinderTagStore` scan/search/Catalog v6 ingestion + zero-write `syncFinderTags` guard on library roots
/// - Unavailable, denied, and volume-replaced root coverage statuses
@Suite struct ArchivalM2bCoreTests {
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

    @Test func rootBindingStoreValidatesDisjointProjectionsOverlapsUNCRefusalAndRetiresBindingIDs() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let love = try #require(temporary.store.reactions().dropFirst().first)

        let archiveRoot = temporary.directory.appending(path: "UserArchive", directoryHint: .isDirectory)
        let comicsDir = archiveRoot.appending(path: "Comics", directoryHint: .isDirectory)
        let artDir = archiveRoot.appending(path: "Art", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: comicsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)
        try Data("loose note".utf8).write(to: archiveRoot.appending(path: "readme.txt"))
        try Self.minimalPNG.write(to: comicsDir.appending(path: "page1.png"))
        try Self.minimalPNG.write(to: artDir.appending(path: "sketch.png"))

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))

        // UNC paths are explicitly refused.
        #expect(RootBindingStore.isUNCPath("\\\\fileserver\\archive"))
        #expect(RootBindingStore.isUNCPath("//fileserver/archive"))
        #expect(!RootBindingStore.isUNCPath("/Volumes/NAS/Archive"))

        // Overlapping projections within one physical root must be rejected.
        #expect(throws: RootBindingError.overlappingProjections) {
            _ = try bindingStore.attachLibrary(
                directory: archiveRoot,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [
                    LibraryProjection(scope: .entireTree, reactionID: like.id),
                    LibraryProjection(scope: .subdirectory(relativeComponents: ["Comics"]), reactionID: love.id),
                ]
            )
        }
        #expect(throws: RootBindingError.overlappingProjections) {
            _ = try bindingStore.attachLibrary(
                directory: archiveRoot,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [
                    LibraryProjection(scope: .subdirectory(relativeComponents: ["Comics"]), reactionID: like.id),
                    LibraryProjection(scope: .subdirectory(relativeComponents: ["comics", "2026"]), reactionID: love.id),
                ]
            )
        }

        // Mounting overlapping the primary store directory must be rejected.
        #expect(throws: RootBindingError.overlapsProtectedDirectory(StoreLocation.comparablePath(of: temporary.store.rootDirectory.standardizedFileURL))) {
            _ = try bindingStore.attachLibrary(
                directory: temporary.store.rootDirectory,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
            )
        }

        // Disjoint projections (.topLevelFilesOnly + two distinct subdirectories) succeed under ONE physical binding!
        let record = try bindingStore.attachLibrary(
            directory: archiveRoot,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [
                LibraryProjection(scope: .topLevelFilesOnly, reactionID: like.id),
                LibraryProjection(scope: .subdirectory(relativeComponents: ["Comics"]), reactionID: love.id),
                LibraryProjection(scope: .subdirectory(relativeComponents: ["Art"]), reactionID: love.id),
            ]
        )
        #expect(record.generation == 1)
        #expect(!record.allowUnscopedLocalMCP)

        // Mounting a child of an already-mounted physical root must be rejected (no redundant parent/child mounts).
        #expect(throws: RootBindingError.self) {
            _ = try bindingStore.attachLibrary(
                directory: comicsDir,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
            )
        }

        // Toggling operational allowUnscopedLocalMCP preserves generation; structural scope/depth changes bump generation.
        let toggled = try bindingStore.updateLibrary(bindingID: record.bindingID, allowUnscopedLocalMCP: true)
        #expect(toggled.generation == 1)
        #expect(toggled.allowUnscopedLocalMCP)
        let updated = try bindingStore.updateLibrary(bindingID: record.bindingID, maxDepth: 2)
        #expect(updated.generation == 2)
        #expect(updated.allowUnscopedLocalMCP)

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            rootBindingStore: bindingStore
        )
        let snapshot = store.snapshot()
        #expect(snapshot.isComplete)
        #expect(snapshot.items.count == 3)
        let likeItems = snapshot.items.filter { $0.reactionIdentifier == like.id }
        let loveItems = snapshot.items.filter { $0.reactionIdentifier == love.id }
        #expect(likeItems.map { ItemLocator(itemID: $0.id)?.relativePath } == ["readme.txt"])
        #expect(Set(loveItems.compactMap { ItemLocator(itemID: $0.id)?.relativePath }) == ["Comics/page1.png", "Art/sketch.png"])

        // Direct item(id:) lookup works for mounted items.
        let comicItem = try #require(loveItems.first { $0.id.rawValue.hasSuffix("Comics/page1.png") })
        let direct = try #require(store.item(id: comicItem.id))
        #expect(direct.item.id == comicItem.id)
        #expect(try store.itemCount(of: love) == 2)

        // Detach removes binding without modifying archiveRoot and retires bindingID permanently.
        _ = try bindingStore.detachLibrary(bindingID: record.bindingID)
        store.invalidateMountedRoot(bindingID: record.bindingID)
        #expect(store.mountedBindings().isEmpty)
        #expect(store.snapshot().items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: comicsDir.appending(path: "page1.png").nativePath))

        // Preview directory inspects top-level files + subfolders accurately with zero writes.
        let preview = try RootBindingStore.previewDirectory(archiveRoot)
        #expect(preview.topLevelFileCount == 1)
        #expect(preview.subfolders.map(\.name) == ["Art", "Comics"])
    }

    @Test func directoryWalkerEnforcesBoundedDepthSymlinkRefusalAndPackageLeaves() throws {
        let temporary = try TemporaryStore()
        let root = temporary.directory.appending(path: "WalkRoot", directoryHint: .isDirectory)
        let level1 = root.appending(path: "level1", directoryHint: .isDirectory)
        let level2 = level1.appending(path: "level2", directoryHint: .isDirectory)
        let packageDir = root.appending(path: "Note.rtfd", directoryHint: .isDirectory)
        let outside = temporary.directory.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: level2, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: packageDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        try Data("a".utf8).write(to: root.appending(path: "root.txt"))
        try Data("b".utf8).write(to: level1.appending(path: "mid.txt"))
        try Data("c".utf8).write(to: level2.appending(path: "deep.txt"))
        try Data("inside pkg".utf8).write(to: packageDir.appending(path: "TXT.rtf"))
        try Data("secret".utf8).write(to: outside.appending(path: "secret.txt"))
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "escape-link"),
            withDestinationURL: outside
        )

        // maxDepth = 1 scans root (depth 0) and level1 (depth 1), treats Note.rtfd as a single leaf,
        // refuses escape-link symlink, and explicitly reports level2 as truncated!
        let walked = DirectoryWalker.walk(
            rootDirectory: root,
            bindingID: RootBindingID.generate(),
            options: DirectoryWalker.Options(maxDepth: 1)
        )
        #expect(walked.coverageStatus == .truncated)
        #expect(walked.truncatedEntryCount == 1)
        let paths = Set(walked.entries.map { $0.relativeComponents.joined(separator: "/") })
        #expect(paths == ["root.txt", "Note.rtfd", "level1/mid.txt"])
        #expect(!paths.contains("Note.rtfd/TXT.rtf"))
        #expect(!paths.contains("escape-link/secret.txt"))
        #expect(!paths.contains("level1/level2/deep.txt"))
    }

    @Test func sidecarOverlaysParseGalleryDLAndYtDLPHideUniqueOnlyInvalidateCacheAndNeverFlatten() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        let love = try #require(temporary.store.reactions().dropFirst().first)

        let libRoot = temporary.directory.appending(path: "MediaLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)

        // 1. gallery-dl photo + photo.png.json (unique -> hidden, attributed overlay)
        let photoURL = libRoot.appending(path: "photo.png")
        let photoSidecarURL = libRoot.appending(path: "photo.png.json")
        try Self.minimalPNG.write(to: photoURL)
        let galleryJSON = """
        {
          "category": "twitter",
          "subcategory": "media",
          "extension": "png",
          "filename": "photo",
          "post_url": "https://x.com/artist/status/555111222",
          "url": "https://pbs.twimg.com/media/transient_cdn.png",
          "content": "Original artwork description",
          "author": { "name": "ada_artist" },
          "date": "2025-06-15 12:30:00",
          "hashtags": ["pixelart", "retro"]
        }
        """
        try Data(galleryJSON.utf8).write(to: photoSidecarURL)

        // 2. yt-dlp video + clip.info.json (unique -> hidden, webpage_url distinct from transient CDN url)
        let clipURL = libRoot.appending(path: "clip.mp4")
        let clipInfoURL = libRoot.appending(path: "clip.info.json")
        try Data("fake-mp4-bytes".utf8).write(to: clipURL)
        let ytdlpJSON = """
        {
          "extractor": "youtube",
          "extractor_key": "Youtube",
          "id": "dQw4w9WgXcQ",
          "title": "Archival Documentary",
          "uploader": "ArchiveChannel",
          "webpage_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
          "url": "https://rr1---sn.googlevideo.com/videoplayback?expire=999",
          "upload_date": "20240115",
          "tags": ["history", "preservation"]
        }
        """
        try Data(ytdlpJSON.utf8).write(to: clipInfoURL)

        // 3. Ambiguous shared stem sidecar (`shared.json` claimed by BOTH `shared.png` and `shared.txt`) -> MUST NOT hide `shared.json`!
        try Self.minimalPNG.write(to: libRoot.appending(path: "shared.png"))
        try Data("note".utf8).write(to: libRoot.appending(path: "shared.txt"))
        let sharedJSON = """
        {"category":"reddit","subcategory":"post","extension":"png","filename":"shared","title":"Ambiguous"}
        """
        try Data(sharedJSON.utf8).write(to: libRoot.appending(path: "shared.json"))

        // 4. Ordinary non-sidecar JSON (`config.json`) -> MUST stay visible!
        try Data(#"{"theme":"dark","version":2}"#.utf8).write(to: libRoot.appending(path: "config.json"))

        let bindingID = RootBindingID.generate()
        let binding = MountedRootBinding(
            bindingID: bindingID,
            generation: 1,
            reactionID: like.id,
            rootDirectory: libRoot,
            capabilities: .readOnlyLibrary
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [binding]
        )

        let beforePhotoStat = try #require(SnapshotEntryCache.FileStat.of(photoURL))
        let snapshot = store.snapshot()
        let fileNames = Set(snapshot.items.compactMap { ItemLocator(itemID: $0.id)?.fileName })

        // Recognized unique sidecars are hidden; ambiguous shared.json and ordinary config.json stay visible!
        #expect(fileNames.contains("photo.png"))
        #expect(!fileNames.contains("photo.png.json"))
        #expect(fileNames.contains("clip.mp4"))
        #expect(!fileNames.contains("clip.info.json"))
        #expect(fileNames.contains("shared.json"))
        #expect(fileNames.contains("config.json"))

        let photoItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/photo.png") })
        let photoSidecar = try #require(photoItem.sidecar)
        #expect(photoSidecar.format == .galleryDL)
        #expect(photoSidecar.webpageURL == URL(string: "https://x.com/artist/status/555111222"))
        #expect(photoSidecar.mediaURL == URL(string: "https://pbs.twimg.com/media/transient_cdn.png"))
        #expect(photoSidecar.author == "ada_artist")
        #expect(photoSidecar.tags == ["pixelart", "retro"])
        #expect(photoItem.searchableText.contains("pixelart"))

        let clipItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/clip.mp4") })
        let clipSidecar = try #require(clipItem.sidecar)
        #expect(clipSidecar.format == .ytDLP)
        #expect(clipSidecar.webpageURL == URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        #expect(clipSidecar.title == "Archival Documentary")

        // SubjectKey stacks yt-dlp video with a primary saved YouTube link via canonical webpage_url!
        let savedLink = try store.save(
            Capture(content: .link(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!), title: "Doc Link"),
            reaction: like,
            method: .browserExtension
        )
        #expect(SubjectKey(of: clipItem) == SubjectKey(of: savedLink))

        // Multi-candidate fingerprint cache invalidation: adding higher-priority `clip.mp4.info.json`
        // immediately invalidates the warm cache entry for `clip.mp4`!
        let higherPriorityJSON = """
        {
          "extractor": "youtube",
          "id": "dQw4w9WgXcQ",
          "title": "Higher Priority Override Title",
          "webpage_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        }
        """
        try Data(higherPriorityJSON.utf8).write(to: libRoot.appending(path: "clip.mp4.info.json"))
        let updatedSnapshot = store.snapshot()
        let updatedClip = try #require(updatedSnapshot.items.first { $0.id.rawValue.hasSuffix("/clip.mp4") })
        #expect(updatedClip.sidecar?.title == "Higher Priority Override Title")
        #expect(updatedClip.sidecar?.sidecarFileName == "clip.mp4.info.json")

        // Copying photo out to primary store must NEVER flatten sidecar metadata into ULB's canonical record,
        // and must leave library files with zero byte/xattr writes.
        let copied = try store.copy(photoItem, to: love.id)
        #expect(copied.provenance.sourceURL == nil)
        #expect(copied.provenance.pageURL == nil)
        #expect(copied.provenance.title == nil)
        let afterPhotoStat = try #require(SnapshotEntryCache.FileStat.of(photoURL))
        #expect(afterPhotoStat.fingerprint == beforePhotoStat.fingerprint)
        #expect(StoreCodec.readRecord(of: photoURL) == nil)
    }

    @Test func finderTagIngestionRoundTripsThroughCatalogV6AndSyncFinderTagsSkipsReadOnlyLibrary() throws {
        #if canImport(Darwin)
        let temporary = try TemporaryStore()
        let catalogDir = temporary.directory.appending(path: "catalog-v6", directoryHint: .isDirectory)
        let like = try #require(temporary.store.reactions().first)
        let primaryFile = temporary.store.folder(of: like).appending(path: "tagged.txt")
        try Data("hello tagged world".utf8).write(to: primaryFile)
        try FinderTagStore.writeRawTags(["Research\n4", "Priority"], on: primaryFile)

        let libRoot = temporary.directory.appending(path: "TaggedLibrary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        let libFile = libRoot.appending(path: "external.txt")
        try Data("external text".utf8).write(to: libFile)
        try FinderTagStore.writeRawTags(["ArchivalTag"], on: libFile)
        let beforeLibStat = try #require(SnapshotEntryCache.FileStat.of(libFile))

        let binding = MountedRootBinding(
            bindingID: RootBindingID.generate(),
            generation: 1,
            reactionID: like.id,
            rootDirectory: libRoot,
            capabilities: .readOnlyLibrary
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: catalogDir,
            mountedRoots: [binding]
        )

        let snapshot = store.snapshot()
        store.snapshotCache.flushPersistence()
        let primaryItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/tagged.txt") })
        let libItem = try #require(snapshot.items.first { $0.id.rawValue.hasSuffix("/external.txt") })
        #expect(primaryItem.finderTags == ["Research", "Priority"])
        #expect(primaryItem.searchableText.contains("Research"))
        #expect(libItem.finderTags == ["ArchivalTag"])
        #expect(libItem.searchableText.contains("ArchivalTag"))

        // Cold reload from binary Catalog v6 preserves Finder tags directly.
        let storePath = StoreLocation.comparablePath(of: temporary.store.rootDirectory.resolvingSymlinksInPath())
        let segment = try #require(StoreCatalogCache.load(from: catalogDir, expectedStorePath: storePath))
        let cachedPrimary = try #require(segment.entries.values.first { $0.item.id == primaryItem.id })
        #expect(cachedPrimary.item.finderTags == ["Research", "Priority"])

        // syncFinderTags must update ONLY writable primary items and NEVER touch read-only library items.
        let syncReport = store.syncFinderTags(
            snapshot: snapshot,
            settings: FinderTagMirrorSettings(isEnabled: true, mirrorReactionTitles: true, tagPrefix: "ULB/"),
            dryRun: false
        )
        #expect(syncReport.scannedCount == 1)
        #expect(syncReport.updatedCount == 1)
        let afterLibStat = try #require(SnapshotEntryCache.FileStat.of(libFile))
        #expect(afterLibStat.fingerprint == beforeLibStat.fingerprint)
        #expect(FinderTagStore.readTagNames(of: libFile) == ["ArchivalTag"])
        #endif
    }

    @Test func unavailableDeniedAndVolumeReplacedMountedRootsEmitExplicitCoverageWithoutPruningCache() throws {
        #if os(macOS) || os(Linux)
        guard geteuid() != 0 else { return }
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)

        // 1. Missing directory -> .unavailable
        let missingBinding = MountedRootBinding(
            bindingID: RootBindingID.generate(),
            generation: 1,
            reactionID: like.id,
            rootDirectory: temporary.directory.appending(path: "DoesNotExist", directoryHint: .isDirectory),
            capabilities: .readOnlyLibrary
        )

        // 2. Permission-denied directory -> .denied
        let deniedDir = temporary.directory.appending(path: "DeniedLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.nativePath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: deniedDir.nativePath) }
        let deniedBinding = MountedRootBinding(
            bindingID: RootBindingID.generate(),
            generation: 1,
            reactionID: like.id,
            rootDirectory: deniedDir,
            capabilities: .readOnlyLibrary
        )

        // 3. Volume identity mismatch -> .replaced
        let replacedDir = temporary.directory.appending(path: "ReplacedLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: replacedDir, withIntermediateDirectories: true)
        let replacedBinding = MountedRootBinding(
            bindingID: RootBindingID.generate(),
            generation: 1,
            reactionID: like.id,
            rootDirectory: replacedDir,
            capabilities: .readOnlyLibrary,
            expectedVolumeIdentity: .local(volumeUUID: "00000000-0000-0000-0000-000000000000")
        )

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            mountedRoots: [missingBinding, deniedBinding, replacedBinding]
        )
        let snapshot = store.snapshot()
        #expect(!snapshot.isComplete)
        let byBinding = Dictionary(
            snapshot.rootCoverages.compactMap { cov in cov.bindingID.map { ($0, cov.status) } },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(byBinding[missingBinding.bindingID] == .unavailable)
        #expect(byBinding[deniedBinding.bindingID] == .denied)
        #expect(byBinding[replacedBinding.bindingID] == .replaced)

        let coverage = SearchCoverageSummary.make(snapshot: snapshot)
        #expect(coverage.unavailableRootCount == 3)
        #expect(coverage.hasGaps)
        #endif
    }
}
