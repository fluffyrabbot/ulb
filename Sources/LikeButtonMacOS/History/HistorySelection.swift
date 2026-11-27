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

    mutating func intersect(with existing: Set<Item.ID>) {
        selectedIDs.formIntersection(existing)
        if let anchor, !existing.contains(anchor) { self.anchor = nil }
        if let focus, !existing.contains(focus) { self.focus = nil }
    }

    mutating func select(_ identifier: Item.ID, in order: [Item.ID], toggling: Bool = false, extending: Bool = false) {
        if extending, let anchor,
           let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: identifier) {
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
    mutating func move(by offset: Int, in order: [Item.ID], extending: Bool = false) -> Item.ID? {
        guard !order.isEmpty else { return nil }
        let current = [focus, anchor].compactMap { $0 }.first { selectedIDs.contains($0) }
            ?? order.first { selectedIDs.contains($0) }
        let target: Int
        if let current, let index = order.firstIndex(of: current) {
            target = min(max(index + offset, 0), order.count - 1)
        } else {
            target = offset < 0 ? order.count - 1 : 0
        }
        let identifier = order[target]
        if extending, let anchor, let from = order.firstIndex(of: anchor) {
            selectedIDs = Set(order[min(from, target)...max(from, target)])
        } else {
            selectedIDs = [identifier]
            anchor = identifier
        }
        focus = identifier
        return identifier
    }

    @discardableResult
    mutating func moveVertically(_ direction: Int, rows: [[Item.ID]], order: [Item.ID], extending: Bool = false) -> Item.ID? {
        let current = [focus, anchor].compactMap { $0 }.first { selectedIDs.contains($0) }
        guard let current,
              let row = rows.firstIndex(where: { $0.contains(current) }),
              let column = rows[row].firstIndex(of: current)
        else { return move(by: direction, in: order, extending: extending) }
        let targetRow = min(max(row + direction, 0), rows.count - 1)
        let target = rows[targetRow][min(column, rows[targetRow].count - 1)]
        guard let from = order.firstIndex(of: current), let to = order.firstIndex(of: target) else { return nil }
        return move(by: to - from, in: order, extending: extending)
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
