/// A kind of reaction a person can attach to a captured item.
///
/// The reaction is also the category under which the item is filed.
public struct Reaction: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier stored with every item, for example `"heart"`.
    public let id: String
    /// The emoji drawn on the button.
    public let symbol: String
    /// The name shown in menus and filters.
    public let title: String

    public init(id: String, symbol: String, title: String) {
        self.id = id
        self.symbol = symbol
        self.title = title
    }

    /// The reactions offered until the set becomes configurable.
    /// The first one is the default used by the clipboard hotkey.
    public static let standard: [Reaction] = [
        Reaction(id: "thumbs-up", symbol: "👍", title: "Like"),
        Reaction(id: "heart", symbol: "❤️", title: "Love"),
        Reaction(id: "star", symbol: "⭐️", title: "Favorite"),
        Reaction(id: "bookmark", symbol: "🔖", title: "Read Later"),
        Reaction(id: "laugh", symbol: "😂", title: "Funny"),
    ]
}
