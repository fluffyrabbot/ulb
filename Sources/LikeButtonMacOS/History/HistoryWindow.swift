// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Carbon.HIToolbox
import LikeButtonCore
import Quartz
import SwiftUI

/// The window the history is shown in. Its title and toolbar are the history's own:
/// what is shown and how many, the choice of layout, the review and the search field,
/// which the system takes from `HistoryView` and lays out beside the sidebar. It
/// answers Quick Look for the selected items, and passes the arrow keys pressed in the
/// Quick Look panel back to the history, so the preview follows the selection as it
/// does in the Finder. Quick Look calls its data source and delegate on the main
/// thread, which `@preconcurrency` checks at run time.
final class HistoryWindow: NSWindow, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    let history: History

    init(
        history: History,
        onEditReactions: @escaping () -> Void = {
            NSApplication.shared.sendAction(#selector(ApplicationController.showReactions), to: nil, from: nil)
        }
    ) {
        self.history = history
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Until the history names the section it shows.
        title = String(localized: "History", bundle: .module)
        toolbarStyle = .unified
        let controller = NSHostingController(rootView: HistoryView(history: history, onEditReactions: onEditReactions))
        // The history's title, toolbar and search field become the window's.
        controller.sceneBridgingOptions = [.title, .toolbars]
        contentViewController = controller
        setContentSize(NSSize(width: 960, height: 620))
        contentMinSize = NSSize(width: 620, height: 380)
        isReleasedWhenClosed = false
        center()
        setFrameAutosaveName("History")
    }

    override func close() {
        super.close()
        history.thumbnails.clearCache()
    }

    // MARK: - Search

    /// The search field of the toolbar.
    var searchField: NSSearchField? {
        toolbar?.items.lazy.compactMap { ($0 as? NSSearchToolbarItem)?.searchField }.first
    }

    /// Command-F finds and Command-I toggles the Inspector: the application has no Edit/View
    /// main menu to carry these keys, so the window dispatches them in one place.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.shortcutModifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f":
                if let item = toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first {
                    item.beginSearchInteraction()
                    return true
                }
            case "i":
                history.isInspecting.toggle()
                return true
            default:
                break
            }
            // A key a private build's command answers to.
            if let key = event.charactersIgnoringModifiers?.lowercased().first,
               let command = history.command(forKeyEquivalent: key) {
                Task { @MainActor [history] in await command.perform(history) }
                return true
            }
        }
        if changeItemSize(for: event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - Item size

    /// Command-Plus draws the grid's items larger and Command-Minus smaller, wherever
    /// the keyboard is in the window, as in the Finder. Command-Equals is Command-Plus
    /// without the Shift a plus takes on most keyboards. A size already at its end, the
    /// list and a review take the key and change nothing.
    private func changeItemSize(for event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.shortcutModifiers
        guard modifiers == .command || modifiers == [.command, .shift] else { return false }
        let larger: Bool
        switch event.charactersIgnoringModifiers {
        case "+", "=": larger = true
        case "-" where modifiers == .command: larger = false
        default: return false
        }
        if history.layout == .grid, !history.isReviewing {
            history.itemSize = larger ? history.itemSize.larger : history.itemSize.smaller
        }
        return true
    }

    // MARK: - Quick Look

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    /// The files Quick Look shows: those of the selected items, in the order shown, and
    /// of a selected stack every file of it, excluding untrusted web archives/HTML files
    /// (`PreviewSafety`) so Quick Look never executes embedded scripts or loads external assets.
    var previewFiles: [URL] {
        Self.previewFiles(for: history.stackedItems(of: history.selectedItems), in: history.store)
    }

    static func previewFiles(for items: [Item], in store: ItemStore) -> [URL] {
        items.compactMap { item in
            guard !PreviewSafety.isExcludedFromSystemPreview(item: item) else { return nil }
            let url = store.fileURL(of: item)
            guard !PreviewSafety.isExcludedFromSystemPreview(url: url) else { return nil }
            return url
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewFiles.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let files = previewFiles
        return files.indices.contains(index) ? files[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        let extending = event.modifierFlags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_LeftArrow: history.moveSelection(by: -1, extending: extending)
        case kVK_RightArrow: history.moveSelection(by: 1, extending: extending)
        case kVK_UpArrow: history.moveSelection(vertically: -1, extending: extending)
        case kVK_DownArrow: history.moveSelection(vertically: 1, extending: extending)
        default: return false
        }
        panel.reloadData()
        return true
    }
}

/// Opening, closing and refreshing the shared Quick Look panel.
@MainActor
enum QuickLook {
    static func toggle() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows the current selection in the panel, if it is open.
    static func reloadIfVisible() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        panel.reloadData()
    }
}
