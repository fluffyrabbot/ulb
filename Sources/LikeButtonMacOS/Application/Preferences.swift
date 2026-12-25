// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import Observation

/// The person's macOS UI preferences, kept in user defaults.
///
/// Settings shared with the native messaging host live in `HostSettingsStore` (`settings.json`).
struct Preferences: Observable {
    // Copies handed to the menu, setup and History share the registrar. The
    // existing defaults key remains the single source of button visibility.
    private let observation = ObservationRegistrar()

    static let clickActionKey = "ClickAction"
    static let buttonOriginKey = "ButtonOrigin"
    static let buttonOrientationKey = "ButtonOrientation"
    static let historyGroupingKey = "HistoryGrouping"
    static let historyLayoutKey = "HistoryLayout"
    static let historyItemSizeKey = "HistoryItemSize"
    static let historySortColumnKey = "HistorySortColumn"
    static let historySortAscendingKey = "HistorySortAscending"
    static let historySearchRankingKey = "HistorySearchRanking"
    static let hasAnsweredRecordingNoticeKey = "HasAnsweredRecordingNotice"
    static let hasShownGettingStartedKey = "HasShownGettingStarted"
    static let isButtonVisibleKey = "IsButtonVisible"
    static let lastAppliedProfileIDKey = "LastAppliedProfileID"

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

    /// Whether the button opens in a row or in a column: in a row, unless the person
    /// chose otherwise.
    var buttonOrientation: Orientation {
        get { defaults.string(forKey: Self.buttonOrientationKey).flatMap(Orientation.init(rawValue:)) ?? .horizontal }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.buttonOrientationKey) }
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

    /// How large the history's grid draws its items: the standard size, unless the
    /// person chose another. Stored as a number of points; anything else reads as the
    /// standard size, and a number out of range as the nearest size there is.
    var historyItemSize: HistoryItemSize {
        get { (defaults.object(forKey: Self.historyItemSizeKey) as? Double).map { HistoryItemSize(CGFloat($0)) } ?? .standard }
        nonmutating set { defaults.set(Double(newValue.width), forKey: Self.historyItemSizeKey) }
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

    /// How search matches are ordered in History: newest first unless the person chose Best Matches.
    var historySearchRanking: QueryRanking {
        get { defaults.string(forKey: Self.historySearchRankingKey).flatMap(QueryRanking.init(rawValue:)) ?? .newestFirst }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.historySearchRankingKey) }
    }

    /// Whether the person has answered the notice that says reactions given on sites
    /// are recorded, or has used the switch it speaks of. Until then the Site Recording pane
    /// shows the notice.
    var hasAnsweredRecordingNotice: Bool {
        get { defaults.bool(forKey: Self.hasAnsweredRecordingNoticeKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.hasAnsweredRecordingNoticeKey) }
    }

    /// Whether the Getting Started window has been shown, as it is at the first launch.
    var hasShownGettingStarted: Bool {
        get { defaults.bool(forKey: Self.hasShownGettingStartedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.hasShownGettingStartedKey) }
    }

    /// Whether the floating reaction button is shown on launch and across launches.
    var isButtonVisible: Bool {
        get {
            observation.access(self, keyPath: \.isButtonVisible)
            return defaults.object(forKey: Self.isButtonVisibleKey) as? Bool ?? true
        }
        nonmutating set {
            guard isButtonVisible != newValue else { return }
            observation.withMutation(of: self, keyPath: \.isButtonVisible) {
                defaults.set(newValue, forKey: Self.isButtonVisibleKey)
            }
        }
    }

    /// The last archival profile applied in Getting Started, kept only as a highlight hint.
    var lastAppliedProfileID: String? {
        get { defaults.string(forKey: Self.lastAppliedProfileIDKey) }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastAppliedProfileIDKey)
            } else {
                defaults.removeObject(forKey: Self.lastAppliedProfileIDKey)
            }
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
