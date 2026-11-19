import AppKit
import Carbon.HIToolbox
import LikeButtonCore
import OSLog
import SwiftUI

/// Starts the menu bar application, or the native messaging host when a browser
/// started the executable. Does not return.
@MainActor
public func runApplication() -> Never {
    if NativeMessagingHost.isHostInvocation(arguments: CommandLine.arguments) {
        // Host mode: no application object, and standard output carries only replies.
        let host = NativeMessagingHost.live()
        Task.detached {
            exit(await host.run(input: .standardInput, output: .standardOutput))
        }
        dispatchMain()
    }
    let application = NSApplication.shared
    let controller = ApplicationController()
    application.delegate = controller
    application.setActivationPolicy(.accessory)
    application.run()
    exit(0)
}

@MainActor
final class ApplicationController: NSObject, NSApplicationDelegate {
    private let reactions = Reaction.standard
    private let captureController: CaptureController
    private let history: History
    private let preferences = Preferences()
    private let clickController: ClickController

    private var panel: ReactionPanel?
    private var statusItem: NSStatusItem?
    private var historyWindow: NSWindow?
    private var clipboardHotkey: GlobalHotkey?
    private var clickActionItems: [NSMenuItem] = []

    /// Reloads the history whenever anything under the store's folder changes.
    private var storeWatcher: StoreWatcher?

    override init() {
        let store = ItemStore(rootDirectory: StoreLocation.directory(), reactions: reactions)
        Self.prepare(store)
        captureController = CaptureController(store: store)
        history = History(store: store, reactions: reactions)
        clickController = ClickController(preferences: preferences, captureController: captureController)
        super.init()
        captureController.itemsDidChange = { [history] in history.reload() }
        storeWatcher = StoreWatcher(directory: store.rootDirectory) { [history] in
            MainActor.assumeIsolated { history.reload() }
        }
    }

    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "store")

    /// Moves the old store's items in, when the store is in its default place; makes
    /// every reaction's folder; and clears what interrupted saves left behind.
    private static func prepare(_ store: ItemStore) {
        if StoreLocation.replacedDirectory() == nil, LegacyStore.hasItems(at: StoreLocation.legacyDirectory) {
            let outcome = LegacyStore.migrate(from: StoreLocation.legacyDirectory, into: store)
            logger.notice("Moved \(outcome.moved) items from the old store; \(outcome.kept) could not be moved.")
        }
        do {
            try store.createReactionFolders()
        } catch {
            logger.error("The reaction folders could not be made: \(String(describing: error), privacy: .public)")
        }
        // A save takes seconds; an hour leaves any save still running alone.
        store.removeAbandonedStaging(olderThan: 60 * 60)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = ReactionPanel(reactions: reactions, preferences: preferences)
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
        panel.dropView.menu = statusItem?.menu
        clickActionDidChange()

        // The native messaging host is another process; it announces what it stores.
        DistributedNotificationCenter.default().addObserver(
            forName: NativeMessagingHost.itemsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let announcement = NativeMessagingHost.Announcement(userInfo: notification.userInfo) else { return }
            MainActor.assumeIsolated {
                self?.itemsDidChangeElsewhere(announcement)
            }
        }

        // Control-Option-Command-L saves the clipboard under the first reaction.
        clipboardHotkey = GlobalHotkey(keyCode: kVK_ANSI_L, modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            guard let self, let reaction = self.reactions.first else { return }
            self.saveClipboardAndShowOutcome(under: reaction)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func itemsDidChangeElsewhere(_ announcement: NativeMessagingHost.Announcement) {
        guard announcement.storePath == NativeMessagingHost.storePath(of: history.store.rootDirectory) else { return }
        history.reload()
        if let reaction = reactions.first(where: { $0.id == announcement.reactionIdentifier }) {
            panel?.dropView.showConfirmation(for: reaction)
        }
    }

    /// Saves the clipboard under a reaction and marks the reaction on the button, or
    /// beeps when the clipboard holds nothing to save. Clipboard contents already saved
    /// under the reaction are marked too: they are in the history, which is what the
    /// mark says.
    private func saveClipboardAndShowOutcome(under reaction: Reaction) {
        show(captureController.saveClipboard(.general, under: reaction), for: reaction)
    }

    private func show(_ outcome: ClipboardSaveOutcome, for reaction: Reaction) {
        switch outcome {
        case .saved, .alreadySaved:
            panel?.dropView.showConfirmation(for: reaction)
        case .nothingToSave:
            NSSound.beep()
        }
    }

    // MARK: Menu

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = MenuBarIcon.image() {
            item.button?.image = image
        } else {
            item.button?.title = reactions.first?.symbol ?? "👍"
        }
        item.button?.toolTip = "Universal Like Button"

        let menu = NSMenu()
        menu.addItem(withTitle: "Show History", action: #selector(showHistory), keyEquivalent: "").target = self

        let clipboardItem = NSMenuItem(title: "Save Clipboard As", action: nil, keyEquivalent: "")
        let clipboardMenu = NSMenu()
        for (index, reaction) in reactions.enumerated() {
            let reactionItem = NSMenuItem(
                title: "\(reaction.symbol) \(reaction.title)",
                action: #selector(saveClipboardFromMenu(_:)),
                keyEquivalent: ""
            )
            reactionItem.target = self
            reactionItem.tag = index
            clipboardMenu.addItem(reactionItem)
        }
        clipboardItem.submenu = clipboardMenu
        menu.addItem(clipboardItem)

        let clickItem = NSMenuItem(title: "Clicking the Button", action: nil, keyEquivalent: "")
        let clickMenu = NSMenu()
        clickActionItems = ClickAction.allCases.enumerated().map { index, action in
            let actionItem = NSMenuItem(title: action.menuTitle, action: #selector(chooseClickAction(_:)), keyEquivalent: "")
            actionItem.target = self
            actionItem.tag = index
            clickMenu.addItem(actionItem)
            return actionItem
        }
        clickItem.submenu = clickMenu
        menu.addItem(clickItem)

        menu.addItem(withTitle: "Show or Hide Button", action: #selector(togglePanel), keyEquivalent: "").target = self
        menu.addItem(
            withTitle: "Install Browser Integration…", action: #selector(installBrowserIntegration), keyEquivalent: ""
        ).target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Universal Like Button", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func chooseClickAction(_ sender: NSMenuItem) {
        guard ClickAction.allCases.indices.contains(sender.tag) else { return }
        preferences.clickAction = ClickAction.allCases[sender.tag]
        clickActionDidChange()
    }

    /// Makes the menu's check mark and the button's tool tip say what a click does now.
    private func clickActionDidChange() {
        let chosen = preferences.clickAction
        for (item, action) in zip(clickActionItems, ClickAction.allCases) {
            item.state = action == chosen ? .on : .off
        }
        panel?.dropView.toolTip = chosen.buttonToolTip
    }

    @objc private func saveClipboardFromMenu(_ sender: NSMenuItem) {
        guard reactions.indices.contains(sender.tag) else { return }
        saveClipboardAndShowOutcome(under: reactions[sender.tag])
    }

    /// Registers this executable with the Chromium browsers in use, then says what is left to do.
    @objc private func installBrowserIntegration() {
        let alert = NSAlert()
        do {
            guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
            let installation = try BrowserIntegration.install(
                executablePath: executablePath,
                applicationSupportDirectory: URL.applicationSupportDirectory
            )
            if installation.browserNames.isEmpty {
                alert.messageText = "No supported browser was found"
                alert.informativeText = "Google Chrome, Brave, Chromium and Microsoft Edge are supported."
            } else {
                alert.messageText = "Registered with \(installation.browserNames.formatted(.list(type: .and)))"
                alert.informativeText = """
                    To finish, open the browser's extensions page, turn on Developer mode, choose \
                    Load unpacked and select the BrowserExtension folder.

                    Choose this command again if the application is moved.
                    """
            }
        } catch {
            alert.alertStyle = .warning
            alert.messageText = "Browser integration could not be installed"
            alert.informativeText = error.localizedDescription
        }
        NSApplication.shared.activate()
        alert.runModal()
    }

    @objc private func togglePanel() {
        guard let panel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Opens the history at a reaction's tab. The menu's Show History leaves the tab as it was.
    private func showHistoryOfReaction(_ reaction: Reaction) {
        history.selectedReactionIdentifier = reaction.id
        showHistory()
    }

    @objc private func showHistory() {
        history.reload()
        if historyWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: HistoryView(history: history)))
            window.title = "History"
            window.setContentSize(NSSize(width: 760, height: 520))
            window.isReleasedWhenClosed = false
            window.center()
            historyWindow = window
        }
        NSApplication.shared.activate()
        historyWindow?.makeKeyAndOrderFront(nil)
    }
}
