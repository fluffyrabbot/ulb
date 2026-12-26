// SPDX-License-Identifier: MIT

import Foundation

/// What giving a store a set of reactions changes: which reactions it gains, which it
/// loses, and the order the button then has.
///
/// Nothing a person keeps is lost to it. A reaction goes only when it is an entry of
/// the registry, the set does not hold it, and its folder holds no item; one the
/// person made or renamed stays, and so does any that holds something. A reaction of
/// the set the store already has, by its identifier or its title, stays as it is,
/// with whatever name and picture the person gave it.
public struct ReactionSetChange: Equatable, Sendable {
    /// The entries the store gains, in the set's order.
    public let added: [ReactionRegistry.Entry]
    /// The entries of the set the store neither has nor gains: those the button has no
    /// room for once it holds `Reaction.maximumCount`, and any whose identifier or
    /// title the record of an external reaction has.
    public let omitted: [ReactionRegistry.Entry]
    /// The reactions the store loses, in the button's order. Each holds no item.
    public let removed: [Reaction]
    /// The identifiers of the button's reactions afterwards, in order: those of the
    /// set first, in the set's order, then the others in the order they had.
    public let order: [ReactionID]
    /// Whether the store is left as it was.
    public let isEmpty: Bool

    /// The change that gives the store with these reactions the set. `itemCount` says
    /// how many items a reaction's folder holds (or `nil` when unreadable, in which case
    /// the reaction is never removed). A set with no entry changes nothing,
    /// and neither does one that would leave the button without a reaction.
    public init(applying set: ReactionSet, to reactions: [Reaction], itemCount: (Reaction) -> Int?) {
        let pinned = reactions.filter(\.isPinnedToButton)
        let archiveOnly = reactions.filter(\.isArchiveOnly)
        let externals = reactions.filter(\.isExternal)
        guard !set.entries.isEmpty else {
            self.init(added: [], omitted: [], removed: [], order: (pinned + archiveOnly).map(\.id), isEmpty: true)
            return
        }

        func isSame(_ reaction: Reaction, _ entry: ReactionRegistry.Entry) -> Bool {
            reaction.id == entry.id || Reaction.isSameTitle(reaction.title, entry.reaction.title)
        }
        // The store's reaction that stands for each entry of the set, by identifier
        // before title, each reaction for one entry alone. Archive-only buckets are preserved
        // untouched and never removed by applying a button preset.
        var held: [Int: Reaction] = [:]
        var holding = Set<ReactionID>()
        for entry in set.entries {
            let candidates = pinned.filter { !holding.contains($0.id) }
            guard let reaction = candidates.first(where: { $0.id == entry.id }) ?? candidates.first(where: { isSame($0, entry) })
            else { continue }
            held[entry.number] = reaction
            holding.insert(reaction.id)
        }

        let removed = pinned.filter { reaction in
            !holding.contains(reaction.id)
                && !reaction.isDetachOnly
                && ReactionRegistry.entry(of: reaction) != nil
                && itemCount(reaction) == 0
        }
        let removedIdentifiers = Set(removed.map(\.id))
        let remainingPinned = pinned.filter { !removedIdentifiers.contains($0.id) }

        var room = max(0, Reaction.maximumCount - remainingPinned.count)
        var added: [ReactionRegistry.Entry] = []
        var omitted: [ReactionRegistry.Entry] = []
        for entry in set.entries where held[entry.number] == nil {
            // A reaction that stays may have the entry's title though it stands for
            // another entry, and no two reactions of a store have one title.
            let isTaken = (remainingPinned + archiveOnly + externals).contains { isSame($0, entry) }
            if room > 0, !isTaken {
                added.append(entry)
                room -= 1
            } else {
                omitted.append(entry)
            }
        }

        let addedNumbers = Set(added.map(\.number))
        let first = set.entries.compactMap { entry in
            held[entry.number]?.id ?? (addedNumbers.contains(entry.number) ? entry.id : nil)
        }
        let pinnedOrder = first + remainingPinned.map(\.id).filter { !holding.contains($0) }
        let order = pinnedOrder + archiveOnly.map(\.id)
        // Every entry may be omitted while every reaction goes; then nothing is done.
        guard !pinnedOrder.isEmpty else {
            self.init(added: [], omitted: omitted, removed: [], order: (pinned + archiveOnly).map(\.id), isEmpty: true)
            return
        }
        self.init(
            added: added, omitted: omitted, removed: removed, order: order,
            isEmpty: added.isEmpty && removed.isEmpty && order == (pinned + archiveOnly).map(\.id)
        )
    }

    private init(added: [ReactionRegistry.Entry], omitted: [ReactionRegistry.Entry], removed: [Reaction], order: [ReactionID], isEmpty: Bool) {
        self.added = added
        self.omitted = omitted
        self.removed = removed
        self.order = order
        self.isEmpty = isEmpty
    }
}
