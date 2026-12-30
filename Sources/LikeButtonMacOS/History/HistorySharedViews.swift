// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// Compact footer bar shared by search coverage and Pro search discovery notices in History.
struct HistoryNoteFooter: View {
    let symbolName: String
    let text: String
    let accessibilityID: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbolName)
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityIdentifier(accessibilityID)
    }
}

/// Compact square thumbnail shared by History list rows and Inspector related-item rows.
struct CompactItemThumbnail: View {
    let item: Item
    let history: History
    var cornerRadius: CGFloat = 3
    var usesBackgroundForFallback = false

    var body: some View {
        switch item.payload {
        case .image:
            ThumbnailView(
                file: history.fileURL(of: item),
                loader: history.thumbnails,
                fills: true,
                side: ThumbnailView.rowSide,
                modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        case .file(let fileName):
            ThumbnailView(
                file: history.fileURL(of: item),
                loader: history.thumbnails,
                fills: History.isVideo(fileName: fileName),
                side: ThumbnailView.rowSide,
                modified: history.modificationDate(of: item),
                isDataless: history.isDataless(item),
                bindingID: ItemLocator(itemID: item.id)?.bindingID
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        case .link, .text:
            let symbol = Image(systemName: History.kind(of: item).symbolName)
                .foregroundStyle(.secondary)
            if usesBackgroundForFallback {
                symbol
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                symbol
            }
        }
    }
}

/// Circular color filter swatch button shared by the visual-filter popover and Inspector palette.
struct ColorSwatchButton: View {
    let red: Double
    let green: Double
    let blue: Double
    let isSelected: Bool
    var diameter: CGFloat = 24
    let helpText: String
    let accessibilityLabelText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(.sRGB, red: red, green: green, blue: blue, opacity: 1))
                .frame(width: diameter, height: diameter)
                .overlay {
                    Circle()
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.primary.opacity(0.2),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(accessibilityLabelText)
    }
}

/// Click-to-seek timestamped transcript cue button shared by Inspector and Review.
struct TranscriptCueRow: View {
    let cue: TranscriptCue
    var compact = false
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: compact ? 6 : 8) {
                Text(cue.formattedTimestamp)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, compact ? 5 : 6)
                    .padding(.vertical, compact ? 1 : 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                if compact {
                    VStack(alignment: .leading, spacing: 1) {
                        if cue.source == .youtubeChapter || cue.source == .keyframeOCR {
                            Text(cue.source.localizedTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(SearchMatchDetail.sanitizeDisplayText(cue.text))
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    if cue.source == .youtubeChapter || cue.source == .keyframeOCR {
                        Text(cue.source.localizedTitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(SearchMatchDetail.sanitizeDisplayText(cue.text))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 4 : 5)
            .background(Color.secondary.opacity(compact ? 0.06 : 0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(String(localized: "Jump to \(cue.formattedTimestamp)", bundle: .module))
    }
}
