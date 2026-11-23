import AppKit
import LikeButtonCore

/// Draws the pictures of Fluent UI Emoji (`LikeButtonCore.FluentEmojiSet`) for macOS views.
enum FluentEmojiIcons {
    /// The shapes of a picture in a square of `side` points with the origin at the
    /// bottom left, each with whether it is filled by the even-odd rule; nil for a
    /// name the set does not have.
    static func paths(named name: String, side: CGFloat) -> [(path: CGPath, isEvenOdd: Bool)]? {
        guard let icon = FluentEmojiSet.byName[name] else { return nil }
        // The picture's square, with its margin, is the square drawn in; its vertical axis points down.
        let scale = side / (FluentEmojiSet.side + 2 * FluentEmojiSet.margin)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: (x + FluentEmojiSet.margin) * scale, y: side - (y + FluentEmojiSet.margin) * scale)
        }
        var paths: [(path: CGPath, isEvenOdd: Bool)] = []
        for shape in icon.shapes {
            guard let segments = shape.segments else { return nil }
            let path = CGMutablePath()
            for segment in segments {
                switch segment {
                case .move(let x, let y): path.move(to: point(x, y))
                case .line(let x, let y): path.addLine(to: point(x, y))
                case .curve(let firstX, let firstY, let secondX, let secondY, let x, let y):
                    path.addCurve(to: point(x, y), control1: point(firstX, firstY), control2: point(secondX, secondY))
                case .close: path.closeSubpath()
                }
            }
            paths.append((path, shape.isEvenOdd))
        }
        return paths
    }

    /// A picture drawn in a colour, in a square of `side` points. A dynamic system
    /// colour follows the appearance, since the image is drawn whenever it is shown.
    static func image(named name: String, color: NSColor, side: CGFloat) -> NSImage? {
        guard let paths = paths(named: name, side: side) else { return nil }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(color.cgColor)
            for (path, isEvenOdd) in paths {
                context.addPath(path)
                context.fillPath(using: isEvenOdd ? .evenOdd : .winding)
            }
            return true
        }
        image.accessibilityDescription = name
        return image
    }
}
