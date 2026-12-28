// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

/// Phase 0 Custody & Data-Safety + Unified Lifecycle Core regression suite.
@Suite struct Phase0CustodyAndLifecycleTests {
    @Test func operationalDocumentsFailClosedOnCorruptionInsteadOfResettingToEmpty() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)

        // Corrupt root-bindings.json must throw and never overwrite the file with empty state.
        let bindingsURL = temporary.directory.appending(path: "corrupt-bindings.json")
        let corruptBytes = Data("{ not valid json".utf8)
        try corruptBytes.write(to: bindingsURL)
        let bindingStore = RootBindingStore(file: bindingsURL)
        let libDir = temporary.directory.appending(path: "Lib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) {
            _ = try bindingStore.attachLibrary(
                directory: libDir,
                to: storeID,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
            )
        }
        #expect(try Data(contentsOf: bindingsURL) == corruptBytes)
    }

    @Test func archiveVerifierRejectsEmptyManifestAndDetectsHiddenPackageTampering() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = try #require(temporary.store.reactions().first)
        _ = try temporary.store.save(Capture(content: .text("Present item"), title: "Item"), reaction: like, method: .clipboard)

        // Empty `roots: []` manifest must be INVALID, never `.verified`!
        let emptyManifest = ArchiveManifest(
            storeIdentity: temporary.store.identity?.description,
            scope: ArchiveManifest.Scope(includeMountedRoots: true),
            roots: [],
            entries: [],
            excluded: []
        )
        let emptyData = try JSONEncoder().encode(emptyManifest)
        let emptyReport = ArchiveVerifier.verify(manifestData: emptyData, against: temporary.store)
        #expect(emptyReport.status == .invalid)

        // Package bundle with a hidden file: tampering the hidden file must flip verify to `.changed`.
        let pkgDir = temporary.store.folder(of: like).appending(path: "notes.rtfd", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        try Data("visible".utf8).write(to: pkgDir.appending(path: "TXT.rtf"))
        let hiddenInPkg = pkgDir.appending(path: ".hidden-attachment")
        try Data("original-hidden".utf8).write(to: hiddenInPkg)

        let manifest = ArchiveVerifier.generateManifest(for: temporary.store)
        let manifestData = try JSONEncoder().encode(manifest)
        #expect(ArchiveVerifier.verify(manifestData: manifestData, against: temporary.store).status == .verified)

        try Data("tampered-hidden".utf8).write(to: hiddenInPkg)
        #expect(ArchiveVerifier.verify(manifestData: manifestData, against: temporary.store).status == .changed)
    }

    @Test func removeReactionRefusesToTrashWhenHiddenFileRemainsAfterRelocation() throws {
        let temporary = try TemporaryStore()
        let reactions = try temporary.store.prepareReactions()
        let source = try #require(reactions.first)
        let target = try #require(reactions.dropFirst().first)

        let sourceFolder = temporary.store.folder(of: source)
        let hiddenUserFile = sourceFolder.appending(path: ".secret-notes")
        try Data("do not trash me".utf8).write(to: hiddenUserFile)

        #expect(throws: StoreError.nonEmptyAfterRelocation(source.folderName)) {
            try temporary.store.removeReaction(source.id, movingItemsTo: target.id)
        }
        #expect(FileManager.default.fileExists(atPath: hiddenUserFile.nativePath))
    }

    @Test func liveCaptureMembershipProtectsUserDuplicatesFromWithdrawalAndHandlesNestedLayouts() throws {
        let temporary = try TemporaryStore()
        let postURL = URL(string: "https://x.com/ada/status/555666777")!
        let subject = try #require(ExternalReaction.likeOnX.subject(at: postURL))

        let recorded = try temporary.store.record(.likeOnX, givenTo: subject, title: "Tracked Like", date: Date())
        let original = try #require(recorded.first)
        let originalURL = temporary.store.fileURL(of: original)
        let reactionFolder = originalURL.deletingLastPathComponent()

        // User makes an independent Finder copy inside the same folder (carrying identical provenance & itemUUID).
        let duplicateURL = reactionFolder.appending(path: "User Copy - \(originalURL.lastPathComponent)")
        try FileManager.default.copyItem(at: originalURL, to: duplicateURL)

        let withdrawn = try temporary.store.withdraw(.likeOnX, from: subject)
        #expect(withdrawn == 1)
        #expect(!FileManager.default.fileExists(atPath: originalURL.nativePath))
        #expect(FileManager.default.fileExists(atPath: duplicateURL.nativePath), "Independent Finder duplicate must survive withdrawal!")

        // Nested external-reaction layout: record + deduplicate + withdraw works across subdirectories.
        let extReaction = try #require(temporary.store.reaction(holding: .likeOnX))
        try temporary.store.setWriteLayout(.yearMonth, of: extReaction.id)
        let nestedPost = URL(string: "https://x.com/ada/status/999000111")!
        let nestedSubject = try #require(ExternalReaction.likeOnX.subject(at: nestedPost))
        let nestedSaved = try temporary.store.record(.likeOnX, givenTo: nestedSubject, title: "Nested Like", date: Date())
        #expect(nestedSaved.count == 1)
        #expect(temporary.store.isOnRecord(nestedSubject, of: .likeOnX))
        #expect(try temporary.store.record(.likeOnX, givenTo: nestedSubject, title: "Dup").isEmpty)
        #expect(try temporary.store.withdraw(.likeOnX, from: nestedSubject) == 1)
        #expect(!temporary.store.isOnRecord(nestedSubject, of: .likeOnX))
    }

    @Test func itemExportPrimaryOnlyExcludesMountedLibraryItemsAndCoverages() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        let primarySaved = try temporary.store.save(Capture(content: .text("Primary only"), title: "Primary"), reaction: like, method: .clipboard)

        let libDir = temporary.directory.appending(path: "ExtLib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
        try Data("Mounted external text".utf8).write(to: libDir.appending(path: "mounted.txt"))

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "bindings.json"))
        _ = try bindingStore.attachLibrary(
            directory: libDir,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            rootBindingStore: bindingStore
        )

        let pipeAll = Pipe()
        let reportAll = try ItemExport.writeDetailed(store, to: pipeAll.fileHandleForWriting, filter: .init(includeMountedRoots: true))
        try pipeAll.fileHandleForWriting.close()
        #expect(reportAll.exportedCount == 2)

        let pipePrimary = Pipe()
        let reportPrimary = try ItemExport.writeDetailed(store, to: pipePrimary.fileHandleForWriting, filter: .init(includeMountedRoots: false))
        try pipePrimary.fileHandleForWriting.close()
        let dataPrimary = pipePrimary.fileHandleForReading.readDataToEndOfFile()
        let textPrimary = String(data: dataPrimary, encoding: .utf8) ?? ""
        #expect(reportPrimary.exportedCount == 1)
        #expect(textPrimary.contains(primarySaved.id.rawValue))
        #expect(!textPrimary.contains(".mount/"))
    }
}
