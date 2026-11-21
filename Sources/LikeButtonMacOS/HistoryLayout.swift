import Foundation
import LikeButtonCore

/// How the history lays its items out: cells with large thumbnails under headings, or
/// one line each under columns that sort.
enum HistoryLayout: String, CaseIterable, Hashable, Sendable {
    case grid, list

    var title: String {
        switch self {
        case .grid: "Grid"
        case .list: "List"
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

/// A column of the list: one thing said of every item, which the list can sort by.
enum HistoryColumn: String, CaseIterable, Hashable, Sendable {
    case title, reaction, kind, site, application, date, size

    var title: String {
        switch self {
        case .title: "Name"
        case .reaction: "Reaction"
        case .kind: "Kind"
        case .site: "Site"
        case .application: "Application"
        case .date: "Saved"
        case .size: "Size"
        }
    }

    /// The column's width in points. The name's is the least it is given: it takes
    /// whatever the others leave.
    var width: CGFloat {
        switch self {
        case .title: 150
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
    static func columns(fitting width: CGFloat) -> [HistoryColumn] {
        let byNeed: [HistoryColumn] = [.title, .date, .reaction, .site, .kind, .size, .application]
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
