// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// What a review shows under its item: the item's name and origin, the steps to the
/// items before and after, a button for each reaction and the one that removes.
struct ReviewControls: View {
    let item: Item
    let history: History

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(History.title(of: item)).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(caption).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if let stack = history.stack(of: item), let position = history.reviewedFilePosition,
                       let file = history.reviewedFile {
                        HStack(spacing: 6) {
                            Label(stack.summary, systemImage: "square.stack").fixedSize()
                            // Which file is shown: saves of one picture look the same.
                            Text(Self.fileCaption(
                                of: file, place: position.place, count: position.count,
                                reactionTitle: history.reaction(of: file)?.title
                            ))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            Button { history.reviewFile(by: -1) } label: { Image(systemName: "chevron.up") }
                                .help(String(localized: "The file before (Up Arrow)", bundle: .module))
                                .accessibilityLabel(String(localized: "Previous File", bundle: .module))
                                .disabled(position.place == 1)
                            Button { history.reviewFile(by: 1) } label: { Image(systemName: "chevron.down") }
                                .help(String(localized: "The file after (Down Arrow)", bundle: .module))
                                .accessibilityLabel(String(localized: "Next File", bundle: .module))
                                .disabled(position.place == position.count)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                    let duplicateCount = history.nearDuplicateItemIDs(for: item.id).count
                    if duplicateCount > 0 {
                        Button {
                            history.beginDuplicateComparison(for: item)
                        } label: {
                            Label(
                                duplicateCount == 1 ? String(localized: "1 near duplicate…", bundle: .module) : String(localized: "\(duplicateCount) near duplicates…", bundle: .module),
                                systemImage: "square.on.square"
                            )
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(String(localized: "Compare near duplicates", bundle: .module))
                        .accessibilityIdentifier("review-compare-duplicates")
                    }
                }
                Spacer(minLength: 8)
                if history.webhooks != nil {
                    Button {
                        history.beginDiscordSendForReviewedFile()
                    } label: {
                        Image(systemName: "paperplane")
                    }
                    .help(String(localized: "Send to Discord… (Shift-Command-D)", bundle: .module))
                    .accessibilityLabel(String(localized: "Send to Discord", bundle: .module))
                }
                Button { HistoryActions.undo(in: history) } label: { Image(systemName: "arrow.uturn.backward") }
                    .help(history.undoHelpText)
                    .accessibilityLabel(history.undoTitle ?? String(localized: "Undo", bundle: .module))
                    .disabled(history.undoTitle == nil)
                let deleteTarget = history.reviewedFile ?? item
                let canDeleteReviewed = history.canDelete(deleteTarget)
                Button(role: .destructive) {
                    HistoryActions.removeReviewedItem(in: history)
                } label: {
                    Image(systemName: "trash")
                }
                .help(canDeleteReviewed ? String(localized: "Move to Trash (Delete)", bundle: .module) : String(localized: "Read-only library item cannot be moved to Trash", bundle: .module))
                .accessibilityLabel(String(localized: "Move to Trash", bundle: .module))
                .disabled(!canDeleteReviewed)
                .padding(.trailing, 12)
                Button { history.review(by: -1) } label: { Image(systemName: "chevron.left") }
                    .help(String(localized: "The item before (Left Arrow)", bundle: .module))
                    .accessibilityLabel(String(localized: "Previous Item", bundle: .module))
                    .disabled(history.reviewPosition?.place == 1)
                Button { history.review(by: 1) } label: { Image(systemName: "chevron.right") }
                    .help(String(localized: "Keep this item and go on (Right Arrow)", bundle: .module))
                    .accessibilityLabel(String(localized: "Next Item", bundle: .module))
                    .disabled(history.reviewPosition.map { $0.place == $0.count } ?? true)
            }
            let productFields = ItemFormatter.productMetadataItems(of: item)
            if !productFields.isEmpty {
                ProductMetadataStrip(items: productFields)
            }
            // With their names where there is room for every one, else by face alone:
            // nine fit that way beside the sidebar at the window's narrowest.
            ViewThatFits(in: .horizontal) {
                reactionButtons(titled: true)
                reactionButtons(titled: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Every key where there is room, else those that answer an item, else none:
            // the buttons above say the same to a pointer.
            ViewThatFits(in: .horizontal) {
                let hasFiles = history.stack(of: item) != nil
                ReviewKeyLegend(keys: ReviewKey.legend(undoTitle: history.undoTitle, isBrief: false, hasFiles: hasFiles))
                ReviewKeyLegend(keys: ReviewKey.legend(undoTitle: history.undoTitle, isBrief: true, hasFiles: hasFiles))
                Color.clear.frame(height: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func reactionButtons(titled: Bool) -> some View {
        HStack(spacing: titled ? 6 : 4) {
            ForEach(Array(history.buttonReactions.enumerated()), id: \.element.id) { index, reaction in
                ReviewReactionButton(
                    reaction: reaction, number: index + 1, isTitled: titled,
                    isCurrent: reaction.id == item.reactionIdentifier, history: history
                )
            }
            if !history.archiveOnlyReactions.isEmpty {
                ReviewArchiveBucketsButton(item: item, history: history, isTitled: titled)
            }
        }
    }

    /// Where the item came from and when it was saved, matching the grid and list rules.
    static func caption(of item: Item, now: Date = Date(), calendar: Calendar = .current) -> String {
        let origin = HistoryGrouping.site(of: item) ?? HistoryGrouping.application(of: item)
        let saved = History.savedText(of: item.captureDate, now: now, calendar: calendar)
        return [origin, saved].compactMap { $0 }.joined(separator: " · ")
    }

    private var caption: String {
        Self.caption(of: item)
    }

    /// What is said of the file of a stack a review shows: its place among the stack's
    /// files, the reaction it is under and when it was saved.
    static func fileCaption(
        of file: Item, place: Int, count: Int, reactionTitle: String?, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        let saved = History.savedText(of: file.captureDate, now: now, calendar: calendar)
        return [String(localized: "File \(place) of \(count)", bundle: .module, comment: "Noun: position within the files of one save"), reactionTitle, saved].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A key a review answers, beyond the numbers that name the reactions, as the legend
/// under the reactions shows it. What each does is `HistoryContent`'s to carry out.
struct ReviewKey: Equatable, Identifiable {
    /// The key as a menu writes it.
    let symbol: String
    /// The key in words, for those who are read the screen.
    let name: String
    /// What the key does.
    let title: String

    var id: String { symbol }

    static let keep = ReviewKey(symbol: "→", name: String(localized: "Right Arrow", bundle: .module), title: String(localized: "Keep", bundle: .module, comment: "Verb: what the right arrow key does in a review"))
    static let back = ReviewKey(symbol: "←", name: String(localized: "Left Arrow", bundle: .module), title: String(localized: "Back", bundle: .module))
    static let remove = ReviewKey(symbol: "⌫", name: String(localized: "Delete", bundle: .module), title: String(localized: "Trash", bundle: .module))
    static let files = ReviewKey(symbol: "↑↓", name: String(localized: "Up and Down Arrows", bundle: .module), title: String(localized: "Files", bundle: .module, comment: "Noun: what the up and down arrow keys go through"))
    static let quickLook = ReviewKey(symbol: String(localized: "space", bundle: .module, comment: "The space bar, as a key cap"), name: String(localized: "Space", bundle: .module, comment: "The space bar, read aloud"), title: String(localized: "Quick Look", bundle: .module))
    static let open = ReviewKey(symbol: "↩", name: String(localized: "Return", bundle: .module), title: String(localized: "Open", bundle: .module))
    static let done = ReviewKey(symbol: "esc", name: String(localized: "Escape", bundle: .module), title: String(localized: "Done", bundle: .module))

    static func undo(titled title: String) -> ReviewKey {
        ReviewKey(symbol: "⌘Z", name: String(localized: "Command-Z", bundle: .module), title: title)
    }

    /// The keys the legend shows: those that answer an item, the pair that goes through
    /// the files of a stack while one is shown, and Undo while there is something to take
    /// back, named by what it is. Brief, it leaves out the two that only look at the item.
    static func legend(undoTitle: String?, isBrief: Bool, hasFiles: Bool = false) -> [ReviewKey] {
        var keys = [keep, back, remove]
        if hasFiles { keys.append(files) }
        if !isBrief { keys += [quickLook, open] }
        if let undoTitle { keys.append(undo(titled: undoTitle)) }
        keys.append(done)
        return keys
    }
}

/// The keys of a review in a line, each on a key cap before what it does.
struct ReviewKeyLegend: View {
    let keys: [ReviewKey]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(keys) { key in
                HStack(spacing: 4) {
                    Text(key.symbol)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 4)
                        .frame(minWidth: 18, minHeight: 16)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5))
                    Text(key.title).font(.caption)
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(key.name): \(key.title)"))
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Keys", bundle: .module, comment: "Keyboard keys, read aloud before their list"))
    }
}

/// One reaction in a review: the number key that names it, its face and, where there
/// is room, its name. The reaction the item is under is marked; pressing it keeps the
/// item there and goes on.
struct ReviewReactionButton: View {
    let reaction: Reaction
    let number: Int
    let isTitled: Bool
    let isCurrent: Bool
    let history: History

    var body: some View {
        Button {
            HistoryActions.moveReviewedItem(to: reaction, in: history)
        } label: {
            HStack(spacing: isTitled ? 5 : 4) {
                Text(number, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16)
                if isTitled { Text(reaction.title).lineLimit(1).fixedSize() }
            }
            .padding(.horizontal, isTitled ? 8 : 6)
            .padding(.vertical, 5)
            .background(isCurrent ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isCurrent ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(isCurrent ? String(localized: "Keep under \(reaction.title) and go on (\(number))", bundle: .module) : String(localized: "Move to \(reaction.title) and go on (\(number))", bundle: .module))
        .accessibilityLabel(isCurrent ? String(localized: "Keep under \(reaction.title)", bundle: .module) : String(localized: "Move to \(reaction.title)", bundle: .module))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Compact "More…" trigger beside the 1–9 pinned reaction buttons in Review, opening the
/// searchable filing popover for Archive-Only buckets (also reachable via `⌘⇧M`).
private struct ReviewArchiveBucketsButton: View {
    let item: Item
    let history: History
    let isTitled: Bool
    @State private var isPresented = false

    private var isInArchiveBucket: Bool {
        history.archiveOnlyReactions.contains { $0.id == item.reactionIdentifier }
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "archivebox")
                    .font(.caption)
                if isTitled {
                    Text(String(localized: "More…", bundle: .module))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, isTitled ? 8 : 6)
            .padding(.vertical, 5)
            .background(isInArchiveBucket ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isInArchiveBucket ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(String(localized: "File into an Archive-Only bucket (Command-Shift-M)", bundle: .module))
        .accessibilityLabel(String(localized: "File into Archive-Only bucket", bundle: .module))
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            FileToBucketPopover(
                history: history,
                targetItems: [item],
                isReviewMode: true
            ) {
                isPresented = false
            }
        }
    }
}

/// Compact capsule strip showing captured product metadata in Review.
private struct ProductMetadataStrip: View {
    let items: [ItemFormatter.ProductMetadataField]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { field in
                    HStack(spacing: 4) {
                        Text(field.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(field.value)
                            .font(.caption.weight(.medium).monospacedDigit())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.1), in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(field.label): \(field.value)"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
