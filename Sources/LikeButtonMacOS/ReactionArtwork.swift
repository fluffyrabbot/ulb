import AppKit
import ImageIO
import LikeButtonCore
import UniformTypeIdentifiers

/// Whether reactions are drawn as their emoji or as their Tabler icons.
enum SymbolStyle: String, CaseIterable, Hashable, Sendable {
    case emoji, icons

    var title: String {
        switch self {
        case .emoji: "Emoji"
        case .icons: "Icons"
        }
    }
}

/// What is drawn for a reaction: its picture when it has one; else its emoji, when
/// reactions are drawn as emoji and it has one; else its icon.
enum ReactionFace: Hashable, Sendable {
    case picture(URL)
    case emoji(String)
    case icon(ReactionIcon)

    static func of(_ reaction: Reaction, style: SymbolStyle, store: ItemStore) -> ReactionFace {
        if reaction.hasImage { return .picture(store.imageFile(of: reaction)) }
        if style == .emoji, let emoji = reaction.emoji { return .emoji(emoji) }
        return .icon(reaction.icon)
    }
}

/// Images of reactions' faces, for the button, the menus, the history and the editor.
@MainActor
enum ReactionArtwork {
    private static let pictures = NSCache<NSString, NSImage>()

    /// A face drawn in a square of `side` points.
    static func image(of face: ReactionFace, side: CGFloat) -> NSImage {
        switch face {
        case .picture(let file):
            if let picture = picture(at: file) {
                return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                    let path = NSBezierPath(roundedRect: rect, xRadius: side * 0.2, yRadius: side * 0.2)
                    path.addClip()
                    picture.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                    return true
                }
            }
            return emojiImage("•", side: side)
        case .emoji(let emoji):
            return emojiImage(emoji, side: side)
        case .icon(let icon):
            return TablerIcons.image(named: icon.name, color: icon.tint.color, side: side)
                ?? TablerIcons.image(named: "mood-smile", color: icon.tint.color, side: side)
                ?? emojiImage("•", side: side)
        }
    }

    private static func emojiImage(_ emoji: String, side: CGFloat) -> NSImage {
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: side * 0.82)])
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
        image.accessibilityDescription = emoji
        return image
    }

    /// A reaction's picture, read again whenever its file changes.
    private static func picture(at file: URL) -> NSImage? {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = "\(file.path(percentEncoded: false))|\(modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let cached = pictures.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: file) else { return nil }
        pictures.setObject(image, forKey: key)
        return image
    }

    /// The side, in pixels, a reaction's picture is stored at.
    nonisolated static let pictureSide = 128

    /// An image file scaled to fit a square of `side` pixels and encoded as PNG; nil for
    /// a file that is not an image.
    nonisolated static func pictureData(from file: URL, side: Int = pictureSide) -> Data? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return pictureData(from: source, side: side)
    }

    /// Image data scaled to fit a square of `side` pixels and encoded as PNG.
    nonisolated static func pictureData(from data: Data, side: Int = pictureSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return pictureData(from: source, side: side)
    }

    nonisolated private static func pictureData(from source: CGImageSource, side: Int) -> Data? {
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
