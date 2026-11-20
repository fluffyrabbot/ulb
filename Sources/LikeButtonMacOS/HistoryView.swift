import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// The history window: a sidebar of reactions and kinds, and the items of the chosen
/// one, searched, grouped by day and selectable from the keyboard.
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

    var body: some View {
        List(selection: Binding<HistorySection?>(
            get: { history.section },
            set: { if let section = $0 { history.section = section } }
        )) {
            Label("All Items", systemImage: "tray.full")
                .badge(history.count(in: .all))
                .tag(HistorySection.all)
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
            Section("Kinds") {
                ForEach(ItemKind.allCases, id: \.self) { kind in
                    Label(kind.title, systemImage: kind.symbolName)
                        .badge(history.count(in: .kind(kind)))
                        .tag(HistorySection.kind(kind))
                }
            }
        }
        .listStyle(.sidebar)
    }
}

struct HistoryContent: View {
    @Bindable var history: History
    private enum Field: Hashable { case grid, search }
    @FocusState private var focus: Field?

    /// The narrowest a cell is drawn, and the space between cells.
    static let cellMinimumWidth: CGFloat = 180
    static let spacing: CGFloat = 12

    /// How many cells fit across a grid of the given width.
    static func columnCount(width: CGFloat) -> Int {
        max(1, Int((width - 2 * spacing + spacing) / (cellMinimumWidth + spacing)))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
    }

    private var sectionTitle: String {
        switch history.section {
        case .all: "All Items"
        case .reaction(let identifier):
            history.reactions.first { $0.id == identifier }.map { history.catalog.menuTitle(of: $0) } ?? "Reaction"
        case .kind(let kind): kind.title
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(sectionTitle).font(.headline)
            Text(history.visibleItems.count == 1 ? "1 item" : "\(history.visibleItems.count) items")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $history.searchText)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onSubmit { focus = .grid }
                if !history.searchText.isEmpty {
                    Button { history.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Clear the search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: 240)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // Command-F finds, as in every other window.
        .background {
            Button("Find") { focus = .search }
                .keyboardShortcut("f")
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var content: some View {
        let days = history.visibleDays()
        if days.isEmpty {
            Group {
                if !history.searchText.isEmpty {
                    ContentUnavailableView.search(text: history.searchText)
                } else {
                    ContentUnavailableView(
                        "Nothing here yet",
                        systemImage: "tray",
                        description: Text("Drag an image, a link, a file or text onto the floating button, or put a file into a reaction's folder.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geometry in
                let columnCount = Self.columnCount(width: geometry.size.width)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing, alignment: .top), count: columnCount),
                            alignment: .leading,
                            spacing: Self.spacing,
                            pinnedViews: [.sectionHeaders]
                        ) {
                            ForEach(days) { day in
                                Section {
                                    ForEach(day.items) { item in
                                        ItemCell(item: item, history: history, isSelected: history.selection.contains(item.id)) {
                                            focus = .grid
                                        }
                                        .id(item.id)
                                    }
                                } header: {
                                    Text(day.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 4)
                                        .background(.background)
                                }
                            }
                        }
                        .padding(Self.spacing)
                    }
                    // A click between cells clears the selection, as in the Finder.
                    .background {
                        Color.clear.contentShape(Rectangle()).onTapGesture {
                            history.selection = []
                            focus = .grid
                        }
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focus, equals: .grid)
                    .onKeyPress(phases: .down) { press in respond(to: press, proxy: proxy) }
                    .onAppear {
                        history.columnCount = columnCount
                        if focus == nil { focus = .grid }
                    }
                    .onChange(of: columnCount) { history.columnCount = columnCount }
                }
            }
        }
    }

    private func respond(to press: KeyPress, proxy: ScrollViewProxy) -> KeyPress.Result {
        let extending = press.modifiers.contains(.shift)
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
        case .delete where press.modifiers.contains(.command):
            HistoryActions.moveToTrash(history.selectedItems, in: history)
            return .handled
        default:
            if press.modifiers.contains(.command) {
                switch press.characters.lowercased() {
                case "a": history.selectAll()
                case "z" where extending: HistoryActions.redoMove(in: history)
                case "z": HistoryActions.undoMove(in: history)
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
        if let moved { proxy.scrollTo(moved) }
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

    static func undoMove(in history: History) {
        perform { try history.undoMove() }
    }

    static func redoMove(in history: History) {
        perform { try history.redoMove() }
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

struct ItemCell: View {
    let item: Item
    let history: History
    let isSelected: Bool
    /// Called on a click, so the grid takes the keyboard.
    let onClick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            preview
                .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 120)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                // Clipping hides what an image scaled to fill draws outside this frame,
                // but not where it takes clicks: a tall image would answer for the
                // cell above it. This limits clicks to the frame too.
                .contentShape(Rectangle())
            Text(History.title(of: item))
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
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
        .padding(8)
        .background(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(RoundedRectangle(cornerRadius: 10))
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

    /// What dragging the cell carries: for another application the file, the address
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
        // when the cell is in it.
        let dragged = history.draggedItemsData(startingAt: item)
        provider.registerDataRepresentation(forTypeIdentifier: History.draggedItemsType.identifier, visibility: .all) { completion in
            completion(dragged, nil)
            return nil
        }
        return provider
    }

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
                            .font(.system(size: 30))
                            .foregroundStyle(.white, .black.opacity(0.45))
                            .shadow(radius: 2)
                    }
                }
        case .link(let url):
            VStack(spacing: 6) {
                Image(systemName: "link").font(.title)
                Text(url.host() ?? url.absoluteString).font(.callout).lineLimit(2).multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.08))
        case .text(let text):
            Text(text)
                .font(.callout)
                .lineLimit(6)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.secondary.opacity(0.08))
        }
    }

    /// Where it came from and the time it was saved; the day is the heading above.
    private var caption: String {
        let origin = item.provenance.pageURL?.host() ?? item.provenance.sourceURL?.host() ?? item.provenance.application?.name
        let time = item.captureDate.formatted(date: .omitted, time: .shortened)
        return [origin, time].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A file's Quick Look thumbnail, made in the background; the file's icon when there is none.
struct ThumbnailView: View {
    let file: URL
    let loader: ThumbnailLoader
    /// Whether the thumbnail fills the frame, cropped, as photos and videos do; else it fits.
    let fills: Bool
    static let side: CGFloat = 240

    @State private var image: NSImage?
    @State private var hasNoThumbnail = false
    @Environment(\.displayScale) private var displayScale

    init(file: URL, loader: ThumbnailLoader, fills: Bool) {
        self.file = file
        self.loader = loader
        self.fills = fills
        // A thumbnail already made is shown at once, without a frame of placeholder.
        _image = State(initialValue: loader.cachedThumbnail(of: file, side: Self.side))
    }

    /// Changes when the file does, so an edited file gets a new thumbnail.
    private var version: String {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(file.path(percentEncoded: false))|\(modified?.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        Group {
            if let image {
                // An overlay takes no part in layout, so an image scaled to fill a frame
                // of another shape is cropped by the frame rather than widening it.
                Color.clear.overlay {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                }
                .clipped()
            } else if hasNoThumbnail {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false)))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(20)
            } else {
                Color.secondary.opacity(0.08)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(fills ? 0 : 0.08))
        .task(id: version) {
            let made = await loader.thumbnail(of: file, side: Self.side, scale: displayScale)
            image = made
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
