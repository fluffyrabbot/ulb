import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// The window for making, renaming, reordering and removing reactions, and for choosing
/// whether they are drawn as emoji or as icons.
final class ReactionsWindow: NSWindow {
    init(catalog: ReactionCatalog) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        title = "Reactions"
        contentViewController = NSHostingController(rootView: ReactionsView(catalog: catalog))
        setContentSize(NSSize(width: 540, height: 600))
        contentMinSize = NSSize(width: 440, height: 420)
        isReleasedWhenClosed = false
        center()
        setFrameAutosaveName("Reactions")
    }
}

struct ReactionsView: View {
    @Bindable var catalog: ReactionCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Show reactions as")
                Picker("Show reactions as", selection: $catalog.symbolStyle) {
                    ForEach(SymbolStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            ButtonPreview(catalog: catalog)
            Text("Drag to reorder. The first is where the clipboard shortcut saves.")
                .font(.callout)
                .foregroundStyle(.secondary)
            List {
                ForEach(catalog.reactions) { reaction in
                    ReactionRow(catalog: catalog, reaction: reaction, isFirst: reaction.id == catalog.reactions.first?.id)
                }
                .onMove { catalog.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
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
                Spacer()
                Text("\(catalog.reactions.count) of \(Reaction.maximumCount)")
                    .foregroundStyle(.secondary)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([catalog.store.rootDirectory])
                }
            }
        }
        .padding(16)
        .frame(minWidth: 440, minHeight: 420)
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

struct ReactionRow: View {
    let catalog: ReactionCatalog
    let reaction: Reaction
    let isFirst: Bool
    @State private var title: String
    @State private var isPickingSymbol = false
    @State private var isConfirmingRemoval = false
    @FocusState private var isEditingTitle: Bool

    init(catalog: ReactionCatalog, reaction: Reaction, isFirst: Bool) {
        self.catalog = catalog
        self.reaction = reaction
        self.isFirst = isFirst
        _title = State(initialValue: reaction.title)
    }

    private var problem: ReactionProblem? {
        catalog.problem(emoji: reaction.emoji, title: title, of: reaction)
    }

    private var itemCount: Int { catalog.itemCounts[reaction.id] ?? 0 }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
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
                        .foregroundStyle(Color.accentColor)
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
        .padding(.vertical, 4)
        // The separator spans the row; by default it starts under the row's first text,
        // which the name field and the count make different in every row.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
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
    let reactionIdentifier: String
    @State private var page: Page
    @State private var emojiText = ""
    @State private var search = ""

    init(catalog: ReactionCatalog, reactionIdentifier: String) {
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
            let icons = TablerIcons.search(search)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: 8), spacing: 4, pinnedViews: [.sectionHeaders]) {
                    if search.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section {
                            ForEach(TablerIcons.suggested(first: reaction.icon.name)) { iconButton($0, of: reaction) }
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
            Text(icons.count == 1 ? "1 icon" : "\(icons.count) icons from Tabler")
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

    private func iconButton(_ icon: TablerIcon, of reaction: Reaction) -> some View {
        Button {
            var edited = reaction
            edited.icon.name = icon.name
            catalog.update(edited)
        } label: {
            Group {
                if let image = TablerIcons.image(named: icon.name, color: reaction.icon.tint.color, side: 22) {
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
