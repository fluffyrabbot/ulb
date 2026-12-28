// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

extension History {
    // MARK: - Review Mode

    /// The item a review shows: the first selected of those shown, else the first shown.
    var reviewedItem: Item? {
        selectedItems.first ?? visibleItems.first
    }

    /// The files the reviewed cell stands for: of a stack every one, else the item itself.
    var reviewedFiles: [Item] {
        guard let item = reviewedItem else { return [] }
        return stack(of: item)?.items ?? [item]
    }

    /// The file a review shows: the reviewed item, or the file of its stack stepped to.
    var reviewedFile: Item? {
        guard let item = reviewedItem else { return nil }
        let files = reviewedFiles
        guard let place = reviewedFilePlace, place.cover == item.id, files.indices.contains(place.index) else { return item }
        return files[place.index]
    }

    /// The shown file's place among the reviewed stack's files, counted from 1, and how
    /// many there are. Nil for an item that is no stack.
    var reviewedFilePosition: (place: Int, count: Int)? {
        guard let shown = reviewedFile else { return nil }
        let files = reviewedFiles
        guard files.count > 1, let index = files.firstIndex(where: { $0.id == shown.id }) else { return nil }
        return (index + 1, files.count)
    }

    /// Shows the file after the shown one (`offset` 1) or before it (-1) in the reviewed
    /// stack, stopping at either end. Returns false for an item that is no stack.
    @discardableResult
    func reviewFile(by offset: Int) -> Bool {
        guard let item = reviewedItem, let position = reviewedFilePosition else { return false }
        let index = min(max(position.place - 1 + offset, 0), position.count - 1)
        reviewedFilePlace = (item.id, index)
        return true
    }

    /// Returns the human-readable Rediscover resurfacing reason for `itemID`, when active.
    func rediscoverReason(for itemID: Item.ID) -> String? {
        rediscoverEntries.first(where: { $0.itemID == itemID })?.reason
    }

    func beginReview(
        rediscovering entries: [RediscoverEntry],
        whileAvailable isAvailable: @escaping @MainActor @Sendable () -> Bool
    ) {
        withBatchedQueryRefresh {
            isRediscoverAvailable = isAvailable
            rediscoverEntries = entries
            section = .rediscover
            selection = []
            refreshQuery()
            beginReview()
        }
    }

    /// The reviewed item's place among the items shown, counted from 1, and how many
    /// are shown.
    var reviewPosition: (place: Int, count: Int)? {
        let shown = visibleItems
        guard let item = reviewedItem, let index = visibleIndexByID[item.id] else { return nil }
        return (index + 1, shown.count)
    }

    /// Starts a review at the first selected item, or at the first item shown.
    func beginReview() {
        isReviewing = true
        selectReviewedItem()
    }

    /// Starts a review at an item shown.
    func beginReview(at item: Item) {
        select(item.id)
        beginReview()
    }

    /// Shows a section and starts a review at its first item.
    func beginReview(of section: HistorySection) {
        self.section = section
        selection = []
        beginReview()
    }

    /// Ends the review; the item it showed stays selected.
    func endReview() {
        selectReviewedItem()
        isReviewing = false
    }

    /// Makes the reviewed item the one selected item, which Quick Look and the keys go by.
    func selectReviewedItem() {
        if let item = reviewedItem, selection != [item.id] { select(item.id) }
    }

    /// Shows the item after the reviewed one (`offset` 1) or before it (-1), stopping
    /// at either end. The reviewed item is kept as it is.
    func review(by offset: Int) {
        selectReviewedItem()
        moveSelection(by: offset)
    }

    /// Moves the reviewed item to a reaction and shows the item that followed it. The
    /// reaction it is under already keeps it there and goes on the same way, so each
    /// item is answered with one key.
    func moveReviewedItem(to reactionIdentifier: ReactionID) async throws {
        guard let item = reviewedItem else { return }
        selectReviewedItem()
        let count = visibleItems.count
        let sessionID = self.sessionID
        try await move([item], to: reactionIdentifier)
        guard self.sessionID == sessionID, isReviewing else { return }
        // An item still shown is still selected, so the review steps past it. One that
        // has left the items shown, as under the reaction it left, has already given
        // the selection to the item that followed.
        if visibleItems.count == count { moveSelection(by: 1) }
    }

    /// Moves the currently displayed reviewed file to the Trash (never silently sweeping
    /// other saves in a visual stack or bypassing read-only root protection).
    func removeReviewedItem() async throws {
        guard let target = reviewedFile ?? reviewedItem else { return }
        guard canDelete(target) else {
            throw RootOperationError.readOnlyRoot(
                bindingID: ItemLocator(itemID: target.id)?.bindingID,
                operation: "trash items"
            )
        }
        // When stepping through individual files of a stack in Review, remove only the displayed file;
        // for a non-stacked item, remove it directly.
        try await performMutation([.trash(target)])
    }
}
