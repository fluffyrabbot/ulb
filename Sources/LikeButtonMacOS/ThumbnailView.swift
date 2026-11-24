import AppKit
import LikeButtonCore
import SwiftUI

/// A file's Quick Look thumbnail, made in the background; the file's icon when there is none.
struct ThumbnailView: View {
    let file: URL
    let loader: ThumbnailLoader
    /// Whether the thumbnail fills the frame, cropped, as photos and videos do; else it fits.
    let fills: Bool
    /// The side of the square the thumbnail is made to fit, in points.
    let side: CGFloat
    /// The file's modification date from the store snapshot, avoiding synchronous `stat()` in view rendering.
    let modified: Date?
    /// The side a cell's thumbnail is made at, the side a review's is, and the side of
    /// the one on a row of the list.
    static let side: CGFloat = 240
    static let reviewSide: CGFloat = 1024
    static let rowSide: CGFloat = 36

    @State private var loaded: ThumbnailLoader.LoadedThumbnail?
    @State private var hasNoThumbnail = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    init(file: URL, loader: ThumbnailLoader, fills: Bool, side: CGFloat = ThumbnailView.side, modified: Date? = nil) {
        self.file = file
        self.loader = loader
        self.fills = fills
        self.side = side
        self.modified = modified
        // A thumbnail already made (or confirmed unavailable) is reflected without extra async work.
        switch loader.cachedState(of: file, side: side, modified: modified) {
        case .hit(let thumbnail):
            _loaded = State(initialValue: thumbnail)
            _hasNoThumbnail = State(initialValue: false)
        case .unavailable:
            _loaded = State(initialValue: nil)
            _hasNoThumbnail = State(initialValue: true)
        case .miss:
            _loaded = State(initialValue: nil)
            _hasNoThumbnail = State(initialValue: false)
        }
    }

    /// What there is to see of a file's thumbnail, if the file is a picture.
    static func ink(of thumbnail: NSImage, thumbnailOf file: URL) -> PictureInk? {
        guard ThumbnailLoader.isPictureFile(file) else { return nil }
        return PictureInk(thumbnail)
    }

    /// What is drawn behind the thumbnail so that it can be seen in this appearance.
    private func backing(for ink: PictureInk?) -> ThumbnailBacking? {
        ink.flatMap { ThumbnailBacking(of: $0, inDarkAppearance: colorScheme == .dark) }
    }

    /// Changes when the file does, so an edited file gets a new thumbnail.
    private var version: String {
        let timestamp = (modified ?? (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(file.path(percentEncoded: false))|\(timestamp)|\(side)"
    }

    var body: some View {
        let state = loader.cachedState(of: file, side: side, modified: modified)
        let current: ThumbnailLoader.LoadedThumbnail? = switch state {
        case .hit(let thumbnail): thumbnail
        case .unavailable: nil
        case .miss: loaded
        }
        let showUnavailableIcon = switch state {
        case .unavailable: true
        case .hit: false
        case .miss: hasNoThumbnail
        }
        Group {
            if let current {
                // An overlay takes no part in layout, so an image scaled to fill a frame
                // of another shape is cropped by the frame rather than widening it.
                Color.clear.overlay {
                    Image(nsImage: current.image).resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                        // Behind the picture alone, not the frame it is fitted into.
                        .background(backing(for: current.ink)?.color)
                }
                .clipped()
            } else if showUnavailableIcon {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false)))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // A twelfth of the side around a cell's icon, and no more at any size.
                    .padding(min(20, side / 12))
            } else {
                Color.secondary.opacity(0.08)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(fills ? 0 : 0.08))
        .task(id: version) {
            switch loader.cachedState(of: file, side: side, modified: modified) {
            case .hit(let thumbnail):
                loaded = thumbnail
                hasNoThumbnail = false
                return
            case .unavailable:
                loaded = nil
                hasNoThumbnail = true
                return
            case .miss:
                loaded = nil
                hasNoThumbnail = false
            }
            let result = await loader.load(of: file, side: side, scale: displayScale, modified: modified)
            guard !Task.isCancelled else { return }
            loaded = result
            hasNoThumbnail = result == nil
        }
    }
}

/// A reaction's face as the catalog draws it now.
struct ReactionFaceView: View {
    let catalog: ReactionCatalog
    let reaction: Reaction
    let side: CGFloat

    var body: some View {
        Image(nsImage: catalog.image(of: reaction, side: side))
            .frame(width: side, height: side)
            .accessibilityLabel(reaction.title)
    }
}
