import AppKit
import LikeButtonCore
import LikeButtonHost

/// The person's settings, kept in user defaults.
struct Preferences {
    static let clickActionKey = "ClickAction"
    static let buttonOriginKey = "ButtonOrigin"
    static let buttonOrientationKey = "ButtonOrientation"
    static let reactionBarOrientationKey = "ReactionBarOrientation"
    static let symbolStyleKey = "SymbolStyle"
    static let historyGroupingKey = "HistoryGrouping"
    static let historyLayoutKey = "HistoryLayout"
    static let historyItemSizeKey = "HistoryItemSize"
    static let historySortColumnKey = "HistorySortColumn"
    static let historySortAscendingKey = "HistorySortAscending"
    static let recordsExternalReactionsKey = "RecordsExternalReactions"
    static let excludedExternalReactionsKey = "ExcludedExternalReactions"
    static let countsPostsSeenKey = "CountsPostsSeen"
    static let hasAnsweredRecordingNoticeKey = "HasAnsweredRecordingNotice"
    static let notesClipboardOriginKey = "NotesClipboardOrigin"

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

    /// Whether the reaction bar in the browser is laid out in a row or a column: in a
    /// row, unless the person chose otherwise. The native messaging host, the same
    /// executable, reads the same setting, and sets it when the choice in the browser asks.
    var reactionBarOrientation: Orientation {
        get { defaults.string(forKey: Self.reactionBarOrientationKey).flatMap(Orientation.init(rawValue:)) ?? .horizontal }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.reactionBarOrientationKey) }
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

    /// What the person has chosen of the record of external reactions: everything is
    /// recorded, and the posts seen are not counted, until they choose otherwise. The native messaging host, the same
    /// executable, reads the same setting, and sets it when a switch in the browser asks.
    var recordingChoice: RecordingChoice {
        get {
            RecordingChoice(
                isRecording: defaults.object(forKey: Self.recordsExternalReactionsKey) as? Bool ?? true,
                excludedIdentifiers: defaults.stringArray(forKey: Self.excludedExternalReactionsKey) ?? [],
                countsPostsSeen: defaults.bool(forKey: Self.countsPostsSeenKey)
            )
        }
        nonmutating set {
            defaults.set(newValue.isRecording, forKey: Self.recordsExternalReactionsKey)
            defaults.set(newValue.excludedIdentifiers, forKey: Self.excludedExternalReactionsKey)
            defaults.set(newValue.countsPostsSeen, forKey: Self.countsPostsSeenKey)
        }
    }

    /// Whether the person has answered the notice that says reactions given on sites
    /// are recorded, or has used the switch it speaks of. Until then the Browser pane
    /// shows the notice.
    var hasAnsweredRecordingNotice: Bool {
        get { defaults.bool(forKey: Self.hasAnsweredRecordingNoticeKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.hasAnsweredRecordingNoticeKey) }
    }

    /// Whether the application notes where the clipboard's contents came from, so that
    /// a clipboard saved later says where it was copied: off until the person turns it
    /// on. The native messaging host, the same executable, reads the same setting, and
    /// sets it when the switch in the browser asks.
    var notesClipboardOrigin: Bool {
        get { defaults.bool(forKey: Self.notesClipboardOriginKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.notesClipboardOriginKey) }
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
