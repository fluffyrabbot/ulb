// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI
import LikeButtonCore

extension HistoryColumn {
    /// The side of its space a column's text is set against: sizes and prices against
    /// the right, as numbers are, and everything else against the left.
    var alignment: Alignment { self == .size || self == .price ? .trailing : .leading }
}

private extension View {
    /// Gives a view the width of a column: the name takes what the others leave.
    @ViewBuilder func frame(of column: HistoryColumn) -> some View {
        if column == .title {
            frame(minWidth: column.width, maxWidth: .infinity, alignment: column.alignment)
        } else {
            frame(width: column.width, alignment: column.alignment)
        }
    }
}

/// The history's items one to a line, under headings that sort them.
struct HistoryList: View {
    let history: History
    /// The item the list is to scroll to, which a key moved the selection to.
    @Binding var revealedItem: Item.ID?
    /// Called on a click, so the list takes the keyboard.
    let onClick: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let items = history.visibleItems
            let showsPrice = history.section == .products
                || history.sort.column == .price
                || history.hasVisibleProducts
            let indexByID = history.visibleIndexByID
            let columns = HistoryColumn.columns(fitting: geometry.size.width, showsPrice: showsPrice)
            VStack(spacing: 0) {
                HistoryListHeadings(history: history, columns: columns)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                ItemRow(
                                    item: item, history: history, columns: columns,
                                    isShaded: !(indexByID[item.id] ?? 0).isMultiple(of: 2),
                                    onClick: onClick
                                )
                            }
                        }
                    }
                    // A click below the rows clears the selection, as in the Finder.
                    .background {
                        Color.clear.contentShape(Rectangle()).onTapGesture {
                            history.selection = []
                            onClick()
                        }
                    }
                    .onAppear {
                        // Back from a review, the list shows the item the review ended on.
                        if let selected = history.selectedItems.first { proxy.scrollTo(selected.id) }
                    }
                    .onChange(of: revealedItem) {
                        if let revealedItem { proxy.scrollTo(revealedItem) }
                        revealedItem = nil
                    }
                }
            }
        }
    }
}

/// The list's headings. A click on one sorts the list by its column, and a second
/// click the other way.
struct HistoryListHeadings: View {
    let history: History
    let columns: [HistoryColumn]

    var body: some View {
        HStack(spacing: HistoryColumn.spacing) {
            ForEach(columns, id: \.self) { column in
                let isSortedBy = !history.isOrderedByRelevance && history.sort.column == column
                Button {
                    history.sort(by: column)
                } label: {
                    HStack(spacing: 3) {
                        Text(column.title).lineLimit(1)
                        if isSortedBy {
                            Image(systemName: history.sort.isAscending ? "chevron.up" : "chevron.down")
                                .imageScale(.small)
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isSortedBy ? .primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: column.alignment)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(of: column)
                .help("Sort by \(column.title)")
                .accessibilityLabel(column.title)
                .accessibilityValue(isSortedBy ? (history.sort.isAscending ? "Sorted ascending" : "Sorted descending") : "")
            }
        }
        .padding(.horizontal, HistoryColumn.spacing)
        .padding(.vertical, 5)
    }
}

/// One item on one line of the list.
struct ItemRow: View {
    let item: Item
    let history: History
    let columns: [HistoryColumn]
    var isSelected: Bool? = nil
    /// Whether the row is one of every second, which are shaded to lead the eye across.
    let isShaded: Bool
    /// Called on a click, so the list takes the keyboard.
    let onClick: () -> Void

    static let height: CGFloat = 26
    static let snippetRowHeight: CGFloat = 44
    static let iconSide: CGFloat = 18

    private var effectiveIsSelected: Bool {
        isSelected ?? history.selection.contains(item.id)
    }

    private var searchMatch: SearchMatchDetail? {
        history.searchMatch(for: item.id)
    }

    private var showsSnippetLine: Bool {
        searchMatch?.primarySnippet != nil
    }

    var body: some View {
        let selected = effectiveIsSelected
        HStack(spacing: HistoryColumn.spacing) {
            ForEach(columns, id: \.self) { column in
                cell(of: column).frame(of: column)
            }
        }
        .font(.callout)
        .padding(.horizontal, HistoryColumn.spacing)
        .frame(height: showsSnippetLine ? Self.snippetRowHeight : Self.height)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(isShaded ? 0.06 : 0))
        .contentShape(Rectangle())
        .modifier(ItemInteraction(item: item, history: history, isSelected: selected, onClick: onClick))
    }

    @ViewBuilder private func cell(of column: HistoryColumn) -> some View {
        switch column {
        case .title:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    icon.frame(width: Self.iconSide, height: Self.iconSide)
                    Text(ItemFormatter.listTitle(
                        of: item,
                        resolvedTitle: history.text(in: column, of: item),
                        showingPriceColumn: columns.contains(.price)
                    ))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(2)
                    // How many files the row stands for, where that is more than the one named.
                    if let stack = history.stack(of: item) {
                        HStack(spacing: 3) {
                            Image(systemName: "square.stack").imageScale(.small)
                            Text("\(stack.items.count)")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .fixedSize()
                        .layoutPriority(1)
                        .help(stack.summary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(stack.summary)
                    }
                    if let note = ItemFormatter.mediaNotFetchedNote(of: item) {
                        Image(systemName: ItemFormatter.mediaNotFetchedSymbolName)
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .help(note)
                            .accessibilityLabel(note)
                            .layoutPriority(1)
                    }
                    if let badge = ItemFormatter.productListBadge(of: item),
                       !(columns.contains(.price) && badge == ItemFormatter.productPriceBadge(of: item)) {
                        Text(badge)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                            .frame(maxWidth: 160, alignment: .leading)
                            .layoutPriority(0)
                    }
                    if let matchBadge = searchMatch?.primaryBadge {
                        HStack(spacing: 3) {
                            Image(systemName: matchBadge.symbolName)
                                .imageScale(.small)
                                .accessibilityHidden(true)
                            Text(matchBadge.label)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .layoutPriority(0)
                    }
                }
                if let snippet = searchMatch?.primarySnippet {
                    Text(snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, Self.iconSide + 6)
                }
            }
        case .price:
            text(in: column).monospacedDigit()
        case .reaction:
            HStack(spacing: 4) {
                ForEach(history.reactions(markingCellOf: item).prefix(ItemCell.maximumReactionMarkCount)) { reaction in
                    ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 14).accessibilityHidden(true)
                }
                text(in: column)
            }
        default:
            text(in: column)
        }
    }

    /// What a column says of the item, or a dash where it says nothing.
    private func text(in column: HistoryColumn) -> some View {
        let text = history.text(in: column, of: item)
        return Text(text ?? "—")
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(text == nil ? .tertiary : .secondary)
            .accessibilityHidden(text == nil)
    }

    @ViewBuilder private var icon: some View {
        switch item.payload {
        case .image:
            ThumbnailView(
                file: history.fileURL(of: item), loader: history.thumbnails, fills: true,
                side: ThumbnailView.rowSide, modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .clipShape(RoundedRectangle(cornerRadius: 3))
        case .file(let fileName):
            ThumbnailView(
                file: history.fileURL(of: item), loader: history.thumbnails, fills: History.isVideo(fileName: fileName),
                side: ThumbnailView.rowSide, modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .clipShape(RoundedRectangle(cornerRadius: 3))
        case .link, .text:
            Image(systemName: History.kind(of: item).symbolName).foregroundStyle(.secondary)
        }
    }
}
