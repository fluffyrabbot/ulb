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
        case .grid: String(localized: "Grid, grouped by \(history.grouping.title)", bundle: .module)
        case .list: String(localized: "List, sorted by \(history.sort.column.title)", bundle: .module)
        }
    }

    var body: some View {
        Menu {
            Picker(String(localized: "View", bundle: .module, comment: "Noun: how the items are laid out"), selection: $history.layout) {
                ForEach(HistoryLayout.allCases, id: \.self) { Label($0.title, systemImage: $0.symbolName).tag($0) }
            }
            .pickerStyle(.inline)
            // The list has no headings to gather under: it is in the order of a column.
            Picker(String(localized: "Group By", bundle: .module), selection: $history.grouping) {
                ForEach(HistoryGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .disabled(history.layout == .list)
            Picker(String(localized: "Search Order", bundle: .module), selection: Binding(
                get: {
                    if history.hasActiveSearchWords {
                        return history.isOrderedByRelevance ? .relevance : .newestFirst
                    }
                    return history.searchRanking
                },
                set: { history.chooseSearchRanking($0) }
            )) {
                Text(String(localized: "Newest First", bundle: .module)).tag(QueryRanking.newestFirst)
                Text(String(localized: "Best Matches", bundle: .module)).tag(QueryRanking.relevance)
            }
            .pickerStyle(.inline)
            // The window answers the keys, wherever the keyboard is; the menu shows them.
            Section(String(localized: "Item Size", bundle: .module)) {
                Button(String(localized: "Larger", bundle: .module)) { history.itemSize = history.itemSize.larger }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(history.layout == .list || history.itemSize.isLargest)
                Button(String(localized: "Smaller", bundle: .module)) { history.itemSize = history.itemSize.smaller }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(history.layout == .list || history.itemSize.isSmallest)
            }
        } label: {
            Label(String(localized: "View", bundle: .module), systemImage: history.layout.symbolName)
        }
        .help(String(localized: "View: \(layoutTitle)", bundle: .module))
        .accessibilityLabel(String(localized: "View", bundle: .module))
        .accessibilityValue(layoutTitle)
    }
}

struct HistoryContent: View {
    @Bindable var history: History
    var onEditReactions: () -> Void = {
        NSApplication.shared.sendAction(#selector(ApplicationController.showReactions), to: nil, from: nil)
    }
    enum Field: Hashable { case grid }
    @FocusState var focus: Field?
    /// The item the grid is to scroll to, which a key moved the selection to.
    @State var revealedItem: Item.ID?
    @State private var isShowingVisualFilters = false
    @State private var isShowingActivityPopover = false
    @State var isShowingFilePopover = false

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
        .searchable(text: searchBinding, placement: .toolbar, prompt: String(localized: "Search", bundle: .module))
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

    private var sectionTitle: String {
        switch history.section {
        case .all: String(localized: "All Items", bundle: .module)
        case .products: String(localized: "Products", bundle: .module)
        case .incomplete: String(localized: "Incomplete Saves", bundle: .module)
        case .reaction(let identifier):
            history.catalog.reaction(identifier).map { history.catalog.menuTitle(of: $0) } ?? String(localized: "Reaction", bundle: .module)
        case .group(let identifier): history.entry(ofGroup: identifier)?.title ?? String(localized: "Group", bundle: .module, comment: "Noun: several reactions shown as one")
        case .kind(let kind): kind.title
        case .site(let site): site
        case .smartSearch(let id): history.smartSearch(id: id)?.name ?? String(localized: "Smart Search", bundle: .module)
        case .rediscover: String(localized: "Rediscover", bundle: .module)
        }
    }

    /// How many items are shown, or in a review which of them this is.
    private var countTitle: String {
        if history.isReviewing, let position = history.reviewPosition { return String(localized: "\(position.place) of \(position.count)", bundle: .module, comment: "Position in a review, for example “3 of 12”") }
        return LocalizedCount.items(history.visibleItems.count)
    }

    func toggleReview() {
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
                    Label(String(localized: "File…", bundle: .module, comment: "Verb: put the selected items into a reaction’s folder"), systemImage: "folder.badge.plus")
                }
                .disabled(targets.isEmpty)
                .help(String(localized: "Move selected items to any reaction or archive bucket (Command-Shift-M)", bundle: .module))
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
                        String(localized: "Visual Filters", bundle: .module),
                        systemImage: history.hasActiveVisualFilter
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "paintpalette"
                    )
                }
                .help(String(localized: "Filter images by color, scene, aspect ratio, or size", bundle: .module))
                .accessibilityLabel(String(localized: "Visual Filters", bundle: .module))
                .accessibilityValue(history.hasActiveVisualFilter ? String(localized: "Active", bundle: .module) : String(localized: "None", bundle: .module))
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
                    Label(String(localized: "Compare Products", bundle: .module), systemImage: "chart.bar.doc.horizontal")
                }
                .help(String(localized: "Compare saved products, folder totals, and refreshed prices", bundle: .module))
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
                    Button(String(localized: "Review Current View", bundle: .module)) {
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
                    Text(String(localized: "Review", bundle: .module))
                } primaryAction: {
                    if !history.visibleItems.isEmpty {
                        toggleReview()
                    }
                }
                .keyboardShortcut("r")
                .help(String(localized: "Go through the items one at a time (Command-R), or choose another review from the menu", bundle: .module))
            } else {
                Button(history.isReviewing ? String(localized: "Done", bundle: .module) : String(localized: "Review", bundle: .module)) { toggleReview() }
                    .keyboardShortcut("r")
                    .disabled(!history.isReviewing && history.visibleItems.isEmpty)
                    .help(history.isReviewing ? String(localized: "Go back to all the items (Escape)", bundle: .module) : String(localized: "Go through the items one at a time (Command-R)", bundle: .module))
            }
        }
        ToolbarItem(placement: .primaryAction) {
            let retryingCount = history.pendingMediaItemIDs.count
            Button {
                isShowingActivityPopover.toggle()
            } label: {
                Label(
                    String(localized: "Activity", bundle: .module),
                    systemImage: retryingCount > 0 ? "arrow.triangle.2.circlepath.circle.fill" : "clock.arrow.circlepath"
                )
            }
            .help(
                retryingCount > 0
                    ? String(localized: "Show Capture Activity (\(retryingCount) retrying)", bundle: .module)
                    : String(localized: "Show Capture Activity", bundle: .module)
            )
            .accessibilityLabel(String(localized: "Capture Activity", bundle: .module))
            .accessibilityValue(retryingCount > 0 ? String(localized: "\(retryingCount) retrying", bundle: .module) : String(localized: "Idle", bundle: .module, comment: "State read aloud: nothing is being retried"))
            .accessibilityIdentifier("history-activity-button")
            .popover(isPresented: $isShowingActivityPopover, arrowEdge: .bottom) {
                CaptureActivityView(
                    history: history,
                    onRetryNow: { jobID in history.onRetryPendingMedia?(jobID) },
                    onOpenIncompleteSaves: {
                        isShowingActivityPopover = false
                        history.section = .incomplete
                    },
                    onRevealInHistory: { itemID in
                        isShowingActivityPopover = false
                        history.revealItem(itemID)
                    }
                )
                .frame(width: 440, height: 380)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                history.isInspecting.toggle()
                focus = .grid
            } label: {
                Label(String(localized: "Inspector", bundle: .module), systemImage: "info.circle")
            }
            .help(history.isInspecting ? String(localized: "Hide Inspector (Command-I)", bundle: .module) : String(localized: "Show Inspector (Command-I)", bundle: .module))
            .accessibilityLabel(String(localized: "Inspector", bundle: .module))
            .accessibilityValue(history.isInspecting ? String(localized: "Shown", bundle: .module, comment: "State of the inspector, read aloud") : String(localized: "Hidden", bundle: .module, comment: "State"))
        }
    }

    static let unlicensedSearchNote = String(localized: "Text inside saved images, PDFs, and links is searchable with Pro.", bundle: .module)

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
            return String(localized: "Indexing \(completed)/\(total)…", bundle: .module)
        }
        return String(localized: "Indexing…", bundle: .module)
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
                    ? String(localized: "1 external library is offline or incomplete", bundle: .module)
                    : String(localized: "\(incompleteExternalRootCount) external libraries are offline or incomplete", bundle: .module)
            )
        }
        if cloudOnlyItemCount > 0 {
            gaps.append(
                cloudOnlyItemCount == 1
                    ? String(localized: "1 cloud-only item isn’t downloaded locally", bundle: .module)
                    : String(localized: "\(cloudOnlyItemCount) cloud-only items aren’t downloaded locally", bundle: .module)
            )
        }
        if truncatedPDFItemCount > 0 {
            gaps.append(
                truncatedPDFItemCount == 1
                    ? String(localized: "1 PDF was only partially indexed", bundle: .module)
                    : String(localized: "\(truncatedPDFItemCount) PDFs were only partially indexed", bundle: .module)
            )
        }
        if isIndexing {
            gaps.append(String(localized: "indexing is still in progress", bundle: .module))
        }
        guard !gaps.isEmpty else { return nil }
        return String(localized: "Search may be incomplete — \(gaps.formatted(.list(type: .and))).", bundle: .module)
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
            if history.section == .incomplete && !history.pendingMediaItemIDs.isEmpty {
                pendingRetriesBar(count: history.pendingMediaItemIDs.count)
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
                HistoryNoteFooter(
                    symbolName: "info.circle",
                    text: coverageNote,
                    accessibilityID: "history-search-coverage-note"
                )
            }
            if showsUnlicensedSearchNote {
                Divider()
                HistoryNoteFooter(
                    symbolName: "magnifyingglass",
                    text: Self.unlicensedSearchNote,
                    accessibilityID: "unlicensed-search-discovery-note"
                )
            }
        }
    }

    @ViewBuilder private var mainContent: some View {
        if let empty = EmptyHistoryContent.forHistory(history) {
            Group {
                switch empty {
                case .loading:
                    ProgressView(history.searchDraft.isEmpty ? String(localized: "Loading History…", bundle: .module) : String(localized: "Searching…", bundle: .module))
                case .search(let query):
                    ContentUnavailableView {
                        Label(String(localized: "No Search Results", bundle: .module), systemImage: "magnifyingglass")
                    } description: {
                        Text(String(localized: "No items in this section match “\(query)”.", bundle: .module))
                    } actions: {
                        Button(String(localized: "Clear Search", bundle: .module)) { searchBinding.wrappedValue = "" }
                    }
                case .visualFilter:
                    ContentUnavailableView {
                        Label(String(localized: "No Matching Images", bundle: .module), systemImage: "paintpalette")
                    } description: {
                        Text(String(localized: "No indexed images match the active visual filters.", bundle: .module))
                    } actions: {
                        Button(String(localized: "Clear Visual Filters", bundle: .module)) {
                            history.visualFilter = VisualFilter()
                        }
                    }
                case .entityFilter:
                    ContentUnavailableView {
                        Label(String(localized: "No Matching Items", bundle: .module), systemImage: "tag")
                    } description: {
                        Text(String(localized: "No indexed items match the active entity filter.", bundle: .module))
                    } actions: {
                        Button(String(localized: "Clear Entity Filter", bundle: .module)) {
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
                            Button(String(localized: "Show All Items", bundle: .module)) { history.section = .all }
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

    private func pendingRetriesBar(count: Int) -> some View {
        let label = count == 1
            ? String(localized: "1 save is retrying missing media.", bundle: .module)
            : String(localized: "\(count) saves are retrying missing media.", bundle: .module)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(label)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(String(localized: "Retry Now", bundle: .module)) {
                history.onRetryPendingMedia?(nil)
            }
            .controlSize(.small)
            Button(String(localized: "Activity…", bundle: .module)) {
                isShowingActivityPopover = true
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityIdentifier("history-pending-retries-banner")
    }

    /// Over the items shown, when one or more mounted external libraries are offline,
    /// denied, volume-replaced, or truncated by depth limits.
    private func incompleteRootsBar(_ incomplete: [RootCoverage]) -> some View {
        let summary = Self.incompleteRootsSummary(incomplete, bindingsByID: history.contents.mountedBindingsByID)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(summary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(String(localized: "Refresh", bundle: .module)) {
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
                ?? (root.bindingID?.rawValue ?? String(localized: "Archive", bundle: .module))
            switch root.status {
            case .unavailable: return String(localized: "\(name) is offline or disconnected", bundle: .module)
            case .denied: return String(localized: "\(name) cannot be read (permission denied)", bundle: .module)
            case .replaced: return String(localized: "\(name) is on a different volume than when adopted", bundle: .module)
            case .truncated: return String(localized: "\(name) reached maximum folder depth (\(root.truncatedEntryCount) deeper folders not scanned)", bundle: .module)
            case .failed: return String(localized: "\(name) failed to scan", bundle: .module)
            case .stale, .scanning: return String(localized: "\(name) is still updating", bundle: .module)
            case .current: return name
            }
        }
        return String(localized: "Some items are not shown: \(descriptions.joined(separator: "; ")).", bundle: .module)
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
}
