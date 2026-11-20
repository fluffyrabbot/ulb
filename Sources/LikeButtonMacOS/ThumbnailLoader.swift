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
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 500
        // A review's thumbnails are some twenty times a cell's, so the cache is also
        // held to the memory its pictures take.
        cache.totalCostLimit = 512 * 1024 * 1024
    }

    /// The memory a thumbnail takes, in bytes: four for each of its pixels.
    private static func cost(of image: NSImage) -> Int {
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        return pixels * 4
    }

    /// The cache key: the file, when it last changed, and the size asked for. A file
    /// replaced or edited in the Finder gets a new thumbnail.
    private func key(of file: URL, side: CGFloat) -> NSString {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(file.path(percentEncoded: false))|\(modified?.timeIntervalSince1970 ?? 0)|\(side)" as NSString
    }

    /// The thumbnail already made for a file at a size, without waiting for one.
    func cachedThumbnail(of file: URL, side: CGFloat) -> NSImage? {
        cache.object(forKey: key(of: file, side: side))
    }

    /// A thumbnail of a file fitting a square of `side` points, or nil when Quick Look
    /// can draw none.
    func thumbnail(of file: URL, side: CGFloat, scale: CGFloat) async -> NSImage? {
        let key = key(of: file, side: side)
        if let cached = cache.object(forKey: key) { return cached }
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail
        )
        let image: NSImage
        if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            image = representation.nsImage
        } else if let scaled = await Self.scaledImage(of: file, pixels: Int(side * scale)) {
            image = scaled
        } else {
            return nil
        }
        cache.setObject(image, forKey: key, cost: Self.cost(of: image))
        return image
    }

    /// An image file scaled down so its longer side is at most `pixels`, read away from
    /// the main thread; nil for a file that is not an image ImageIO can read.
    private nonisolated static func scaledImage(of file: URL, pixels: Int) async -> NSImage? {
        guard UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) ?? false else { return nil }
        return await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: image, size: .zero)
        }.value
    }
}
