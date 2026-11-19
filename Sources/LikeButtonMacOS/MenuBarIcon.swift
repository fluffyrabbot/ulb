import AppKit

/// The application's image in the menu bar: one flat shape that the system colours for a
/// light or dark bar and dims when the bar is inactive, as it does its own.
enum MenuBarIcon {
    /// The system's symbol for a like.
    static let symbolName = "hand.thumbsup"
    static let accessibilityDescription = "Universal Like Button"

    /// The image, or nil should the system not have the symbol.
    @MainActor
    static func image() -> NSImage? {
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription) else {
            return nil
        }
        image.isTemplate = true
        return image
    }
}
