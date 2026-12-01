// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import ImageIO
import LikeButtonCore
import UniformTypeIdentifiers

/// Images of reactions' faces, for the button, the menus, the history and the editor.
@MainActor
enum ReactionArtwork {
    private static let pictures: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    private static let roundedPictures: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    private static let emojiImages: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    nonisolated static func colorCacheKey(for color: NSColor) -> String {
        if color.type == .catalog {
            return "catalog:\(color.catalogNameComponent):\(color.colorNameComponent)"
        }
        if let rgb = color.usingColorSpace(.sRGB) {
            return "srgb:\(rgb.redComponent):\(rgb.greenComponent):\(rgb.blueComponent):\(rgb.alphaComponent)"
        }
        return "desc:\(color.description)"
    }

    static func invalidatePictures() {
        pictures.removeAllObjects()
        roundedPictures.removeAllObjects()
    }

    /// A face drawn in a square of `side` points.
    static func image(
        of face: ReactionFace, side: CGFloat, isDataless: (URL) -> Bool = FileAvailability.isDataless
    ) -> NSImage {
        switch face {
        case .picture(let file):
            guard !isDataless(file), !FileAvailability.hasCloudPlaceholder(for: file) else {
                return emojiImage("•", side: side)
            }
            let roundedKey = "\(file.path(percentEncoded: false))|\(Double(side))" as NSString
            if let cached = roundedPictures.object(forKey: roundedKey) { return cached }
            if let picture = picture(at: file) {
                let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                    let path = NSBezierPath(roundedRect: rect, xRadius: side * 0.2, yRadius: side * 0.2)
                    path.addClip()
                    picture.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                    return true
                }
                roundedPictures.setObject(image, forKey: roundedKey)
                return image
            }
            return emojiImage("•", side: side)
        case .emoji(let emoji):
            return emojiImage(emoji, side: side)
        case .icon(let icon):
            return image(ofIconNamed: icon.name, color: icon.tint.color, side: side)
                ?? TablerIcons.image(named: "mood-smile", color: icon.tint.color, side: side)
                ?? emojiImage("•", side: side)
        }
    }

    /// An icon of either set a reaction may be drawn from (`ReactionIconSet`), in a
    /// colour and a square of `side` points; nil for a name neither has.
    static func image(ofIconNamed name: String, color: NSColor, side: CGFloat) -> NSImage? {
        TablerIcons.image(named: name, color: color, side: side) ?? FluentEmojiIcons.image(named: name, color: color, side: side)
    }

    private static func emojiImage(_ emoji: String, side: CGFloat) -> NSImage {
        let key = "\(emoji)|\(Double(side))" as NSString
        if let cached = emojiImages.object(forKey: key) { return cached }
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: side * 0.82)])
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
        image.accessibilityDescription = emoji
        emojiImages.setObject(image, forKey: key)
        return image
    }

    /// A reaction's picture, cached until `invalidatePictures()` is called.
    private static func picture(at file: URL) -> NSImage? {
        let key = file.path(percentEncoded: false) as NSString
        if let cached = pictures.object(forKey: key) { return cached }
        guard let data = try? VerifiedPath.localData(file, limit: 4 * 1024 * 1024),
              let image = NSImage(data: data) else { return nil }
        pictures.setObject(image, forKey: key)
        return image
    }

    /// The side, in pixels, a reaction's picture is stored at.
    nonisolated static let pictureSide = 128
    /// Maximum decoded width or height permitted for reaction artwork to prevent decompression bombs.
    nonisolated static let maximumPixelDimension = 4_096

    /// An image file scaled to fit a square of `side` pixels and encoded as PNG; nil for
    /// a file that is not an image.
    nonisolated static func pictureData(from file: URL, side: Int = pictureSide) -> Data? {
        guard let data = try? VerifiedPath.localData(file, limit: 50 * 1024 * 1024),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return pictureData(from: source, side: side, maximumDimension: nil)
    }

    /// Image data scaled to fit a square of `side` pixels and encoded as PNG.
    /// Pass `maximumPixelDimension` to enforce a pre-decode pixel width/height ceiling.
    nonisolated static func pictureData(
        from data: Data,
        side: Int = pictureSide,
        maximumPixelDimension: Int? = nil
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return pictureData(from: source, side: side, maximumDimension: maximumPixelDimension)
    }

    nonisolated private static func pictureData(
        from source: CGImageSource,
        side: Int,
        maximumDimension: Int?
    ) -> Data? {
        if let maximumDimension {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0,
                  width <= maximumDimension, height <= maximumDimension
            else { return nil }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
