// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// What the history does to items, shared by the keyboard, the cells and their menu.
@MainActor
enum HistoryActions {
    static func open(_ items: [Item], in history: History) {
        for item in items {
            history.desktop.openURL(history.openableURL(of: item))
        }
    }

    /// Shows the items' files in the Finder, and of a stack every file of it.
    static func showInFinder(_ items: [Item], in history: History) {
        history.desktop.revealInFinder(history.stackedItems(of: items).map { history.fileURL(of: $0) })
    }

    /// What the command that removes the items is called: it says how many writable files go
    /// when that is more than the cells chosen.
    static func moveToTrashTitle(of items: [Item], in history: History) -> String {
        let fileCount = history.removableItems(for: items).count
        return fileCount > items.count ? String(localized: "Move \(fileCount) Files to Trash", bundle: .module) : String(localized: "Move to Trash", bundle: .module)
    }

    static func moveToTrash(_ items: [Item], in history: History) {
        guard !items.isEmpty else { return }
        history.enqueueUserMutation { try await history.remove(items) }
    }

    static func move(_ items: [Item], to reaction: Reaction, in history: History) {
        guard !items.isEmpty else { return }
        history.enqueueUserMutation { try await history.move(items, to: reaction.id) }
    }

    static func moveReviewedItem(to reaction: Reaction, in history: History) {
        history.enqueueUserMutation { try await history.moveReviewedItem(to: reaction.id) }
    }

    static func removeReviewedItem(in history: History) {
        history.enqueueUserMutation { try await history.removeReviewedItem() }
    }

    static func undo(in history: History) {
        history.enqueueUserMutation { try await history.undo() }
    }

    static func redo(in history: History) {
        history.enqueueUserMutation { try await history.redo() }
    }

    static func copyText(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func discordDigest(
        for items: [Item],
        heading: String? = nil,
        in history: History,
        target: SessionDigestFormatter.DeliveryTarget = .clipboard,
        maximumPartLength: Int = SessionDigestFormatter.defaultMaximumPartLength
    ) -> DiscordSittingDigest {
        var reactionsByID: [ReactionID: Reaction] = [:]
        for item in items {
            if reactionsByID[item.reactionIdentifier] == nil, let reaction = history.reaction(of: item) {
                reactionsByID[item.reactionIdentifier] = reaction
            }
        }
        return SessionDigestFormatter.format(
            items: items,
            heading: heading,
            reactionsByID: reactionsByID,
            target: target,
            maximumPartLength: maximumPartLength
        )
    }

    static func copyDiscordDigestPart(
        _ digest: DiscordSittingDigest,
        partIndex: Int = 0,
        to pasteboard: NSPasteboard = .general
    ) {
        guard digest.parts.indices.contains(partIndex) else { return }
        copyText(digest.parts[partIndex], to: pasteboard)
    }

    /// Moves the items a drag within the history carries to a reaction. Returns whether
    /// the drag carries any, which is known before they are read.
    static func move(itemsDraggedIn providers: [NSItemProvider], to reaction: Reaction, in history: History) -> Bool {
        let type = History.draggedItemsType.identifier
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type) }) else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            guard let data else { return }
            Task { @MainActor in move(history.items(inDraggedItemsData: data), to: reaction, in: history) }
        }
        return true
    }

    /// Makes a change to the history, shows why when it fails, and has Quick Look
    /// follow the selection the change leaves.
    static func perform(in history: History, _ change: () throws -> Void) {
        do {
            try change()
        } catch {
            history.desktop.presentError(error)
        }
        history.desktop.reloadQuickLook()
    }
}

/// What a person does to an item wherever the history shows it, in a cell of the grid
/// or on a row of the list: a click selects it, a double click opens it, dragging
/// carries it, and a secondary click gives its menu.
struct ItemInteraction: ViewModifier {
    let item: Item
    let history: History
    let isSelected: Bool
    /// Called on a click, so the items take the keyboard.
    let onClick: () -> Void

    func body(content: Content) -> some View {
        content
            .onTapGesture { click() }
            .onDrag { dragProvider }
            .contextMenu { menu }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    /// A click selects; Command adds or removes; Shift selects the run; a double click opens.
    private func click() {
        onClick()
        let event = NSApp.currentEvent
        if (event?.clickCount ?? 1) >= 2 {
            history.select(item.id)
            HistoryActions.open([item], in: history)
            return
        }
        let flags = event?.modifierFlags ?? []
        history.select(item.id, toggling: flags.contains(.command), extending: flags.contains(.shift))
        history.desktop.reloadQuickLook()
    }

    @ViewBuilder private var menu: some View {
        let targets = history.targets(of: item)
        Button(String(localized: "Open", bundle: .module)) { HistoryActions.open(targets, in: history) }
        Button(String(localized: "Quick Look", bundle: .module)) {
            if !history.selection.contains(item.id) { history.select(item.id) }
            history.desktop.toggleQuickLook()
        }
        Button(String(localized: "Show in Finder", bundle: .module)) { HistoryActions.showInFinder(targets, in: history) }
        Button(String(localized: "Review from Here", bundle: .module)) { history.beginReview(at: item) }
        if targets.count == 1 {
            Button(String(localized: "Inspect", bundle: .module)) {
                if !history.selection.contains(item.id) { history.select(item.id) }
                history.inspectorScrollTarget = nil
                history.isInspecting = true
            }
            if history.features.isSemanticSearchAvailable {
                Button(String(localized: "Find Related", bundle: .module)) {
                    if !history.selection.contains(item.id) { history.select(item.id) }
                    history.inspectorScrollTarget = ItemInspectorView.relatedSectionID
                    history.isInspecting = true
                }
            }
            if !history.nearDuplicateItemIDs(for: item.id).isEmpty {
                Button(String(localized: "Compare Near Duplicates…", bundle: .module)) {
                    history.beginDuplicateComparison(for: item)
                }
            }
            if let source = item.provenance.sourceURL {
                Button(String(localized: "Open Source Address", bundle: .module)) { history.desktop.openURL(source) }
            }
            if let page = item.provenance.pageURL {
                Button(String(localized: "Open Page", bundle: .module)) { history.desktop.openURL(page) }
            }
            if let ocrText = history.enrichment.ocrText(for: item.id), !ocrText.isEmpty {
                Button(String(localized: "Copy Text in Image", bundle: .module)) {
                    HistoryActions.copyText(ocrText)
                }
            }
            if history.features.isMarkdownExportAvailable,
               let reaction = history.reaction(of: item),
               let markdown = history.markdownExport.markdown(
                   for: item,
                   reaction: reaction,
                   store: history.store,
                   enrichment: history.enrichment
               ) {
                Button(String(localized: "Copy as Markdown", bundle: .module)) {
                    HistoryActions.copyText(markdown)
                }
            }
            if case .link = item.payload, history.features.isLinkSnapshottingAvailable {
                if let snapshot = history.offlineSnapshot(for: item) {
                    Button(String(localized: "Show Offline Snapshot", bundle: .module)) {
                        history.revealItem(snapshot.id)
                    }
                } else {
                    Button(String(localized: "Save Offline Snapshot", bundle: .module)) {
                        Task { @MainActor in
                            await history.saveOfflineSnapshotPresentingErrors(of: item)
                        }
                    }
                }
            }
        }
        if targets.count == 1 {
            Button(String(localized: "Copy for Discord", bundle: .module)) {
                let digest = HistoryActions.discordDigest(for: targets, in: history)
                HistoryActions.copyDiscordDigestPart(digest)
            }
        } else {
            let discordDigest = HistoryActions.discordDigest(for: targets, in: history)
            if discordDigest.parts.count == 1 {
                Button(String(localized: "Copy Selection for Discord", bundle: .module)) {
                    HistoryActions.copyDiscordDigestPart(discordDigest)
                }
            } else if discordDigest.parts.count > 1 {
                Menu(String(localized: "Copy Selection for Discord", bundle: .module)) {
                    ForEach(Array(discordDigest.parts.enumerated()), id: \.offset) { index, _ in
                        Button(String(localized: "Copy Part \(index + 1) of \(discordDigest.parts.count)", bundle: .module)) {
                            HistoryActions.copyDiscordDigestPart(discordDigest, partIndex: index)
                        }
                    }
                }
            }
        }
        if history.webhooks != nil {
            Button(String(localized: "Send to Discord…", bundle: .module)) {
                history.beginDiscordSend(for: targets)
            }
            if targets.count > 1 {
                Button(String(localized: "Send Selection as Discord Digest…", bundle: .module)) {
                    history.beginDiscordDigestSend(for: targets)
                }
            }
        }
        Divider()
        // External reaction records and read-only library items are copied, leaving originals untouched.
        let copyOnly = targets.allSatisfy { history.isRecord($0) || !history.canDelete($0) }
        Menu(copyOnly ? String(localized: "Copy To", bundle: .module) : String(localized: "Move To", bundle: .module)) {
            ForEach(history.reactions) { reaction in
                Button {
                    HistoryActions.move(targets, to: reaction, in: history)
                } label: {
                    Label { Text(reaction.title) } icon: { Image(nsImage: history.catalog.image(of: reaction, side: 16)) }
                }
                // The reaction every writable item is already under (read-only library items can always be copied into their reaction's primary folder).
                .disabled(targets.allSatisfy { history.canDelete($0) && $0.reactionIdentifier == reaction.id })
            }
        }
        Button(HistoryActions.moveToTrashTitle(of: targets, in: history), role: .destructive) {
            HistoryActions.moveToTrash(targets, in: history)
        }
        .disabled(history.removableItems(for: targets).isEmpty)
    }

    /// What dragging the item carries: for another application the file, the address
    /// or the text, and for the history which of its items they are.
    var dragProvider: NSItemProvider {
        let provider: NSItemProvider
        switch item.payload {
        case .link(let url):
            provider = NSItemProvider(object: url as NSURL)
        case .text(let preview):
            let full = (history.byteCount(of: item) ?? Int.max) > preview.utf8.count
                ? (history.store.fullText(of: item) ?? preview)
                : preview
            provider = NSItemProvider(object: full as NSString)
        case .image, .file:
            provider = NSItemProvider(contentsOf: history.fileURL(of: item)) ?? NSItemProvider()
        }
        // For the history's own sidebar: which items are dragged, the whole selection
        // when the item is in it.
        let dragged = history.draggedItemsData(startingAt: item)
        provider.registerDataRepresentation(forTypeIdentifier: History.draggedItemsType.identifier, visibility: .all) { completion in
            completion(dragged, nil)
            return nil
        }
        return provider
    }
}
