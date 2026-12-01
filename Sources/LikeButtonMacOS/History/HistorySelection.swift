// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Tracks selected item identifiers, Shift-selection anchor, and keyboard navigation focus.
struct HistorySelection: Equatable, Sendable {
    var selectedIDs: Set<Item.ID> = []
    private(set) var anchor: Item.ID?
    private(set) var focus: Item.ID?

    mutating func clear() {
        selectedIDs = []
    }

    mutating func retain(where exists: (Item.ID) -> Bool) {
        selectedIDs = selectedIDs.filter(exists)
        if let anchor, !exists(anchor) { self.anchor = nil }
        if let focus, !exists(focus) { self.focus = nil }
    }

    mutating func select(_ identifier: Item.ID, in order: [Item.ID], indexByID: [Item.ID: Int]? = nil, toggling: Bool = false, extending: Bool = false) {
        if extending, let anchor,
           let from = indexByID?[anchor] ?? order.firstIndex(of: anchor), let to = indexByID?[identifier] ?? order.firstIndex(of: identifier) {
            selectedIDs = Set(order[min(from, to)...max(from, to)])
            focus = identifier
            return
        }
        if toggling {
            if selectedIDs.contains(identifier) { selectedIDs.remove(identifier) } else { selectedIDs.insert(identifier) }
        } else {
            selectedIDs = [identifier]
        }
        anchor = identifier
        focus = identifier
    }

    mutating func selectAll(in order: [Item.ID]) {
        selectedIDs = Set(order)
    }

    @discardableResult
    mutating func move(by offset: Int, in order: [Item.ID], indexByID: [Item.ID: Int]? = nil, extending: Bool = false) -> Item.ID? {
        guard !order.isEmpty else { return nil }
        let current = [focus, anchor].compactMap { $0 }.first { selectedIDs.contains($0) }
            ?? order.first { selectedIDs.contains($0) }
        let target: Int
        if let current, let index = indexByID?[current] ?? order.firstIndex(of: current) {
            target = min(max(index + offset, 0), order.count - 1)
        } else {
            target = offset < 0 ? order.count - 1 : 0
        }
        let identifier = order[target]
        if extending, let anchor, let from = indexByID?[anchor] ?? order.firstIndex(of: anchor) {
            selectedIDs = Set(order[min(from, target)...max(from, target)])
        } else {
            selectedIDs = [identifier]
            anchor = identifier
        }
        focus = identifier
        return identifier
    }

    @discardableResult
    mutating func moveVertically(
        _ direction: Int, columns: Int, ranges: [Range<Int>], order: [Item.ID],
        indexByID: [Item.ID: Int], extending: Bool = false
    ) -> Item.ID? {
        let current = [focus, anchor].compactMap { $0 }.first { selectedIDs.contains($0) }
        guard let current, let index = indexByID[current] else {
            return move(by: direction, in: order, extending: extending)
        }
        var lower = 0
        var upper = ranges.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if ranges[middle].upperBound <= index { lower = middle + 1 } else { upper = middle }
        }
        guard ranges.indices.contains(lower) else { return nil }
        let range = ranges[lower]
        let column = (index - range.lowerBound) % columns
        let start = index - column
        let target: Int
        if range.contains(start + direction * columns) {
            target = min(start + direction * columns + column, range.upperBound - 1)
        } else if direction > 0, lower + 1 < ranges.count {
            let next = ranges[lower + 1]
            target = min(next.lowerBound + column, next.upperBound - 1)
        } else if direction < 0, lower > 0 {
            let previous = ranges[lower - 1]
            let lastRow = previous.lowerBound + ((previous.count - 1) / columns) * columns
            target = min(lastRow + column, previous.upperBound - 1)
        } else {
            target = index
        }
        return move(by: target - index, in: order, indexByID: indexByID, extending: extending)
    }

    @discardableResult
    mutating func selectShown(among identifiers: [Item.ID], in order: [Item.ID]) -> Bool {
        let wanted = Set(identifiers)
        let shown = order.filter(wanted.contains)
        guard let first = shown.first else { return false }
        selectedIDs = Set(shown)
        anchor = first
        focus = first
        return true
    }

    mutating func selectNeighbour(of gone: [Item.ID], in order: [Item.ID], remaining: Set<Item.ID>) {
        let goneSet = Set(gone)
        guard !goneSet.isEmpty else { return }
        var firstGone: Int?
        var lastGone: Int?
        for (index, identifier) in order.enumerated() where goneSet.contains(identifier) {
            if firstGone == nil { firstGone = index }
            lastGone = index
        }
        guard let first = firstGone, let last = lastGone else { return }
        let kept = { (identifier: Item.ID) in !goneSet.contains(identifier) && remaining.contains(identifier) }
        if let next = order[(last + 1)...].first(where: kept) ?? order[..<first].last(where: kept) {
            selectedIDs = [next]
            anchor = next
            focus = next
        }
    }
}
