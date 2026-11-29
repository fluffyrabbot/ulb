// SPDX-License-Identifier: MIT

import Foundation

/// The reactions of a button, as they can be told to anyone else: the entries of the
/// registry among them, in the button's order, and how many more the person made
/// themselves. What a person named is never part of a set, only that it is there.
///
/// A set is what a person chooses when a button's reactions are chosen for them to
/// start with, and what `ItemStore.apply(_:)` gives a store.
public struct ReactionSet: Equatable, Sendable {
    /// The entries of the registry in the set, each once, in the button's order.
    public let entries: [ReactionRegistry.Entry]
    /// How many reactions of the button are the person's own, and so no entry.
    public let customCount: Int

    /// A set of these entries. An entry listed again is left out, and a count below
    /// nothing is none.
    public init(entries: [ReactionRegistry.Entry], customCount: Int = 0) {
        var seen = Set<Int>()
        self.entries = entries.filter { seen.insert($0.number).inserted }
        self.customCount = max(0, customCount)
    }

    /// The set a store's reactions are: those of the button that are entries of the
    /// registry, and the count of the rest. The records of external reactions are not
    /// the button's, and are left out.
    public init(of reactions: [Reaction]) {
        let own = reactions.filter { !$0.isExternal }
        let entries = own.compactMap(ReactionRegistry.entry(of:))
        self.init(entries: entries, customCount: own.count - entries.count)
    }

    /// The reactions a new store starts with.
    public static let standard = ReactionSet(entries: [.like, .love, .favorite, .readLater, .funny])

    /// Formats this reaction set as a clean Discord message carrying registry entries,
    /// an explicit custom-reaction count when present, mention neutralization, and an
    /// optional preview URL (`#set=<code>`).
    public func discordSummary(pageAddress: URL? = ReactionSet.publishedPageAddress) -> String {
        var segments = entries.map { entry in
            let label = entry.reaction.emoji.map { "\($0) \(entry.reaction.title)" } ?? entry.reaction.title
            return SessionDigestFormatter.neutralizeDiscordMentions(in: label)
        }
        if customCount > 0 {
            segments.append(customCount == 1 ? "+ 1 custom reaction" : "+ \(customCount) custom reactions")
        }
        var lines = ["**Universal Like Button — Reaction Set**"]
        if !segments.isEmpty {
            lines.append(segments.joined(separator: " · "))
        }
        if let pageAddress {
            let shareURL = address(onPageAt: pageAddress)
            lines.append("Preview & import: \(shareURL.absoluteString)")
        }
        return lines.joined(separator: "\n")
    }
}
