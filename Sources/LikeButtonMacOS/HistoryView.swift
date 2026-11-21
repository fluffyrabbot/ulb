import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// The history window: a sidebar of reactions, kinds and sites, and the items of the chosen
/// one, searched, grouped by day and selectable from the keyboard.
///
/// What is shown and how many, the choice of layout, the review and the search field
/// are the window's title and toolbar, as in the Finder: `HistoryWindow` has the
/// system put them there. Drawn in a bare view, as most tests draw it, the history is
/// its sidebar and its items alone.
struct HistoryView: View {
    @Bindable var history: History

    var body: some View {
        NavigationSplitView {
            HistorySidebar(history: history)
                .navigationSplitViewColumnWidth(min: 160, ideal: 190, max: 260)
        } detail: {
            HistoryContent(history: history)
        }
        .frame(minWidth: 620, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
    }
}

struct HistorySidebar: View {
    @Bindable var history: History
    /// The reaction a drag of the history's items is over.
    @State private var dropTarget: String?
    /// Whether every site is listed, rather than those with the most items.
    @State private var showsEverySite = false

    /// How many sites are listed until a person asks for all of them.
    static let siteLimit = 8

    /// The sites the sidebar lists: all of them when asked for, else those with the
    /// most items. The site whose items the window shows is listed whatever its
    /// place, and stays listed when its last item is gone, so the section a person is
    /// looking at does not leave the sidebar under them.
    static func sites(shownOf sites: [HistorySite], everySite: Bool, section: HistorySection) -> [HistorySite] {
        var shown = everySite ? sites : Array(sites.prefix(siteLimit))
        if case .site(let name) = section, !shown.contains(where: { $0.name == name }) {
            shown.append(sites.first { $0.name == name } ?? HistorySite(name: name, itemCount: 0))
        }
        return shown
    }

    /// The kinds the sidebar lists: those with an item, as Photos lists the kinds of
    /// media it has. The kind whose items the window shows stays listed when its last
    /// item is gone, for the reason a site does.
    static func kinds(shownWith itemCount: (ItemKind) -> Int, section: HistorySection) -> [ItemKind] {
        ItemKind.allCases.filter { itemCount($0) > 0 || section == .kind($0) }
    }

    private func editReactions() {
        NSApplication.shared.sendAction(#selector(ApplicationController.showReactions), to: nil, from: nil)
    }

    /// What marks the reaction a drag is over, as the Finder marks a folder.
    private static var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2).padding(.horizontal, 10)
    }

    /// Whether a drag is over a reaction's row, as a drop destination reports it.
    private func isDropTarget(_ reaction: Reaction) -> Binding<Bool> {
        Binding(
            get: { dropTarget == reaction.id },
            set: { isOver in
                if isOver { dropTarget = reaction.id } else if dropTarget == reaction.id { dropTarget = nil }
            }
        )
    }

    /// The command, in a section's menu, that goes through its items one at a time.
    private func reviewButton(of section: HistorySection) -> some View {
        Button("Review") { history.beginReview(of: section) }
            .disabled(history.count(in: section) == 0)
    }

    var body: some View {
        List(selection: Binding<HistorySection?>(
            get: { history.section },
            set: { if let section = $0 { history.section = section } }
        )) {
            Label("All Items", systemImage: "tray.full")
                .badge(history.count(in: .all))
                .tag(HistorySection.all)
                .contextMenu { reviewButton(of: .all) }
            Section {
                ForEach(history.reactions) { reaction in
                    Label { Text(reaction.title) } icon: { ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16) }
                        .badge(history.count(in: .reaction(reaction.id)))
                        // The whole row takes the drop, not only its words.
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onDrop(of: [History.draggedItemsType], isTargeted: isDropTarget(reaction)) { providers in
                            HistoryActions.move(itemsDraggedIn: providers, to: reaction, in: history)
                        }
                        .listRowBackground(dropTarget == reaction.id ? Self.dropHighlight : nil)
                        .tag(HistorySection.reaction(reaction.id))
                        .contextMenu {
                            reviewButton(of: .reaction(reaction.id))
                            Divider()
                            Button("Edit Reactions…") { editReactions() }
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([history.store.folder(of: reaction)])
                            }
                        }
                }
            } header: {
                HStack {
                    Text("Reactions")
                    Spacer()
                    Button(action: editReactions) { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.borderless)
                        .help("Edit Reactions")
                        .accessibilityLabel("Edit Reactions")
                }
            }
            let externalReactions = history.catalog.externalReactions
            if !externalReactions.isEmpty {
                // What was reacted to on a site, with the site's own control. Nothing is
                // dropped here: the site is where such a reaction is given.
                Section("Given Elsewhere") {
                    ForEach(externalReactions) { reaction in
                        Label { Text(reaction.title) } icon: { ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16) }
                            .badge(history.count(in: .reaction(reaction.id)))
                            .tag(HistorySection.reaction(reaction.id))
                            .contextMenu {
                                reviewButton(of: .reaction(reaction.id))
                                Divider()
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([history.store.folder(of: reaction)])
                                }
                            }
                    }
                }
            }
            let kinds = Self.kinds(shownWith: { history.count(in: .kind($0)) }, section: history.section)
            if !kinds.isEmpty {
                Section("Kinds") {
                    ForEach(kinds, id: \.self) { kind in
                        Label(kind.title, systemImage: kind.symbolName)
                            .badge(history.count(in: .kind(kind)))
                            .tag(HistorySection.kind(kind))
                            .contextMenu { reviewButton(of: .kind(kind)) }
                    }
                }
            }
            let sites = history.sites
            if !sites.isEmpty {
                Section("Sources") {
                    ForEach(Self.sites(shownOf: sites, everySite: showsEverySite, section: history.section)) { site in
                        Label { Text(site.name) } icon: { SiteTile(name: site.name) }
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .badge(site.itemCount)
                            .tag(HistorySection.site(site.name))
                            .help(site.name)
                            .contextMenu { reviewButton(of: .site(site.name)) }
                    }
                    if sites.count > Self.siteLimit {
                        Button(showsEverySite ? "Show Fewer" : "Show All \(sites.count)") { showsEverySite.toggle() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

struct HistoryContent: View {
    @Bindable var history: History
    private enum Field: Hashable { case grid }
    @FocusState private var focus: Field?
    /// The item the grid is to scroll to, which a key moved the selection to.
    @State private var revealedItem: Item.ID?

    /// The item size when a pinch began, which the pinch scales; nil between pinches.
    @State private var sizeAtPinchStart: HistoryItemSize?

    /// How many cells of the given size fit across a grid of the given width.
    static func columnCount(width: CGFloat, itemSize: HistoryItemSize = .standard) -> Int {
        let spacing = itemSize.spacing
        return max(1, Int((width - 2 * spacing + spacing) / (itemSize.width + spacing)))
    }

    var body: some View {
        // The grid and the review take the keyboard as one view: were each to take
        // it for itself, it would be left behind with the one that goes away.
        ZStack {
            if history.isReviewing { HistoryReview(history: history) } else { content }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .grid)
        .onKeyPress(phases: .down) { press in history.isReviewing ? respondInReview(to: press) : respond(to: press) }
        .onAppear { if focus == nil { focus = .grid } }
        // A review answers the keyboard wherever it was begun or ended from: a menu
        // of the sidebar's leaves the keyboard with the sidebar.
        .onChange(of: history.isReviewing) { focus = .grid }
        .navigationTitle(sectionTitle)
        .navigationSubtitle(countTitle)
        .toolbar { toolbar }
        .searchable(text: $history.searchText, placement: .toolbar, prompt: "Search")
        // Return in the search field gives the keyboard back to the items it found.
        .onSubmit(of: .search) { focus = .grid }
    }

    private func respondInReview(to press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .leftArrow, .upArrow: history.review(by: -1)
        case .rightArrow, .downArrow: history.review(by: 1)
        case .space: QuickLook.toggle()
        case .return: HistoryActions.open(history.reviewedItem.map { [$0] } ?? [], in: history)
        case .escape: toggleReview()
        default:
            if Self.isDelete(press.key) {
                HistoryActions.removeReviewedItem(in: history)
            } else if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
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
        QuickLook.reloadIfVisible()
        return .handled
    }

    private var sectionTitle: String {
        switch history.section {
        case .all: "All Items"
        case .reaction(let identifier):
            history.catalog.reaction(identifier).map { history.catalog.menuTitle(of: $0) } ?? "Reaction"
        case .kind(let kind): kind.title
        case .site(let site): site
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
    }

    @ViewBuilder private var content: some View {
        if history.visibleItems.isEmpty {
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
                                NSWorkspace.shared.activateFileViewerSelecting([history.store.folder(of: reaction)])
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
                    grid
                    Divider()
                    HistoryGridBar(history: history)
                }
            case .list: HistoryList(history: history, revealedItem: $revealedItem) { focus = .grid }
            }
        }
    }

    /// A pinch on the grid scales the item size from what it was when the pinch began.
    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = sizeAtPinchStart ?? history.itemSize
                sizeAtPinchStart = start
                history.itemSize = HistoryItemSize(start.width * value.magnification)
            }
            .onEnded { _ in sizeAtPinchStart = nil }
    }

    private var grid: some View {
        let groups = history.visibleGroups()
        let itemSize = history.itemSize
        let spacing = itemSize.spacing
        let marksReactions = !itemSize.showsCaptions && history.showsSeveralReactions
        return GeometryReader { geometry in
            let columnCount = Self.columnCount(width: geometry.size.width, itemSize: itemSize)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columnCount),
                        alignment: .leading,
                        spacing: spacing,
                        pinnedViews: [.sectionHeaders]
                    ) {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.items) { item in
                                    ItemCell(
                                        item: item, history: history, isSelected: history.selection.contains(item.id),
                                        size: itemSize, marksReaction: marksReactions
                                    ) {
                                        focus = .grid
                                    }
                                    .id(item.id)
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    Text(group.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if history.grouping.headingStatesItemCount {
                                        Text("\(group.items.count)").font(.subheadline).foregroundStyle(.tertiary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .background(.background)
                            }
                        }
                    }
                    .padding(spacing)
                }
                .simultaneousGesture(pinch)
                // A click between cells clears the selection, as in the Finder.
                .background {
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        history.selection = []
                        focus = .grid
                    }
                }
                .onAppear {
                    history.columnCount = columnCount
                    // Back from a review, the grid shows the item the review ended on.
                    if let selected = history.selectedItems.first { proxy.scrollTo(selected.id) }
                }
                .onChange(of: columnCount) { history.columnCount = columnCount }
                .onChange(of: revealedItem) {
                    if let revealedItem { proxy.scrollTo(revealedItem) }
                    revealedItem = nil
                }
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
            QuickLook.toggle()
            return .handled
        case .return:
            HistoryActions.open(history.selectedItems, in: history)
            return .handled
        default:
            if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
                case "a": history.selectAll()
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
        QuickLook.reloadIfVisible()
        return .handled
    }

    /// The reaction a typed digit names: 1 the first, up to 9; none for anything else.
    static func reaction(numbered characters: String, among reactions: [Reaction]) -> Reaction? {
        guard characters.count == 1, let number = Int(characters), reactions.indices.contains(number - 1) else { return nil }
        return reactions[number - 1]
    }
}

/// What the history does to items, shared by the keyboard, the cells and their menu.
@MainActor
enum HistoryActions {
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
    private static func perform(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            NSAlert(error: error).runModal()
        }
        QuickLook.reloadIfVisible()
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
        Menu("Move To") {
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
        case .text(let text):
            provider = NSItemProvider(object: text as NSString)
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

/// The line under the grid: what is selected, said as a caption would say it where
/// cells have none, and the slider that sets how large the items are drawn.
struct HistoryGridBar: View {
    @Bindable var history: History

    /// The item size as a number the slider sets.
    private var width: Binding<CGFloat> {
        Binding(get: { history.itemSize.width }, set: { history.itemSize = HistoryItemSize($0) })
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(history.selectionSummary(showingCaptions: history.itemSize.showsCaptions))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "square.grid.3x3").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: width, in: HistoryItemSize.range)
                .controlSize(.small)
                .frame(width: 110)
                // The grid keeps the keyboard: its arrow keys are the selection's.
                .focusable(false)
                .accessibilityLabel("Item Size")
                .help("Item Size (Command-Plus, Command-Minus)")
            Image(systemName: "square.grid.2x2").imageScale(.large).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
    }
}

struct ItemCell: View {
    let item: Item
    let history: History
    let isSelected: Bool
    /// How large the grid draws its items, which decides whether the cell has a caption.
    var size: HistoryItemSize = .standard
    /// Whether a cell with no caption is marked with its reaction, as it is where the
    /// items shown are under more than one.
    var marksReaction = false
    /// Called on a click, so the grid takes the keyboard.
    let onClick: () -> Void

    /// The radius of the preview's corners, and how far outside it the ring that marks
    /// a selected item is drawn.
    static let previewCornerRadius: CGFloat = 8
    static let selectionRingOutset: CGFloat = 4
    /// The side of the reaction a cell with no caption is marked with, and the margin
    /// of the patch it stands on around it.
    static let reactionMarkSide: CGFloat = 14
    static let reactionMarkMargin: CGFloat = 3

    /// The side of a link's site tile in a cell of the given size: a third of the cell,
    /// within what reads as a mark and not as a picture.
    static func siteTileSide(for size: HistoryItemSize) -> CGFloat {
        min(56, max(24, (size.width / 3).rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The preview is the cell: nothing is drawn behind it, and a selected item
            // is marked by a ring around its preview, as a photo is in Photos.
            Color.clear
                .aspectRatio(size.previewAspectRatio, contentMode: .fit)
                .overlay { preview }
                .clipShape(RoundedRectangle(cornerRadius: Self.previewCornerRadius))
                // An edge, so a pale picture does not run into the window behind it.
                .overlay(RoundedRectangle(cornerRadius: Self.previewCornerRadius).strokeBorder(Color.primary.opacity(0.08)))
                .overlay(alignment: .bottomLeading) {
                    if marksReaction && !size.showsCaptions, let reaction = history.reaction(of: item) {
                        // On a patch of the window's own colour, which no picture shows
                        // through, so a heart is seen on a red picture as on any other.
                        // Its edge and shadow part it from a picture as pale as itself.
                        let patch = RoundedRectangle(cornerRadius: 6)
                        ReactionFaceView(catalog: history.catalog, reaction: reaction, side: Self.reactionMarkSide)
                            .padding(Self.reactionMarkMargin)
                            .background(Color(nsColor: .controlBackgroundColor), in: patch)
                            .overlay(patch.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                            .padding(4)
                    }
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Self.previewCornerRadius + Self.selectionRingOutset)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(-Self.selectionRingOutset)
                    }
                }
            if size.showsCaptions { captionLines }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The cell takes clicks over its whole frame, between its lines as on them,
        // and nowhere else. Clipping hides what an image scaled to fill draws outside
        // its preview, but not where it takes clicks: without this a tall image
        // answers for the cells above and below it.
        .contentShape(Rectangle())
        // What a caption says, and what it leaves out or cuts short, is shown when the
        // pointer rests on the cell: with no caption, that is the one place it is.
        .help(history.details(of: item))
        .modifier(interaction)
    }

    /// The name and the caption under the preview.
    private var captionLines: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = Self.title(under: item) {
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 4) {
                if let reaction = history.reaction(of: item) {
                    ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 14)
                }
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    /// The item's name, where its preview does not already give it. A text is named
    /// by its first line and an untitled link by its host, and the preview shows both;
    /// either has a line of its own only when the page it came from named it otherwise.
    static func title(under item: Item) -> String? {
        let title = History.title(of: item)
        switch item.payload {
        case .image, .file:
            return title
        case .link(let url):
            return title.caseInsensitiveCompare(url.host() ?? url.absoluteString) == .orderedSame ? nil : title
        case .text(let text):
            guard let named = item.provenance.pageTitle ?? item.provenance.title, !named.isEmpty else { return nil }
            return text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(named) ? nil : title
        }
    }

    /// Where the item came from, as far as nothing nearer says it: its site, unless the
    /// heading over it or a link's own preview names that site, else its application,
    /// unless the heading names that.
    static func origin(of item: Item, under grouping: HistoryGrouping) -> String? {
        var siteOfPreview: String?
        if case .link(let url) = item.payload { siteOfPreview = HistoryGrouping.site(of: url) }
        if grouping != .site, let site = HistoryGrouping.site(of: item), site != siteOfPreview { return site }
        if grouping != .application, let name = item.provenance.application?.name, !name.isEmpty { return name }
        return nil
    }

    private var interaction: ItemInteraction {
        ItemInteraction(item: item, history: history, isSelected: isSelected, onClick: onClick)
    }

    /// What dragging the cell carries.
    var dragProvider: NSItemProvider { interaction.dragProvider }

    @ViewBuilder private var preview: some View {
        switch item.payload {
        case .image:
            ThumbnailView(file: history.store.fileURL(of: item), loader: history.thumbnails, fills: true)
        case .file(let fileName):
            let isVideo = History.isVideo(fileName: fileName)
            ThumbnailView(file: history.store.fileURL(of: item), loader: history.thumbnails, fills: isVideo)
                .overlay {
                    if isVideo {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: min(30, (size.width / 5).rounded())))
                            .foregroundStyle(.white, .black.opacity(0.45))
                            .shadow(radius: 2)
                    }
                }
        case .link(let url):
            // The site the link leads to, marked as the sidebar marks it, and named
            // where the cell has room for words.
            VStack(spacing: 6) {
                SiteTile(name: HistoryGrouping.site(of: url) ?? "", side: Self.siteTileSide(for: size))
                if size.showsCaptions {
                    Text(url.host() ?? url.absoluteString).font(.callout).lineLimit(2).multilineTextAlignment(.center)
                }
            }
            .foregroundStyle(.secondary)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.08))
        case .text(let text):
            // As many lines as the preview has room for.
            Text(text)
                .font(size.showsCaptions ? .callout : .caption)
                .padding(size.showsCaptions ? 10 : 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.secondary.opacity(0.08))
        }
    }

    /// Where it came from and when it was saved: the time alone under a day's heading,
    /// which gives the day, and the date with it under any other.
    private var caption: String {
        let origin = Self.origin(of: item, under: history.grouping)
        let saved = item.captureDate.formatted(date: history.grouping.headingStatesDay ? .omitted : .abbreviated, time: .shortened)
        return [origin, saved].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A file's Quick Look thumbnail, made in the background; the file's icon when there is none.
struct ThumbnailView: View {
    let file: URL
    let loader: ThumbnailLoader
    /// Whether the thumbnail fills the frame, cropped, as photos and videos do; else it fits.
    let fills: Bool
    /// The side of the square the thumbnail is made to fit, in points.
    let side: CGFloat
    /// The side a cell's thumbnail is made at, the side a review's is, and the side of
    /// the one on a row of the list.
    static let side: CGFloat = 240
    static let reviewSide: CGFloat = 1024
    static let rowSide: CGFloat = 36

    @State private var image: NSImage?
    @State private var hasNoThumbnail = false
    /// What there is to see of the thumbnail, measured for a picture alone: a file's
    /// icon is made to be seen on anything.
    @State private var ink: PictureInk?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    init(file: URL, loader: ThumbnailLoader, fills: Bool, side: CGFloat = ThumbnailView.side) {
        self.file = file
        self.loader = loader
        self.fills = fills
        self.side = side
        // A thumbnail already made is shown at once, without a frame of placeholder.
        let cached = loader.cachedThumbnail(of: file, side: side)
        _image = State(initialValue: cached)
        _ink = State(initialValue: cached.flatMap { Self.ink(of: $0, thumbnailOf: file) })
    }

    /// What there is to see of a file's thumbnail, if the file is a picture.
    static func ink(of thumbnail: NSImage, thumbnailOf file: URL) -> PictureInk? {
        guard UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else { return nil }
        return PictureInk(thumbnail)
    }

    /// What is drawn behind the thumbnail so that it can be seen in this appearance.
    private var backing: ThumbnailBacking? {
        ink.flatMap { ThumbnailBacking(of: $0, inDarkAppearance: colorScheme == .dark) }
    }

    /// Changes when the file does, so an edited file gets a new thumbnail.
    private var version: String {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(file.path(percentEncoded: false))|\(modified?.timeIntervalSince1970 ?? 0)|\(side)"
    }

    var body: some View {
        Group {
            if let image {
                // An overlay takes no part in layout, so an image scaled to fill a frame
                // of another shape is cropped by the frame rather than widening it.
                Color.clear.overlay {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                        // Behind the picture alone, not the frame it is fitted into.
                        .background(backing?.color)
                }
                .clipped()
            } else if hasNoThumbnail {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false)))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // A twelfth of the side around a cell's icon, and no more at any size.
                    .padding(min(20, side / 12))
            } else {
                Color.secondary.opacity(0.08)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(fills ? 0 : 0.08))
        .task(id: version) {
            let made = await loader.thumbnail(of: file, side: side, scale: displayScale)
            image = made
            ink = made.flatMap { Self.ink(of: $0, thumbnailOf: file) }
            hasNoThumbnail = made == nil
        }
    }
}

/// A reaction's face as the catalog draws it now.
struct ReactionFaceView: View {
    let catalog: ReactionCatalog
    let reaction: Reaction
    let side: CGFloat

    var body: some View {
        Image(nsImage: catalog.image(of: reaction, side: side))
            .frame(width: side, height: side)
            .accessibilityLabel(reaction.title)
    }
}
