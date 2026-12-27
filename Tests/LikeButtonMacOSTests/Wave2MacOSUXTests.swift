// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct Wave2MacOSUXTests {
    @Test func digitsOneThroughNineTargetOnlyPinnedButtonReactionsIgnoringArchiveOnlyBuckets() throws {
        let pinned1 = Reaction.standard[0]
        let pinned2 = Reaction.standard[1]
        let archiveBucket = Reaction(
            id: ReactionID("archive-bucket"),
            emoji: "🗂️",
            title: "Deep Archive",
            icon: ReactionIcon(name: "folder", tint: .blue),
            isArchiveOnly: true
        )
        let external = Reaction(
            id: ReactionID("x-like"),
            emoji: "❤️",
            title: "X Likes",
            icon: ReactionIcon(name: "heart", tint: .red),
            externalIdentifier: ExternalReaction.likeOnX.rawValue
        )

        let mixed = [archiveBucket, pinned1, external, pinned2]
        #expect(HistoryContent.reaction(numbered: "1", among: mixed) == pinned1)
        #expect(HistoryContent.reaction(numbered: "2", among: mixed) == pinned2)
        #expect(HistoryContent.reaction(numbered: "3", among: mixed) == nil)
        #expect(HistoryContent.reaction(numbered: "0", among: mixed) == nil)
    }

    @Test func historyContentsAndStoreSnapshotPreserveCoverageUnreadableAndAmbiguousMetadata() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let bindingID = RootBindingID.generate()
        let incompleteCoverage = RootCoverage(
            bindingID: bindingID,
            bindingGeneration: 1,
            kind: .library,
            status: .unavailable,
            reason: "External volume disconnected"
        )
        let ambiguousID = ItemID("\(like.folderName)/duplicate.txt")
        let snapshot = StoreSnapshot(
            reactions: [like],
            groups: [],
            items: [],
            unreadableFolders: ["Broken": "Permission denied"],
            rootCoverages: [incompleteCoverage],
            ambiguousItemIDs: [ambiguousID]
        )

        let history = History(store: temporary.store, snapshot: snapshot)
        #expect(history.contents.rootCoverages == [incompleteCoverage])
        #expect(history.contents.incompleteRootCoverages == [incompleteCoverage])
        #expect(history.contents.ambiguousItemIDs == [ambiguousID])
        #expect(history.contents.unreadableFolders == ["Broken": "Permission denied"])

        let rebuilt = history.storeSnapshot
        #expect(rebuilt.rootCoverages == [incompleteCoverage])
        #expect(rebuilt.ambiguousItemIDs == [ambiguousID])
        #expect(rebuilt.unreadableFolders == ["Broken": "Permission denied"])

        let summary = HistoryContent.incompleteRootsSummary([incompleteCoverage])
        #expect(summary.contains("offline or disconnected"))

        let searchNote = HistoryContent.searchCoverageNote(
            cloudOnlyItemCount: 0,
            truncatedPDFItemCount: 0,
            isIndexing: false,
            incompleteExternalRootCount: 1
        )
        #expect(searchNote?.contains("1 external library is offline or incomplete") == true)
    }

    @Test func acceptsScanRejectsStaleMountedRootGenerations() throws {
        let temporary = try TemporaryStore()
        let history = History(
            store: temporary.store,
            snapshot: StoreSnapshot(reactions: Reaction.standard, groups: [], items: [])
        )
        let bindingID = RootBindingID.generate()
        #expect(history.acceptsScan(sessionID: history.sessionID, revision: 0, mountedGenerations: [:]))
        #expect(!history.acceptsScan(sessionID: history.sessionID, revision: 0, mountedGenerations: [bindingID: 1]))
    }

    @Test func storageCustodyViewDistinguishesDisconnectedExternalRootsFromNotCreatedYet() {
        let disconnectedLibrary = CustodyLocation(
            id: "mounted-library-abcdef123456",
            label: "Library: NAS Photos",
            path: "/Volumes/NAS/Photos",
            custodyClass: .canonicalDurable,
            exists: false,
            byteCount: 0,
            itemCount: 0
        )
        let disconnectedReplica = CustodyLocation(
            id: "replica-abcdef123456",
            label: "Replica: BackupDrive",
            path: "/Volumes/Backup/ULB",
            custodyClass: .canonicalDurable,
            exists: false,
            byteCount: 0,
            itemCount: 0
        )
        let missingConfig = CustodyLocation(
            id: "config-site-checks",
            label: "Site button checks",
            path: "/Users/example/Library/Application Support/site-checks.json",
            custodyClass: .durableConfiguration,
            exists: false,
            byteCount: 0
        )

        #expect(StorageCustodyView.sizeDescription(for: disconnectedLibrary) == "Unavailable (disconnected)")
        #expect(StorageCustodyView.sizeDescription(for: disconnectedReplica) == "Unavailable (disconnected)")
        #expect(StorageCustodyView.sizeDescription(for: missingConfig) == "Not created yet")
    }

    @Test func validateLibraryAttachmentRejectsOverlappingStoreBeforeCreatingArchiveBuckets() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let bindings = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let beforeReactions = temporary.store.reactions()

        #expect(throws: RootBindingError.self) {
            try bindings.validateLibraryAttachment(
                directory: temporary.store.rootDirectory,
                to: temporary.store.identity,
                primaryStoreDirectory: temporary.store.rootDirectory,
                projections: [LibraryProjection(scope: .entireTree, reactionID: ReactionID("__planned-0"))]
            )
        }
        #expect(temporary.store.reactions() == beforeReactions)
    }
}
