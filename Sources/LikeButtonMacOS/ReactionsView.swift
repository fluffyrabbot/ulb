import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// The Reactions pane of the settings: making, renaming, reordering and removing
/// reactions, with the button as they leave it, and the way to the choosing of the
/// button's reactions from the registry.
struct ReactionsView: View {
    let catalog: ReactionCatalog
    /// Opens the choosing of the button's reactions.
    var chooseReactions: () -> Void = {}

    static let chooseReactionsTitle = "Choose Reactions…"

    /// The height each row is drawn at, by its reaction.
    @State private var rowHeights: [Reaction.ID: CGFloat] = [:]
    /// The row being dragged to another place, while it is.
    @State private var move: RowMove?
    @Environment(\.colorScheme) private var colorScheme

    private static let listCornerRadius: CGFloat = 8
    /// The height a row is taken to have until it has been measured.
    private static let estimatedRowHeight: CGFloat = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ButtonPreview(catalog: catalog)
            Text("Drag a reaction by its handle to reorder. The first is where the clipboard shortcut saves.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            rows
            if let problem = catalog.lastProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            HStack {
                Button {
                    catalog.addReaction()
                } label: {
                    Label("Add Reaction", systemImage: "plus")
                }
                .disabled(catalog.reactions.count >= Reaction.maximumCount)
                Button(Self.chooseReactionsTitle) { chooseReactions() }
                    .help("Choose the button's reactions from those the application offers, or take a set made beforehand.")
                Spacer()
                Text("\(catalog.reactions.count) of \(Reaction.maximumCount)")
                    .foregroundStyle(.secondary)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([catalog.store.rootDirectory])
                }
            }
        }
        .padding(20)
        .frame(width: SettingsPane.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The reactions, one to a row. The rows are not a list's: a list is a table, and a
    /// table holds a click in a text field back for as long as a double click may
    /// take, to see whether it is one, so a name would take half a second to answer.
    private var rows: some View {
        let reactions = catalog.reactions
        return VStack(spacing: 0) {
            ForEach(Array(reactions.enumerated()), id: \.element.id) { index, reaction in
                ReactionRow(catalog: catalog, reaction: reaction, isFirst: index == 0) {
                    handle(of: reaction, at: index, among: reactions)
                }
                .padding(.horizontal, 10)
                .background {
                    // The row dragged covers those it passes over, and is lifted above
                    // them: lighter than they are, which in the dark appearance the
                    // window's own colour is not.
                    if move?.source == index {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .windowBackgroundColor))
                            .overlay(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(colorScheme == .dark ? 0.12 : 0)))
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.2), radius: 4, y: 1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if index < reactions.count - 1, move?.source != index { Divider().padding(.horizontal, 10) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeights[reaction.id] = $0 }
                .offset(y: move?.offset(ofRowAt: index) ?? 0)
                .zIndex(move?.source == index ? 1 : 0)
                .animation(move?.source == index ? nil : .snappy(duration: 0.18), value: move?.destination)
            }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Self.listCornerRadius))
    }

    /// The handle a row is dragged by, which also moves it a place at a time for
    /// those who do not drag.
    private func handle(of reaction: Reaction, at index: Int, among reactions: [Reaction]) -> some View {
        Image(systemName: "line.3.horizontal")
            .foregroundStyle(.tertiary)
            .frame(width: 20, height: 34)
            .overlay {
                RowDragArea { translation in
                    if move == nil {
                        let heights = reactions.map { rowHeights[$0.id] ?? Self.estimatedRowHeight }
                        move = RowMove(source: index, rowHeights: heights)
                    }
                    move?.translation = translation
                } onEnded: {
                    if let move, move.destination != move.source {
                        catalog.move(fromOffsets: [move.source], toOffset: move.insertionOffset)
                    }
                    move = nil
                }
            }
            .help("Drag to reorder")
            .accessibilityLabel("Place of \(reaction.title)")
            .accessibilityValue("\(index + 1) of \(reactions.count)")
            .accessibilityAction(named: "Move Up") {
                if index > 0 { catalog.move(fromOffsets: [index], toOffset: index - 1) }
            }
            .accessibilityAction(named: "Move Down") {
                if index < reactions.count - 1 { catalog.move(fromOffsets: [index], toOffset: index + 2) }
            }
    }
}

/// The part of a row it is dragged by. It follows the mouse itself, in the window's
/// coordinates: the row moves under the pointer while it is dragged, and a table, which
/// would do this for a list, is what the rows cannot be.
struct RowDragArea: NSViewRepresentable {
    /// Told how far down the pointer has gone since the drag began; negative, up.
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeNSView(context: Context) -> TrackingView {
        TrackingView()
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onChanged = onChanged
        view.onEnded = onEnded
    }

    final class TrackingView: NSView {
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: () -> Void = {}
        /// Where the mouse went down, in the window's coordinates; nil while it is up.
        private var start: NSPoint?

        // The settings need not be in front for a row to be dragged.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: start == nil ? .openHand : .closedHand)
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            window?.invalidateCursorRects(for: self)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            // The window's coordinates rise upward; a row's place is counted downward.
            onChanged(start.y - event.locationInWindow.y)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            window?.invalidateCursorRects(for: self)
            onEnded()
        }
    }
}

/// A row of a column being dragged to another place in it.
struct RowMove: Equatable {
    /// The place of the row dragged, before the drag.
    let source: Int
    /// The heights of the column's rows, in order.
    let rowHeights: [CGFloat]
    /// How far the pointer has gone down since the drag began; negative, up.
    var translation: CGFloat = 0

    /// How far the row is drawn from its place: as far as the pointer has gone, but
    /// not out of the column.
    var sourceOffset: CGFloat {
        let above = rowHeights[..<source].reduce(0, +)
        let below = rowHeights[(source + 1)...].reduce(0, +)
        return min(max(translation, -above), below)
    }

    /// The place the row would have were it let go now. It takes another row's place
    /// once its edge on that side has passed that row's middle, so a row held at the
    /// end of the column is the last.
    var destination: Int {
        var top: CGFloat = 0
        var middles: [CGFloat] = []
        for height in rowHeights {
            middles.append(top + height / 2)
            top += height
        }
        let upperEdge = middles[source] - rowHeights[source] / 2 + sourceOffset
        let lowerEdge = upperEdge + rowHeights[source]
        let passedBelow = middles.indices.filter { $0 > source && middles[$0] < lowerEdge }.count
        let passedAbove = middles.indices.filter { $0 < source && middles[$0] > upperEdge }.count
        return source + passedBelow - passedAbove
    }

    /// The destination as the offset a list's move is given, which counts the places
    /// before the row is taken out.
    var insertionOffset: Int {
        destination > source ? destination + 1 : destination
    }

    /// How far a row is drawn from its place while the drag lasts: the row dragged
    /// follows the pointer, and those between its place and its destination make room.
    func offset(ofRowAt index: Int) -> CGFloat {
        let destination = destination
        if index == source { return sourceOffset }
        if source < index, index <= destination { return -rowHeights[source] }
        if destination <= index, index < source { return rowHeights[source] }
        return 0
    }
}

/// The button as it looks with the reactions as they are now.
struct ButtonPreview: View {
    let catalog: ReactionCatalog

    var body: some View {
        HStack(spacing: 0) {
            ForEach(catalog.buttonReactions) { reaction in
                ReactionFaceView(catalog: catalog, reaction: reaction, side: 28)
                    .frame(width: ReactionDropView.cellSize, height: ReactionDropView.cellSize)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: ReactionDropView.cellSize / 2)
                .fill(Color(nsColor: .windowBackgroundColor))
                .strokeBorder(Color(nsColor: .separatorColor))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Button preview")
    }
}

struct ReactionRow<Handle: View>: View {
    let catalog: ReactionCatalog
    let reaction: Reaction
    let isFirst: Bool
    /// What the row is dragged by, drawn at its leading end.
    let handle: Handle
    @State private var title: String
    @State private var isPickingSymbol = false
    @State private var isConfirmingRemoval = false
    @FocusState private var isEditingTitle: Bool

    init(catalog: ReactionCatalog, reaction: Reaction, isFirst: Bool, @ViewBuilder handle: () -> Handle) {
        self.catalog = catalog
        self.reaction = reaction
        self.isFirst = isFirst
        self.handle = handle()
        _title = State(initialValue: reaction.title)
    }

    private var problem: ReactionProblem? {
        catalog.problem(emoji: reaction.emoji, title: title, of: reaction)
    }

    private var itemCount: Int { catalog.itemCounts[reaction.id] ?? 0 }

    var body: some View {
        HStack(spacing: 10) {
            handle
            Button {
                isPickingSymbol = true
            } label: {
                ReactionFaceView(catalog: catalog, reaction: reaction, side: 24)
                    .frame(width: 34, height: 34)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .help("Choose the emoji, icon or picture")
            .accessibilityLabel("Symbol of \(reaction.title)")
            .popover(isPresented: $isPickingSymbol, arrowEdge: .bottom) {
                SymbolPicker(catalog: catalog, reactionIdentifier: reaction.id)
            }
            .dropDestination(for: Data.self) { items, _ in
                guard let data = items.first else { return false }
                catalog.setPicture(of: reaction, imageData: data)
                return true
            }
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($isEditingTitle)
                    .onSubmit(commitTitle)
                    .onChange(of: isEditingTitle) { _, editing in if !editing { commitTitle() } }
                    .accessibilityLabel("Name")
                if let problem, title != reaction.title {
                    Text(problem.message).font(.caption).foregroundStyle(.red)
                } else if isFirst {
                    Label("Clipboard shortcut saves here", systemImage: "keyboard")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(itemCount == 1 ? "1 item" : "\(itemCount) items")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(minWidth: 60, alignment: .trailing)
            Button {
                isConfirmingRemoval = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(catalog.reactions.count <= 1)
            .help("Delete \(reaction.title)")
            .accessibilityLabel("Delete \(reaction.title)")
            .confirmationDialog("Delete \(reaction.title)?", isPresented: $isConfirmingRemoval) {
                if itemCount > 0 {
                    ForEach(catalog.reactions.filter { $0.id != reaction.id }) { other in
                        Button("Move \(itemCount == 1 ? "1 Item" : "\(itemCount) Items") to \(other.title)") {
                            catalog.remove(reaction, movingItemsTo: other)
                        }
                    }
                }
                Button("Move Folder to the Trash", role: .destructive) { catalog.remove(reaction) }
            } message: {
                Text(itemCount == 0
                    ? "Its empty folder goes to the Trash."
                    : "Move its items to another reaction first, or move the folder with its items to the Trash, from where they can be put back.")
            }
        }
        .padding(.vertical, 8)
        .onChange(of: reaction.title) { _, newTitle in if !isEditingTitle { title = newTitle } }
    }

    private func commitTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed != reaction.title else { return }
        guard problem == nil else { return }
        var edited = reaction
        edited.title = trimmed
        catalog.update(edited)
    }
}

/// The popover choosing what a reaction is drawn as: its emoji, its icon and tint, or a picture.
struct SymbolPicker: View {
    private enum Page: String, CaseIterable { case emoji = "Emoji", icon = "Icon", picture = "Picture" }

    let catalog: ReactionCatalog
    let reactionIdentifier: ReactionID
    @State private var page: Page
    @State private var emojiText = ""
    @State private var search = ""

    init(catalog: ReactionCatalog, reactionIdentifier: ReactionID) {
        self.catalog = catalog
        self.reactionIdentifier = reactionIdentifier
        let reaction = catalog.reaction(reactionIdentifier)
        _page = State(initialValue: reaction?.hasImage == true ? .picture : catalog.symbolStyle == .icons ? .icon : .emoji)
    }

    private var reaction: Reaction? { catalog.reaction(reactionIdentifier) }

    /// Emoji offered at a click.
    private static let suggestedEmoji = ["👍", "❤️", "⭐️", "🔖", "😂", "🔥", "💡", "📌", "🎉", "👀", "✅", "🎵", "📷", "🍕", "🐱", "🚀", "🧠", "📚", "💰", "🛒"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Kind", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let reaction {
                switch page {
                case .emoji: emojiPage(reaction)
                case .icon: iconPage(reaction)
                case .picture: picturePage(reaction)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func emojiPage(_ reaction: Reaction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Type or pick an emoji", text: $emojiText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: emojiText) { _, text in
                        guard let emoji = text.last(where: Reaction.isEmoji) else { return }
                        setEmoji(String(emoji), of: reaction)
                        emojiText = ""
                    }
                Button("Character Viewer") { NSApplication.shared.orderFrontCharacterPalette(nil) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 28), spacing: 2), count: 10), spacing: 4) {
                ForEach(Self.suggestedEmoji, id: \.self) { emoji in
                    Button { setEmoji(emoji, of: reaction) } label: {
                        Text(emoji).font(.system(size: 20)).frame(maxWidth: .infinity, minHeight: 30)
                            .background(reaction.emoji == emoji ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(emoji)
                }
            }
            HStack {
                Text(reaction.emoji.map { "The folder is named “\($0) \(reaction.title)”." } ?? "The folder is named “\(reaction.title)”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if reaction.emoji != nil {
                    Button("No Emoji") { setEmoji(nil, of: reaction) }
                }
            }
        }
    }

    private func setEmoji(_ emoji: String?, of reaction: Reaction) {
        var edited = reaction
        edited.emoji = emoji
        catalog.update(edited)
    }

    private func iconPage(_ reaction: Reaction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(ReactionTint.allCases, id: \.self) { tint in
                    Button {
                        var edited = reaction
                        edited.icon.tint = tint
                        catalog.update(edited)
                    } label: {
                        Circle().fill(Color(nsColor: tint.color))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: reaction.icon.tint == tint ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tint.rawValue.capitalized)
                    .accessibilityAddTraits(reaction.icon.tint == tint ? .isSelected : [])
                }
            }
            TextField("Search icons", text: $search)
                .textFieldStyle(.roundedBorder)
            let icons = ReactionIconSet.search(search)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: 8), spacing: 4, pinnedViews: [.sectionHeaders]) {
                    if search.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section {
                            ForEach(ReactionIconSet.suggested(first: reaction.icon.name)) { iconButton($0, of: reaction) }
                        } header: {
                            gridHeading("Suggested")
                        }
                        Section {
                            ForEach(icons) { iconButton($0, of: reaction) }
                        } header: {
                            gridHeading("All Icons")
                        }
                    } else {
                        ForEach(icons) { iconButton($0, of: reaction) }
                    }
                }
            }
            .frame(height: 240)
            Text(icons.count == 1 ? "1 icon" : "\(icons.count) icons from Tabler and Fluent UI Emoji")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func gridHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .background(.background)
    }

    private func iconButton(_ icon: ReactionIconSet.Icon, of reaction: Reaction) -> some View {
        Button {
            var edited = reaction
            edited.icon.name = icon.name
            catalog.update(edited)
        } label: {
            Group {
                if let image = ReactionArtwork.image(ofIconNamed: icon.name, color: reaction.icon.tint.color, side: 22) {
                    Image(nsImage: image)
                }
            }
            .frame(width: 34, height: 34)
            .background(reaction.icon.name == icon.name ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(icon.name)
        .accessibilityLabel(icon.name)
    }

    private func picturePage(_ reaction: Reaction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("A picture is drawn in place of the emoji and the icon, in either style.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose Image…") { choosePicture(for: reaction) }
                if reaction.hasImage {
                    Button("Remove Picture") { catalog.removePicture(of: reaction) }
                }
            }
            Text("You can also drop an image onto the symbol in the list.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func choosePicture(for reaction: Reaction) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a picture for \(reaction.title)"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        catalog.setPicture(of: reaction, from: file)
    }
}
