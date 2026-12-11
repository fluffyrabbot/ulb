// SPDX-License-Identifier: GPL-3.0-only

import PermissionGuide

/// Leads the person to a list in System Settings, beside System Settings itself:
/// `PermissionGuide`, or a stand-in where a test must not open System Settings.
@MainActor
protocol SettingsGuide: AnyObject {
    /// What to do in System Settings, for the application's own windows.
    var instruction: String { get }
    /// Opens System Settings at the list with the guide beside it. `onGrant` is called
    /// once the permission is found granted while the guide shows.
    func show(onGrant: @escaping () -> Void)
}

extension PermissionGuide: SettingsGuide {
    func show(onGrant: @escaping () -> Void) {
        self.onGrant = onGrant
        show()
    }
}
