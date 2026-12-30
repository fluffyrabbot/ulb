// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

struct HistoryGrid: View {
    @Bindable var history: History
    @Binding var revealedItem: Item.ID?
    let onFocusGrid: () -> Void
    /// The item size when a pinch began, which the pinch scales; nil between pinches.
    @State private var sizeAtPinchStart: HistoryItemSize?
    @State private var digestToCopy: DiscordSittingDigest?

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

    var body: some View {
        let groups = history.visibleGroups
        let itemSize = history.itemSize
        let spacing = itemSize.spacing
        let marksReactions = !itemSize.showsCaptions && history.showsSeveralReactions
        GeometryReader { geometry in
            let columnCount = HistoryContent.columnCount(width: geometry.size.width, itemSize: itemSize)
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
                                        item: item, history: history,
                                        size: itemSize, marksReaction: marksReactions, onClick: onFocusGrid
                                    )
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    Text(group.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if history.displayedGrouping.headingStatesItemCount {
                                        Text(group.items.count, format: .number).font(.subheadline).foregroundStyle(.tertiary)
                                    }
                                    Spacer(minLength: 8)
                                    Button {
                                        let digest = HistoryActions.discordDigest(for: group.items, heading: group.title, in: history)
                                        if digest.parts.count > 1 {
                                            digestToCopy = digest
                                        } else {
                                            HistoryActions.copyDiscordDigestPart(digest)
                                        }
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .imageScale(.small)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .focusable(false)
                                    .help(String(localized: "Copy for Discord", bundle: .module))
                                    .accessibilityLabel(String(localized: "Copy \(group.title) for Discord", bundle: .module))
                                    if history.webhooks != nil, !group.items.isEmpty {
                                        Button {
                                            history.beginDiscordDigestSend(for: group.items, heading: group.title)
                                        } label: {
                                            Image(systemName: "paperplane")
                                                .imageScale(.small)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .focusable(false)
                                        .help(String(localized: "Send sitting digest to Discord…", bundle: .module))
                                        .accessibilityLabel(String(localized: "Send \(group.title) to Discord", bundle: .module))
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
                        onFocusGrid()
                    }
                }
                .onAppear {
                    history.columnCount = columnCount
                    // Back from a review, the grid shows the item the review ended on.
                    if let selected = history.selectedItems.first { proxy.scrollTo(selected.id) }
                }
                .onChange(of: history.displayedGrouping) {
                    if let selected = history.selectedItems.first { proxy.scrollTo(selected.id) }
                }
                .onChange(of: columnCount) { history.columnCount = columnCount }
                .onChange(of: revealedItem) {
                    if let revealedItem { proxy.scrollTo(revealedItem) }
                    revealedItem = nil
                }
            }
        }
        .confirmationDialog(String(localized: "Copy for Discord", bundle: .module), isPresented: Binding(
            get: { digestToCopy != nil },
            set: { if !$0 { digestToCopy = nil } }
        )) {
            if let digest = digestToCopy {
                ForEach(digest.parts.indices, id: \.self) { index in
                    Button(String(localized: "Copy Part \(index + 1) of \(digest.parts.count)", bundle: .module)) {
                        HistoryActions.copyDiscordDigestPart(digest, partIndex: index)
                    }
                }
            }
        }
        .onChange(of: history.sessionID) { digestToCopy = nil }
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
            if let statusText = HistoryContent.indexingProgressText(for: history.indexStatus) {
                IndexingStatusLabel(text: statusText, font: .callout)
                    .fixedSize()
            }
            Image(systemName: "square.grid.3x3").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: width, in: HistoryItemSize.range)
                .controlSize(.small)
                .frame(width: 110)
                // The grid keeps the keyboard: its arrow keys are the selection's.
                .focusable(false)
                .accessibilityLabel(String(localized: "Item Size", bundle: .module))
                .help(String(localized: "Item Size (Command-Plus, Command-Minus)", bundle: .module))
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
    var isSelected: Bool? = nil
    /// How large the grid draws its items, which decides whether the cell has a caption.
    var size: HistoryItemSize = .standard
    /// Whether a cell with no caption is marked with its reaction, as it is where the
    /// items shown are under more than one.
    var marksReaction = false
    /// Called on a click, so the grid takes the keyboard.
    let onClick: () -> Void

    private var effectiveIsSelected: Bool {
        isSelected ?? history.selection.contains(item.id)
    }

    /// The radius of the preview's corners, and how far outside it the ring that marks
    /// a selected item is drawn.
    static let previewCornerRadius: CGFloat = 8
    static let selectionRingOutset: CGFloat = 4
    /// The side of the reaction a cell with no caption is marked with, and the margin
    /// of the patch it stands on around it.
    static let reactionMarkSide: CGFloat = 14
    static let reactionMarkMargin: CGFloat = 3
    /// The most reactions a cell is marked with: a stack saved under more shows the newest.
    static let maximumReactionMarkCount = 3

    /// The side of a link's site tile in a cell of the given size: a third of the cell,
    /// within what reads as a mark and not as a picture.
    static func siteTileSide(for size: HistoryItemSize) -> CGFloat {
        min(56, max(24, (size.width / 3).rounded()))
    }

    @State private var isHovered = false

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
                    if marksReaction && !size.showsCaptions {
                        let reactions = history.reactions(markingCellOf: item).prefix(Self.maximumReactionMarkCount)
                        if !reactions.isEmpty {
                            // On a patch of the window's own colour, which no picture shows
                            // through, so a heart is seen on a red picture as on any other.
                            // Its edge and shadow part it from a picture as pale as itself.
                            let patch = RoundedRectangle(cornerRadius: 6)
                            HStack(spacing: 2) {
                                ForEach(reactions) { reaction in
                                    ReactionFaceView(catalog: history.catalog, reaction: reaction, side: Self.reactionMarkSide)
                                }
                            }
                            .padding(Self.reactionMarkMargin)
                            .background(Color(nsColor: .controlBackgroundColor), in: patch)
                            .overlay(patch.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                            .padding(4)
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    // How many files the cell stands for, where that is more than the one shown.
                    if let stack = history.stack(of: item) {
                        let patch = Capsule()
                        HStack(spacing: 3) {
                            Image(systemName: "square.stack").imageScale(.small)
                            Text(stack.items.count, format: .number)
                        }
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: .controlBackgroundColor), in: patch)
                        .overlay(patch.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                        .padding(4)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(stack.summary)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    // An item kept as a link or text because its media could not be downloaded.
                    if let note = ItemFormatter.mediaNotFetchedNote(of: item) {
                        let patch = Circle()
                        Image(systemName: ItemFormatter.mediaNotFetchedSymbolName)
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .background(Color(nsColor: .controlBackgroundColor), in: patch)
                            .overlay(patch.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                            .padding(4)
                            .help(note)
                            .accessibilityLabel(note)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let price = ItemFormatter.productPriceBadge(of: item) {
                        let patch = Capsule()
                        Text(price)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: .controlBackgroundColor), in: patch)
                            .overlay(patch.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                            .padding(4)
                            .accessibilityLabel(String(localized: "Price \(price)", bundle: .module))
                    }
                }
                .overlay {
                    if effectiveIsSelected {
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
        .onHover { isHovered = $0 }
        // What a caption says, and what it leaves out or cuts short, is shown when the
        // pointer rests on the cell: with no caption, that is the one place it is.
        .help(isHovered ? hoverDetails : "")
        .modifier(interaction)
    }

    private var hoverDetails: String {
        let base = history.details(of: item)
        guard let summary = history.searchMatch(for: item.id)?.compactSummary else { return base }
        return "\(base) · \(summary)"
    }

    /// The name and the caption under the preview.
    private var captionLines: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = Self.title(under: item, resolvedTitle: history.index.titlesByID[item.id]) {
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let productSubtitle = ItemFormatter.productSubtitle(of: item) {
                Text(productSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let match = history.searchMatch(for: item.id), let summary = match.compactSummary {
                HStack(spacing: 3) {
                    if let badge = match.primaryBadge {
                        Image(systemName: badge.symbolName)
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    Text(summary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                ForEach(history.reactions(markingCellOf: item).prefix(Self.maximumReactionMarkCount)) { reaction in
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
    static func title(under item: Item, resolvedTitle: String? = nil) -> String? {
        let title = resolvedTitle ?? History.title(of: item)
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
        ItemInteraction(item: item, history: history, isSelected: effectiveIsSelected, onClick: onClick)
    }

    /// What dragging the cell carries.
    var dragProvider: NSItemProvider { interaction.dragProvider }

    @ViewBuilder private var preview: some View {
        switch item.payload {
        case .image:
            ThumbnailView(
                file: history.fileURL(of: item), loader: history.thumbnails, fills: true,
                modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
        case .file(let fileName):
            let isVideo = History.isVideo(fileName: fileName)
            ThumbnailView(
                file: history.fileURL(of: item), loader: history.thumbnails, fills: isVideo,
                modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .overlay {
                if isVideo {
                    VideoPlayBadge(size: min(30, (size.width / 5).rounded()))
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
        let saved = history.formattedCaptionDate(of: item.captureDate, includeDate: !history.grouping.headingStatesDay)
        return [origin, saved].compactMap { $0 }.joined(separator: " · ")
    }
}
