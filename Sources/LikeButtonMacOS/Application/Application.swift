// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Carbon.HIToolbox
import LikeButtonApplicationInterface
import LikeButtonCore
import LikeButtonHost
import LikeButtonShare
import os
import OSLog
import SafariBridgeTransport
import SafeFetch

/// Builds the `ProContext` passed to `makeAdditions`, reading `linkIndexingEnabled`
/// dynamically so toggling it in Settings takes effect without restarting.
///
/// - Parameter storeDirectoryOverride: the store a command names with `--store`, asked
///   each time the store's folder is: which words name one is known only once the
///   private build has said which commands it adds.
package func makeProContext(
    settings: HostSettingsStore,
    storeDirectoryOverride: @escaping @Sendable () -> URL? = { nil }
) -> ProContext {
    ProContext(
        supportDirectory: settings.file.deletingLastPathComponent(),
        storeDirectory: {
            storeDirectoryOverride() ?? StoreLocationSetting(settings: settings).resolve().directory
        },
        isLinkIndexingEnabled: { settings.read().linkIndexingEnabled },
        isAutoSaveLinkSnapshotsEnabled: {
            let current = settings.read()
            return current.linkIndexingEnabled && current.autoSaveLinkSnapshots
        }
    )
}

private func resolvedCommandStoreDirectory(settings: HostSettingsStore) -> @Sendable () throws -> (directory: URL, isMissing: Bool) {
    {
        let configured = try settings.storeLocation()
        guard configured.isMissing else { return configured }
        if case .found(let directory) = StoreLocationSetting(settings: settings).resolve() {
            return HostSettingsStore.explicitStoreLocation(directory)
        }
        return configured
    }
}

/// Runs an async headless entry point on a dedicated POSIX `Thread` (off Swift
/// Concurrency's cooperative pool) and delivers its exit status to `finish`.
package func makeHeadlessCommandThread(
    name: String = "\(StoreLocation.reverseDomainName).headless-command",
    operation: @escaping @Sendable () async -> Int32?,
    finish: @escaping @Sendable (Int32) -> Void = { exit($0) }
) -> Thread {
    let thread = Thread {
        let semaphore = DispatchSemaphore(value: 0)
        let exitStatus = OSAllocatedUnfairLock<Int32>(initialState: 0)
        Task {
            let status = await operation()
            exitStatus.withLock { $0 = status ?? 0 }
            semaphore.signal()
        }
        semaphore.wait()
        finish(exitStatus.withLock { $0 })
    }
    thread.name = name
    return thread
}

/// Starts the menu bar application, the native messaging host when a browser started
/// the executable, or a command that reads the store (see `StoreCommand`). Does not return.
@MainActor
public func runApplication(
    makeUpdateDriver: (() -> (any UpdateDriver)?)? = nil,
    makeAdditions: ((ProContext) -> ApplicationAdditions)? = nil
) -> Never {
    let settings = HostSettingsStore.resolved()
    let storeOverride = OSAllocatedUnfairLock<URL?>(initialState: nil)
    let context = makeProContext(settings: settings, storeDirectoryOverride: { storeOverride.withLock { $0 } })
    let additions = makeAdditions?(context) ?? .none
    let named = StoreCommand.explicitStoreDirectory(in: CommandLine.arguments, additionalCommands: additions.storeCommands)
    storeOverride.withLock { $0 = named }
    runApplication(
        settings: settings,
        additions: additions,
        makeUpdateDriver: makeUpdateDriver
    )
}

@MainActor
package func runApplication(
    settings: HostSettingsStore,
    additions: ApplicationAdditions,
    makeUpdateDriver: (() -> (any UpdateDriver)?)? = nil
) -> Never {
    let arguments = CommandLine.arguments
    let capabilities = additions.capabilities
    let additionalCommands = additions.storeCommands
    if StoreCommand.isNamed(in: arguments, additionalCommands: additionalCommands) {
        let programName = URL(fileURLWithPath: arguments.first ?? "Universal Like Button").lastPathComponent
        let storeDirectory = resolvedCommandStoreDirectory(settings: settings)
        let thread = Thread {
            let status = StoreCommand.run(
                arguments: arguments,
                programName: programName,
                capabilities: capabilities,
                additionalCommands: additionalCommands,
                storeDirectory: storeDirectory
            )
            exit(status)
        }
        thread.name = "\(StoreLocation.reverseDomainName).store-command"
        thread.start()
        dispatchMain()
    }
    if HeadlessCommand.isRequested(in: arguments) {
        // The host for a browser: no application object, and standard output carries only replies.
        let programName = URL(fileURLWithPath: arguments.first ?? "Universal Like Button").lastPathComponent
        let storeDirectory = resolvedCommandStoreDirectory(settings: settings)
        let thread = makeHeadlessCommandThread {
            await HeadlessCommand.runIfRequested(
                arguments: arguments,
                programName: programName,
                host: NativeMessagingHost.live(settings: settings, backlogRescue: capabilities.backlogRescue),
                capabilities: capabilities,
                storeDirectory: storeDirectory
            )
        }
        thread.start()
        dispatchMain()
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
    let controller = ApplicationController(
        storeDirectory: storeDirectory,
        settings: settings,
        updateDriver: makeUpdateDriver?(),
        capabilities: capabilities,
        historyWindow: additions.historyWindow,
        permissions: additions.permissions
    )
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
    private var safariBridgeServer: SafariBridgeServer?
    private var clipboardHotkey: GlobalHotkey?
    private var shortcutMonitor: Any?

    init(parts: ApplicationParts, windows: ApplicationWindows) {
        self.parts = parts
        self.windows = windows
        super.init()
    }

    convenience init(
        storeDirectory: URL,
        settings: HostSettingsStore,
        updateDriver: (any UpdateDriver)?,
        capabilities: ProCapabilities = .openSource,
        historyWindow: HistoryWindowAdditions = .none,
        permissions: [SettingsPermission] = []
    ) {
        let parts = ApplicationParts(
            storeDirectory: storeDirectory,
            settings: settings,
            preferences: Preferences(),
            updateDriver: updateDriver,
            capabilities: capabilities,
            historyWindow: historyWindow,
            permissions: permissions
        )
        self.init(parts: parts, windows: ApplicationWindows(parts: parts))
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
        startSafariBridgeIfConfigured()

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
        NSApplication.shared.servicesProvider = self
    }

    /// Saves selected URLs, text, files, or images handed in via macOS Services under the primary reaction.
    @objc func saveFromService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let reaction = defaultServiceReaction,
              let batch = ServicesShareAdapter.stagedBatch(from: pasteboard)
        else {
            error?.pointee = "Nothing to save from the selected content."
            NSSound.beep()
            return
        }
        if batch.payloads.isEmpty {
            if let failure = batch.firstRejection {
                let totalCount = max(1, batch.rejectedCount)
                error?.pointee = failure.localizedDescription as NSString
                windows.tell(of: SaveFailure(
                    reaction: reaction,
                    failedCount: totalCount,
                    captureCount: totalCount,
                    error: failure
                ))
            } else {
                error?.pointee = "Nothing to save from the selected content."
                NSSound.beep()
            }
            return
        }
        if batch.requiresAsyncResolution {
            _ = handleServiceBatch(batch, under: reaction)
            return
        }
        let outcome = batch.saveSynchronously(to: reaction, in: parts.store)
        recordServiceReceipt(outcome: outcome, reaction: reaction, in: parts.store)
        if !outcome.savedItems.isEmpty {
            parts.requestStoreReload(preparing: false, confirming: reaction.id)
        }
        if let failure = outcome.firstError {
            error?.pointee = failure.localizedDescription as NSString
            windows.tell(of: SaveFailure(
                reaction: reaction,
                failedCount: outcome.failedCount,
                captureCount: batch.payloads.count + batch.rejectedCount,
                error: failure
            ))
            return
        }
        guard !outcome.savedItems.isEmpty else {
            error?.pointee = "Nothing to save from the selected content."
            NSSound.beep()
            return
        }
    }

    private func startSafariBridgeIfConfigured() {
        guard let group = SafariBridgeLocation.appGroupIdentifier(in: .main),
              let socketURL = SafariBridgeLocation.socketURL(forAppGroup: group, createContainerDirectory: true)
        else { return }
        let bridge = SafariWebExtensionBridge(settingsFile: parts.settings.file, backlogRescue: parts.features.capabilities.backlogRescue)
        let server = SafariBridgeServer(socketURL: socketURL, bridge: bridge)
        do {
            try server.start()
            safariBridgeServer = server
        } catch {
            Self.logger.error("Could not start Safari bridge socket: \(error.localizedDescription, privacy: .public)")
        }
    }

    private var defaultServiceReaction: Reaction? {
        parts.catalog.buttonReactions.first ?? parts.catalog.reactions.first
    }

    /// Normalizes a Service pasteboard payload (including retail shortlink resolution) and saves it.
    @discardableResult
    func handleServicePasteboard(
        _ pasteboard: NSPasteboard,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        }
    ) -> Task<Item?, Never> {
        guard let reaction = defaultServiceReaction,
              let batch = ServicesShareAdapter.stagedBatch(from: pasteboard)
        else {
            NSSound.beep()
            return Task { nil }
        }
        if batch.payloads.isEmpty {
            if let failure = batch.firstRejection {
                let totalCount = max(1, batch.rejectedCount)
                windows.tell(of: SaveFailure(
                    reaction: reaction,
                    failedCount: totalCount,
                    captureCount: totalCount,
                    error: failure
                ))
            } else {
                NSSound.beep()
            }
            return Task { nil }
        }
        return handleServiceBatch(batch, under: reaction, resolveShortlink: resolveShortlink)
    }

    private func handleServiceBatch(
        _ batch: StagedShareBatch,
        under reaction: Reaction,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        }
    ) -> Task<Item?, Never> {
        let store = parts.store
        let totalCount = batch.payloads.count + batch.rejectedCount
        return Task { @MainActor [weak self] in
            let outcome = await batch.save(to: reaction, in: store, resolveShortlink: resolveShortlink)
            self?.recordServiceReceipt(outcome: outcome, reaction: reaction, in: store)
            if !outcome.savedItems.isEmpty {
                self?.parts.requestStoreReload(preparing: false, confirming: reaction.id)
            }
            if let failure = outcome.firstError {
                self?.windows.tell(of: SaveFailure(
                    reaction: reaction,
                    failedCount: outcome.failedCount,
                    captureCount: totalCount,
                    error: failure
                ))
            } else if outcome.savedItems.isEmpty {
                NSSound.beep()
            }
            return outcome.savedItems.first
        }
    }

    private func recordServiceReceipt(
        outcome: ShareSaveOutcome,
        reaction: Reaction,
        in store: ItemStore
    ) {
        guard let log = CaptureReceiptLog.defaultLog(for: store.rootDirectory) else { return }
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        if let first = outcome.savedItems.first {
            let kind: String = switch first.payload {
            case .image: "image"
            case .file: "file"
            case .link: "link"
            case .text: "text"
            }
            let bytes = outcome.savedItems.reduce(Int64(0)) { sum, item in
                let size = (try? FileManager.default.attributesOfItem(
                    atPath: store.fileURL(of: item).nativePath
                )[.size] as? NSNumber)?.int64Value ?? 0
                return sum + size
            }
            log.append(
                CaptureReceipt(
                    method: .shareSheet,
                    reactionID: reaction.id,
                    itemUUIDs: outcome.savedItems.compactMap { store.itemUUID(of: $0) },
                    itemKind: kind,
                    itemCount: outcome.savedItems.count,
                    byteCount: bytes,
                    outcome: outcome.failedCount > 0 ? .partialFailure : .saved,
                    omittedMediaCount: outcome.failedCount
                ),
                storeID: store.identity,
                sessionKey: storePath
            )
        } else if let error = outcome.firstError {
            log.append(
                CaptureReceipt(
                    method: .shareSheet,
                    reactionID: reaction.id,
                    itemKind: "item",
                    itemCount: 0,
                    outcome: .failed,
                    errorCode: CaptureReceipt.ErrorCategory.classify(error)
                ),
                storeID: store.identity,
                sessionKey: storePath
            )
        }
    }

    /// Opens the settings at the reactions, as the history's sidebar asks via the responder chain.
    @objc func showReactions() {
        windows.showReactions()
    }

    /// Extracts the license key from a `universal-like-button://license/<key>` deep link.
    nonisolated static func licenseKey(fromApplicationAddress url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == ReactionSet.applicationScheme,
              components.host?.lowercased() == "license",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.path.hasPrefix("/")
        else { return nil }
        let key = String(components.path.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains("/") else { return nil }
        return key
    }

    /// Returns the first license key offered among URLs opened with the application.
    nonisolated static func licenseKeyOffered(by urls: [URL]) -> String? {
        urls.lazy.compactMap(licenseKey(fromApplicationAddress:)).first
    }

    /// An address of the application was opened, by a link on the web page or
    /// anywhere else. It can offer a license key (`universal-like-button://license/<key>`),
    /// a starting setup (`universal-like-button://profile/<id>`), or a set of reactions
    /// (`universal-like-button://set/<code>`); nothing changes until the person accepts it.
    func application(_ application: NSApplication, open urls: [URL]) {
        handleOpenedURLs(urls)
    }

    func handleOpenedURLs(_ urls: [URL]) {
        if let licenseKey = Self.licenseKeyOffered(by: urls) {
            windows.presentLicenseActivation(forKey: licenseKey)
            return
        }
        if let profile = ArchiveProfile.profileOffered(by: urls) {
            windows.showGettingStarted(offering: profile)
            return
        }
        guard let set = ReactionPicker.setOffered(by: urls) else { return }
        windows.showReactionPicker(offering: set)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        if (NSApplication.shared.servicesProvider as AnyObject?) === self {
            NSApplication.shared.servicesProvider = nil
        }
        hostAnnouncements?.stop()
        hostAnnouncements = nil
        safariBridgeServer?.stop()
        safariBridgeServer = nil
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
