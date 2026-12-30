// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonApplicationInterface
import LikeButtonCore
import UniformTypeIdentifiers

extension History {
    // MARK: - List Formatting & Ordering

    /// The size of an item's file in bytes; nil for a folder, and for a file that
    /// cannot be read.
    func byteCount(of item: Item) -> Int? { contents.byteCount(of: item) }
    func modificationDate(of item: Item) -> Date? { contents.modificationDate(of: item) }

    func text(in column: HistoryColumn, of item: Item) -> String? {
        formatter.text(
            in: column,
            of: item,
            resolvedTitle: contents.index.titlesByID[item.id],
            reactionTitle: reaction(of: item)?.title,
            fileSize: byteCount(of: item)
        )
    }

    func formattedCaptionDate(of date: Date, includeDate: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        formatter.captionDate(of: date, includeDate: includeDate, now: now, calendar: calendar)
    }

    static func savedText(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        ItemFormatter.savedText(of: date, now: now, calendar: calendar)
    }

    /// Sorts the list by a column, as a click on its heading does.
    func sort(by column: HistoryColumn) {
        if layout == .list, isOrderedByRelevance {
            withBatchedQueryRefresh {
                listSortOverridesRelevance = false
                searchRanking = .newestFirst
                if column == .date {
                    sort = .newestFirst
                } else {
                    sort = sort.choosing(column)
                }
            }
            return
        }
        sort = sort.choosing(column)
    }

    /// Everything a search looks through for an item.
    func searchableText(of item: Item) -> String {
        contents.index.searchableTextByID[item.id] ?? HistoryIndex.searchableText(of: item)
    }

    // MARK: - Private-Build Additions & Programmatic Reveal

    /// The commands a private build adds at `placement` that are available now.
    func commands(at placement: HistoryCommand.Placement) -> [HistoryCommand] {
        additions.commands.filter { command in command.placement == placement && features.allows { command.isAvailable(self) } }
    }

    /// The available command that Command with `key` performs in the window.
    func command(forKeyEquivalent key: Character) -> HistoryCommand? {
        additions.commands.first { command in command.keyEquivalent == key && features.allows { command.isAvailable(self) } }
    }

    func present(_ sheet: HistorySheet) {
        activeSheet = .added(sheet)
    }

    func noteEnrichmentChanged() {
        enrichmentGeneration &+= 1
    }

    var storeSnapshot: StoreSnapshot {
        StoreSnapshot(
            reactions: contents.reactions + catalog.externalReactions,
            groups: catalog.groups,
            items: contents.items,
            fileSizes: contents.fileSizes,
            modificationDates: contents.modificationDates,
            datalessItems: contents.datalessItems,
            contentDigests: contents.index.contentDigestsByID,
            unreadableFolders: contents.unreadableFolders,
            rootCoverages: contents.rootCoverages,
            ambiguousItemIDs: contents.ambiguousItemIDs
        )
    }

    /// Selects and scrolls to an item anywhere in the current store, mapping stack members to
    /// their cover cell and routing unlisted external records to their site reaction folder.
    func revealItem(_ itemID: Item.ID) {
        guard let target = index.itemsByID[itemID] else { return }
        discardSearchDraft()
        let current = queryOutput
        if applyRevealSelection(for: itemID, in: current) {
            pendingRevealItemID = nil
            return
        }
        let isListedInAll = index.listedItems.contains { $0.id == itemID }
        let targetSection: HistorySection = isListedInAll ? .all : .reaction(target.reactionIdentifier)
        let needsSearchClear = !searchText.isEmpty
        let needsVisualFilterClear = !visualFilter.isEmpty
        let needsEntityFilterClear = !entityFilter.isEmpty
        let needsSectionChange = section != targetSection
        guard needsSearchClear || needsVisualFilterClear || needsEntityFilterClear || needsSectionChange else {
            pendingRevealItemID = nil
            return
        }
        withBatchedQueryRefresh {
            isApplyingProgrammaticReveal = true
            pendingRevealItemID = itemID
            if needsSearchClear { searchText = "" }
            if needsVisualFilterClear { visualFilter = VisualFilter() }
            if needsEntityFilterClear { entityFilter = EntityFilter() }
            if needsSectionChange { section = targetSection }
            isApplyingProgrammaticReveal = false
        }
    }

    @discardableResult
    func applyRevealSelection(for itemID: Item.ID, in output: HistoryQuery.Output) -> Bool {
        let coverID: Item.ID
        if output.indexByID[itemID] != nil {
            coverID = itemID
        } else if let mappedCover = output.coverByMemberID[itemID], output.indexByID[mappedCover] != nil {
            coverID = mappedCover
        } else {
            return false
        }
        let wasProgrammatic = isApplyingProgrammaticReveal
        isApplyingProgrammaticReveal = true
        select(coverID)
        isApplyingProgrammaticReveal = wasProgrammatic
        if isReviewing, let stack = output.stacksByCoverID[coverID],
           let memberIndex = stack.items.firstIndex(where: { $0.id == itemID }) {
            reviewedFilePlace = (coverID, memberIndex)
        }
        revealedItemID = coverID
        return true
    }

    // MARK: - Dragging Within History

    /// The type of what a drag of the history's items carries for the history itself:
    /// the identifiers of the dragged items, as JSON. It is a type the system makes
    /// from a tag, the same in every process, and so needs no declaration: a drop is
    /// handed only data of a type the system knows, and a type the application
    /// declared would be known only where its bundle is registered, which a build run
    /// from its build folder, or a test, may not be. No other application reads it.
    static let draggedItemsType = UTType(tag: "universal-like-button-history-items", tagClass: .filenameExtension, conformingTo: .data)!

    private static let dragEncoder = JSONEncoder()

    /// What a drag that starts on an item carries for the history: the identifiers of
    /// the selection when the item is in it, as in the Finder, else the item's alone.
    func draggedItemsData(startingAt item: Item) -> Data {
        (try? Self.dragEncoder.encode(DragPayload(sessionID: sessionID, ids: targets(of: item).map(\.id)))) ?? Data()
    }

    struct DragPayload<Identifier: Codable>: Codable {
        let sessionID: UUID
        let ids: [Identifier]
    }

    /// Resolves only drags from this activation of the store.
    func items(inDraggedItemsData data: Data) -> [Item] {
        guard let payload = try? StoreCodec.decoder.decode(DragPayload<Item.ID>.self, from: data),
              payload.sessionID == sessionID else { return [] }
        return payload.ids.compactMap { contents.index.itemsByID[$0] }
    }

    // MARK: - Describing Items

    nonisolated static func kind(of item: Item) -> ItemKind { ItemFormatter.kind(of: item) }
    nonisolated static func isVideo(fileName: String) -> Bool { ItemFormatter.isVideo(fileName: fileName) }
    nonisolated static func title(of item: Item) -> String { ItemFormatter.title(of: item) }

    /// The reaction an item is filed under.
    func reaction(of item: Item) -> Reaction? { contents.reaction(of: item) }

    /// The reactions the cell of an item is marked with: those the saves of a stack are
    /// under, that of the newest save first, and of any other item its own.
    func reactions(markingCellOf item: Item) -> [Reaction] {
        guard let stack = stack(of: item) else { return reaction(of: item).map { [$0] } ?? [] }
        return stack.reactionIdentifiers.compactMap { catalog.reaction($0) }
    }

    /// Whether the items shown are under more than one reaction, so that a cell too
    /// small for a caption is marked with its reaction. Under one, every mark would be
    /// the same.
    var showsSeveralReactions: Bool { queryOutput.showsSeveralReactions }

    func details(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        let details = formatter.details(
            of: item,
            resolvedTitle: contents.index.titlesByID[item.id],
            reactionTitle: reaction(of: item)?.title,
            now: now,
            calendar: calendar
        )
        guard let stack = stack(of: item) else { return details }
        return "\(details) · \(stack.summary)"
    }

    /// What the line under the grid says of the selection: the details of the one
    /// selected item where cells carry no caption, else how many are selected, and
    /// nothing when none is.
    func selectionSummary(showingCaptions: Bool) -> String {
        let selected = selectedItems
        if selected.count == 1, !showingCaptions, let item = selected.first { return details(of: item) }
        return selected.isEmpty ? "" : String(localized: "\(selected.count) selected", bundle: .module)
    }
}
