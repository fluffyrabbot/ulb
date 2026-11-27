// SPDX-License-Identifier: GPL-3.0-only

import AppKit

extension NSPanel {
    /// Configures a non-activating borderless floating overlay joined to all Spaces and
    /// staying visible beside full-screen windows.
    ///
    /// Whether the panel takes the pointer is left as it was. A clear window that was
    /// never told lets a click through wherever it draws nothing, and one told either
    /// way no longer does: the button is as large as it is when open and draws one
    /// cell while closed, so it must not be told.
    func configureFloatingOverlay() {
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
    }
}
