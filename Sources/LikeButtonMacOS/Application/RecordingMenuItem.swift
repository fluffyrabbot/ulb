// SPDX-License-Identifier: GPL-3.0-only

import AppKit

/// The menu bar menu's switch over every record of a reaction given on a site: the
/// way out of what is recorded unless turned off, a step from anywhere. It is the
/// same switch as the one at the head of the Site Recording pane of Settings, and is called
/// the same.
@MainActor
final class RecordingMenuItem: NSMenuItem {
    private let recording: RecordingController

    init(recording: RecordingController) {
        self.recording = recording
        super.init(title: BrowserSettingsView.recordingTitle, action: #selector(toggleRecording), keyEquivalent: "")
        target = self
        showSetting()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("A recording menu item is made in code.")
    }

    /// Marks the item as the setting stands, which the browser's switch or the
    /// Settings window may have changed since the menu was last opened.
    func showSetting() {
        state = recording.isRecording ? .on : .off
    }

    @objc private func toggleRecording() {
        recording.isRecording.toggle()
        showSetting()
        if let error = recording.recordingError {
            let alert = NSAlert()
            alert.messageText = error
            alert.runModal()
        }
    }
}
