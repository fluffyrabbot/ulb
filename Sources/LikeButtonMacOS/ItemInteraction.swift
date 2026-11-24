import AppKit
import LikeButtonCore
import SwiftUI

/// What the history does to items, shared by the keyboard, the cells and their menu.
@MainActor
enum HistoryActions {
    static var presentError: (any Error) -> Void = { NSAlert(error: $0).runModal() }
    static var reloadQuickLook: () -> Void = { QuickLook.reloadIfVisible() }

    static func open(_ items: [Item], in history: History) {
        for item in items { NSWorkspace.shared.open(history.openableURL(of: item)) }
    }

    static func showInFinder(_ items: [Item], in history: History) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map { history.store.fileURL(of: $0) })
    }

    static func moveToTrash(_ items: [Item], in history: History) {
        guard !items.isEmpty else { return }
        perform { try history.remove(items) }
    }

    static func move(_ items: [Item], to reaction: Reaction, in history: History) {
        guard !items.isEmpty else { return }
        perform { try history.move(items, to: reaction.id) }
    }

    static func moveReviewedItem(to reaction: Reaction, in history: History) {
        perform { try history.moveReviewedItem(to: reaction.id) }
    }

    static func removeReviewedItem(in history: History) {
        perform { try history.removeReviewedItem() }
    }

    static func undo(in history: History) {
        perform { try history.undo() }
    }

    static func redo(in history: History) {
        perform { try history.redo() }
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
    static func perform(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            presentError(error)
        }
        reloadQuickLook()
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
        QuickLook.reloadIfVisible()
    }

    @ViewBuilder private var menu: some View {
        let targets = history.targets(of: item)
        Button("Open") { HistoryActions.open(targets, in: history) }
        Button("Quick Look") {
            if !history.selection.contains(item.id) { history.select(item.id) }
            QuickLook.toggle()
        }
        Button("Show in Finder") { HistoryActions.showInFinder(targets, in: history) }
        Button("Review from Here") { history.beginReview(at: item) }
        if targets.count == 1 {
            if let source = item.provenance.sourceURL {
                Button("Open Source Address") { NSWorkspace.shared.open(source) }
            }
            if let page = item.provenance.pageURL {
                Button("Open Page") { NSWorkspace.shared.open(page) }
            }
        }
        Divider()
        // A record of a reaction given on a site is copied, and stays on record.
        Menu(targets.allSatisfy(history.isRecord) ? "Copy To" : "Move To") {
            ForEach(history.reactions) { reaction in
                Button {
                    HistoryActions.move(targets, to: reaction, in: history)
                } label: {
                    Label { Text(reaction.title) } icon: { Image(nsImage: history.catalog.image(of: reaction, side: 16)) }
                }
                // The reaction every one of them is under already.
                .disabled(targets.allSatisfy { $0.reactionIdentifier == reaction.id })
            }
        }
        Button("Move to Trash", role: .destructive) { HistoryActions.moveToTrash(targets, in: history) }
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
            provider = NSItemProvider(contentsOf: history.store.fileURL(of: item)) ?? NSItemProvider()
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
