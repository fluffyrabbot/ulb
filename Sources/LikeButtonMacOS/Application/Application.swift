import AppKit
import Carbon.HIToolbox
import LikeButtonCore
import LikeButtonHost
import OSLog

/// Starts the menu bar application, the native messaging host when a browser started
/// the executable, or a command that reads the store (see `StoreCommand`). Does not return.
@MainActor
public func runApplication(makeUpdateDriver: (() -> (any UpdateDriver)?)? = nil) -> Never {
    let settings = HostSettingsStore.resolved()
    if NativeMessagingHost.isHostInvocation(arguments: CommandLine.arguments) {
        // Host mode: no application object, and standard output carries only replies.
        let host = NativeMessagingHost.live(settings: settings)
        Task.detached {
            exit(await host.run(input: .standardInput, output: .standardOutput))
        }
        dispatchMain()
    }
    if StoreCommand.isNamed(in: CommandLine.arguments) {
        // A command for another program: no application object, and standard output
        // carries only what the command writes.
        let executableName = URL(fileURLWithPath: CommandLine.arguments.first ?? "Universal Like Button").lastPathComponent
        exit(StoreCommand.run(arguments: CommandLine.arguments, programName: executableName) {
            let location = StoreLocationSetting(settings: settings).resolve()
            if case .missing(let directory) = location { return (directory, true) }
            return (location.directory, false)
        })
    }
    let application = NSApplication.shared
    // A folder the person chose for the store that is not there is asked about first:
    // nothing is made in its place.
    let setting = StoreLocationSetting(settings: settings)
    let storeDirectory: URL
    switch setting.resolve() {
    case .found(let directory):
        storeDirectory = directory
    case .missing(let missing):
        guard let directory = StoreFolderPanel.directoryForMissingStore(missing, setting: setting) else { exit(0) }
        storeDirectory = directory
    }
    let controller = ApplicationController(storeDirectory: storeDirectory, settings: settings, updateDriver: makeUpdateDriver?())
    application.delegate = controller
    application.setActivationPolicy(.accessory)
    application.run()
    exit(0)
}

@MainActor
final class ApplicationController: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "app")

    private let parts: ApplicationParts
    private let windows: ApplicationWindows
    private var menuBarItem: MenuBarItem?
    private var hostAnnouncements: HostAnnouncements?
    private var clipboardHotkey: GlobalHotkey?
    private var shortcutMonitor: Any?

    init(storeDirectory: URL, settings: HostSettingsStore = .resolved(), updateDriver: (any UpdateDriver)? = nil) {
        parts = ApplicationParts(storeDirectory: storeDirectory, settings: settings, updateDriver: updateDriver)
        windows = ApplicationWindows(parts: parts)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        parts.refreshStaleRegistration()

        let menuBarItem = MenuBarItem(parts: parts, windows: windows)
        self.menuBarItem = menuBarItem
        windows.installPanel(contextMenu: menuBarItem.menu)
        windows.showGettingStartedAtFirstLaunch()

        parts.updateController.startIfConfigured()
        menuBarItem.updateToolTip()
        parts.catalog.observe { [weak menuBarItem] in
            menuBarItem?.fillClipboardMenu()
        }

        hostAnnouncements = HostAnnouncements(parts: parts)

        // Control-Option-Command-L saves the clipboard under the first reaction.
        clipboardHotkey = GlobalHotkey(keyCode: kVK_ANSI_L, modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            guard let self, let reaction = self.parts.catalog.reactions.first else { return }
            self.windows.saveClipboardAndShowOutcome(under: reaction)
        }
        // The settings say so where they name the keys (see `ApplicationWindows.showSettings(at:)`).
        if clipboardHotkey == nil {
            windows.isClipboardShortcutAvailable = false
            Self.logger.error("The system refused the keys that save the clipboard.")
        }

        // The application has no main menu to carry these keys to its windows.
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let shortcut = ApplicationShortcut(event) else { return event }
            // Events are handed out on the main thread.
            let isPerformed = MainActor.assumeIsolated { self?.perform(shortcut) ?? false }
            return isPerformed ? nil : event
        }
    }

    /// Opens the settings at the reactions, as the history's sidebar asks via the responder chain.
    @objc func showReactions() {
        windows.showReactions()
    }

    /// An address of the application was opened, by a link on the web page or
    /// anywhere else. The only kind answered offers a set of reactions: the choosing
    /// opens with it chosen, and the store is given nothing until the person says so
    /// there, since any page may hold such a link.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let set = ReactionPicker.setOffered(by: urls) else { return }
        windows.showReactionPicker(offering: set)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        hostAnnouncements?.stop()
        hostAnnouncements = nil
        if let shortcutMonitor {
            NSEvent.removeMonitor(shortcutMonitor)
            self.shortcutMonitor = nil
        }
        clipboardHotkey?.unregister()
        clipboardHotkey = nil
        parts.stop()
    }

    /// Carries out a shortcut; false when there is nothing for it to act on, which
    /// leaves the key to whatever else answers it.
    private func perform(_ shortcut: ApplicationShortcut) -> Bool {
        switch shortcut {
        case .showSettings:
            windows.showSettings()
            return true
        case .closeWindow:
            guard let window = NSApplication.shared.keyWindow, window.styleMask.contains(.closable) else { return false }
            window.performClose(nil)
            return true
        case .edit(let edit):
            return NSApplication.shared.keyWindow?.perform(edit) ?? false
        }
    }
}
