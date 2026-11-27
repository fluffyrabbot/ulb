// SPDX-License-Identifier: MIT

import Foundation

/// Whether reactions are drawn as their emoji or as their Tabler icons.
public enum SymbolStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case emoji, icons

    public var title: String {
        switch self {
        case .emoji: "Emoji"
        case .icons: "Icons"
        }
    }
}

/// What is drawn for a reaction: its picture when it has one; else its emoji, when
/// reactions are drawn as emoji and it has one; else its icon.
public enum ReactionFace: Hashable, Sendable {
    case picture(URL)
    case emoji(String)
    case icon(ReactionIcon)

    public static func of(_ reaction: Reaction, style: SymbolStyle, store: ItemStore) -> ReactionFace {
        if reaction.hasImage { return .picture(store.imageFile(of: reaction)) }
        if style == .emoji, let emoji = reaction.emoji { return .emoji(emoji) }
        return .icon(reaction.icon)
    }
}
