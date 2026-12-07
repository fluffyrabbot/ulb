// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// The history window: a sidebar of reactions, kinds and sites, and the items of the chosen
/// one, searched, grouped by day and selectable from the keyboard.
///
/// What is shown and how many, the choice of layout, the review and the search field
/// are the window's title and toolbar, as in the Finder: `HistoryWindow` has the
/// system put them there. Drawn in a bare view, as most tests draw it, the history is
/// its sidebar and its items alone.
struct HistoryView: View {
    @Bindable var history: History
    var onEditReactions: () -> Void = {
        NSApplication.shared.sendAction(#selector(ApplicationController.showReactions), to: nil, from: nil)
    }

    var body: some View {
        NavigationSplitView {
            HistorySidebar(history: history, onEditReactions: onEditReactions)
                .navigationSplitViewColumnWidth(min: 160, ideal: 190, max: 260)
        } detail: {
            HistoryContent(history: history, onEditReactions: onEditReactions)
        }
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
    }
}

struct HistoryContent: View {
    @Bindable var history: History
    var onEditReactions: () -> Void = {
        NSApplication.shared.sendAction(#selector(ApplicationController.showReactions), to: nil, from: nil)
    }
    private enum Field: Hashable { case grid }
    @FocusState private var focus: Field?
    /// The item the grid is to scroll to, which a key moved the selection to.
    @State private var revealedItem: Item.ID?
    @State private var searchDraft = ""
    @State private var searchDebounceTask: Task<Void, Never>?

    /// How many cells of the given size fit across a grid of the given width.
    static func columnCount(width: CGFloat, itemSize: HistoryItemSize = .standard) -> Int {
        let spacing = itemSize.spacing
        return max(1, Int((width - 2 * spacing + spacing) / (itemSize.width + spacing)))
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { searchDraft },
            set: { newValue in
                searchDraft = newValue
                scheduleSearchCommit(newValue)
            }
        )
    }

    private func scheduleSearchCommit(_ newValue: String) {
        searchDebounceTask?.cancel()
        if newValue.isEmpty {
            if history.searchText != "" { history.searchText = "" }
            return
        }
        searchDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            if history.searchText != newValue {
                history.searchText = newValue
            }
        }
    }

    var body: some View {
        // The grid and the review take the keyboard as one view: were each to take
        // it for itself, it would be left behind with the one that goes away.
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ZStack {
                    if history.isReviewing { HistoryReview(history: history) } else { content }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if history.isInspecting {
                    Divider()
                    ItemInspectorView(
                        history: history,
                        panelWidth: min(ItemInspectorView.width, max(200, (geometry.size.width * 0.42).rounded()))
                    ) {
                        history.isInspecting = false
                        focus = .grid
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .grid)
        .onKeyPress(phases: .down) { press in history.isReviewing ? respondInReview(to: press) : respond(to: press) }
        .onAppear {
            if focus == nil { focus = .grid }
            searchDraft = history.searchText
        }
        .onDisappear { searchDebounceTask?.cancel() }
        // A review answers the keyboard wherever it was begun or ended from: a menu
        // of the sidebar's leaves the keyboard with the sidebar.
        .onChange(of: history.isReviewing) { focus = .grid }
        .onChange(of: history.isInspecting) { focus = .grid }
        .onChange(of: history.revealedItemID) { _, next in
            if let next {
                revealedItem = next
                history.revealedItemID = nil
            }
        }
        .onChange(of: history.searchText) { _, newValue in
            if newValue != searchDraft {
                searchDebounceTask?.cancel()
                searchDraft = newValue
            }
        }
        .navigationTitle(sectionTitle)
        .navigationSubtitle(countTitle)
        .toolbar { toolbar }
        .searchable(text: searchBinding, placement: .toolbar, prompt: "Search")
        // Return in the search field gives the keyboard back to the items it found.
        .onSubmit(of: .search) {
            searchDebounceTask?.cancel()
            if history.searchText != searchDraft {
                history.searchText = searchDraft
            }
            focus = .grid
        }
        .onAppear { history.refreshQuery() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            history.refreshQuery()
        }
        .sheet(item: $history.activeSheet, onDismiss: { focus = .grid }) { sheet in
            switch sheet {
            case .discord(let request):
                if let webhooks = history.webhooks {
                    DiscordSendSheet(
                        request: request,
                        isCurrentSession: { history.sessionID == request.sessionID },
                        controller: webhooks,
                        onManageWebhooks: onEditReactions
                    )
                }
            case .duplicates(let request):
                NearDuplicateResolverSheet(request: request, history: history)
            case .smartSearch(let request):
                SmartSearchEditorSheet(request: request, history: history)
            }
        }
    }

    private func respondInReview(to press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .leftArrow: history.review(by: -1)
        case .rightArrow: history.review(by: 1)
        // Through the files of a stack; of an item that is none, to the item before or after.
        case .upArrow: if !history.reviewFile(by: -1) { history.review(by: -1) }
        case .downArrow: if !history.reviewFile(by: 1) { history.review(by: 1) }
        case .space: history.desktop.toggleQuickLook()
        case .return: HistoryActions.open(history.reviewedFile.map { [$0] } ?? [], in: history)
        case .escape: toggleReview()
        default:
            if Self.isDelete(press.key) {
                HistoryActions.removeReviewedItem(in: history)
            } else if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
                case "d" where press.modifiers.contains(.shift):
                    if !history.beginDiscordSendForReviewedFile() {
                        return .ignored
                    }
                case "z" where press.modifiers.contains(.shift): HistoryActions.redo(in: history)
                case "z": HistoryActions.undo(in: history)
                default: return .ignored
                }
            } else if press.modifiers.isDisjoint(with: [.control, .option]), let reaction = Self.reaction(numbered: press.characters, among: history.reactions) {
                HistoryActions.moveReviewedItem(to: reaction, in: history)
            } else {
                return .ignored
            }
        }
        history.desktop.reloadQuickLook()
        return .handled
    }

    private var sectionTitle: String {
        switch history.section {
        case .all: "All Items"
        case .products: "Products"
        case .reaction(let identifier):
            history.catalog.reaction(identifier).map { history.catalog.menuTitle(of: $0) } ?? "Reaction"
        case .group(let identifier): history.entry(ofGroup: identifier)?.title ?? "Group"
        case .kind(let kind): kind.title
        case .site(let site): site
        case .smartSearch(let id): history.smartSearch(id: id)?.name ?? "Smart Search"
        }
    }

    /// How many items are shown, or in a review which of them this is.
    private var countTitle: String {
        if history.isReviewing, let position = history.reviewPosition { return "\(position.place) of \(position.count)" }
        return history.visibleItems.count == 1 ? "1 item" : "\(history.visibleItems.count) items"
    }

    /// The layout in words, with what orders it: the grid's grouping or the list's column.
    private var layoutTitle: String {
        switch history.layout {
        case .grid: "Grid, grouped by \(history.grouping.title)"
        case .list: "List, sorted by \(history.sort.column.title)"
        }
    }

    private func toggleReview() {
        if history.isReviewing { history.endReview() } else { history.beginReview() }
        focus = .grid
    }

    /// The window's toolbar: the choice of layout and the review. The search field is
    /// put beside them by `searchable`, and Command-F reaches it through the window.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("View", selection: $history.layout) {
                    ForEach(HistoryLayout.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                }
                .pickerStyle(.inline)
                // The list has no headings to gather under: it is in the order of a column.
                Picker("Group By", selection: $history.grouping) {
                    ForEach(HistoryGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .disabled(history.layout == .list)
                Picker("Search Order", selection: Binding(
                    get: {
                        if history.hasActiveSearchWords {
                            return history.isOrderedByRelevance ? .relevance : .newestFirst
                        }
                        return history.searchRanking
                    },
                    set: { history.chooseSearchRanking($0) }
                )) {
                    Text("Newest First").tag(QueryRanking.newestFirst)
                    Text("Best Matches").tag(QueryRanking.relevance)
                }
                .pickerStyle(.inline)
                // The window answers the keys, wherever the keyboard is; the menu shows them.
                Section("Item Size") {
                    Button("Larger") { history.itemSize = history.itemSize.larger }
                        .keyboardShortcut("+", modifiers: .command)
                        .disabled(history.layout == .list || history.itemSize.isLargest)
                    Button("Smaller") { history.itemSize = history.itemSize.smaller }
                        .keyboardShortcut("-", modifiers: .command)
                        .disabled(history.layout == .list || history.itemSize.isSmallest)
                }
            } label: {
                Label("View", systemImage: history.layout.symbolName)
            }
            .help("View: \(layoutTitle)")
            .accessibilityLabel("View")
            .accessibilityValue(layoutTitle)
        }
        ToolbarItem(placement: .primaryAction) {
            Button(history.isReviewing ? "Done" : "Review") { toggleReview() }
                .keyboardShortcut("r")
                .disabled(!history.isReviewing && history.visibleItems.isEmpty)
                .help(history.isReviewing ? "Go back to all the items (Escape)" : "Go through the items one at a time (Command-R)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                history.isInspecting.toggle()
                focus = .grid
            } label: {
                Label("Inspector", systemImage: "info.circle")
            }
            .help(history.isInspecting ? "Hide Inspector (Command-I)" : "Show Inspector (Command-I)")
            .accessibilityLabel("Inspector")
            .accessibilityValue(history.isInspecting ? "Shown" : "Hidden")
        }
    }

    static let unlicensedSearchNote = "Text inside saved images, PDFs, and links is searchable with Pro."

    static func showsUnlicensedSearchNote(
        searchText: String,
        isLicenseConfigured: Bool,
        licenseStatus: LicenseStatus,
        hasEnrichableMedia: Bool
    ) -> Bool {
        !searchText.isEmpty
            && isLicenseConfigured
            && licenseStatus == .unlicensed
            && hasEnrichableMedia
    }

    static func indexingProgressText(for status: StoreIndexStatus) -> String? {
        guard status.isIndexing else { return nil }
        let completed = status.ocrIndexedCount + status.linkIndexedCount
        let total = completed + status.pendingOCRCount + status.pendingLinkCount
        if total > 0 {
            return "Indexing \(completed)/\(total)…"
        }
        return "Indexing…"
    }

    var showsUnlicensedSearchNote: Bool {
        Self.showsUnlicensedSearchNote(
            searchText: history.searchText,
            isLicenseConfigured: history.license.isConfigured,
            licenseStatus: history.licenseStatus,
            hasEnrichableMedia: history.contents.hasEnrichableMedia
        )
    }

    private var activeSmartSearch: SavedSmartSearch? {
        guard case .smartSearch(let id) = history.section else { return nil }
        return history.smartSearch(id: id)
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: 0) {
            if history.hasActiveSearchWords || activeSmartSearch != nil {
                SearchRankingBar(history: history, activeSmartSearch: activeSmartSearch)
                Divider()
            }
            mainContent
                .overlay(alignment: .bottomTrailing) {
                    if history.layout != .grid || history.visibleItems.isEmpty,
                       let statusText = Self.indexingProgressText(for: history.indexStatus) {
                        IndexingStatusPill(text: statusText)
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
            if showsUnlicensedSearchNote {
                Divider()
                UnlicensedSearchNoteFooter()
            }
        }
    }

    @ViewBuilder private var mainContent: some View {
        if history.visibleItems.isEmpty, (history.isQueryPending || !history.catalog.countsLoaded) {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if history.visibleItems.isEmpty {
            Group {
                if !history.searchText.isEmpty {
                    ContentUnavailableView.search(text: history.searchText)
                } else {
                    let notice = EmptySectionNotice(of: history.section, reaction: history.catalog.reaction)
                    ContentUnavailableView {
                        Label(notice.title, systemImage: notice.symbolName)
                    } description: {
                        Text(notice.description)
                    } actions: {
                        if let reaction = notice.folderReaction {
                            Button("Show in Finder") {
                                history.desktop.revealInFinder([history.store.folder(of: reaction)])
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch history.layout {
            case .grid:
                VStack(spacing: 0) {
                    HistoryGrid(history: history, revealedItem: $revealedItem) { focus = .grid }
                    Divider()
                    HistoryGridBar(history: history)
                }
            case .list:
                HistoryList(history: history, revealedItem: $revealedItem) { focus = .grid }
            }
        }
    }

    /// Whether a key press is of the Delete key or of Forward Delete. The keyboard
    /// sends Delete as U+007F, which is not the character SwiftUI names `delete`
    /// (U+0008), so a press compared with that name alone is never Delete.
    static func isDelete(_ key: KeyEquivalent) -> Bool {
        key == .delete || key == .deleteForward || key.character == "\u{7F}"
    }

    private func respond(to press: KeyPress) -> KeyPress.Result {
        let extending = press.modifiers.contains(.shift)
        if Self.isDelete(press.key) {
            guard press.modifiers.contains(.command) else { return .ignored }
            HistoryActions.moveToTrash(history.selectedItems, in: history)
            return .handled
        }
        let moved: Item.ID?
        switch press.key {
        case .leftArrow: moved = history.moveSelection(by: -1, extending: extending)
        case .rightArrow: moved = history.moveSelection(by: 1, extending: extending)
        case .upArrow: moved = history.moveSelection(vertically: -1, extending: extending)
        case .downArrow: moved = history.moveSelection(vertically: 1, extending: extending)
        case .space:
            history.desktop.toggleQuickLook()
            return .handled
        case .return:
            HistoryActions.open(history.selectedItems, in: history)
            return .handled
        default:
            if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
                case "a": history.selectAll()
                case "d" where extending:
                    guard history.webhooks != nil, !history.selectedItems.isEmpty else { return .ignored }
                    history.beginDiscordSend(for: history.selectedItems)
                case "z" where extending: HistoryActions.redo(in: history)
                case "z": HistoryActions.undo(in: history)
                default: return .ignored
                }
                return .handled
            }
            // A number moves the selection to the reaction in that place on the button.
            if press.modifiers.isDisjoint(with: [.control, .option]), let reaction = Self.reaction(numbered: press.characters, among: history.reactions) {
                HistoryActions.move(history.selectedItems, to: reaction, in: history)
                return .handled
            }
            return .ignored
        }
        revealedItem = moved
        history.desktop.reloadQuickLook()
        return .handled
    }

    /// The reaction a typed digit names: 1 the first, up to 9; none for anything else.
    static func reaction(numbered characters: String, among reactions: [Reaction]) -> Reaction? {
        guard characters.count == 1, let number = Int(characters), reactions.indices.contains(number - 1) else { return nil }
        return reactions[number - 1]
    }
}

private struct SearchRankingBar: View {
    @Bindable var history: History
    let activeSmartSearch: SavedSmartSearch?

    var body: some View {
        HStack(spacing: 8) {
            if let activeSmartSearch {
                Label(activeSmartSearch.name, systemImage: activeSmartSearch.symbolName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("Search order")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if history.hasActiveSearchWords || !(activeSmartSearch?.searchText.isEmpty ?? true) {
                Picker("Search Order", selection: Binding(
                    get: { history.isOrderedByRelevance ? QueryRanking.relevance : QueryRanking.newestFirst },
                    set: { history.chooseSearchRanking($0) }
                )) {
                    Text("Newest").tag(QueryRanking.newestFirst)
                    Text("Best Matches").tag(QueryRanking.relevance)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Search Order")
            }
            if let activeSmartSearch {
                Button("Edit…") {
                    history.beginEditSmartSearch(activeSmartSearch)
                }
                .controlSize(.small)
                .accessibilityIdentifier("edit-smart-search-button")
            } else if history.isSmartSearchesAvailable, history.hasActiveSearchWords {
                Button("Save Search…") {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
                .accessibilityIdentifier("save-smart-search-button")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .accessibilityIdentifier("history-search-ranking-bar")
    }
}

private struct UnlicensedSearchNoteFooter: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(HistoryContent.unlicensedSearchNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(HistoryContent.unlicensedSearchNote)
        .accessibilityIdentifier("unlicensed-search-discovery-note")
    }
}

struct IndexingStatusLabel: View {
    let text: String
    var font: Font = .caption

    var body: some View {
        HStack(spacing: 5) {
            ProgressView()
                .controlSize(.mini)
            Text(text)
                .font(font)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityIdentifier("history-indexing-status")
    }
}

private struct IndexingStatusPill: View {
    let text: String

    var body: some View {
        IndexingStatusLabel(text: text)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .floatingPill(cornerRadius: 8)
    }
}
