// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonApplicationInterface
import Observation
import PermissionGuide

/// A permission a private build asks for, as Getting Started shows it: where it stands,
/// the asking, and the guide to its list in System Settings once it is refused.
@MainActor
@Observable
final class SettingsPermissionController {
    let permission: SettingsPermission
    /// Where the permission stood when last read.
    private(set) var standing: SettingsPermission.Standing
    /// Whether macOS's prompt for the permission is up.
    private(set) var isRequesting = false
    @ObservationIgnored private let features: ProFeatures
    @ObservationIgnored private let guide: any SettingsGuide

    /// - Parameter guide: leads to the permission's list; nil for `PermissionGuide`.
    init(permission: SettingsPermission, features: ProFeatures, guide: (any SettingsGuide)? = nil) {
        self.permission = permission
        self.features = features
        self.guide = guide ?? PermissionGuide(list: permission.list) { permission.standing() == .granted }
        standing = permission.standing()
    }

    /// Whether Getting Started offers the permission now. Read in a view, it is read
    /// again when the license changes.
    var isOffered: Bool {
        features.allows { permission.isOffered() }
    }

    /// What to do in System Settings while the permission is refused.
    var instruction: String { guide.instruction }

    /// Reads where the permission stands again, as when the application comes back to the
    /// front.
    func refresh() {
        standing = permission.standing()
    }

    /// Asks macOS for the permission, while it has never been asked for.
    func request() async {
        guard standing == .unrequested, !isRequesting else { return }
        isRequesting = true
        await permission.request()
        isRequesting = false
        refresh()
    }

    /// Opens System Settings at the permission's list, with the guide beside it.
    func openSystemSettings() {
        guide.show { [weak self] in self?.refresh() }
    }
}
