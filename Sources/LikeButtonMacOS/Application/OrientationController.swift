// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import Observation

extension Orientation {
    /// The orientation's name in the settings, completing "The button opens" or the
    /// pointer capture bar's layout picker.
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

    var orientation: Orientation {
        switch self {
        case .rightward, .leftward: .horizontal
        case .downward, .upward: .vertical
        }
    }

    /// The usual direction of an orientation.
    static func usual(for orientation: Orientation) -> OpeningDirection {
        switch orientation {
        case .horizontal: .rightward
        case .vertical: .downward
        }
    }

    /// The direction opposite the usual one of an orientation.
    static func opposite(for orientation: Orientation) -> OpeningDirection {
        switch orientation {
        case .horizontal: .leftward
        case .vertical: .upward
        }
    }
}

/// Where the person chooses an orientation kept in the preferences: the button's or the
/// reaction bar's. It tells whoever lays the cells out when they choose it here.
@MainActor
@Observable
final class OrientationController {
    private let setting: ObservableSetting<Orientation>

    /// Told the orientation chosen, when the person chooses it here.
    var orientationDidChange: (Orientation) -> Void {
        get { setting.onChange }
        set { setting.onChange = newValue }
    }

    /// The orientation. It is kept in the preferences and read from them, so nothing
    /// here can disagree with them.
    var orientation: Orientation {
        get { setting.value }
        set { setting.value = newValue }
    }

    init(read: @escaping () -> Orientation, write: @escaping (Orientation) -> Void) {
        self.setting = ObservableSetting(read: read, write: write)
    }

    init(setting: ObservableSetting<Orientation>) {
        self.setting = setting
    }

    /// The orientation of the button on the desktop.
    static func button(_ preferences: Preferences) -> OrientationController {
        OrientationController(read: { preferences.buttonOrientation }, write: { preferences.buttonOrientation = $0 })
    }
}
