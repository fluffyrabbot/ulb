// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// The saves of one subject among the items a section shows, which the history shows as
/// one cell: a post liked and later bookmarked, the four pictures one like kept, a
/// picture saved under two reactions. Nothing on disk is gathered: every save stays the
/// files it is, under the reactions it is under.
struct SubjectStack: Sendable, Equatable {
    /// Every file of every save: the newest save first, and a save's files in the order
    /// of their names.
    let items: [Item]
    /// How many times the subject was saved. Files under one reaction saved at one moment
    /// are one save.
    let saveCount: Int
    /// The reactions the saves are under, that of the newest save first.
    let reactionIdentifiers: [ReactionID]

    /// The item the cell shows and the selection holds: the first file of the newest save.
    var cover: Item { items[0] }

    /// The files of the save the cover is of, which is what moving the cell moves.
    var coverSave: [Item] {
        items.filter { Self.isSameSave($0, cover) }
    }

    /// What the stack holds, for where a cell says so: "4 files", "Saved 2 times",
    /// "5 files in 2 saves".
    var summary: String {
        if saveCount == 1 { return String(localized: "\(items.count) files", bundle: .module) }
        if saveCount == items.count { return String(localized: "Saved \(saveCount) times", bundle: .module) }
        return String(localized: "\(items.count) files in \(saveCount) saves", bundle: .module)
    }

    private struct Save: Hashable {
        let reactionIdentifier: ReactionID
        let captureDate: Date
    }

    private static func isSameSave(_ one: Item, _ other: Item) -> Bool {
        one.reactionIdentifier == other.reactionIdentifier && one.captureDate == other.captureDate
    }

    /// Nil for fewer than two items: one item is a cell by itself.
    init?(of members: [Item]) {
        guard members.count > 1 else { return nil }
        let names = Dictionary(members.map { ($0.id, FileName(of: $0)) }, uniquingKeysWith: { first, _ in first })
        items = members.sorted { one, other in
            if one.captureDate != other.captureDate { return one.captureDate > other.captureDate }
            if let first = names[one.id], let second = names[other.id], first != second { return first < second }
            return one.id < other.id
        }
        saveCount = Set(members.map { Save(reactionIdentifier: $0.reactionIdentifier, captureDate: $0.captureDate) }).count
        var seen: Set<ReactionID> = []
        reactionIdentifiers = items.map(\.reactionIdentifier).filter { seen.insert($0).inserted }
    }

    /// A file's name as the files of one save are ordered by it: `Post.jpg` before
    /// `Post 2.jpg` before `Post 10.jpg`, which is the order they were saved in.
    private struct FileName: Comparable {
        let stem: String
        let fileExtension: String

        init(of item: Item) {
            let name = (item.id.rawValue as NSString).lastPathComponent as NSString
            stem = name.deletingPathExtension
            fileExtension = name.pathExtension
        }

        static func < (one: FileName, other: FileName) -> Bool {
            switch one.stem.localizedStandardCompare(other.stem) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return one.fileExtension.localizedStandardCompare(other.fileExtension) == .orderedAscending
            }
        }
    }

    /// Gathers items into one cell for each subject. The cells are in the order their
    /// subjects first come in `items`, so items given newest first, or best match first,
    /// give cells in that order.
    ///
    /// - Returns: the item each cell shows, and the stack of every cell that stands for
    ///   more than one item, by that item.
    static func cells(
        of items: [Item], subjectKey: (Item) -> SubjectKey
    ) -> (covers: [Item], stacksByCoverID: [Item.ID: SubjectStack]) {
        var firstIndex: [SubjectKey: Int] = [:]
        firstIndex.reserveCapacity(items.count)
        var order: [Int] = []
        order.reserveCapacity(items.count)
        // Most subjects occur once. Allocate a member list only on the second occurrence.
        var membersByFirstIndex: [Int: [Item]] = [:]
        for index in items.indices {
            let key = subjectKey(items[index])
            if let first = firstIndex[key] {
                membersByFirstIndex[first, default: [items[first]]].append(items[index])
            } else {
                firstIndex[key] = index
                order.append(index)
            }
        }
        guard !membersByFirstIndex.isEmpty else { return (items, [:]) }
        var covers: [Item] = []
        covers.reserveCapacity(order.count)
        var stacks: [Item.ID: SubjectStack] = [:]
        for first in order {
            if let members = membersByFirstIndex[first], let stack = SubjectStack(of: members) {
                covers.append(stack.cover)
                stacks[stack.cover.id] = stack
            } else {
                covers.append(items[first])
            }
        }
        return (covers, stacks)
    }
}
