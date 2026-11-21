import AppKit
import LikeButtonCore

/// The person's settings, kept in user defaults.
struct Preferences {
    static let clickActionKey = "ClickAction"
    static let buttonOriginKey = "ButtonOrigin"
    static let symbolStyleKey = "SymbolStyle"
    static let historyGroupingKey = "HistoryGrouping"
    static let historyLayoutKey = "HistoryLayout"
    static let historySortColumnKey = "HistorySortColumn"
    static let historySortAscendingKey = "HistorySortAscending"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Opening the history unless the person chose otherwise: a click that writes to
    /// the history is too easy to make by accident to be the default.
    var clickAction: ClickAction {
        get { defaults.string(forKey: Self.clickActionKey).flatMap(ClickAction.init(rawValue:)) ?? .showHistory }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.clickActionKey) }
    }

    /// Whether reactions are drawn as their emoji or as their icons. The native
    /// messaging host, the same executable, reads the same setting.
    var symbolStyle: SymbolStyle {
        get { defaults.string(forKey: Self.symbolStyleKey).flatMap(SymbolStyle.init(rawValue:)) ?? .emoji }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.symbolStyleKey) }
    }

    /// What the history gathers its items by: the day they were saved, unless the
    /// person chose otherwise.
    var historyGrouping: HistoryGrouping {
        get { defaults.string(forKey: Self.historyGroupingKey).flatMap(HistoryGrouping.init(rawValue:)) ?? .day }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.historyGroupingKey) }
    }

    /// How the history lays its items out: as a grid, unless the person chose otherwise.
    var historyLayout: HistoryLayout {
        get { defaults.string(forKey: Self.historyLayoutKey).flatMap(HistoryLayout.init(rawValue:)) ?? .grid }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.historyLayoutKey) }
    }

    /// The order of the history's list: newest first, unless the person chose otherwise.
    var historySort: HistorySort {
        get {
            guard let column = defaults.string(forKey: Self.historySortColumnKey).flatMap(HistoryColumn.init(rawValue:)),
                  defaults.object(forKey: Self.historySortAscendingKey) is Bool
            else { return .newestFirst }
            return HistorySort(column: column, isAscending: defaults.bool(forKey: Self.historySortAscendingKey))
        }
        nonmutating set {
            defaults.set(newValue.column.rawValue, forKey: Self.historySortColumnKey)
            defaults.set(newValue.isAscending, forKey: Self.historySortAscendingKey)
        }
    }

    /// Where the person last left the button, in screen coordinates, or nil when it was
    /// never moved. Stored as two numbers; anything else reads as nil, never as a point.
    var buttonOrigin: NSPoint? {
        get {
            guard let numbers = defaults.array(forKey: Self.buttonOriginKey) as? [Double],
                  numbers.count == 2, numbers.allSatisfy(\.isFinite)
            else { return nil }
            return NSPoint(x: numbers[0], y: numbers[1])
        }
        nonmutating set {
            guard let newValue else {
                defaults.removeObject(forKey: Self.buttonOriginKey)
                return
            }
            defaults.set([Double(newValue.x), Double(newValue.y)], forKey: Self.buttonOriginKey)
        }
    }
}
