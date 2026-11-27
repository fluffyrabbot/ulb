// SPDX-License-Identifier: GPL-3.0-only

import AppKit

/// The application's image in the menu bar: one flat shape that the system colours for a
/// light or dark bar and dims when the bar is inactive, as it does its own.
enum MenuBarIcon {
    /// The system's symbol for a like.
    static let symbolName = "hand.thumbsup"
    static let accessibilityDescription = "Universal Like Button"
    /// Heavier than the system's regular line, which goes soft on a display of ordinary density.
    static let weight = NSFont.Weight.semibold
    /// The size at which the symbol stands as tall as the bar's other items.
    static let pointSize: CGFloat = 14

    /// The image, or nil should the system not have the symbol.
    @MainActor
    static func image() -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(configuration) else {
            return nil
        }
        // Drawn into an image of its own: the bar then sees one flat shape, and draws it
        // whole. Handed the symbol itself, it drew only some of the symbol's layers.
        let image = NSImage(size: symbol.size, flipped: false) { bounds in
            symbol.draw(in: bounds)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
