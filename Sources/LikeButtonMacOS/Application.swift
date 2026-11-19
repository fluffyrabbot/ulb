import AppKit
import Carbon.HIToolbox
import LikeButtonCore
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

    private var panel: ReactionPanel?
    private var statusItem: NSStatusItem?
    private var historyWindow: NSWindow?
    private var clipboardHotkey: GlobalHotkey?

    override init() {
        let store = ItemStore(rootDirectory: StoreLocation.directory())
        captureController = CaptureController(store: store)
        history = History(store: store, reactions: reactions)
        super.init()
        captureController.itemsDidChange = { [history] in history.reload() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = ReactionPanel(reactions: reactions)
        panel.dropView.dropHandler = { [captureController] pasteboard, reaction, application in
            guard captureController.canSave(contentsOf: pasteboard) else { return false }
            captureController.save(contentsOf: pasteboard, reaction: reaction, method: .drop, application: application)
            return true
        }
        panel.dropView.clipboardHandler = { [captureController] reaction in
            captureController.saveClipboard(.general, under: reaction) != .nothingToSave
        }
        panel.orderFrontRegardless()
        self.panel = panel

        installStatusItem()
        panel.dropView.menu = statusItem?.menu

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
        switch captureController.saveClipboard(.general, under: reaction) {
        case .saved, .alreadySaved:
            panel?.dropView.showConfirmation(for: reaction)
        case .nothingToSave:
            NSSound.beep()
        }
    }

    // MARK: Menu

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = reactions.first?.symbol ?? "👍"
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

        menu.addItem(withTitle: "Show or Hide Button", action: #selector(togglePanel), keyEquivalent: "").target = self
        menu.addItem(
            withTitle: "Install Browser Integration…", action: #selector(installBrowserIntegration), keyEquivalent: ""
        ).target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Universal Like Button", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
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
