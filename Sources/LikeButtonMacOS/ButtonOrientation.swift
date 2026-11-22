import Foundation
import Observation

/// The line the button's cells lie along when it opens: a row or a column.
enum ButtonOrientation: String, CaseIterable {
    case horizontal
    case vertical

    /// The orientation's name in the settings, completing "The button opens".
    var title: String {
        switch self {
        case .horizontal: "In a Row"
        case .vertical: "In a Column"
        }
    }
}

/// The way the cells after the first lie from it once the button opens. Each
/// orientation has a usual direction, the way text reads, and its opposite, which the
/// panel takes where the screen has no room the usual way.
enum OpeningDirection: CaseIterable {
    case rightward
    case leftward
    case downward
    case upward

    var orientation: ButtonOrientation {
        switch self {
        case .rightward, .leftward: .horizontal
        case .downward, .upward: .vertical
        }
    }

    /// The usual direction of an orientation.
    static func usual(for orientation: ButtonOrientation) -> OpeningDirection {
        switch orientation {
        case .horizontal: .rightward
        case .vertical: .downward
        }
    }

    /// The direction opposite the usual one of an orientation.
    static func opposite(for orientation: ButtonOrientation) -> OpeningDirection {
        switch orientation {
        case .horizontal: .leftward
        case .vertical: .upward
        }
    }
}

/// Where the person chooses how the button opens; it tells the button when they do.
@MainActor
@Observable
final class ButtonOrientationController {
    let preferences: Preferences

    /// Told the orientation chosen, when the person chooses it here.
    @ObservationIgnored var orientationDidChange: (ButtonOrientation) -> Void = { _ in }

    /// How the button opens. It is kept in the preferences and read from them, so
    /// nothing here can disagree with them.
    var orientation: ButtonOrientation {
        get {
            access(keyPath: \.orientation)
            return preferences.buttonOrientation
        }
        set {
            guard newValue != preferences.buttonOrientation else { return }
            withMutation(keyPath: \.orientation) { preferences.buttonOrientation = newValue }
            orientationDidChange(newValue)
        }
    }

    init(preferences: Preferences) {
        self.preferences = preferences
    }
}
