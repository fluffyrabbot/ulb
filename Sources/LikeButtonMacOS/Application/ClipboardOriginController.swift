// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation

/// Notes where the clipboard's contents came from, while the person has that turned
/// on, so that a clipboard saved later says where it was copied.
///
/// Only the clipboard's change count is looked at: what is on the clipboard is never
/// read here. A change is noted when focus moves between applications or when a copy
/// or save occurs, with the application that was in front and the page reported by the
/// browser extension (see `ClipboardOriginNote`). The note is kept in memory alone and
/// cleared when noting is turned off.
@MainActor
@Observable
final class ClipboardOriginController {
    /// The type the system puts on a clipboard that came from another of the person's
    /// devices: no application on this Mac made that copy.
    static let fromAnotherDeviceType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")

    @ObservationIgnored let settings: HostSettingsStore
    private let notingSetting: ObservableSetting<Bool>
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let frontmostApplication: () -> SourceApplication?
    @ObservationIgnored private let now: () -> Date
    /// The note, while noting is on.
    @ObservationIgnored private var note: ClipboardOriginNote?
    /// The application in front as last heard, which a change seen now was made in.
    @ObservationIgnored private var applicationInFront: SourceApplication?
    @ObservationIgnored private nonisolated(unsafe) var activationObserver: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - settings: the unified host settings store keeping `notesClipboardOrigin`.
    ///   - pasteboard: the clipboard whose origin is noted.
    ///   - frontmostApplication: the application in front now, other than this one.
    ///   - now: the time, as a change is dated.
    init(
        settings: HostSettingsStore = .resolved(),
        pasteboard: NSPasteboard = .general,
        frontmostApplication: @escaping () -> SourceApplication? = { ClipboardOriginController.application(NSWorkspace.shared.frontmostApplication) },
        now: @escaping () -> Date = Date.init
    ) {
        self.settings = settings
        self.pasteboard = pasteboard
        self.frontmostApplication = frontmostApplication
        self.now = now
        self.notingSetting = ObservableSetting.hostSetting(settings, keyPath: \.notesClipboardOrigin)
        self.notingSetting.onChange = { [weak self] _ in
            self?.applySetting()
        }
        applySetting()
    }

    /// Whether the origin of the clipboard is noted: off until the person turns it on.
    var isNoting: Bool {
        get { notingSetting.value }
        // The setting says when it changed, and noting begins or ends then.
        set { notingSetting.value = newValue }
    }

    /// Reads the settings again, after the native messaging host set them, and
    /// begins or ends noting as they now say.
    func settingDidChangeElsewhere() {
        notingSetting.refresh()
        applySetting()
    }

    /// Where the contents of a clipboard came from, or nil when that was not noted:
    /// noting is off, they were copied before it was on, or the clipboard is another.
    func origin(of pasteboard: NSPasteboard) -> ClipboardOrigin? {
        guard pasteboard.name == self.pasteboard.name else { return nil }
        lookAtClipboard()
        return note?.origin(ofChangeCount: pasteboard.changeCount)
    }

    /// Takes a copy a browser reported for the clipboard's present contents, if it is
    /// of them.
    func notePageCopy(_ copy: PageCopy) {
        lookAtClipboard()
        note?.notePageCopy(copy)
    }

    /// Notes a change to the clipboard, if there was one since it was last looked at,
    /// with the application that was in front.
    func lookAtClipboard() {
        guard let noted = note, pasteboard.changeCount != noted.changeCount else { return }
        let isFromAnotherDevice = pasteboard.types?.contains(Self.fromAnotherDeviceType) ?? false
        note?.noteChange(
            to: pasteboard.changeCount, application: isFromAnotherDevice ? nil : applicationInFront, date: now()
        )
    }

    /// Another application came to the front: a change not yet seen was made in the
    /// one in front until now.
    func applicationDidActivate(_ application: SourceApplication?) {
        lookAtClipboard()
        applicationInFront = application
    }

    /// A running application as an origin names it, or nil for this application: what
    /// is copied in its own windows was not copied from elsewhere.
    static func application(_ application: NSRunningApplication?) -> SourceApplication? {
        guard let application, application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return SourceApplication(identifier: application.bundleIdentifier, name: application.localizedName)
    }

    /// Stops noting and tears down workspace observers.
    func stop() {
        note = nil
        teardownObservers()
    }

    deinit {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    private func teardownObservers() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    /// Begins or ends noting, as the setting says.
    private func applySetting() {
        let isWanted = settings.read().notesClipboardOrigin
        guard isWanted != (note != nil) else { return }
        guard isWanted else {
            note = nil
            teardownObservers()
            return
        }
        note = ClipboardOriginNote(changeCount: pasteboard.changeCount)
        applicationInFront = frontmostApplication()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.applicationDidActivate(Self.application(activated))
            }
        }
    }
}
