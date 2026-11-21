import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Thumbnails of stored files, made by Quick Look away from the main thread and kept
/// until the file changes. Quick Look draws images, a frame of a video, the first page
/// of a document, and whatever else the system has a thumbnail extension for. An image
/// Quick Look draws no thumbnail for, as happens with some TIFF files, is scaled down
/// by ImageIO instead.
@MainActor
final class ThumbnailLoader {
    struct LoadedThumbnail {
        let image: NSImage
        let ink: PictureInk?
    }

    private final class CacheEntry {
        let image: NSImage
        let ink: PictureInk?

        init(image: NSImage, ink: PictureInk?) {
            self.image = image
            self.ink = ink
        }
    }

    private let cache = NSCache<NSString, CacheEntry>()

    init() {
        cache.countLimit = 500
        // A review's thumbnails are some twenty times a cell's, so the cache is also
        // held to the memory its pictures take.
        cache.totalCostLimit = 512 * 1024 * 1024
    }

    nonisolated static func isPictureFile(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
    }

    /// The memory a thumbnail takes, in bytes: four for each of its pixels.
    private static func cost(of image: NSImage) -> Int {
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        return pixels * 4
    }

    /// The cache key: the file, when it last changed, and the size asked for. A file
    /// replaced or edited in the Finder gets a new thumbnail.
    private func key(of file: URL, side: CGFloat, modified: Date?) -> NSString {
        let timestamp = (modified ?? (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(file.path(percentEncoded: false))|\(timestamp)|\(side)" as NSString
    }

    /// The thumbnail already made for a file at a size, without waiting for one.
    func cachedThumbnail(of file: URL, side: CGFloat, modified: Date? = nil) -> NSImage? {
        cache.object(forKey: key(of: file, side: side, modified: modified))?.image
    }

    /// The thumbnail and measured picture ink already cached for a file at a size.
    func cachedEntry(of file: URL, side: CGFloat, modified: Date? = nil) -> LoadedThumbnail? {
        guard let entry = cache.object(forKey: key(of: file, side: side, modified: modified)) else { return nil }
        return LoadedThumbnail(image: entry.image, ink: entry.ink)
    }

    /// A thumbnail of a file fitting a square of `side` points, or nil when Quick Look
    /// can draw none.
    func thumbnail(of file: URL, side: CGFloat, scale: CGFloat, modified: Date? = nil) async -> NSImage? {
        await load(of: file, side: side, scale: scale, modified: modified)?.image
    }

    /// Loads a thumbnail together with its precomputed picture ink (off the main actor).
    func load(of file: URL, side: CGFloat, scale: CGFloat, modified: Date? = nil) async -> LoadedThumbnail? {
        let key = key(of: file, side: side, modified: modified)
        if let cached = cache.object(forKey: key) {
            return LoadedThumbnail(image: cached.image, ink: cached.ink)
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail
        )
        let isPicture = Self.isPictureFile(file)
        let loaded: LoadedThumbnail
        if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            let image = representation.nsImage
            let cgImage = representation.cgImage
            let ink = isPicture ? await Task.detached(priority: .utility) { PictureInk(cgImage) }.value : nil
            loaded = LoadedThumbnail(image: image, ink: ink)
        } else if let scaled = await Self.scaledCGImage(of: file, pixels: Int(side * scale)) {
            loaded = LoadedThumbnail(image: NSImage(cgImage: scaled.cgImage, size: .zero), ink: scaled.ink)
        } else {
            return nil
        }
        cache.setObject(CacheEntry(image: loaded.image, ink: loaded.ink), forKey: key, cost: Self.cost(of: loaded.image))
        return loaded
    }

    /// An image file scaled down so its longer side is at most `pixels`, read away from
    /// the main thread; nil for a file that is not an image ImageIO can read.
    private nonisolated static func scaledCGImage(of file: URL, pixels: Int) async -> (cgImage: CGImage, ink: PictureInk?)? {
        guard isPictureFile(file) else { return nil }
        return await Task.detached(priority: .utility) { () -> (cgImage: CGImage, ink: PictureInk?)? in
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return (cgImage, PictureInk(cgImage))
        }.value
    }
}
