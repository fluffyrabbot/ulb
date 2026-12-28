// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import LikeButtonHost
import OSLog

/// The parts the application is made of, each made once and held here: the store and
/// the settings, the catalog and the history, the controllers of each setting, and the
/// reading of the store off the main thread. The windows and the menu are given these.
@MainActor
final class ApplicationParts {
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "store")

    var store: ItemStore { session.store }
    private(set) var session: StoreSession
    private let scanStore: StoreSession.Scanner?
    let settings: HostSettingsStore
    let preferences: Preferences
    let desktop: Desktop
    /// What the paid capabilities offer now, and the engines that offer it.
    let features: ProFeatures
    let catalog: ReactionCatalog
    let captureController: CaptureController
    let discordWebhooks: DiscordWebhookController
    let history: History
    let clickController: ClickController
    let buttonOrientation: OrientationController
    let captureBar: CaptureBarController
    let recordingController: RecordingController
    let clipboardOrigin: ClipboardOriginController
    /// The rates, read when the Settings window first asks for them: until then the
    /// file is not read, and a count the host announces has nothing to renew.
    var rates: ReactionRateModel {
        if let readRates { return readRates }
        let rates = ReactionRateModel(file: .located(in: BrowserIntegration.supportDirectory()))
        readRates = rates
        return rates
    }
    private var readRates: ReactionRateModel?
    let loginItemController: LoginItemController
    /// The permissions in System Settings the build's capabilities need, in the order
    /// Getting Started asks for them.
    let permissions: [SettingsPermissionController]
    let updateController: UpdateController
    let storeLocation: StoreLocationController
    let browserConnection: BrowserConnection
    private var localhostMCPServer: LocalhostMCPServer?

    var activeWarmMCPPort: UInt16? {
        guard let server = localhostMCPServer, server.isRunning else { return nil }
        return server.boundPort
    }

    var onStoreActivation: () -> Void = {}
    var onStoreReload: (StoreLoadResult) -> Void = { _ in }

    init(
        storeDirectory: URL,
        settings: HostSettingsStore,
        preferences: Preferences,
        desktop: Desktop = .live,
        updateDriver: (any UpdateDriver)? = nil,
        capabilities: ProCapabilities = .openSource,
        historyWindow: HistoryWindowAdditions = .none,
        permissions: [SettingsPermission] = [],
        discordWebhookSecretStore: any DiscordWebhookSecretStoring = DiscordWebhookKeychain(),
        discordWebhookSend: DiscordWebhookController.SendPayload? = nil,
        scanStore: StoreSession.Scanner? = nil
    ) {
        self.settings = settings
        self.preferences = preferences
        self.desktop = desktop
        features = ProFeatures(capabilities: capabilities)
        self.scanStore = scanStore

        let store = ItemStore(
            rootDirectory: storeDirectory
        )
        session = StoreSession(store: store, indexing: capabilities.indexing)

        catalog = ReactionCatalog(session: session, settings: settings, contextPacks: capabilities.contextPacks)
        let folderSnapshot = StoreSnapshot(
            reactions: catalog.reactions + catalog.externalReactions,
            groups: catalog.groups,
            items: []
        )
        captureController = CaptureController(store: store)
        discordWebhooks = DiscordWebhookController(
            settings: settings,
            secretStore: discordWebhookSecretStore,
            sendPayload: discordWebhookSend
        )
        catalog.onClearedBindings = { [weak discordWebhooks] in
            discordWebhooks?.reload()
        }
        history = History(
            session: session,
            catalog: catalog,
            preferences: preferences,
            settings: settings,
            snapshot: folderSnapshot,
            desktop: desktop,
            features: features,
            additions: historyWindow,
            webhooks: discordWebhooks
        )
        clickController = ClickController(preferences: preferences, captureController: captureController)
        buttonOrientation = OrientationController.button(preferences)
        captureBar = CaptureBarController(settings: settings)
        recordingController = RecordingController(settings: settings, preferences: preferences)
        clipboardOrigin = ClipboardOriginController(settings: settings)
        loginItemController = LoginItemController()
        self.permissions = permissions.map { [features] in SettingsPermissionController(permission: $0, features: features) }
        updateController = UpdateController(driver: updateDriver)
        browserConnection = BrowserConnection(
            settings: settings,
            registrationStatus: Self.currentRegistrationStatus,
            desktop: desktop,
            repair: Self.repairRegistration,
            unregister: Self.unregisterFromBrowsers,
            register: Self.registerWithBrowsers
        )
        storeLocation = StoreLocationController(
            directory: storeDirectory,
            setting: StoreLocationSetting(settings: settings),
            desktop: desktop
        )
        storeLocation.switchStore = { [weak self] newDirectory in
            self?.switchStore(to: newDirectory)
        }

        captureController.itemsDidChange = { [weak self] in
            self?.requestStoreReload(preparing: false)
            self?.session.notifyCaptureCompletedForReplication()
        }
        captureController.clipboardOrigin = { [clipboardOrigin] pasteboard in
            clipboardOrigin.origin(of: pasteboard)
        }
        history.onSwitchVault = { [weak self] vault in
            _ = self?.switchToNamedVault(vault)
        }
        history.onWarmMCPServerChanged = { [weak self] in
            self?.reconcileWarmMCPServer()
        }
        history.activeWarmMCPServerPort = { [weak self] in
            self?.activeWarmMCPPort
        }
        features.observe { [weak self] in self?.reconcileWarmMCPServer() }
        reconcileWarmMCPServer()
        activateSession()
    }

    private func activateSession() {
        session.start(
            for: history,
            catalog: catalog,
            scan: scanStore,
            onArtworkChange: { [weak self] in
                ReactionArtwork.invalidatePictures()
                self?.catalog.artworkDidChange()
            },
            onLoad: { [weak self] result in
                self?.onStoreReload(result)
            }
        )
    }

    func switchStore(to directory: URL) {
        let teardown = session.stop()
        let nextStore = ItemStore(rootDirectory: directory)
        session = StoreSession(store: nextStore, indexing: features.capabilities.indexing, after: teardown)
        storeLocation.setDirectory(directory)
        captureController.setStore(nextStore)
        catalog.open(session)
        history.open(session)
        discordWebhooks.reload()
        discordWebhooks.onBindingsChanged()
        reconcileWarmMCPServer()
        onStoreActivation()
        activateSession()
    }

    /// Switches the running application in-process to a configured `NamedVault` after validating
    /// directory safety and persisting the location for the browser host.
    @discardableResult
    func switchToNamedVault(_ vault: NamedVault) -> Bool {
        let destination = vault.directoryURL
        guard StoreLocation.isSelectableDirectory(destination) else { return false }
        let currentPath = StoreLocation.comparablePath(of: store.rootDirectory)
        let targetPath = StoreLocation.comparablePath(of: destination)
        if currentPath == targetPath { return true }
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try StoreLocationSetting(settings: settings).keep(destination)
        } catch {
            Self.logger.error("Named vault switch failed: \(String(describing: error), privacy: .public)")
            return false
        }
        switchStore(to: destination)
        return true
    }

    /// Starts, restarts, or stops the optional warm `127.0.0.1` Streamable HTTP MCP server to match
    /// the active Pro `v2` license and persisted configuration.
    func reconcileWarmMCPServer() {
        guard features.isContextPacksAvailable else {
            localhostMCPServer?.stop()
            localhostMCPServer = nil
            return
        }
        let config = features.capabilities.contextPacks.warmServerConfiguration()
        guard config.isEnabled else {
            localhostMCPServer?.stop()
            localhostMCPServer = nil
            return
        }
        if let existing = localhostMCPServer, existing.isRunning, existing.boundPort == config.port {
            return
        }
        localhostMCPServer?.stop()
        localhostMCPServer = nil
        let activeSettings = settings
        let server = LocalhostMCPServer(
            resolveStore: {
                let resolved = try activeSettings.storeLocation()
                return (ItemStore(rootDirectory: resolved.directory), resolved.isMissing)
            },
            version: BuildVersion.stated,
            capabilities: features.capabilities,
            port: config.port
        )
        do {
            try server.start()
            localhostMCPServer = server
        } catch {
            Self.logger.error("Warm localhost MCP server could not start: \(String(describing: error), privacy: .public)")
        }
    }

    func requestStoreReload(preparing: Bool = false, confirming reactionIdentifier: ReactionID? = nil) {
        session.requestReload(preparing: preparing, confirming: reactionIdentifier)
    }

    func itemsDidChangeElsewhere(_ announcement: NativeMessagingHost.Announcement) {
        guard announcement.storePath == NativeMessagingHost.storePath(of: store.rootDirectory) else { return }
        // The host may have made a reaction for what it stored, as for the first like on record.
        requestStoreReload(preparing: true, confirming: announcement.reactionIdentifier)
        session.notifyCaptureCompletedForReplication(reactionID: announcement.reactionIdentifier)
    }

    /// Reads the rates again after the host counted, where they have been read at all.
    func reactionRatesDidChangeElsewhere() {
        readRates?.reload()
    }

    /// Triggers an asynchronous drain of any deferred browser media upgrades for the active store.
    func drainPendingMedia() {
        history.reloadPendingMediaIDsAsync()
        session.drainPendingMedia()
    }

    /// Forces one pending media job (or all backed-off jobs of the active store) immediately due
    /// and starts draining right away.
    func retryPendingMedia(jobID: String? = nil) {
        history.reloadPendingMediaIDsAsync()
        session.retryPendingMedia(jobID: jobID)
    }

    private static func repairRegistration(switchingFrom paths: Set<String> = []) throws -> BrowserIntegration.Installation? {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try BrowserIntegration.refreshStaleRegistration(executablePath: executablePath, switchingFrom: paths)
    }

    func refreshStaleRegistration() {
        do {
            _ = try Self.repairRegistration()
        } catch {
            Self.logger.error("Browser registration could not be refreshed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Registers the application with the browsers in use, from where it is now.
    static func registerWithBrowsers() throws -> BrowserIntegration.Installation {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try BrowserIntegration.install(executablePath: executablePath, preservingExistingManifests: true)
    }

    /// A removed browser may still have a manifest for another copy.
    static func unregisterFromBrowsers() throws -> BrowserIntegration.Installation {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try BrowserIntegration.uninstall(matchingExecutablePath: executablePath)
    }

    nonisolated static func currentRegistrationStatus() -> BrowserIntegration.RegistrationStatus {
        guard let executablePath = Bundle.main.executablePath else { return .noBrowserFound }
        return BrowserIntegration.registrationStatus(executablePath: executablePath)
    }

    func stop() {
        localhostMCPServer?.stop()
        localhostMCPServer = nil
        clipboardOrigin.stop()
        session.stop()
    }
}
