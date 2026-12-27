// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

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
    /// Snapshot-provided cloud-evicted state so scrolling never performs synchronous `stat()` on `MainActor`.
    let isDataless: Bool?
    /// Mounted root binding identifier so mounted thumbnail reads stay on that root's isolated I/O lane.
    let bindingID: RootBindingID?
    /// The side a cell's thumbnail is made at, the side a review's is, and the side of
    /// the one on a row of the list.
    static let side: CGFloat = 240
    static let reviewSide: CGFloat = 1024
    static let rowSide: CGFloat = 36

    @State private var loaded: (version: String, state: ThumbnailLoader.CachedState)?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    init(
        file: URL,
        loader: ThumbnailLoader,
        fills: Bool,
        side: CGFloat = ThumbnailView.side,
        modified: Date? = nil,
        isDataless: Bool? = nil,
        bindingID: RootBindingID? = nil
    ) {
        self.file = file
        self.loader = loader
        self.fills = fills
        self.side = side
        self.modified = modified
        self.isDataless = isDataless
        self.bindingID = bindingID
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

    var body: some View {
        let (version, cached) = loader.lookup(
            of: file,
            side: side,
            scale: displayScale,
            modified: modified,
            isDataless: isDataless
        )
        // Keep a visible cell's result if it is evicted from the shared cache.
        let state: ThumbnailLoader.CachedState = if case .miss = cached, let loaded, loaded.version == version {
            loaded.state
        } else {
            cached
        }
        Group {
            switch state {
            case .hit(let current):
                // An overlay takes no part in layout, so an image scaled to fill a frame
                // of another shape is cropped by the frame rather than widening it.
                Color.clear.overlay {
                    Image(nsImage: current.image).resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                        // Behind the picture alone, not the frame it is fitted into.
                        .background(backing(for: current.ink)?.color)
                }
                .clipped()
            case .unavailable:
                Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: file.pathExtension) ?? .data))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // A twelfth of the side around a cell's icon, and no more at any size.
                    .padding(min(20, side / 12))
            case .miss:
                Color.secondary.opacity(0.08)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(fills ? 0 : 0.08))
        .onDisappear { loaded = nil }
        .task(id: version) {
            guard !Task.isCancelled else { return }
            if loaded?.version != version { loaded = nil }
            let result = await loader.load(
                of: file,
                side: side,
                scale: displayScale,
                modified: modified,
                isDataless: isDataless,
                bindingID: bindingID
            )
            guard !Task.isCancelled else { return }
            loaded = (version, result.map(ThumbnailLoader.CachedState.hit) ?? .unavailable)
        }
    }
}
