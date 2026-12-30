// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore

/// Local saving uses the same commands with or without an extension.
enum LocalSave {
    static let historyTitle = String(localized: "Show History", bundle: .module)
    static let clipboardTitle = String(localized: "Save Clipboard As", bundle: .module)
    static let showButtonTitle = String(localized: "Show Button", bundle: .module)

    static func instruction(buttonVisible: Bool, reaction: String? = nil) -> String {
        let reaction = reaction ?? String(localized: "a reaction", bundle: .module, comment: "Stands in a sentence for the name of a reaction")
        if buttonVisible {
            return String(localized: "Drop a file onto \(reaction) on the floating button. In History, right-click the item and choose Show in Finder.", bundle: .module)
        }
        return String(localized: "Copy text. Click the thumbs-up in the menu bar and choose \(clipboardTitle), then \(reaction).", bundle: .module)
    }
}

/// The application's item in the menu bar, with its menu and the items there that
/// save the clipboard under a reaction.
@MainActor
final class MenuBarItem: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private let parts: ApplicationParts
    private weak var windows: ApplicationWindows?

    private var statusItem: NSStatusItem?
    private let clipboardMenu = NSMenu()
    private let vaultsMenu = NSMenu()
    private var vaultsMenuItem: NSMenuItem?
    private var captureActivityItem: NSMenuItem?
    private var buttonVisibilityItem: NSMenuItem?
    private var recordingItem: RecordingMenuItem?
    private var checkForUpdatesItem: NSMenuItem?

    var menu: NSMenu? { statusItem?.menu }

    init(parts: ApplicationParts, windows: ApplicationWindows) {
        self.parts = parts
        self.windows = windows
        super.init()

        installStatusItem()
        updateToolTip()
        parts.updateController.onReminderChange = { [weak self] in
            self?.updateToolTip()
        }
    }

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
        menu.addItem(withTitle: LocalSave.historyTitle, action: #selector(showHistory), keyEquivalent: "").target = self

        let activityItem = NSMenuItem(title: String(localized: "Capture Activity…", bundle: .module), action: #selector(showIncompleteSaves), keyEquivalent: "")
        activityItem.target = self
        activityItem.isHidden = true
        menu.addItem(activityItem)
        captureActivityItem = activityItem

        let vaultsItem = NSMenuItem(title: String(localized: "Switch Vault", bundle: .module), action: nil, keyEquivalent: "")
        vaultsItem.submenu = vaultsMenu
        vaultsItem.isHidden = !parts.features.isContextPacksAvailable
        menu.addItem(vaultsItem)
        vaultsMenuItem = vaultsItem
        fillVaultsMenu()

        let clipboardItem = NSMenuItem(title: LocalSave.clipboardTitle, action: nil, keyEquivalent: "")
        clipboardItem.submenu = clipboardMenu
        menu.addItem(clipboardItem)
        fillClipboardMenu()

        let visibilityItem = NSMenuItem(title: String(localized: "Hide Button", bundle: .module), action: #selector(togglePanel), keyEquivalent: "")
        visibilityItem.target = self
        menu.addItem(visibilityItem)
        buttonVisibilityItem = visibilityItem
        menu.addItem(.separator())

        let recordingItem = RecordingMenuItem(recording: parts.recordingController)
        menu.addItem(recordingItem)
        self.recordingItem = recordingItem

        menu.addItem(withTitle: String(localized: "Settings…", bundle: .module), action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: GettingStartedWindow.menuTitle, action: #selector(showGettingStarted), keyEquivalent: "").target = self

        let updateItem = NSMenuItem(title: String(localized: "Check for Updates…", bundle: .module), action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
        checkForUpdatesItem = updateItem

        menu.addItem(withTitle: String(localized: "About Universal Like Button", bundle: .module), action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit Universal Like Button", bundle: .module), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        item.menu = menu
        statusItem = item
    }

    /// Lists every reaction in the Save Clipboard As menu, drawn as the button draws it.
    func fillClipboardMenu() {
        clipboardMenu.removeAllItems()
        for reaction in parts.catalog.reactions {
            let item = NSMenuItem(title: reaction.title, action: #selector(saveClipboardFromMenu(_:)), keyEquivalent: "")
            item.image = parts.catalog.image(of: reaction, side: 16)
            item.target = self
            item.representedObject = reaction.id
            clipboardMenu.addItem(item)
        }
    }

    /// Lists every named Multi-Vault workspace when Pro `.mcpContextPacks` is unlocked.
    func fillVaultsMenu() {
        vaultsMenu.removeAllItems()
        let available = parts.features.isContextPacksAvailable
        vaultsMenuItem?.isHidden = !available
        guard available else { return }

        let currentPath = StoreLocation.comparablePath(of: parts.store.rootDirectory)
        let vaults = parts.features.capabilities.contextPacks.namedVaults()
        if vaults.isEmpty {
            let emptyItem = NSMenuItem(title: String(localized: "No Named Vaults Yet", bundle: .module), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            vaultsMenu.addItem(emptyItem)
        } else {
            for vault in vaults {
                let item = NSMenuItem(title: vault.name, action: #selector(switchToVaultFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = vault
                item.state = vault.directoryPath == currentPath ? .on : .off
                vaultsMenu.addItem(item)
            }
        }
        let commands = parts.history.commands(at: .vaultsMenu)
        guard !commands.isEmpty else { return }
        vaultsMenu.addItem(.separator())
        for command in commands {
            let item = NSMenuItem(title: command.title, action: #selector(performHistoryCommandFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command.id
            vaultsMenu.addItem(item)
        }
    }

    func updateToolTip() {
        statusItem?.button?.toolTip = parts.updateController.statusItemToolTip
    }

    static func captureActivityMenuState(retryingCount: Int) -> (isHidden: Bool, title: String) {
        if retryingCount > 0 {
            return (false, String(localized: "Capture Activity (\(retryingCount) retrying)…", bundle: .module))
        }
        return (true, String(localized: "Capture Activity…", bundle: .module))
    }

    /// The menu says what its command would do to the button now, and whether
    /// reactions given on sites are recorded now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        fillVaultsMenu()
        parts.history.reloadPendingMediaIDs()
        let activity = Self.captureActivityMenuState(retryingCount: parts.history.pendingMediaItemIDs.count)
        captureActivityItem?.isHidden = activity.isHidden
        captureActivityItem?.title = activity.title
        buttonVisibilityItem?.title = windows?.isButtonVisible == true ? String(localized: "Hide Button", bundle: .module) : LocalSave.showButtonTitle
        recordingItem?.showSetting()
        checkForUpdatesItem?.title = parts.updateController.menuItemTitle
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === checkForUpdatesItem {
            return parts.updateController.canCheckForUpdates
        }
        return true
    }

    @objc private func showHistory() {
        windows?.showHistory()
    }

    @objc private func showIncompleteSaves() {
        windows?.showHistory(section: .incomplete)
    }

    @objc private func switchToVaultFromMenu(_ sender: NSMenuItem) {
        guard let vault = sender.representedObject as? NamedVault else { return }
        _ = parts.switchToNamedVault(vault)
    }

    /// Shows the History window, then performs there the command the entry stands for.
    @objc private func performHistoryCommandFromMenu(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? String,
              let command = parts.history.commands(at: .vaultsMenu).first(where: { $0.id == identifier })
        else { return }
        windows?.showHistory()
        Task { @MainActor [history = parts.history] in await command.perform(history) }
    }

    @objc private func saveClipboardFromMenu(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? ReactionID,
              let reaction = parts.catalog.reaction(identifier) else { return }
        windows?.saveClipboardAndShowOutcome(under: reaction)
    }

    @objc private func togglePanel() {
        windows?.toggleButton()
    }

    @objc private func showSettings() {
        windows?.showSettings()
    }

    @objc private func showGettingStarted() {
        windows?.showGettingStarted()
    }

    @objc private func checkForUpdates() {
        parts.updateController.checkForUpdates()
    }

    @objc private func showAbout() {
        windows?.showAbout()
    }
}
