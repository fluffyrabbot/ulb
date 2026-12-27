// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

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

struct ReactionRow<Handle: View>: View {
    let catalog: ReactionCatalog
    let reaction: Reaction
    let isFirst: Bool
    var webhooks: DiscordWebhookController? = nil
    /// What the row is dragged by, drawn at its leading end.
    let handle: Handle
    @State private var title: String
    @State private var isPickingSymbol = false
    @State private var isConfirmingRemoval = false
    @FocusState private var isEditingTitle: Bool

    init(
        catalog: ReactionCatalog,
        reaction: Reaction,
        isFirst: Bool,
        webhooks: DiscordWebhookController? = nil,
        @ViewBuilder handle: () -> Handle
    ) {
        self.catalog = catalog
        self.reaction = reaction
        self.isFirst = isFirst
        self.webhooks = webhooks
        self.handle = handle()
        _title = State(initialValue: reaction.title)
    }

    private var boundDestination: DiscordWebhookDestination? {
        webhooks?.boundDestination(for: reaction, in: catalog.store)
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
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                if url.isFileURL {
                    catalog.setPicture(of: reaction, from: url)
                    return true
                }
                guard DiscordAddress.customEmoji(from: url) != nil else { return false }
                Task { @MainActor in
                    if let png = try? await DiscordEmojiArtwork.fetchPNGData(from: url) {
                        catalog.setPicture(of: reaction, imageData: png)
                    }
                }
                return true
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
                } else if let boundDestination {
                    Label("Drop sends to \(boundDestination.name)", systemImage: "paperplane.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                } else if reaction.isArchiveOnly {
                    let layoutSuffix = reaction.writeLayout != .flat ? " · \(reaction.writeLayout.shortLabel)" : ""
                    Label("Archive-only bucket\(layoutSuffix)", systemImage: "archivebox")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if reaction.writeLayout != .flat || reaction.namingPreset != .standard {
                    let parts = [
                        reaction.writeLayout != .flat ? reaction.writeLayout.shortLabel : nil,
                        reaction.namingPreset != .standard ? reaction.namingPreset.shortLabel : nil,
                    ].compactMap { $0 }.joined(separator: " · ")
                    Label("New saves: \(parts)", systemImage: "folder.badge.gearshape")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if isFirst {
                    Label("Clipboard shortcut saves here", systemImage: "keyboard")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(catalog.countsLoaded ? (itemCount == 1 ? "1 item" : "\(itemCount) items") : "Loading…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(minWidth: 60, alignment: .trailing)
            if let webhooks, !webhooks.destinations.isEmpty {
                Menu {
                    Button {
                        webhooks.setBinding(nil, for: reaction, in: catalog.store)
                    } label: {
                        if boundDestination == nil {
                            Label("Local Only", systemImage: "checkmark")
                        } else {
                            Text("Local Only")
                        }
                    }
                    Divider()
                    ForEach(webhooks.destinations) { destination in
                        Button {
                            webhooks.setBinding(destination.id, for: reaction, in: catalog.store)
                        } label: {
                            let label = destination.hasThreadTarget ? "\(destination.name) (Thread)" : destination.name
                            if boundDestination?.id == destination.id {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    Image(systemName: boundDestination == nil ? "paperplane" : "paperplane.fill")
                        .foregroundStyle(boundDestination == nil ? Color.secondary : Color.accentColor)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(boundDestination.map { "Saves locally and sends to \($0.name)" } ?? "Bind drop-to-send Discord webhook")
                .accessibilityLabel(boundDestination.map { "Discord destination for \(reaction.title): \($0.name)" } ?? "Bind Discord webhook for \(reaction.title)")
            }
            Menu {
                Section("Folder Layout (New Saves)") {
                    ForEach(BucketWriteLayout.allCases, id: \.self) { layout in
                        Button {
                            catalog.setWriteLayout(layout, of: reaction)
                        } label: {
                            if reaction.writeLayout == layout {
                                Label(layout.displayName, systemImage: "checkmark")
                            } else {
                                Text(layout.displayName)
                            }
                        }
                    }
                    if let warning = reaction.writeLayout.mixedVersionWarning {
                        Text(warning)
                    }
                }
                Section("File Naming (New Saves)") {
                    ForEach(BucketNamingPreset.allCases, id: \.self) { preset in
                        Button {
                            catalog.setNamingPreset(preset, of: reaction)
                        } label: {
                            if reaction.namingPreset == preset {
                                Label(preset.displayName, systemImage: "checkmark")
                            } else {
                                Text(preset.displayName)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "folder.badge.gearshape")
                    .foregroundStyle(
                        (reaction.writeLayout != .flat || reaction.namingPreset != .standard)
                            ? Color.accentColor
                            : Color.secondary
                    )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Configure folder write layout and naming preset for new saves in \(reaction.title)")
            .accessibilityLabel("Layout and naming for \(reaction.title)")
            Button {
                catalog.setArchiveOnly(!reaction.isArchiveOnly, of: reaction)
            } label: {
                Image(systemName: reaction.isArchiveOnly ? "archivebox" : "pin.fill")
                    .foregroundStyle(reaction.isArchiveOnly ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.borderless)
            .disabled(
                reaction.isArchiveOnly
                    ? catalog.buttonReactions.count >= Reaction.maximumCount
                    : catalog.buttonReactions.count <= 1
            )
            .help(
                reaction.isArchiveOnly
                    ? "Pin \(reaction.title) to the floating button"
                    : "Make \(reaction.title) an archive-only bucket (frees a floating button slot)"
            )
            .accessibilityLabel(
                reaction.isArchiveOnly
                    ? "Pin \(reaction.title) to button"
                    : "Make \(reaction.title) archive-only"
            )
            Button {
                isConfirmingRemoval = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(!catalog.countsLoaded || (reaction.isPinnedToButton && catalog.buttonReactions.count <= 1))
            .help(reaction.isDetachOnly ? "Detach \(reaction.title)" : "Delete \(reaction.title)")
            .accessibilityLabel(reaction.isDetachOnly ? "Detach \(reaction.title)" : "Delete \(reaction.title)")
            .confirmationDialog(
                reaction.isDetachOnly ? "Detach \(reaction.title)?" : "Delete \(reaction.title)?",
                isPresented: $isConfirmingRemoval
            ) {
                if reaction.isDetachOnly {
                    Button("Detach Folder", role: .destructive) { catalog.remove(reaction) }
                } else {
                    if itemCount > 0 {
                        ForEach(catalog.reactions.filter { $0.id != reaction.id }) { other in
                            Button("Move \(itemCount == 1 ? "1 Item" : "\(itemCount) Items") to \(other.title)") {
                                catalog.remove(reaction, movingItemsTo: other)
                            }
                        }
                    }
                    Button("Move Folder to the Trash", role: .destructive) { catalog.remove(reaction) }
                }
            } message: {
                if reaction.isDetachOnly {
                    Text("This removes the folder from Universal Like Button without trashing or modifying its files.")
                } else {
                    Text(itemCount == 0
                        ? "Its empty folder goes to the Trash."
                        : "Move its items to another reaction first, or move the folder with its items to the Trash, from where they can be put back.")
                }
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
