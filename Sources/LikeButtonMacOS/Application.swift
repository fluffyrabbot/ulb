import AppKit
import Carbon.HIToolbox
import LikeButtonCore
import LikeButtonHost
import OSLog
import SwiftUI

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
        exit(StoreCommand.run(arguments: CommandLine.arguments) {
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
final class ApplicationController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let settings: HostSettingsStore
    private let catalog: ReactionCatalog
    private let captureController: CaptureController
    private let history: History
    private let preferences = Preferences()
    private let clickController: ClickController
    private let buttonOrientation: OrientationController
    private let reactionBarOrientation: OrientationController
    private let recordingController: RecordingController
    private let clipboardOrigin: ClipboardOriginController
    private let loginItemController = LoginItemController()
    private let updateController: UpdateController
    private let storeLocation: StoreLocationController
    private let browserConnection: BrowserConnection

    private var panel: ReactionPanel?
    private var statusItem: NSStatusItem?
    private var historyWindow: NSWindow?
    private var settingsWindow: SettingsWindow?
    private var gettingStartedWindow: GettingStartedWindow?
    private var reactionPickerWindow: ReactionPickerWindow?
    private let clipboardMenu = NSMenu()
    private var buttonVisibilityItem: NSMenuItem?
    private var recordingItem: RecordingMenuItem?
    private var checkForUpdatesItem: NSMenuItem?
    private var clipboardHotkey: GlobalHotkey?
    private var isTellingOfFailedSave = false
    private var shortcutMonitor: Any?
    private var distributedObservers: [any NSObjectProtocol] = []

    /// Reloads the history whenever anything under the store's folder changes.
    private var storeWatcher: StoreWatcher?
    private var storeCoordinator: StoreCoordinator?

    init(storeDirectory: URL, settings: HostSettingsStore = .resolved(), updateDriver: (any UpdateDriver)? = nil) {
        self.settings = settings
        let store = ItemStore(rootDirectory: storeDirectory)
        Self.prepare(store)
        catalog = ReactionCatalog(store: store, settings: settings)
        let folderSnapshot = StoreSnapshot(
            reactions: catalog.reactions + catalog.externalReactions,
            groups: catalog.groups,
            items: []
        )
        captureController = CaptureController(store: store)
        history = History(store: store, catalog: catalog, preferences: preferences, snapshot: folderSnapshot)
        clickController = ClickController(preferences: preferences, captureController: captureController)
        buttonOrientation = OrientationController.button(preferences)
        reactionBarOrientation = OrientationController.reactionBar(settings)
        recordingController = RecordingController(settings: settings, preferences: preferences)
        clipboardOrigin = ClipboardOriginController(settings: settings)
        updateController = UpdateController(driver: updateDriver)
        storeLocation = StoreLocationController(directory: storeDirectory, setting: StoreLocationSetting(settings: settings))
        browserConnection = BrowserConnection(settings: settings, register: Self.registerWithBrowsers)
        super.init()
        storeCoordinator = StoreCoordinator(store: store) { [weak self] result in
            guard let self else { return }
            self.catalog.apply(result.snapshot)
            self.history.apply(result.snapshot, index: result.index)
            for identifier in result.confirmedReactionIDs {
                // An external reaction has no place on the button to confirm it at.
                if let reaction = self.catalog.reactions.first(where: { $0.id == identifier }) {
                    self.panel?.dropView.showConfirmation(for: reaction)
                }
            }
        }
        updateController.onReminderChange = { [weak self] in
            self?.updateStatusItemToolTip()
        }
        captureController.itemsDidChange = { [weak self] in
            self?.requestStoreReload(preparing: false)
        }
        captureController.saveDidSucceed = { [weak self] reaction in
            self?.panel?.dropView.showConfirmation(for: reaction)
        }
        captureController.saveDidFail = { [weak self] failure in
            self?.tell(of: failure)
        }
        captureController.clipboardOrigin = { [clipboardOrigin] pasteboard in clipboardOrigin.origin(of: pasteboard) }
        storeWatcher = StoreWatcher(directory: store.rootDirectory) { [weak self] in
            self?.requestStoreReload(preparing: true)
        }
        requestStoreReload(preparing: false)
    }

    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "store")

    /// Makes the reactions' folders ready and clears what interrupted saves left behind.
    private static func prepare(_ store: ItemStore) {
        do {
            try store.prepareReactions()
        } catch {
            logger.error("The reaction folders could not be made: \(String(describing: error), privacy: .public)")
        }
        // A save takes seconds; an hour leaves any save still running alone.
        store.removeAbandonedStaging(olderThan: 60 * 60)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let executablePath = Bundle.main.executablePath {
            do {
                try BrowserIntegration.refreshStaleRegistration(executablePath: executablePath)
            } catch {
                Self.logger.error("Browser registration could not be refreshed: \(String(describing: error), privacy: .public)")
            }
        }

        let panel = ReactionPanel(reactions: catalog.buttonReactions, preferences: preferences)
        panel.dropView.face = { [catalog] reaction in catalog.face(of: reaction) }
        panel.dropView.dropHandler = { [captureController] pasteboard, reaction, application in
            guard captureController.canSave(contentsOf: pasteboard) else { return false }
            captureController.save(contentsOf: pasteboard, reaction: reaction, method: .drop, application: application)
            return true
        }
        clickController.showHistory = { [weak self] reaction in self?.showHistoryOfReaction(reaction) }
        clickController.showClipboardSaveOutcome = { [weak self] outcome, reaction in
            self?.show(outcome, for: reaction)
        }
        panel.dropView.clickHandler = { [clickController] reaction in clickController.click(on: reaction) }
        panel.orderFrontRegardless()
        self.panel = panel

        installStatusItem()
        if !preferences.hasShownGettingStarted {
            registerAtFirstLaunch()
            showGettingStarted()
            // A person whose store is as it was made is asked for their reactions
            // first, unless the application was opened with a set to offer, whose
            // window is then put before Getting Started again.
            if let window = reactionPickerWindow, window.isVisible {
                window.bringToFront()
            } else {
                chooseReactions(onlyIfStoreIsUntouched: true)
            }
            preferences.hasShownGettingStarted = true
        }
        updateController.startIfConfigured()
        updateStatusItemToolTip()
        panel.dropView.menu = statusItem?.menu
        // The button's tool tip says what a click on it does.
        panel.dropView.toolTip = clickController.clickAction.buttonToolTip
        clickController.clickActionDidChange = { [weak panel] action in panel?.dropView.toolTip = action.buttonToolTip }
        buttonOrientation.orientationDidChange = { [weak panel] orientation in panel?.orientation = orientation }
        catalog.observe { [weak self] in self?.reactionsDidChange() }

        // The native messaging host is another process; it announces what it stores.
        distributedObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NativeMessagingHost.itemsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] notification in
                guard let announcement = NativeMessagingHost.Announcement(userInfo: notification.userInfo) else { return }
                MainActor.assumeIsolated {
                    self?.itemsDidChangeElsewhere(announcement)
                }
            }
        )

        // And that a browser reached it, which says the extension is connected.
        let settingsPath = HostSettingsStore.comparablePath(of: settings.file)
        distributedObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NativeMessagingHost.browserDidConnectNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsPath else { return }
                MainActor.assumeIsolated {
                    self?.browserConnection.contactDidChangeElsewhere()
                }
            }
        )

        // So does it announce a setting it changed, as the switch in the browser has it do.
        distributedObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NativeMessagingHost.settingsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsPath else { return }
                MainActor.assumeIsolated {
                    self?.recordingController.settingsDidChangeElsewhere()
                    self?.reactionBarOrientation.orientationDidChangeElsewhere()
                    self?.clipboardOrigin.settingDidChangeElsewhere()
                }
            }
        )

        // And a copy made on a page, while the origin of the clipboard is noted.
        distributedObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NativeMessagingHost.pageCopyNotification, object: nil, queue: .main
            ) { [weak self] notification in
                guard let copy = PageCopy(userInfo: notification.userInfo) else { return }
                MainActor.assumeIsolated {
                    self?.clipboardOrigin.notePageCopy(copy)
                }
            }
        )

        // Control-Option-Command-L saves the clipboard under the first reaction.
        clipboardHotkey = GlobalHotkey(keyCode: kVK_ANSI_L, modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            guard let self, let reaction = self.catalog.reactions.first else { return }
            self.saveClipboardAndShowOutcome(under: reaction)
        }
        // The settings say so where they name the keys (see `showSettings(at:)`).
        if clipboardHotkey == nil {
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

    /// Carries out a shortcut; false when there is nothing for it to act on, which
    /// leaves the key to whatever else answers it.
    private func perform(_ shortcut: ApplicationShortcut) -> Bool {
        switch shortcut {
        case .showSettings:
            showSettings(at: nil)
            return true
        case .closeWindow:
            guard let window = NSApplication.shared.keyWindow, window.styleMask.contains(.closable) else { return false }
            window.performClose(nil)
            return true
        case .edit(let edit):
            return NSApplication.shared.keyWindow?.perform(edit) ?? false
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        for observer in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        distributedObservers.removeAll()
        if let shortcutMonitor {
            NSEvent.removeMonitor(shortcutMonitor)
            self.shortcutMonitor = nil
        }
        clipboardHotkey?.unregister()
        clipboardHotkey = nil
        clipboardOrigin.stop()
        storeWatcher?.stop()
        storeWatcher = nil
        let coordinator = storeCoordinator
        storeCoordinator = nil
        Task { await coordinator?.stop() }
    }

    private func requestStoreReload(preparing: Bool = false, confirming reactionIdentifier: ReactionID? = nil) {
        let coordinator = storeCoordinator
        Task {
            await coordinator?.requestReload(preparing: preparing, confirming: reactionIdentifier)
        }
    }

    private func itemsDidChangeElsewhere(_ announcement: NativeMessagingHost.Announcement) {
        guard announcement.storePath == NativeMessagingHost.storePath(of: history.store.rootDirectory) else { return }
        // The host may have made a reaction for what it stored, as for the first like on record.
        requestStoreReload(preparing: true, confirming: announcement.reactionIdentifier)
    }

    /// Saves the clipboard under a reaction, or beeps when the clipboard holds nothing
    /// to save. The reaction is marked on the button once the contents are stored (see
    /// `CaptureController.saveDidSucceed`). Clipboard contents already saved under the
    /// reaction are marked at once: they are in the history, which is what the mark says.
    private func saveClipboardAndShowOutcome(under reaction: Reaction) {
        show(captureController.saveClipboard(.general, under: reaction), for: reaction)
    }

    private func show(_ outcome: ClipboardSaveOutcome, for reaction: Reaction) {
        switch outcome {
        case .saved:
            // Marked when it is stored, and told of when it is not.
            break
        case .alreadySaved:
            panel?.dropView.showConfirmation(for: reaction)
        case .nothingToSave:
            NSSound.beep()
        }
    }

    /// Tells the person that a save stored less than it was given, and why.
    ///
    /// The alert is shown once whatever led here has returned: a drop is answered
    /// before it, so the application dragged from is not kept waiting on the alert.
    /// One alert stands at a time; a save that fails while it does is in the log.
    private func tell(of failure: SaveFailure) {
        guard !isTellingOfFailedSave else { return }
        isTellingOfFailedSave = true
        Task { [weak self] in
            defer { self?.isTellingOfFailedSave = false }
            NSApplication.shared.activateRegardless()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = failure.message
            alert.informativeText = failure.explanation
            alert.runModal()
        }
    }

    // MARK: Menu

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = MenuBarIcon.image() {
            item.button?.image = image
        } else {
            item.button?.title = "👍"
        }
        item.button?.toolTip = "Universal Like Button"

        // What is done often is in the menu; what is set once is in the settings.
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Show History", action: #selector(showHistory), keyEquivalent: "").target = self

        let clipboardItem = NSMenuItem(title: "Save Clipboard As", action: nil, keyEquivalent: "")
        clipboardItem.submenu = clipboardMenu
        menu.addItem(clipboardItem)
        fillClipboardMenu()

        let visibilityItem = NSMenuItem(title: "Hide Button", action: #selector(togglePanel), keyEquivalent: "")
        visibilityItem.target = self
        menu.addItem(visibilityItem)
        buttonVisibilityItem = visibilityItem
        menu.addItem(.separator())
        let recordingItem = RecordingMenuItem(recording: recordingController)
        menu.addItem(recordingItem)
        self.recordingItem = recordingItem
        menu.addItem(withTitle: "Settings…", action: #selector(showSettingsFromMenu), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Getting Started…", action: #selector(showGettingStarted), keyEquivalent: "").target = self
        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
        checkForUpdatesItem = updateItem
        menu.addItem(withTitle: "About Universal Like Button", action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Universal Like Button", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    /// The menu says what its command would do to the button now, and whether
    /// reactions given on sites are recorded now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        buttonVisibilityItem?.title = panel?.isVisible == true ? "Hide Button" : "Show Button"
        recordingItem?.showSetting()
        checkForUpdatesItem?.title = updateController.menuItemTitle
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === checkForUpdatesItem {
            return updateController.canCheckForUpdates
        }
        return true
    }

    @objc private func saveClipboardFromMenu(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? ReactionID, let reaction = catalog.reaction(identifier) else { return }
        saveClipboardAndShowOutcome(under: reaction)
    }

    /// Lists every reaction in the Save Clipboard As menu, drawn as the button draws it.
    private func fillClipboardMenu() {
        clipboardMenu.removeAllItems()
        for reaction in catalog.reactions {
            let item = NSMenuItem(title: reaction.title, action: #selector(saveClipboardFromMenu(_:)), keyEquivalent: "")
            item.image = catalog.image(of: reaction, side: 16)
            item.target = self
            item.representedObject = reaction.id
            clipboardMenu.addItem(item)
        }
    }

    /// Shows the reactions as they now are on the button and in the menu.
    private func reactionsDidChange() {
        panel?.show(catalog.buttonReactions)
        panel?.dropView.face = { [catalog] reaction in catalog.face(of: reaction) }
        fillClipboardMenu()
    }

    /// Opens the settings at the reactions, as the history's sidebar asks.
    @objc func showReactions() {
        showSettings(at: .reactions)
    }

    @objc private func showAbout() {
        AboutPanel.show()
    }

    @objc private func checkForUpdates() {
        updateController.checkForUpdates()
    }

    private func updateStatusItemToolTip() {
        statusItem?.button?.toolTip = updateController.statusItemToolTip
    }

    @objc private func showSettingsFromMenu() {
        showSettings(at: nil)
    }

    /// Registers the application with the browsers in use, from where it is now.
    private static func registerWithBrowsers() throws -> BrowserIntegration.Installation {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try BrowserIntegration.install(executablePath: executablePath)
    }

    /// At the first launch the application registers itself with the browsers in use,
    /// so the extension, once added, saves through it with no step of the person's: a
    /// registration is a file in each browser's own folder naming this executable.
    private func registerAtFirstLaunch() {
        guard let executablePath = Bundle.main.executablePath else { return }
        switch BrowserIntegration.registrationStatus(executablePath: executablePath) {
        case .notRegistered, .partiallyRegistered:
            browserConnection.registerWithBrowsers()
        case .noBrowserFound:
            browserConnection.registration = .noBrowserFound
        case let status:
            browserConnection.registration = BrowserRegistrationOutcome(status: status)
        }
    }

    @objc private func showGettingStarted() {
        browserConnection.contactDidChangeElsewhere()
        if gettingStartedWindow == nil {
            gettingStartedWindow = GettingStartedWindow(
                catalog: catalog, chooseReactions: { [weak self] in self?.chooseReactions() },
                connection: browserConnection, recording: recordingController, storeLocation: storeLocation
            )
        }
        gettingStartedWindow?.bringToFront()
    }

    /// An address of the application was opened, by a link on the web page or
    /// anywhere else. The only kind answered offers a set of reactions: the choosing
    /// opens with it chosen, and the store is given nothing until the person says so
    /// there, since any page may hold such a link.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let set = ReactionPicker.setOffered(by: urls) else { return }
        chooseReactions(offering: set)
    }

    /// Opens the choosing of the button's reactions, in a window of its own in front
    /// of the others, with a set someone else told offered in it if there is one.
    private func chooseReactions(onlyIfStoreIsUntouched: Bool = false, offering set: ReactionSet? = nil) {
        let picker = ReactionPicker(catalog: catalog)
        guard !onlyIfStoreIsUntouched || picker.storeIsUntouched else { return }
        if let set { picker.offer(set) }
        reactionPickerWindow?.close()
        let window = ReactionPickerWindow(picker: picker)
        reactionPickerWindow = window
        window.bringToFront()
    }

    /// Opens the settings at a pane, or as they were left.
    private func showSettings(at pane: SettingsPane?) {
        catalog.reload()
        loginItemController.refresh()
        if settingsWindow == nil {
            settingsWindow = SettingsWindow(
                catalog: catalog,
                clickController: clickController,
                storeLocation: storeLocation,
                browserConnection: browserConnection,
                recordingController: recordingController,
                buttonOrientation: buttonOrientation,
                reactionBarOrientation: reactionBarOrientation,
                clipboardOrigin: clipboardOrigin,
                loginItemController: loginItemController,
                updateController: updateController,
                registrationStatus: {
                    guard let executablePath = Bundle.main.executablePath else { return .noBrowserFound }
                    return BrowserIntegration.registrationStatus(executablePath: executablePath)
                },
                isClipboardShortcutAvailable: clipboardHotkey != nil,
                chooseReactions: { [weak self] in self?.chooseReactions() },
                registerWithBrowsers: Self.registerWithBrowsers
            )
        }
        if let pane { settingsWindow?.pane = pane }
        settingsWindow?.bringToFront()
    }

    @objc private func togglePanel() {
        guard let panel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Opens the history at a reaction. The menu's Show History leaves the section as it was.
    private func showHistoryOfReaction(_ reaction: Reaction) {
        history.section = .reaction(reaction.id)
        showHistory()
    }

    @objc private func showHistory() {
        requestStoreReload(preparing: false)
        if historyWindow == nil {
            historyWindow = HistoryWindow(history: history) { [weak self] in
                self?.showReactions()
            }
        }
        historyWindow?.bringToFront()
    }
}
