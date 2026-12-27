// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonMacOS
import Testing

/// M3b macOS continuity tests:
/// - `HistoryUndoStack.rebase(using:)` re-keys undo/redo items across migrations
/// - Occurrence-identity verification before reversal
/// - Deferred offline reversals preserved until mounted root reconnects
@MainActor
@Suite struct ArchivalM3bMacOSTests {
    @Test func undoStackRebasesAcrossOccurrenceMappingsVerifiesIdentityAndPreservesOfflineReversals() throws {
        let like = ReactionID("thumbs-up")
        let love = ReactionID("heart")
        let bindingID = RootBindingID.generate()
        let oldLocator = ItemLocator.primary(reactionFolder: "❤️ Love", relativeComponents: ["photo.png"])
        let newLocator = ItemLocator.mounted(
            reactionFolder: "❤️ Love",
            bindingID: bindingID,
            relativeComponents: ["ULB Archive", "photo.png"]
        )

        let movedItem = Item(
            id: oldLocator.itemID,
            reactionIdentifier: love,
            payload: .image(fileName: "photo.png"),
            provenance: Provenance(method: .drop),
            captureDate: Date()
        )
        var stack = HistoryUndoStack()
        stack.record(.moves([.init(item: movedItem, previousReactionIdentifier: like)]))

        let destVersion = PhysicalFileVersion(
            volume: .local(volumeUUID: "VOL-123"),
            fileID: 42,
            fileSize: 1024,
            mtimeNs: 1000,
            ctimeNs: 1000
        )
        let mapping = OccurrenceMapping(
            oldLocator: oldLocator,
            newLocator: newLocator,
            itemUUID: UUID(),
            oldFileVersion: nil,
            newFileVersion: destVersion,
            verifiedRawSHA256: String(repeating: "c", count: 64)
        )
        stack.rebase(using: [mapping])

        // Undo entry now references the migrated mounted ItemID.
        let poppedValue = stack.popUndo()
        let popped = try #require(poppedValue)
        #expect(popped.referencedItems.map(\.id) == [newLocator.itemID])

        // Occurrence identity check accepts matching file version and rejects mutated file.
        let rebasedItem = try #require(popped.referencedItems.first)
        #expect(stack.verifiesOccurrenceIdentity(of: rebasedItem, currentVersion: destVersion))
        let alteredVersion = PhysicalFileVersion(
            volume: .local(volumeUUID: "VOL-123"),
            fileID: 42,
            fileSize: 2048,
            mtimeNs: 2000,
            ctimeNs: 2000
        )
        #expect(!stack.verifiesOccurrenceIdentity(of: rebasedItem, currentVersion: alteredVersion))
        #expect(!stack.verifiesOccurrenceIdentity(of: rebasedItem, currentVersion: nil))

        // Deferring an offline reversal preserves it safely until the root becomes available again.
        stack.deferOfflineReversal(popped)
        #expect(stack.pendingOfflineReversals.count == 1)
        let reclaimedOffline = stack.reclaimAvailableOfflineReversals { _ in false }
        #expect(reclaimedOffline == 0)
        #expect(stack.pendingOfflineReversals.count == 1)
        let reclaimedOnline = stack.reclaimAvailableOfflineReversals { _ in true }
        #expect(reclaimedOnline == 1)
        #expect(stack.pendingOfflineReversals.isEmpty)
        #expect(stack.undoableChanges.count == 1)
    }
}
