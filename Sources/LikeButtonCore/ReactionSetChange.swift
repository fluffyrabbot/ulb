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
    public let order: [String]
    /// Whether the store is left as it was.
    public let isEmpty: Bool

    /// The change that gives the store with these reactions the set. `itemCount` says
    /// how many items a reaction's folder holds. A set with no entry changes nothing,
    /// and neither does one that would leave the button without a reaction.
    public init(applying set: ReactionSet, to reactions: [Reaction], itemCount: (Reaction) -> Int) {
        let own = reactions.filter { !$0.isExternal }
        let externals = reactions.filter(\.isExternal)
        guard !set.entries.isEmpty else {
            self.init(added: [], omitted: [], removed: [], order: own.map(\.id), isEmpty: true)
            return
        }

        func isSame(_ reaction: Reaction, _ entry: ReactionRegistry.Entry) -> Bool {
            reaction.id == entry.id || Reaction.isSameTitle(reaction.title, entry.reaction.title)
        }
        // The store's reaction that stands for each entry of the set, by identifier
        // before title, each reaction for one entry alone.
        var held: [Int: Reaction] = [:]
        var holding = Set<String>()
        for entry in set.entries {
            let candidates = own.filter { !holding.contains($0.id) }
            guard let reaction = candidates.first(where: { $0.id == entry.id }) ?? candidates.first(where: { isSame($0, entry) })
            else { continue }
            held[entry.number] = reaction
            holding.insert(reaction.id)
        }

        let removed = own.filter { reaction in
            !holding.contains(reaction.id) && ReactionRegistry.entry(of: reaction) != nil && itemCount(reaction) == 0
        }
        let removedIdentifiers = Set(removed.map(\.id))
        let remaining = own.filter { !removedIdentifiers.contains($0.id) }

        var room = max(0, Reaction.maximumCount - remaining.count)
        var added: [ReactionRegistry.Entry] = []
        var omitted: [ReactionRegistry.Entry] = []
        for entry in set.entries where held[entry.number] == nil {
            // A reaction that stays may have the entry's title though it stands for
            // another entry, and no two reactions of a store have one title.
            let isTaken = (remaining + externals).contains { isSame($0, entry) }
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
        let order = first + remaining.map(\.id).filter { !holding.contains($0) }
        // Every entry may be omitted while every reaction goes; then nothing is done.
        guard !order.isEmpty else {
            self.init(added: [], omitted: omitted, removed: [], order: own.map(\.id), isEmpty: true)
            return
        }
        self.init(
            added: added, omitted: omitted, removed: removed, order: order,
            isEmpty: added.isEmpty && removed.isEmpty && order == own.map(\.id)
        )
    }

    private init(added: [ReactionRegistry.Entry], omitted: [ReactionRegistry.Entry], removed: [Reaction], order: [String], isEmpty: Bool) {
        self.added = added
        self.omitted = omitted
        self.removed = removed
        self.order = order
        self.isEmpty = isEmpty
    }
}

extension ItemStore {
    /// Gives the store a set of reactions and returns what that changed (see
    /// `ReactionSetChange`): the entries it lacked are made, each with its folder and
    /// record, the folders of those that go are moved to the Trash, and the order is
    /// written.
    ///
    /// It is done as making a store ready is, by one process at a time, so no other
    /// process that waits to make the store ready reads it half changed.
    @discardableResult
    public func apply(_ set: ReactionSet) throws -> ReactionSetChange {
        try ensureNotBeingMoved()
        try prepareReactions()
        return try withPreparationLock {
            let change = ReactionSetChange(applying: set, to: reactions(), itemCount: itemCount(of:))
            guard !change.isEmpty else { return change }
            for entry in change.added {
                do {
                    try FileManager.default.createDirectory(at: folder(of: entry.reaction), withIntermediateDirectories: false)
                } catch CocoaError.fileWriteFileExists {
                    throw StoreError.nameTaken(entry.reaction.folderName)
                }
                try writeRecord(of: entry.reaction)
            }
            for reaction in change.removed {
                _ = try moveToTrash(folder(of: reaction))
            }
            try reorderReactions(change.order)
            return change
        }
    }
}
