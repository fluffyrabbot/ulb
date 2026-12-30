// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Presentation metadata for `HistoryLayout`.
extension HistoryLayout {
    var title: String {
        switch self {
        case .grid: String(localized: "Grid", bundle: .module)
        case .list: String(localized: "List", bundle: .module)
        }
    }

    /// The SF Symbol that stands for the layout.
    var symbolName: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

/// How large the grid draws its items: the narrowest a cell is drawn, in points, which
/// the person sets with a slider, Command-Plus and Command-Minus, or a pinch. Cells
/// wide enough to carry a name and a caption have them, under a preview of four to
/// three; narrower ones are square previews alone, and what a caption would say is
/// said in the line under the grid and when the pointer rests on the cell.
struct HistoryItemSize: Equatable, Sendable {
    /// The narrowest a cell is drawn, in points, always within `range`.
    let width: CGFloat

    /// The sizes there are. Under the least, a site's letter is no longer read at a
    /// glance; at the most, the narrowest window has one column.
    static let range: ClosedRange<CGFloat> = 80...240
    /// The size the history has until the person chooses another.
    static let standard = HistoryItemSize(160)
    /// How far Command-Plus and Command-Minus change the size.
    static let step: CGFloat = 20
    /// The narrowest a cell is drawn with its name and caption, which fit there whole.
    static let captionThreshold: CGFloat = 140
    /// Under this, cells are drawn closer together, so small ones do not float apart.
    static let closeSpacingThreshold: CGFloat = 110

    /// The size of the given width, or the nearest there is; the standard size for a
    /// width that is not a number.
    init(_ width: CGFloat) {
        self.width = width.isFinite ? min(max(width, Self.range.lowerBound), Self.range.upperBound) : Self.standard.width
    }

    /// Whether a cell carries its name and caption under its preview.
    var showsCaptions: Bool { width >= Self.captionThreshold }

    /// The width of a preview to its height: four to three with a caption, else square.
    var previewAspectRatio: CGFloat { showsCaptions ? 4 / 3 : 1 }

    /// The space between cells, and around them.
    var spacing: CGFloat { width < Self.closeSpacingThreshold ? 8 : 12 }

    /// The next size up that is a whole number of steps, as Command-Plus makes it.
    var larger: HistoryItemSize { HistoryItemSize(((width / Self.step).rounded(.down) + 1) * Self.step) }

    /// The next size down that is a whole number of steps, as Command-Minus makes it.
    var smaller: HistoryItemSize { HistoryItemSize(((width / Self.step).rounded(.up) - 1) * Self.step) }

    var isLargest: Bool { width >= Self.range.upperBound }
    var isSmallest: Bool { width <= Self.range.lowerBound }
}

/// A column of the list: one thing said of every item, which the list can sort by.
enum HistoryColumn: String, CaseIterable, Hashable, Sendable {
    case title, price, reaction, kind, site, application, date, size

    var title: String {
        switch self {
        case .title: String(localized: "Name", bundle: .module)
        case .price: String(localized: "Price", bundle: .module)
        case .reaction: String(localized: "Reaction", bundle: .module)
        case .kind: String(localized: "Kind", bundle: .module)
        case .site: String(localized: "Site", bundle: .module)
        case .application: String(localized: "Application", bundle: .module)
        case .date: String(localized: "Saved", bundle: .module)
        case .size: String(localized: "Size", bundle: .module)
        }
    }

    /// The column's width in points. The name's is the least it is given: it takes
    /// whatever the others leave.
    var width: CGFloat {
        switch self {
        case .title: 150
        case .price: 84
        case .reaction: 96
        case .kind: 60
        case .site: 130
        case .application: 110
        case .date: 135
        case .size: 70
        }
    }

    /// Whether the first click on the column's heading sorts downwards: the newest and
    /// the largest are what a person looks for first, as the first of an alphabet is.
    var sortsDescendingFirst: Bool { self == .date || self == .size }

    /// The space between columns, and at either end of a row.
    static let spacing: CGFloat = 12

    /// The columns a list of the given width shows, in the order shown. A column is
    /// left out when it does not fit, the least needed first: the application, then
    /// the size, the kind, the site, the reaction, the date. The name is always shown.
    /// When `showsPrice` is true (e.g., viewing products or sorting by price), the
    /// price column is included right after the name.
    static func columns(fitting width: CGFloat, showsPrice: Bool = false) -> [HistoryColumn] {
        let byNeed: [HistoryColumn] = showsPrice
            ? [.title, .price, .date, .reaction, .site, .kind, .size, .application]
            : [.title, .date, .reaction, .site, .kind, .size, .application]
        var shown: Set<HistoryColumn> = []
        var used = spacing
        for column in byNeed {
            // A narrower column further down is not put in the place of one left out.
            guard shown.isEmpty || used + column.width + spacing <= width else { break }
            shown.insert(column)
            used += column.width + spacing
        }
        return allCases.filter(shown.contains)
    }
}

/// The order of the list: the column it is sorted by, and which way.
struct HistorySort: Equatable, Sendable {
    var column: HistoryColumn
    var isAscending: Bool

    /// The order the history has when nothing else was chosen, which is the grid's.
    static let newestFirst = HistorySort(column: .date, isAscending: false)

    /// The order after a click on a column's heading: the other way for the column
    /// sorted by already, and for another column the way it sorts first.
    func choosing(_ chosen: HistoryColumn) -> HistorySort {
        chosen == column
            ? HistorySort(column: column, isAscending: !isAscending)
            : HistorySort(column: chosen, isAscending: !chosen.sortsDescendingFirst)
    }
}
