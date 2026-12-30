// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// Offline Markdown reader sheet shown inside Review for extracted `link_markdown` and durable `.md` snapshots.
struct ReviewLinkReaderView: View {
    enum SnapshotButtonState: Equatable {
        case hidden
        case available
        case saving
        case saved
    }

    let headerTitle: String
    let isOfflineSnapshot: Bool
    let document: ParsedMarkdownDocument
    let snapshotState: SnapshotButtonState
    let onSaveSnapshot: () -> Void
    let onOpenLink: (() -> Void)?
    let onCopyText: () -> Void
    let alternateToggleTitle: String
    let onToggleAlternate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isOfflineSnapshot ? "doc.richtext" : "doc.text")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(headerTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isOfflineSnapshot {
                    Text(String(localized: "Offline Snapshot", bundle: .module))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 8)
                switch snapshotState {
                case .hidden:
                    EmptyView()
                case .available:
                    Button(String(localized: "Save Snapshot", bundle: .module), action: onSaveSnapshot)
                        .accessibilityIdentifier("review-save-offline-snapshot")
                case .saving:
                    ProgressView()
                        .controlSize(.small)
                case .saved:
                    Label(String(localized: "Offline Copy Saved", bundle: .module), systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("review-offline-snapshot-saved")
                }
                Button(String(localized: "Copy Text", bundle: .module), action: onCopyText)
                if let onOpenLink {
                    Button(isOfflineSnapshot ? String(localized: "Open Original", bundle: .module) : String(localized: "Open Link", bundle: .module), action: onOpenLink)
                }
                Button(alternateToggleTitle, action: onToggleAlternate)
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(document.blocks) { block in
                        blockView(block)
                    }
                    if document.isTruncated {
                        Text(String(localized: "Showing preview — use Copy Text or Open Link for the full page.", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .accessibilityIdentifier("review-link-reader-truncated")
                    }
                }
                .textSelection(.enabled)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: 720, maxHeight: .infinity)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityIdentifier("review-link-reader")
    }

    @ViewBuilder
    private func blockView(_ block: ReadableMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text, _):
            Text(text)
                .font(level <= 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 6 : 2)
        case .paragraph(let text, _):
            Text(text)
                .font(.body)
                .lineSpacing(4)
        case .code(let language, let text, _):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(text)
                        .font(.callout.monospaced())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        case .quote(let text, _):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 3)
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .padding(.vertical, 2)
        case .bullet(let level, let text, _):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "•")
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.body)
                    .lineSpacing(3)
            }
            .padding(.leading, CGFloat(level) * 14)
        case .divider:
            Divider()
                .padding(.vertical, 4)
        }
    }
}
