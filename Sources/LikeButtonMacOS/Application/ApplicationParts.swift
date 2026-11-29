// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import OSLog

/// The parts the application is made of, each made once and held here: the store and
/// the settings, the catalog and the history, the controllers of each setting, and the
/// reading of the store off the main thread. The windows and the menu are given these.
@MainActor
final class ApplicationParts {
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "store")

    private(set) var store: ItemStore
    let settings: HostSettingsStore
    let preferences: Preferences
    let desktop: Desktop
    let capabilities: ProCapabilities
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
    let updateController: UpdateController
    let storeLocation: StoreLocationController
    let browserConnection: BrowserConnection

    var onStoreReload: (StoreLoadResult) -> Void = { _ in }

    /// Reloads the history whenever anything under the store's folder changes.
    private var storeWatcher: StoreWatcher?
    private var storeCoordinator: StoreCoordinator?
    private var mediaArchiveCoordinator: MediaArchiveCoordinator?

    init(
        storeDirectory: URL,
        settings: HostSettingsStore,
        preferences: Preferences,
        desktop: Desktop = .live,
        updateDriver: (any UpdateDriver)? = nil,
        capabilities: ProCapabilities = .openSource,
        discordWebhookSecretStore: any DiscordWebhookSecretStoring = DiscordWebhookKeychain(),
        discordWebhookSend: DiscordWebhookController.SendPayload? = nil
    ) {
        self.settings = settings
        self.preferences = preferences
        self.desktop = desktop
        self.capabilities = capabilities

        let store = ItemStore(
            rootDirectory: storeDirectory,
            catalogCacheFile: StoreCatalogCache.defaultFile(for: storeDirectory)
        )
        self.store = store
        Self.prepare(store)

        catalog = ReactionCatalog(store: store, settings: settings)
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
        history = History(
            store: store,
            catalog: catalog,
            preferences: preferences,
            snapshot: folderSnapshot,
            desktop: desktop,
            enrichment: capabilities.enrichment,
            license: capabilities.license,
            indexing: capabilities.indexing,
            markdownExport: capabilities.markdownExport,
            webhooks: discordWebhooks
        )
        clickController = ClickController(preferences: preferences, captureController: captureController)
        buttonOrientation = OrientationController.button(preferences)
        captureBar = CaptureBarController(settings: settings)
        recordingController = RecordingController(settings: settings, preferences: preferences)
        clipboardOrigin = ClipboardOriginController(settings: settings)
        loginItemController = LoginItemController()
        updateController = UpdateController(driver: updateDriver)
        browserConnection = BrowserConnection(
            settings: settings,
            desktop: desktop,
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
        }
        captureController.clipboardOrigin = { [clipboardOrigin] pasteboard in
            clipboardOrigin.origin(of: pasteboard)
        }
        startStoreServices(for: store)
        requestStoreReload(preparing: false)
    }

    private func startStoreServices(for store: ItemStore) {
        storeCoordinator = StoreCoordinator(store: store) { [weak self] result in
            guard let self, self.store.rootDirectory == store.rootDirectory else { return }
            self.catalog.apply(result.snapshot)
            self.history.apply(result.snapshot, index: result.index)
            self.onStoreReload(result)
            self.index(result.snapshot)
        }
        storeWatcher = StoreWatcher(directory: store.rootDirectory) { [weak self] paths in
            guard let self else { return }
            if paths.contains(where: { $0.isEmpty || $0.hasSuffix(".reaction.png") }) {
                ReactionArtwork.invalidatePictures()
            }
            self.requestStoreReload(preparing: true)
        }
        if storeWatcher == nil { Self.logger.error("The store directory could not be watched for changes.") }
        if let queue = PendingMediaQueue.defaultQueue(for: store.rootDirectory) {
            let coordinator = MediaArchiveCoordinator(
                queue: queue,
                downloader: .background,
                onItemsDidChange: { [weak self] directory, reaction in
                    let storePath = NativeMessagingHost.storePath(of: directory)
                    Task { @MainActor [weak self] in
                        self?.itemsDidChangeElsewhere(
                            NativeMessagingHost.Announcement(reactionIdentifier: reaction.id, storePath: storePath)
                        )
                    }
                }
            )
            mediaArchiveCoordinator = coordinator
            let activeStorePath = NativeMessagingHost.storePath(of: store.rootDirectory)
            Task {
                await coordinator.requestDrain(storePath: activeStorePath)
            }
        } else {
            mediaArchiveCoordinator = nil
        }
    }

    /// Switches the running application in-process to `directory` without relaunching.
    func switchStore(to directory: URL) {
        storeWatcher?.stop()
        storeWatcher = nil
        mediaArchiveCoordinator = nil
        let previousCoordinator = storeCoordinator
        storeCoordinator = nil
        let indexing = capabilities.indexing
        Task {
            await previousCoordinator?.stop()
            await indexing.stop()
        }

        let nextStore = ItemStore(
            rootDirectory: directory,
            catalogCacheFile: StoreCatalogCache.defaultFile(for: directory)
        )
        store = nextStore
        Self.prepare(nextStore)
        storeLocation.setDirectory(directory)
        captureController.setStore(nextStore)
        catalog.setStore(nextStore)
        history.setStore(nextStore)
        discordWebhooks.reload()
        discordWebhooks.onBindingsChanged()
        startStoreServices(for: nextStore)
        requestStoreReload(preparing: false)
    }

    func pauseStoreWatcher() {
        storeWatcher?.pause()
        let indexing = capabilities.indexing
        Task { await indexing.pause() }
    }

    func resumeStoreWatcher(flushChanges: Bool = true) {
        storeWatcher?.resume(flushChanges: flushChanges)
        let indexing = capabilities.indexing
        Task { await indexing.resume() }
    }

    /// Brings the private build's index up to what the store was just read to hold.
    private func index(_ snapshot: StoreSnapshot) {
        let indexing = capabilities.indexing
        let store = store
        Task {
            do {
                try await indexing.update(snapshot, of: store)
            } catch {
                Self.logger.error("The store's index could not be updated: \(String(describing: error), privacy: .public)")
            }
        }
    }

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

    func requestStoreReload(preparing: Bool = false, confirming reactionIdentifier: ReactionID? = nil) {
        let coordinator = storeCoordinator
        Task {
            await coordinator?.requestReload(preparing: preparing, confirming: reactionIdentifier)
        }
    }

    func itemsDidChangeElsewhere(_ announcement: NativeMessagingHost.Announcement) {
        guard announcement.storePath == NativeMessagingHost.storePath(of: history.store.rootDirectory) else { return }
        // The host may have made a reaction for what it stored, as for the first like on record.
        requestStoreReload(preparing: true, confirming: announcement.reactionIdentifier)
    }

    /// Reads the rates again after the host counted, where they have been read at all.
    func reactionRatesDidChangeElsewhere() {
        readRates?.reload()
    }

    /// Triggers an asynchronous drain of any deferred browser media upgrades for the active store.
    func drainPendingMedia() {
        guard let coordinator = mediaArchiveCoordinator else { return }
        let activeStorePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        Task {
            await coordinator.requestDrain(storePath: activeStorePath)
        }
    }

    func refreshStaleRegistration() {
        guard let executablePath = Bundle.main.executablePath else { return }
        do {
            try BrowserIntegration.refreshStaleRegistration(executablePath: executablePath)
        } catch {
            Self.logger.error("Browser registration could not be refreshed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Registers the application with the browsers in use, from where it is now.
    static func registerWithBrowsers() throws -> BrowserIntegration.Installation {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try BrowserIntegration.install(executablePath: executablePath)
    }

    /// Removes the application's native messaging host manifests from all browsers.
    static func unregisterFromBrowsers() throws -> BrowserIntegration.Installation {
        try BrowserIntegration.uninstall()
    }

    nonisolated static func currentRegistrationStatus() -> BrowserIntegration.RegistrationStatus {
        guard let executablePath = Bundle.main.executablePath else { return .noBrowserFound }
        return BrowserIntegration.registrationStatus(executablePath: executablePath)
    }

    /// Reads current browser registration state without writing manifests before consent.
    func inspectBrowserRegistration() {
        switch Self.currentRegistrationStatus() {
        case .noBrowserFound:
            browserConnection.registration = .noBrowserFound
        case let status:
            browserConnection.registration = BrowserRegistrationOutcome(status: status)
        }
    }

    func stop() {
        clipboardOrigin.stop()
        storeWatcher?.stop()
        storeWatcher = nil
        mediaArchiveCoordinator = nil
        let indexing = capabilities.indexing
        Task { await indexing.stop() }
        let coordinator = storeCoordinator
        storeCoordinator = nil
        Task { await coordinator?.stop() }
    }
}
