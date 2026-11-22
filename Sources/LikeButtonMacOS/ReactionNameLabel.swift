import AppKit
import LikeButtonCore

/// A reaction's name, shown beside the button over the cell a drag is on. The faces
/// alone do not say what a picture or an icon stands for, and a drag gets no tool tip.
///
/// It is a window of its own so that it can lie outside the button's, which is no
/// larger than the open button. It takes no clicks and no drags.
final class ReactionNameLabel: NSPanel {
    static let height: CGFloat = 24
    /// The space between the label and the cell it names.
    static let gap: CGFloat = 6
    /// The widest a label is drawn; a longer name is cut short.
    static let maximumWidth: CGFloat = 240
    /// The space kept between the label and the edge of its screen.
    static let screenMargin: CGFloat = 4
    private static let horizontalPadding: CGFloat = 10
    private static let fieldMargin: CGFloat = 4
    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)

    private let field = NSTextField(labelWithString: "")

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.height, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        field.font = Self.font
        field.textColor = .labelColor
        field.alignment = .center
        field.lineBreakMode = .byTruncatingTail
        let body = Body(frame: NSRect(x: 0, y: 0, width: Self.height, height: Self.height))
        body.addSubview(field)
        contentView = body
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The name shown. Setting it makes the label as wide as the name needs.
    var name: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            let size = Self.size(of: newValue)
            setContentSize(size)
            let textHeight = ceil(Self.font.ascender - Self.font.descender + Self.font.leading)
            // The field is centred and wider than the name by most of the padding: a
            // text field keeps a little space of its own at each end, and one exactly
            // as wide as the name would cut the name short.
            field.frame = NSRect(
                x: Self.fieldMargin, y: ((size.height - textHeight) / 2).rounded(),
                width: size.width - 2 * Self.fieldMargin, height: textHeight
            )
            contentView?.needsDisplay = true
            invalidateShadow()
        }
    }

    /// The size of a label that shows a name.
    static func size(of name: String) -> NSSize {
        let text = ceil((name as NSString).size(withAttributes: [.font: font]).width)
        return NSSize(width: min(maximumWidth, max(height, text + 2 * horizontalPadding)), height: height)
    }

    /// Where a label of a size goes to name a cell, both in the coordinates of the
    /// screens, clear of the cells beside it. In a row: centred above the cell, or below
    /// it where the screen has no room above, and moved sideways as far as keeps it on
    /// the screen. In a column: centred to the left of the cell, or to its right where
    /// the screen has no room on the left, and moved up or down as far as keeps it on
    /// the screen.
    static func origin(
        ofLabelSized size: NSSize, naming cell: NSRect, on screen: NSRect, orientation: Orientation = .horizontal
    ) -> NSPoint {
        switch orientation {
        case .horizontal:
            let above = cell.maxY + gap
            let y = above + size.height + screenMargin <= screen.maxY ? above : cell.minY - gap - size.height
            let leftmost = screen.minX + screenMargin
            let rightmost = max(leftmost, screen.maxX - screenMargin - size.width)
            return NSPoint(x: min(max((cell.midX - size.width / 2).rounded(), leftmost), rightmost), y: y)
        case .vertical:
            let left = cell.minX - gap - size.width
            let x = left >= screen.minX + screenMargin ? left : cell.maxX + gap
            let lowest = screen.minY + screenMargin
            let highest = max(lowest, screen.maxY - screenMargin - size.height)
            return NSPoint(x: x, y: min(max((cell.midY - size.height / 2).rounded(), lowest), highest))
        }
    }

    /// The label's shape, drawn as the button's is.
    private final class Body: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let shape = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2
            )
            NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
            shape.fill()
            NSColor.separatorColor.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }
}
