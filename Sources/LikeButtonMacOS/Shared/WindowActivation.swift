// SPDX-License-Identifier: GPL-3.0-only

import AppKit

extension NSApplication {
    /// Makes this application the active one, in front of whatever application is.
    ///
    /// Since macOS 14 `activate()` is only a request, which the system refuses while
    /// another application is in front. This application has no Dock icon, and what it
    /// shows is asked for from the floating button, which never takes the focus, or from
    /// the menu bar item: refused, a window came up behind the application in front,
    /// without the keyboard. Activating regardless of other applications is still
    /// honoured, though deprecated since macOS 14.
    public func activateRegardless() {
        (self as any ActivationRegardlessOfOtherApplications).activate(ignoringOtherApps: true)
    }
}

/// The deprecated `activate(ignoringOtherApps:)`, named through a protocol so that its
/// one deliberate use in `activateRegardless()` raises no warning in every build.
@MainActor
private protocol ActivationRegardlessOfOtherApplications {
    func activate(ignoringOtherApps: Bool)
}

extension NSApplication: ActivationRegardlessOfOtherApplications {}

extension NSWindow {
    /// Shows the window in front of every application's and gives it the keyboard.
    public func bringToFront() {
        NSApplication.shared.activateRegardless()
        makeKeyAndOrderFront(nil)
        // Should activation be refused all the same, the window is still in front, if
        // not yet given the keyboard.
        orderFrontRegardless()
    }
}
