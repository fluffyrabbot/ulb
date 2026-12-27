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

/// Observe the requested layout here. The items keep their previous layout
/// until the matching query result is available.
private struct HistoryLayoutMenu: View {
    @Bindable var history: History

    /// The layout in words, with what orders it: the grid's grouping or the list's column.
    private var layoutTitle: String {
        switch history.layout {
        case .grid: "Grid, grouped by \(history.grouping.title)"
        case .list: "List, sorted by \(history.sort.column.title)"
        }
    }

    var body: some View {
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
    @State private var isShowingVisualFilters = false
    @State private var isShowingFilePopover = false

    /// How many cells of the given size fit across a grid of the given width.
    static func columnCount(width: CGFloat, itemSize: HistoryItemSize = .standard) -> Int {
        let spacing = itemSize.spacing
        return max(1, Int((width - 2 * spacing + spacing) / (itemSize.width + spacing)))
    }

    private var searchBinding: Binding<String> {
        Binding(get: { history.searchDraft }, set: history.editSearch)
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
        }
        .onDisappear { history.discardSearchDraft() }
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
        .navigationTitle(sectionTitle)
        .navigationSubtitle(countTitle)
        .toolbar { toolbar }
        .searchable(text: searchBinding, placement: .toolbar, prompt: "Search")
        // Return in the search field gives the keyboard back to the items it found.
        .onSubmit(of: .search) {
            history.submitSearch()
            focus = .grid
        }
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
            case .productComparison(let request):
                ProductComparisonSheet(request: request, history: history)
            case .added(let sheet):
                sheet.content()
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
                case "m" where press.modifiers.contains(.shift):
                    guard history.reviewedItem != nil else { return .ignored }
                    isShowingFilePopover = true
                case "d" where press.modifiers.contains(.shift):
                    if !history.beginDiscordSendForReviewedFile() {
                        return .ignored
                    }
                case "z" where press.modifiers.contains(.shift): HistoryActions.redo(in: history)
                case "z": HistoryActions.undo(in: history)
                default: return .ignored
                }
            } else if press.modifiers.isDisjoint(with: [.control, .option]), let reaction = Self.reaction(numbered: press.characters, among: history.buttonReactions) {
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
        case .incomplete: "Incomplete Saves"
        case .reaction(let identifier):
            history.catalog.reaction(identifier).map { history.catalog.menuTitle(of: $0) } ?? "Reaction"
        case .group(let identifier): history.entry(ofGroup: identifier)?.title ?? "Group"
        case .kind(let kind): kind.title
        case .site(let site): site
        case .smartSearch(let id): history.smartSearch(id: id)?.name ?? "Smart Search"
        case .rediscover: "Rediscover"
        }
    }

    /// How many items are shown, or in a review which of them this is.
    private var countTitle: String {
        if history.isReviewing, let position = history.reviewPosition { return "\(position.place) of \(position.count)" }
        return history.visibleItems.count == 1 ? "1 item" : "\(history.visibleItems.count) items"
    }

    private func toggleReview() {
        if history.isReviewing { history.endReview() } else { history.beginReview() }
        focus = .grid
    }

    /// The window's toolbar: the choice of layout and the review. The search field is
    /// put beside them by `searchable`, and Command-F reaches it through the window.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            HistoryLayoutMenu(history: history)
        }
        if !history.archiveOnlyReactions.isEmpty || isShowingFilePopover {
            ToolbarItem(placement: .primaryAction) {
                let targets = history.isReviewing
                    ? (history.reviewedItem.map { [$0] } ?? [])
                    : history.selectedItems
                Button {
                    isShowingFilePopover.toggle()
                } label: {
                    Label("File…", systemImage: "folder.badge.plus")
                }
                .disabled(targets.isEmpty)
                .help("Move selected items to any reaction or archive bucket (Command-Shift-M)")
                .accessibilityIdentifier("history-file-to-bucket-button")
                .popover(isPresented: $isShowingFilePopover, arrowEdge: .bottom) {
                    FileToBucketPopover(
                        history: history,
                        targetItems: targets,
                        isReviewMode: history.isReviewing
                    ) {
                        isShowingFilePopover = false
                        focus = .grid
                    }
                }
            }
        }
        if history.features.isVisualIntelligenceAvailable {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isShowingVisualFilters.toggle()
                } label: {
                    Label(
                        "Visual Filters",
                        systemImage: history.hasActiveVisualFilter
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "paintpalette"
                    )
                }
                .help("Filter images by color, scene, aspect ratio, or size")
                .accessibilityLabel("Visual Filters")
                .accessibilityValue(history.hasActiveVisualFilter ? "Active" : "None")
                .accessibilityIdentifier("history-visual-filters-button")
                .popover(isPresented: $isShowingVisualFilters, arrowEdge: .bottom) {
                    VisualFilterPopover(history: history)
                }
            }
        }
        if history.features.isEntityExtractionAvailable && (history.section == .products || history.hasVisibleProducts) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    let initialReaction: ReactionID? = if case .reaction(let id) = history.section { id } else { nil }
                    history.beginProductComparison(initialReactionID: initialReaction)
                } label: {
                    Label("Compare Products", systemImage: "chart.bar.doc.horizontal")
                }
                .help("Compare saved products, folder totals, and refreshed prices")
                .accessibilityIdentifier("history-compare-products-button")
            }
        }
        // What a private build adds to the toolbar, in the order it gives it.
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(history.commands(at: .toolbar)) { command in
                Button {
                    Task { @MainActor in await command.perform(history) }
                } label: {
                    Label(command.title, systemImage: command.systemImage)
                }
                .help(command.help)
                .accessibilityIdentifier(command.id)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            let reviewCommands = history.commands(at: .reviewMenu)
            if !reviewCommands.isEmpty && !history.isReviewing {
                Menu {
                    Button("Review Current View") {
                        toggleReview()
                    }
                    .disabled(history.visibleItems.isEmpty)
                    Divider()
                    ForEach(reviewCommands) { command in
                        Button(command.title) {
                            Task { @MainActor in
                                await command.perform(history)
                                focus = .grid
                            }
                        }
                        .accessibilityIdentifier(command.id)
                    }
                } label: {
                    Text("Review")
                } primaryAction: {
                    if !history.visibleItems.isEmpty {
                        toggleReview()
                    }
                }
                .keyboardShortcut("r")
                .help("Go through the items one at a time (Command-R), or choose another review from the menu")
            } else {
                Button(history.isReviewing ? "Done" : "Review") { toggleReview() }
                    .keyboardShortcut("r")
                    .disabled(!history.isReviewing && history.visibleItems.isEmpty)
                    .help(history.isReviewing ? "Go back to all the items (Escape)" : "Go through the items one at a time (Command-R)")
            }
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

    /// Whether a search says that Pro would find words inside the store's media: while the
    /// build has Pro and no license unlocks it, and the store holds such media.
    static func showsUnlicensedSearchNote(searchText: String, isLocked: Bool, hasEnrichableMedia: Bool) -> Bool {
        !searchText.isEmpty && isLocked && hasEnrichableMedia
    }

    static func indexingProgressText(for status: StoreIndexStatus) -> String? {
        guard status.isIndexing else { return nil }
        let completed = status.ocrIndexedCount + status.linkIndexedCount + status.transcriptIndexedCount
        let total = completed + status.pendingOCRCount + status.pendingLinkCount + status.pendingTranscriptCount
        if total > 0 {
            return "Indexing \(completed)/\(total)…"
        }
        return "Indexing…"
    }

    static func searchCoverageNote(
        cloudOnlyItemCount: Int,
        truncatedPDFItemCount: Int = 0,
        isIndexing: Bool,
        incompleteExternalRootCount: Int = 0
    ) -> String? {
        var gaps: [String] = []
        if incompleteExternalRootCount > 0 {
            gaps.append(
                incompleteExternalRootCount == 1
                    ? "1 external library is offline or incomplete"
                    : "\(incompleteExternalRootCount) external libraries are offline or incomplete"
            )
        }
        if cloudOnlyItemCount > 0 {
            gaps.append(
                cloudOnlyItemCount == 1
                    ? "1 cloud-only item isn’t downloaded locally"
                    : "\(cloudOnlyItemCount) cloud-only items aren’t downloaded locally"
            )
        }
        if truncatedPDFItemCount > 0 {
            gaps.append(
                truncatedPDFItemCount == 1
                    ? "1 PDF was only partially indexed"
                    : "\(truncatedPDFItemCount) PDFs were only partially indexed"
            )
        }
        if isIndexing {
            gaps.append("indexing is still in progress")
        }
        guard !gaps.isEmpty else { return nil }
        return "Search may be incomplete — \(gaps.formatted(.list(type: .and)))."
    }

    static func searchCoverageNote(for summary: SearchCoverageSummary) -> String? {
        searchCoverageNote(
            cloudOnlyItemCount: summary.cloudOnlyItemCount,
            truncatedPDFItemCount: summary.truncatedPDFItemCount,
            isIndexing: summary.isIndexingInProgress
        )
    }

    var searchCoverageNote: String? {
        guard history.hasActiveSearchWords else { return nil }
        let incompleteExternalCount = history.contents.incompleteRootCoverages.filter { $0.bindingID != nil }.count
        return Self.searchCoverageNote(
            cloudOnlyItemCount: history.contents.cloudOnlyItemCount,
            truncatedPDFItemCount: history.indexStatus.truncatedPDFItemCount,
            isIndexing: history.indexStatus.isIndexing,
            incompleteExternalRootCount: incompleteExternalCount
        )
    }

    var showsUnlicensedSearchNote: Bool {
        Self.showsUnlicensedSearchNote(
            searchText: history.searchText,
            isLocked: history.features.isLocked,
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
            if history.hasActiveVisualFilter {
                VisualFilterActiveBar(history: history)
                Divider()
            }
            if history.hasActiveEntityFilter {
                EntityFilterActiveBar(history: history)
                Divider()
            }
            mainContent
                .overlay(alignment: .bottomTrailing) {
                    if history.displayedLayout != .grid || history.visibleItems.isEmpty,
                       let statusText = Self.indexingProgressText(for: history.indexStatus) {
                        IndexingStatusPill(text: statusText)
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
            if let coverageNote = searchCoverageNote {
                Divider()
                SearchCoverageNoteFooter(text: coverageNote)
            }
            if showsUnlicensedSearchNote {
                Divider()
                UnlicensedSearchNoteFooter()
            }
        }
    }

    @ViewBuilder private var mainContent: some View {
        if let empty = EmptyHistoryContent.forHistory(history) {
            Group {
                switch empty {
                case .loading:
                    ProgressView(history.searchDraft.isEmpty ? "Loading History…" : "Searching…")
                case .search(let query):
                    ContentUnavailableView {
                        Label("No Search Results", systemImage: "magnifyingglass")
                    } description: {
                        Text("No items in this section match “\(query)”.")
                    } actions: {
                        Button("Clear Search") { searchBinding.wrappedValue = "" }
                    }
                case .visualFilter:
                    ContentUnavailableView {
                        Label("No Matching Images", systemImage: "paintpalette")
                    } description: {
                        Text("No indexed images match the active visual filters.")
                    } actions: {
                        Button("Clear Visual Filters") {
                            history.visualFilter = VisualFilter()
                        }
                    }
                case .entityFilter:
                    ContentUnavailableView {
                        Label("No Matching Items", systemImage: "tag")
                    } description: {
                        Text("No indexed items match the active entity filter.")
                    } actions: {
                        Button("Clear Entity Filter") {
                            history.entityFilter = EntityFilter()
                        }
                    }
                case .section(let notice):
                    ContentUnavailableView {
                        Label(notice.title, systemImage: notice.symbolName)
                    } description: {
                        Text(notice.description)
                    } actions: {
                        if let reaction = notice.folderReaction {
                            Button(StoreLocationController.finderTitle) {
                                // A folder that cannot be read is shown by its name, where it is.
                                let folder = history.contents.unreadableFolders[reaction.folderName] == nil
                                    ? history.store.folder(of: reaction)
                                    : history.store.rootDirectory.appending(path: reaction.folderName, directoryHint: .isDirectory)
                                history.desktop.revealInFinder([folder])
                            }
                        } else if history.section == .all {
                            Button(StoreLocationController.finderTitle) {
                                history.desktop.revealInFinder([history.store.rootDirectory])
                            }
                        }
                        if history.section != .all {
                            Button("Show All Items") { history.section = .all }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                if let unreadable = EmptySectionNotice.unreadable(history.contents.unreadableFolders) {
                    unreadableFoldersBar(unreadable)
                    Divider()
                }
                if !history.contents.incompleteRootCoverages.isEmpty {
                    incompleteRootsBar(history.contents.incompleteRootCoverages)
                    Divider()
                }
                switch history.displayedLayout {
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
    }

    /// Over the items shown, when one or more mounted external libraries are offline,
    /// denied, volume-replaced, or truncated by depth limits.
    private func incompleteRootsBar(_ incomplete: [RootCoverage]) -> some View {
        let bindingsByID = Dictionary(
            history.store.mountedBindings().map { ($0.bindingID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let summary = Self.incompleteRootsSummary(incomplete, bindingsByID: bindingsByID)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(summary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Refresh") {
                history.reload()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityIdentifier("history-incomplete-roots-banner")
    }

    static func incompleteRootsSummary(
        _ incomplete: [RootCoverage],
        bindingsByID: [RootBindingID: MountedRootBinding] = [:]
    ) -> String {
        let descriptions = incomplete.map { root -> String in
            let name = root.bindingID.flatMap { bindingsByID[$0]?.rootDirectory.lastPathComponent }
                ?? (root.bindingID?.rawValue ?? "Archive")
            switch root.status {
            case .unavailable: return "\(name) is offline or disconnected"
            case .denied: return "\(name) cannot be read (permission denied)"
            case .replaced: return "\(name) is on a different volume than when adopted"
            case .truncated: return "\(name) reached maximum folder depth (\(root.truncatedEntryCount) deeper folders not scanned)"
            case .failed: return "\(name) failed to scan"
            case .stale, .scanning: return "\(name) is still updating"
            case .current: return name
            }
        }
        return "Some items are not shown: \(descriptions.joined(separator: "; "))."
    }

    /// Over the items shown, which folders' items are not, because they could not be read.
    private func unreadableFoldersBar(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.lock")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(StoreLocationController.finderTitle) {
                let folders = history.contents.unreadableFolders.keys.sorted()
                let shown = folders.first.map { $0.isEmpty ? history.store.rootDirectory : history.store.rootDirectory.appending(path: $0) }
                history.desktop.revealInFinder([shown ?? history.store.rootDirectory])
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
                case "m" where extending:
                    guard !history.selectedItems.isEmpty else { return .ignored }
                    isShowingFilePopover = true
                case "d" where extending:
                    guard history.webhooks != nil, !history.selectedItems.isEmpty else { return .ignored }
                    history.beginDiscordSend(for: history.selectedItems)
                case "z" where extending: HistoryActions.redo(in: history)
                case "z": HistoryActions.undo(in: history)
                default: return .ignored
                }
                return .handled
            }
            // A number moves the selection to the pinned button reaction in that slot (1–9).
            if press.modifiers.isDisjoint(with: [.control, .option]), let reaction = Self.reaction(numbered: press.characters, among: history.buttonReactions) {
                HistoryActions.move(history.selectedItems, to: reaction, in: history)
                return .handled
            }
            return .ignored
        }
        revealedItem = moved
        history.desktop.reloadQuickLook()
        return .handled
    }

    /// The pinned button reaction a typed digit names: 1 the first, up to 9; Archive-Only
    /// buckets and external reactions never occupy digit shortcuts.
    static func reaction(numbered characters: String, among reactions: [Reaction]) -> Reaction? {
        guard characters.count == 1, let number = Int(characters),
              (1...Reaction.maximumCount).contains(number)
        else { return nil }
        let pinned = Array(reactions.filter(\.isPinnedToButton).prefix(Reaction.maximumCount))
        guard pinned.indices.contains(number - 1) else { return nil }
        return pinned[number - 1]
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
            } else if history.features.isSmartSearchesAvailable, history.hasActiveSearchWords {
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

private struct VisualFilterPopover: View {
    private struct WidthOption: Identifiable {
        let label: String
        let pixels: Int?
        var id: Int { pixels ?? 0 }
    }

    private struct SceneOption: Identifiable {
        let label: String
        let count: Int
        var id: String { label }
    }

    @Bindable var history: History
    @State private var sceneLabels: [SceneOption] = []

    private static let widthOptions: [WidthOption] = [
        WidthOption(label: "Any", pixels: nil),
        WidthOption(label: "1280 px (HD)", pixels: 1280),
        WidthOption(label: "2048 px (2K)", pixels: 2048),
        WidthOption(label: "3840 px (4K)", pixels: 3840),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Visual Filters")
                    .font(.headline)
                Spacer()
                Button("Reset") {
                    history.visualFilter = VisualFilter()
                }
                .controlSize(.small)
                .disabled(history.visualFilter.isEmpty)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Color")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 5), spacing: 8) {
                    ForEach(ColorSwatch.filterPresets) { preset in
                        let swatch = ColorSwatch.fromHex(preset.hex)
                        let rgb = swatch?.srgbComponents ?? (red: 0.5, green: 0.5, blue: 0.5)
                        let isSelected = history.visualFilter.targetColorHex == preset.hex
                        Button {
                            if isSelected {
                                history.visualFilter.targetColorHex = nil
                            } else {
                                history.visualFilter.targetColorHex = preset.hex
                            }
                        } label: {
                            Circle()
                                .fill(Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1))
                                .frame(width: 24, height: 24)
                                .overlay {
                                    Circle()
                                        .strokeBorder(
                                            isSelected ? Color.accentColor : Color.primary.opacity(0.2),
                                            lineWidth: isSelected ? 2.5 : 1
                                        )
                                }
                        }
                        .buttonStyle(.plain)
                        .help("\(preset.name) (\(preset.hex))")
                        .accessibilityLabel("Filter by \(preset.name)")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Aspect Ratio")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Aspect Ratio", selection: $history.visualFilter.aspectRatio) {
                    Text("Any").tag(Optional<AspectRatioCategory>.none)
                    ForEach(AspectRatioCategory.allCases, id: \.self) { category in
                        Text(category.title).tag(Optional(category))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Minimum Width")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Minimum Width", selection: $history.visualFilter.minimumPixelWidth) {
                    ForEach(Self.widthOptions) { option in
                        Text(option.label).tag(option.pixels)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Scene")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if sceneLabels.isEmpty {
                    Text("Scene labels appear as images finish indexing.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(sceneLabels) { entry in
                                let isSelected = history.visualFilter.sceneLabel?.caseInsensitiveCompare(entry.label) == .orderedSame
                                Button {
                                    if isSelected {
                                        history.visualFilter.sceneLabel = nil
                                    } else {
                                        history.visualFilter.sceneLabel = entry.label
                                    }
                                } label: {
                                    Text("\(entry.label) (\(entry.count))")
                                        .font(.caption2)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 280)
        .task(id: "\(history.sessionID)|\(history.enrichmentGeneration)") {
            sceneLabels = await history.loadAvailableSceneLabels(limit: 24).map {
                SceneOption(label: $0.label, count: $0.count)
            }
        }
        .accessibilityIdentifier("history-visual-filter-popover")
    }
}

private struct VisualFilterActiveBar: View {
    @Bindable var history: History

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "paintpalette")
                .imageScale(.small)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let hex = history.visualFilter.targetColorHex {
                        let rgb = ColorSwatch.fromHex(hex)?.srgbComponents ?? (red: 0.5, green: 0.5, blue: 0.5)
                        filterChip(label: hex, color: Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)) {
                            history.visualFilter.targetColorHex = nil
                        }
                    }
                    if let scene = history.visualFilter.sceneLabel {
                        filterChip(label: "Scene: \(scene)") {
                            history.visualFilter.sceneLabel = nil
                        }
                    }
                    if let aspect = history.visualFilter.aspectRatio {
                        filterChip(label: aspect.title) {
                            history.visualFilter.aspectRatio = nil
                        }
                    }
                    if let minWidth = history.visualFilter.minimumPixelWidth {
                        filterChip(label: "Width ≥ \(minWidth) px") {
                            history.visualFilter.minimumPixelWidth = nil
                        }
                    }
                    if let minHeight = history.visualFilter.minimumPixelHeight {
                        filterChip(label: "Height ≥ \(minHeight) px") {
                            history.visualFilter.minimumPixelHeight = nil
                        }
                    }
                }
            }
            if history.features.isSmartSearchesAvailable, !history.hasActiveSearchWords {
                Button("Save Search…") {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
            }
            Button("Clear") {
                history.visualFilter = VisualFilter()
            }
            .controlSize(.small)
            .accessibilityIdentifier("clear-visual-filters-button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .accessibilityIdentifier("history-visual-filter-bar")
    }

    private func filterChip(label: String, color: Color? = nil, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            if let color {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75))
            }
            Text(label)
                .font(.caption)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(label) filter")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.secondary.opacity(0.14), in: Capsule())
    }
}

private struct EntityFilterActiveBar: View {
    @Bindable var history: History

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: history.entityFilter.kind?.symbolName ?? "tag")
                .imageScale(.small)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if let kind = history.entityFilter.kind {
                    Text(kind.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if let value = history.entityFilter.value {
                    Text(value)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            Spacer(minLength: 4)
            if history.features.isSmartSearchesAvailable, !history.hasActiveSearchWords, !history.hasActiveVisualFilter {
                Button("Save Search…") {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
            }
            Button("Clear") {
                history.entityFilter = EntityFilter()
            }
            .controlSize(.small)
            .accessibilityIdentifier("clear-entity-filter-button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .accessibilityIdentifier("history-entity-filter-bar")
    }
}

private struct SearchCoverageNoteFooter: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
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
        .accessibilityLabel(text)
        .accessibilityIdentifier("history-search-coverage-note")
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
