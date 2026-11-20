import AppKit
import LikeButtonCore
import SwiftUI

/// The history as a review shows it: one item, as large as the window allows, and
/// under it what the item is, the reactions it can be moved to and the way to the
/// items before and after. The keys are the window's (see `HistoryContent`); every
/// control here does what one of them does.
struct HistoryReview: View {
    let history: History

    var body: some View {
        if let item = history.reviewedItem {
            VStack(spacing: 0) {
                ReviewPreview(item: item, history: history)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // An item's own preview, not the one before it scaled into its place.
                    .id(item.id)
                Divider()
                ReviewControls(item: item, history: history)
            }
        } else if !history.searchText.isEmpty {
            ContentUnavailableView.search(text: history.searchText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Nothing left to review",
                systemImage: "checkmark.circle",
                description: Text("Every item here has been moved or removed.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// An item as large as its place allows: a file's picture, a link's address, or the text.
struct ReviewPreview: View {
    let item: Item
    let history: History

    var body: some View {
        switch item.payload {
        case .image:
            thumbnail
        case .file(let fileName):
            thumbnail.overlay {
                if History.isVideo(fileName: fileName) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.white, .black.opacity(0.45))
                        .shadow(radius: 3)
                        .accessibilityLabel("Video")
                }
            }
        case .link(let url):
            VStack(spacing: 10) {
                Image(systemName: "link").font(.system(size: 44)).foregroundStyle(.secondary)
                Text(url.host() ?? url.absoluteString).font(.title2.weight(.semibold))
                Text(url.absoluteString)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: 520)
        case .text(let text):
            ScrollView {
                Text(text)
                    .font(.title3)
                    .lineSpacing(4)
                    .frame(maxWidth: 620, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
    }

    private var thumbnail: some View {
        ThumbnailView(file: history.store.fileURL(of: item), loader: history.thumbnails, fills: false, side: ThumbnailView.reviewSide)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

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
                }
                Spacer(minLength: 8)
                Button(role: .destructive) {
                    HistoryActions.removeReviewedItem(in: history)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Move to Trash (Delete)")
                .accessibilityLabel("Move to Trash")
                .padding(.trailing, 12)
                Button { history.review(by: -1) } label: { Image(systemName: "chevron.left") }
                    .help("The item before (Left Arrow)")
                    .accessibilityLabel("Previous Item")
                    .disabled(history.reviewPosition?.place == 1)
                Button { history.review(by: 1) } label: { Image(systemName: "chevron.right") }
                    .help("Keep this item and go on (Right Arrow)")
                    .accessibilityLabel("Next Item")
                    .disabled(history.reviewPosition.map { $0.place == $0.count } ?? true)
            }
            // With their names where there is room for every one, else by face alone:
            // nine fit that way beside the sidebar at the window's narrowest.
            ViewThatFits(in: .horizontal) {
                reactionButtons(titled: true)
                reactionButtons(titled: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func reactionButtons(titled: Bool) -> some View {
        HStack(spacing: titled ? 6 : 4) {
            ForEach(Array(history.reactions.enumerated()), id: \.element.id) { index, reaction in
                ReviewReactionButton(
                    reaction: reaction, number: index + 1, isTitled: titled,
                    isCurrent: reaction.id == item.reactionIdentifier, history: history
                )
            }
        }
    }

    /// Where the item came from and when it was saved, in full: a review has no day headings.
    private var caption: String {
        let origin = item.provenance.pageURL?.host() ?? item.provenance.sourceURL?.host() ?? item.provenance.application?.name
        let saved = item.captureDate.formatted(date: .abbreviated, time: .shortened)
        return [origin, saved].compactMap { $0 }.joined(separator: " · ")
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
                Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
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
        .help(isCurrent ? "Keep under \(reaction.title) and go on (\(number))" : "Move to \(reaction.title) and go on (\(number))")
        .accessibilityLabel(isCurrent ? "Keep under \(reaction.title)" : "Move to \(reaction.title)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
