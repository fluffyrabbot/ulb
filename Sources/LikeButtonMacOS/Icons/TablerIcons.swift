// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import CoreText
import LikeButtonCore

/// Renders Tabler icons (`LikeButtonCore.TablerIconSet`) via CoreText for macOS views.
enum TablerIcons {
    private final class ValueBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    // A CGFont is immutable once made.
    nonisolated(unsafe) private static let graphicsFont: CGFont? = {
        guard let directory = TablerIconSet.directory,
              let provider = CGDataProvider(url: directory.appending(path: "tabler-icons.ttf") as CFURL)
        else { return nil }
        return CGFont(provider)
    }()

    nonisolated(unsafe) private static let fontCache: NSCache<NSNumber, ValueBox<CTFont>> = {
        let cache = NSCache<NSNumber, ValueBox<CTFont>>()
        cache.countLimit = 32
        return cache
    }()

    nonisolated(unsafe) private static let pathCache: NSCache<NSString, ValueBox<CGPath>> = {
        let cache = NSCache<NSString, ValueBox<CGPath>>()
        cache.countLimit = 512
        return cache
    }()

    nonisolated(unsafe) private static let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    /// The font at a size, whose em square is the icon's square.
    static func font(size: CGFloat) -> CTFont? {
        let key = NSNumber(value: Double(size))
        if let cached = fontCache.object(forKey: key) { return cached.value }
        guard let font = graphicsFont.map({ CTFontCreateWithGraphicsFont($0, size, nil, nil) }) else { return nil }
        fontCache.setObject(ValueBox(font), forKey: key)
        return font
    }

    /// The outline of an icon in a square of `side` points, with the origin at the
    /// bottom left; nil for a name the set does not have.
    static func path(named name: String, side: CGFloat) -> CGPath? {
        let key = "\(name)|\(Double(side))" as NSString
        if let cached = pathCache.object(forKey: key) { return cached.value }
        guard let icon = TablerIconSet.byName[name], let font = font(size: side), let scalar = Unicode.Scalar(icon.codePoint) else { return nil }
        let characters = Array(String(Character(scalar)).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count), glyphs[0] != 0 else { return nil }
        guard let glyphPath = CTFontCreatePathForGlyph(font, glyphs[0], nil) else { return nil }
        // The font draws each icon on its em square between the descender and the ascender.
        var transform = CGAffineTransform(translationX: 0, y: CTFontGetDescent(font))
        let height = CTFontGetAscent(font) + CTFontGetDescent(font)
        if height > 0 { transform = transform.concatenating(CGAffineTransform(scaleX: 1, y: side / height)) }
        guard let copied = glyphPath.copy(using: &transform) else { return nil }
        pathCache.setObject(ValueBox(copied), forKey: key)
        return copied
    }

    /// An icon drawn in a colour, filling a square of `side` points. A dynamic system
    /// colour follows the appearance, since the image is drawn whenever it is shown.
    static func image(named name: String, color: NSColor, side: CGFloat) -> NSImage? {
        let key = "\(name)|\(Double(side))|\(ReactionArtwork.colorCacheKey(for: color))" as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        guard let path = path(named: name, side: side) else { return nil }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.setFillColor(color.cgColor)
            context.fillPath()
            return true
        }
        image.accessibilityDescription = name
        imageCache.setObject(image, forKey: key)
        return image
    }
}

extension ReactionTint {
    /// The system colour the tint names.
    var color: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .mint: .systemMint
        case .teal: .systemTeal
        case .cyan: .systemCyan
        case .blue: .systemBlue
        case .indigo: .systemIndigo
        case .purple: .systemPurple
        case .pink: .systemPink
        case .brown: .systemBrown
        case .gray: .systemGray
        }
    }
}
