// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// Searchable filing popover for moving selected or reviewed items into any pinned reaction
/// (digits 1–9) or Archive-Only bucket (beyond 9) via `⌘⇧M` or the "More…" button.
struct FileToBucketPopover: View {
    let history: History
    let targetItems: [Item]
    let isReviewMode: Bool
    let onDismiss: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var pinnedMatches: [(number: Int, reaction: Reaction)] {
        let numbered = history.buttonReactions.enumerated().map { ($0.offset + 1, $0.element) }
        return filterMatches(numbered, title: { $0.1.title })
    }

    private var archiveMatches: [Reaction] {
        filterMatches(history.archiveOnlyReactions, title: \.title)
    }

    private var firstMatch: Reaction? {
        archiveMatches.first ?? pinnedMatches.first?.reaction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "folder.badge.plus")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(headerTitle)
                    .font(.headline)
                Spacer()
                Text(verbatim: "⌘⇧M")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            TextField(String(localized: "Filter reactions & archive buckets…", bundle: .module), text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit {
                    if let firstMatch {
                        move(to: firstMatch)
                    }
                }
                .accessibilityIdentifier("file-to-bucket-search-field")

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !archiveMatches.isEmpty {
                        Text(String(localized: "Archive-Only Buckets", bundle: .module))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        ForEach(archiveMatches) { reaction in
                            bucketRow(reaction: reaction, number: nil)
                        }
                    }

                    if !pinnedMatches.isEmpty {
                        Text(String(localized: "Pinned Button Reactions (1–9)", bundle: .module))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, archiveMatches.isEmpty ? 2 : 6)
                        ForEach(pinnedMatches, id: \.reaction.id) { entry in
                            bucketRow(reaction: entry.reaction, number: entry.number)
                        }
                    }

                    if archiveMatches.isEmpty && pinnedMatches.isEmpty {
                        Text(String(localized: "No matching reactions or archive buckets.", bundle: .module))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear {
            searchFocused = true
        }
    }

    private var headerTitle: String {
        if isReviewMode { return String(localized: "File Reviewed Item", bundle: .module, comment: "Verb: title of the popover that puts the item under review into a folder") }
        return targetItems.count == 1 ? String(localized: "File Item", bundle: .module, comment: "Verb: title of the popover that puts one item into a folder") : String(localized: "File \(targetItems.count) Items", bundle: .module, comment: "Verb: title of the popover that puts items into a folder")
    }

    private func bucketRow(reaction: Reaction, number: Int?) -> some View {
        let isCurrent = targetItems.count == 1 && targetItems.first?.reactionIdentifier == reaction.id
        return Button {
            move(to: reaction)
        } label: {
            HStack(spacing: 8) {
                ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16)
                Text(reaction.title)
                    .lineLimit(1)
                Spacer()
                if let number {
                    Text(number, format: .number)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                } else {
                    Text(String(localized: "Archive", bundle: .module, comment: "Noun: the folder everything is saved in"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isCurrent ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(number.map { String(localized: "Move to \(reaction.title), shortcut \($0)", bundle: .module) }
            ?? String(localized: "Move to \(reaction.title), archive-only bucket", bundle: .module))
    }

    private func move(to reaction: Reaction) {
        if isReviewMode {
            HistoryActions.moveReviewedItem(to: reaction, in: history)
            CaptureAccessibilityAnnouncer.post(String(localized: "Moved reviewed item to \(reaction.title).", bundle: .module), priority: .medium)
        } else {
            let count = targetItems.count
            HistoryActions.move(targetItems, to: reaction, in: history)
            let noun = LocalizedCount.items(count)
            CaptureAccessibilityAnnouncer.post(String(localized: "Moved \(noun) to \(reaction.title).", bundle: .module), priority: .medium)
        }
        onDismiss()
    }

    private func filterMatches<Element>(_ items: [Element], title: (Element) -> String) -> [Element] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let folded = SearchTextFolding.fold(trimmed)
        return items.filter { SearchTextFolding.fold(title($0)).contains(folded) }
    }
}
