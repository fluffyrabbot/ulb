// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

/// Shared floating pill background and border styling across AppKit panels and SwiftUI previews.
enum FloatingPillStyle {
    static let backgroundAlpha: CGFloat = 0.96
    static let borderLineWidth: CGFloat = 1

    /// Draws the floating pill background and border, returning the bezier path so callers
    /// (such as `ReactionDropView`) can clip child drawing inside it.
    @MainActor
    @discardableResult
    static func drawPill(in rect: NSRect, inset: CGFloat, cornerRadius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath(
            roundedRect: rect.insetBy(dx: inset, dy: inset),
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        NSColor.windowBackgroundColor.withAlphaComponent(backgroundAlpha).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = borderLineWidth
        path.stroke()
        return path
    }
}

extension View {
    func floatingPill(cornerRadius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color(nsColor: .windowBackgroundColor))
                .strokeBorder(Color(nsColor: .separatorColor))
        }
    }
}
