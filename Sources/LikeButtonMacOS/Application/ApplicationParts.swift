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

    let store: ItemStore
    let settings: HostSettingsStore
    let preferences: Preferences
    let desktop: Desktop
    let capabilities: ProCapabilities
    let catalog: ReactionCatalog
    let captureController: CaptureController
    let history: History
    let clickController: ClickController
    let buttonOrientation: OrientationController
    let reactionBarOrientation: OrientationController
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
    var onStorePathsChanged: ([String]) -> Void = { _ in }
    var onEnrichmentStatusChange: (EnrichmentStatus) -> Void = { _ in }

    /// Reloads the history whenever anything under the store's folder changes.
    private var storeWatcher: StoreWatcher?
    private var storeCoordinator: StoreCoordinator?
    private var enrichmentPipeline: EnrichmentPipeline?
    private var lastSnapshot: StoreSnapshot?
    private(set) var enrichmentStatus: EnrichmentStatus = .idle {
        didSet { onEnrichmentStatusChange(enrichmentStatus) }
    }

    init(
        storeDirectory: URL,
        settings: HostSettingsStore,
        preferences: Preferences,
        desktop: Desktop = .live,
        updateDriver: (any UpdateDriver)? = nil,
        capabilities: ProCapabilities = .openSource
    ) {
        self.settings = settings
        self.preferences = preferences
        self.desktop = desktop
        self.capabilities = capabilities

        let store = ItemStore(rootDirectory: storeDirectory)
        self.store = store
        Self.prepare(store)

        var resolvedEnrichment = capabilities.enrichment
        var pipeline: EnrichmentPipeline?
        if capabilities.ocr.isAvailable,
           let createdPipeline = try? EnrichmentPipeline(
               store: store,
               databaseURL: PlatformDirectories.enrichmentDatabaseFile(for: store.rootDirectory),
               ocr: capabilities.ocr
           )
        {
            pipeline = createdPipeline
            if capabilities.enrichment is NoOpEnrichmentReader {
                resolvedEnrichment = GatedEnrichmentReader(
                    store: createdPipeline.enrichmentStore,
                    isOCRUnlocked: { capabilities.isUnlocked(.ocr) }
                )
            }
        }
        self.enrichmentPipeline = pipeline

        catalog = ReactionCatalog(store: store, settings: settings)
        let folderSnapshot = StoreSnapshot(
            reactions: catalog.reactions + catalog.externalReactions,
            groups: catalog.groups,
            items: []
        )
        captureController = CaptureController(store: store)
        history = History(
            store: store,
            catalog: catalog,
            preferences: preferences,
            snapshot: folderSnapshot,
            desktop: desktop,
            enrichment: resolvedEnrichment
        )
        clickController = ClickController(preferences: preferences, captureController: captureController)
        buttonOrientation = OrientationController.button(preferences)
        reactionBarOrientation = OrientationController.reactionBar(settings)
        recordingController = RecordingController(settings: settings, preferences: preferences)
        clipboardOrigin = ClipboardOriginController(settings: settings)
        loginItemController = LoginItemController()
        updateController = UpdateController(driver: updateDriver)
        storeLocation = StoreLocationController(
            directory: storeDirectory,
            setting: StoreLocationSetting(settings: settings),
            desktop: desktop
        )
        browserConnection = BrowserConnection(
            settings: settings,
            desktop: desktop,
            register: Self.registerWithBrowsers
        )

        storeCoordinator = StoreCoordinator(store: store) { [weak self] result in
            guard let self else { return }
            self.lastSnapshot = result.snapshot
            self.catalog.apply(result.snapshot)
            self.history.apply(result.snapshot, index: result.index)
            self.onStoreReload(result)
            let pipeline = self.enrichmentPipeline
            Task { await pipeline?.syncAndEnqueue(snapshot: result.snapshot) }
        }
        captureController.itemsDidChange = { [weak self] in
            self?.requestStoreReload(preparing: false)
        }
        captureController.clipboardOrigin = { [clipboardOrigin] pasteboard in
            clipboardOrigin.origin(of: pasteboard)
        }
        storeWatcher = StoreWatcher(directory: store.rootDirectory) { [weak self] paths in
            guard let self else { return }
            if paths.contains(where: { $0.isEmpty || $0.hasSuffix(".reaction.png") }) {
                ReactionArtwork.invalidatePictures()
            }
            self.onStorePathsChanged(paths)
            self.requestStoreReload(preparing: true)
        }
        history.onMutationNeedsReconciliation = { [weak self] in
            self?.requestStoreReload(preparing: false)
        }
        if let pipeline {
            Task { [weak self] in
                await pipeline.setStatusHandler { [weak self] status in
                    self?.enrichmentStatus = status
                }
            }
        }
        requestStoreReload(preparing: false)
    }

    func pauseStoreWatcher() {
        storeWatcher?.pause()
        let pipeline = enrichmentPipeline
        Task { await pipeline?.pause() }
    }

    func resumeStoreWatcher(flushChanges: Bool = true) {
        storeWatcher?.resume(flushChanges: flushChanges)
        let pipeline = enrichmentPipeline
        let snapshot = lastSnapshot
        Task { await pipeline?.resume(snapshot: snapshot) }
    }

    func rebuildEnrichmentIndex() {
        let pipeline = enrichmentPipeline
        let fallbackStore = store
        let snapshot = lastSnapshot
        Task {
            let resolvedSnapshot = snapshot ?? fallbackStore.snapshot(preparing: false)
            await pipeline?.rebuildIndex(snapshot: resolvedSnapshot)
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

    nonisolated static func currentRegistrationStatus() -> BrowserIntegration.RegistrationStatus {
        guard let executablePath = Bundle.main.executablePath else { return .noBrowserFound }
        return BrowserIntegration.registrationStatus(executablePath: executablePath)
    }

    /// At the first launch the application registers itself with the browsers in use,
    /// so the extension, once added, saves through it with no step of the person's: a
    /// registration is a file in each browser's own folder naming this executable.
    func registerAtFirstLaunch() {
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

    func stop() {
        clipboardOrigin.stop()
        storeWatcher?.stop()
        storeWatcher = nil
        let pipeline = enrichmentPipeline
        enrichmentPipeline = nil
        Task { await pipeline?.stop() }
        let coordinator = storeCoordinator
        storeCoordinator = nil
        Task { await coordinator?.stop() }
    }
}
