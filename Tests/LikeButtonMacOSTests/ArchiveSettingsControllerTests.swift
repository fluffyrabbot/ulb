import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ArchiveSettingsControllerTests {
    @Test func everyNewEntryIsImportedAndASecondImportFindsThemSaved() async throws {
        let temporary = try TemporaryStore()

        var lines: [String] = ["<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p>"]
        for index in 0..<60 {
            lines.append(#"<DT><A HREF="https://example.com/p/\#(index)" ADD_DATE="1800000000">Bookmark \#(index)</A>"#)
        }
        lines.append("</DL><p>")
        let htmlFile = temporary.directory.appending(path: "bookmarks.html")
        try Data(lines.joined(separator: "\n").utf8).write(to: htmlFile)

        var events: [String] = []
        let controller = ArchiveSettingsController(
            store: temporary.store,
            onPauseWatcher: { events.append("pause") },
            onResumeWatcher: { flush in events.append("resume:\(flush)") },
            onDidImport: { events.append("reload") }
        )

        await controller.selectFile(htmlFile)
        #expect(controller.previewReport?.importedCount == 60)
        #expect(controller.previewSummary == "Ready to import 60 new items (0 already saved).")

        await controller.runImport()
        #expect(controller.lastImportReport?.importedCount == 60)
        #expect(controller.importResultSummary == "Imported 60 of 60 (0 already saved)")
        #expect(events == ["pause", "reload", "resume:false"])
        #expect(try temporary.store.items().count == 60)

        let again = ArchiveSettingsController(store: temporary.store)
        await again.selectFile(htmlFile)
        #expect(again.previewReport?.importedCount == 0)
        #expect(again.previewSummary == "All 60 entries are already saved.")
    }

    @Test func anImportThatStopsPartwayPassesOnTheChangesTheWatcherHeldBack() async throws {
        let temporary = try TemporaryStore()
        let htmlFile = temporary.directory.appending(path: "bookmarks.html")
        try Data(#"<DL><p><DT><A HREF="https://example.com/one">One</A><DT><A HREF="javascript:void(0)">Bookmarklet</A></DL>"#.utf8).write(to: htmlFile)
        var events: [String] = []
        let controller = ArchiveSettingsController(
            store: temporary.store,
            onPauseWatcher: { events.append("pause") },
            onResumeWatcher: { flush in events.append("resume:\(flush)") },
            onDidImport: { events.append("reload") }
        )
        await controller.selectFile(htmlFile)
        #expect(controller.previewSummary == "Ready to import 1 new item (0 already saved). 1 entry was left out: not a web page, or unreadable.")

        try FileManager.default.removeItem(at: htmlFile)
        await controller.runImport()
        #expect(events == ["pause", "resume:true"])
        #expect(controller.lastError != nil)
        #expect(controller.isImporting == false)
    }

    @Test func linkIndexingDefaultsOffPersistsToHostSettingsAndRefreshesIndexingPolicy() async throws {
        let temporary = try TemporaryStore()
        let indexing = RecordingStoreIndexer()
        let controller = ArchiveSettingsController(
            store: temporary.store,
            settings: temporary.settings,
            indexing: indexing
        )

        #expect(controller.linkIndexingEnabled == false)
        #expect(temporary.settings.read().linkIndexingEnabled == false)

        controller.linkIndexingEnabled = true
        #expect(controller.linkIndexingEnabled == true)
        #expect(temporary.settings.read().linkIndexingEnabled == true)
        try await waitUntil { await indexing.refreshPolicyCount == 1 }

        // Setting the same value does not re-trigger policy refresh.
        controller.linkIndexingEnabled = true
        try await Task.sleep(for: .milliseconds(30))
        #expect(await indexing.refreshPolicyCount == 1)

        // Fresh controller observes persisted true.
        let reloaded = ArchiveSettingsController(store: temporary.store, settings: temporary.settings, indexing: indexing)
        #expect(reloaded.linkIndexingEnabled == true)

        reloaded.linkIndexingEnabled = false
        #expect(temporary.settings.read().linkIndexingEnabled == false)
        try await waitUntil { await indexing.refreshPolicyCount == 2 }
    }

    @Test func controllerObservesLicenseAndIndexStatusAndRemovesObserversOnDeinit() async throws {
        let temporary = try TemporaryStore()
        let license = MutableLicenseProvider(isConfigured: true, status: .unlicensed)
        let indexing = RecordingStoreIndexer(initialStatus: StoreIndexStatus(
            isIndexing: false,
            catalogItemCount: 10,
            ocrIndexedCount: 4,
            pendingOCRCount: 6,
            linkIndexedCount: 1,
            pendingLinkCount: 2
        ))

        var controller: ArchiveSettingsController? = ArchiveSettingsController(
            store: temporary.store,
            settings: temporary.settings,
            indexing: indexing,
            license: license
        )
        #expect(controller?.features.isLicensed == false)
        #expect(license.observerCount == 1)
        #expect(await indexing.observerCount == 1)

        try license.activate(key: "VALID-KEY")
        #expect(controller?.features.licenseStatus == .licensed(edition: "Pro v1", email: "user@example.com"))
        #expect(controller?.features.isLicensed == true)

        await indexing.emit(StoreIndexStatus(
            isIndexing: true,
            catalogItemCount: 12,
            ocrIndexedCount: 7,
            pendingOCRCount: 5,
            linkIndexedCount: 2,
            pendingLinkCount: 3
        ))
        try await waitUntil { controller?.indexStatus.isIndexing == true }
        #expect(controller?.ocrIndexSummary == "7 indexed, 5 remaining")
        #expect(controller?.linkIndexSummary == "2 indexed, 3 remaining")

        controller = nil
        #expect(license.observerCount == 0)
        #expect(await indexing.observerCount == 0)
    }

    @Test func markdownExportRunsOffMainAndSurfacesReportsAndErrors() async throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        _ = try temporary.store.save(Capture(content: .text("Export me")), reaction: like, method: .drop)
        let destination = temporary.directory.appending(path: "Vault", directoryHint: .isDirectory)

        let unconfiguredController = ArchiveSettingsController(store: temporary.store)
        unconfiguredController.selectExportDestination(destination)
        await unconfiguredController.runMarkdownExport()
        #expect(unconfiguredController.exportError == ProCapabilityError.unconfigured.localizedDescription)
        #expect(unconfiguredController.lastExportReport == nil)
        #expect(unconfiguredController.isExporting == false)

        let exporter = MockMarkdownExporter()
        let enrichment = StubEnrichmentReader()
        let controller = ArchiveSettingsController(
            store: temporary.store,
            enrichment: enrichment,
            markdownExport: exporter
        )
        #expect(controller.copyMediaOnExport == true)
        controller.selectExportDestination(destination)
        controller.copyMediaOnExport = false
        await controller.runMarkdownExport()

        #expect(exporter.lastCallWasMainThread == false)
        #expect(exporter.lastCopyMedia == false)
        #expect(exporter.lastItemCount == 1)
        #expect(controller.lastExportReport == MarkdownExportReport(writtenCount: 1, mediaCopiedCount: 0, destinationDirectory: destination))
        #expect(controller.exportResultSummary == "Exported 1 item to Vault.")
        #expect(controller.exportError == nil)
        #expect(controller.isExporting == false)

        exporter.nextMediaCopiedCount = 2
        controller.copyMediaOnExport = true
        await controller.runMarkdownExport()
        #expect(controller.exportResultSummary == "Exported 1 item and 2 media files to Vault.")

        exporter.errorToThrow = CocoaError(.fileWriteNoPermission)
        await controller.runMarkdownExport()
        #expect(controller.exportError == CocoaError(.fileWriteNoPermission).localizedDescription)
        #expect(controller.lastExportReport == nil)
        #expect(controller.isExporting == false)
    }

    @Test func markdownExportV2ForwardsVaultOptionsAndFormatsIncrementalReportSummary() async throws {
        let temporary = try TemporaryStore()
        let like = try #require(temporary.store.reactions().first)
        _ = try temporary.store.save(Capture(content: .text("V2 vault item")), reaction: like, method: .drop)
        let destination = temporary.directory.appending(path: "ObsidianVault", directoryHint: .isDirectory)

        let exporter = MockV2MarkdownExporter()
        let controller = ArchiveSettingsController(
            store: temporary.store,
            markdownExport: exporter
        )
        controller.selectExportDestination(destination)
        controller.exportMediaMode = .cloneOrCopy
        controller.exportReactionSubfolders = true
        controller.exportRelatedWikilinks = true
        controller.exportIncrementalManagedBlocks = true
        controller.exportFileNameTemplate = "{{date}} {{slug}}"

        await controller.runMarkdownExport()

        let options = try #require(exporter.lastOptions)
        #expect(options.mediaMode == .cloneOrCopy)
        #expect(options.preserveReactionSubfolders == true)
        #expect(options.includeRelatedWikilinks == true)
        #expect(options.incrementalManagedBlocks == true)
        #expect(options.fileNameTemplate == "{{date}} {{slug}}")
        #expect(controller.exportResultSummary == "Exported to ObsidianVault: 1 created, 2 updated, 3 unchanged (4 cloned media).")
    }

    @Test func accountBackfillManagesKeychainTokensAndRunsPreviewAndSyncWithWatcherCoordination() async throws {
        let temporary = try TemporaryStore()
        var events: [String] = []
        let rescuer = MockBacklogRescuer()
        let controller = ArchiveSettingsController(
            store: temporary.store,
            onPauseWatcher: { events.append("pause") },
            onResumeWatcher: { flush in events.append("resume:\(flush)") },
            onDidImport: { events.append("reload") },
            backlogRescue: rescuer
        )

        #expect(controller.hasStoredBackfillToken == false)
        controller.backfillTokenInput = "ghp_test_secret_token"
        controller.saveBackfillToken()
        #expect(controller.backfillTokenInput.isEmpty)
        #expect(controller.hasStoredBackfillToken == true)
        #expect(controller.backfillTokenStatusMessage == "Token saved in Keychain.")

        controller.backfillAccountIdentifier = "octocat"
        await controller.runBackfill(dryRun: true)
        #expect(events.isEmpty)
        #expect(controller.backfillResultSummary == "Ready to save 2 new items (1 already saved).")

        await controller.runBackfill(dryRun: false)
        #expect(events == ["pause", "reload", "resume:false"])
        #expect(controller.backfillResultSummary == "Saved 2 of 3 (1 already saved).")

        controller.removeBackfillToken()
        #expect(controller.hasStoredBackfillToken == false)
        #expect(controller.backfillTokenStatusMessage == "Token removed from Keychain.")
    }

    @Test func discordPackageDirectoryImportsIntoExplicitTargetReactionWithSourceNotice() async throws {
        let temporary = try TemporaryStore()
        let channelDir = temporary.directory.appending(path: "c23456789012345678", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: channelDir, withIntermediateDirectories: true)
        try Data(#"{"id":"234567890123456789","type":"GUILD_TEXT","name":"inspo","guild":{"id":"123456789012345678"}}"#.utf8)
            .write(to: channelDir.appending(path: "channel.json"))
        try Data(#"[{"ID":"345678901234567890","Timestamp":"2026-11-10 09:00:00","Contents":"Keep this UI pattern","Attachments":""}]"#.utf8)
            .write(to: channelDir.appending(path: "messages.json"))

        let love = Reaction.standard[1]
        let controller = ArchiveSettingsController(store: temporary.store)
        controller.selectedTargetReactionID = love.id
        await controller.selectFile(channelDir)

        #expect(controller.selectedFormat == .discordArchiveJSON)
        #expect(controller.previewSourceNotice == DiscordArchiveParser.dataPackageNotice)
        #expect(controller.previewReport?.importedCount == 1)

        await controller.runImport()
        #expect(controller.lastImportReport?.importedCount == 1)
        let items = try temporary.store.items()
        #expect(items.count == 1)
        #expect(items[0].reactionIdentifier == love.id)
        if case .text(let savedText) = items[0].payload {
            #expect(savedText == "Keep this UI pattern")
        } else {
            Issue.record("Expected .text item from Discord Data Package import.")
        }
    }

    private func waitUntil(condition: @escaping @MainActor () async -> Bool) async throws {
        for _ in 0..<50 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for async condition.")
    }
}

private enum MockLicenseError: Error, LocalizedError {
    case invalid

    var errorDescription: String? {
        "License key signature is invalid."
    }
}

private final class MutableLicenseProvider: LicenseProviding, @unchecked Sendable {
    private let lock = NSLock()
    let isConfigured: Bool
    private var currentStatus: LicenseStatus
    private var observers: [UUID: @Sendable (LicenseStatus) -> Void] = [:]

    init(isConfigured: Bool, status: LicenseStatus) {
        self.isConfigured = isConfigured
        self.currentStatus = status
    }

    var status: LicenseStatus { lock.withLock { currentStatus } }
    var observerCount: Int { lock.withLock { observers.count } }

    func preview(key: String) throws -> LicenseStatus {
        guard key == "VALID-KEY" else { throw MockLicenseError.invalid }
        return .licensed(edition: "Pro v1", email: "user@example.com")
    }

    @discardableResult
    func activate(key: String) throws -> LicenseStatus {
        let next = try preview(key: key)
        let handlers: [@Sendable (LicenseStatus) -> Void] = lock.withLock {
            currentStatus = next
            return Array(observers.values)
        }
        for handler in handlers { handler(next) }
        return next
    }

    func deactivate() throws {
        let handlers: [@Sendable (LicenseStatus) -> Void] = lock.withLock {
            currentStatus = .unlicensed
            return Array(observers.values)
        }
        for handler in handlers { handler(.unlicensed) }
    }

    @discardableResult
    func addStatusObserver(_ observer: @escaping @Sendable (LicenseStatus) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = observer }
        return id
    }

    func removeStatusObserver(_ id: UUID) {
        lock.withLock { _ = observers.removeValue(forKey: id) }
    }
}

private actor RecordingStoreIndexer: StoreIndexing {
    private(set) var refreshPolicyCount = 0
    private var status: StoreIndexStatus
    private nonisolated(unsafe) var observers: [UUID: @Sendable (StoreIndexStatus) -> Void] = [:]
    private let lock = NSLock()

    init(initialStatus: StoreIndexStatus = .idle) {
        self.status = initialStatus
    }

    var observerCount: Int { lock.withLock { observers.count } }
    var currentStatus: StoreIndexStatus { status }

    func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
    func pause() async {}
    func resume() async {}
    func stop() async {}

    func refreshPolicy() async {
        refreshPolicyCount += 1
    }

    func emit(_ next: StoreIndexStatus) {
        status = next
        let handlers = lock.withLock { Array(observers.values) }
        for handler in handlers { handler(next) }
    }

    nonisolated func addStatusObserver(_ observer: @escaping @Sendable (StoreIndexStatus) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = observer }
        return id
    }

    nonisolated func removeStatusObserver(_ id: UUID) {
        lock.withLock { _ = observers.removeValue(forKey: id) }
    }
}

private struct StubEnrichmentReader: EnrichmentReading {
    func ocrText(for itemID: ItemID) -> String? { nil }
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
}

private final class MockMarkdownExporter: MarkdownExporting, @unchecked Sendable {
    private let lock = NSLock()
    var isAvailable: Bool = true
    var nextMediaCopiedCount = 0
    var errorToThrow: (any Error)?
    private(set) var lastCallWasMainThread: Bool?
    private(set) var lastCopyMedia: Bool?
    private(set) var lastItemCount: Int?

    func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String? { nil }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        to destinationDirectory: URL,
        copyMedia: Bool
    ) throws -> MarkdownExportReport {
        let isMain = Thread.isMainThread
        let (error, mediaCopiedCount) = lock.withLock {
            lastCallWasMainThread = isMain
            lastCopyMedia = copyMedia
            lastItemCount = snapshot.items.count
            return (errorToThrow, nextMediaCopiedCount)
        }
        if let error { throw error }
        return MarkdownExportReport(
            writtenCount: snapshot.items.count,
            mediaCopiedCount: mediaCopiedCount,
            destinationDirectory: destinationDirectory
        )
    }
}

private final class MockV2MarkdownExporter: MarkdownExporting, @unchecked Sendable {
    private let lock = NSLock()
    let isAvailable = true
    private(set) var lastOptions: MarkdownExportOptions?

    func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String? { nil }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        to destinationDirectory: URL,
        copyMedia: Bool
    ) throws -> MarkdownExportReport {
        MarkdownExportReport(writtenCount: 0, mediaCopiedCount: 0, destinationDirectory: destinationDirectory)
    }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        to destinationDirectory: URL,
        options: MarkdownExportOptions
    ) throws -> MarkdownExportReport {
        lock.withLock { lastOptions = options }
        return MarkdownExportReport(
            writtenCount: 1,
            updatedCount: 2,
            skippedCount: 3,
            mediaCopiedCount: 0,
            mediaClonedCount: 4,
            destinationDirectory: destinationDirectory
        )
    }
}

private final class MockBacklogRescuer: BacklogRescuing, @unchecked Sendable {
    private let lock = NSLock()
    let isAvailable = true
    private var tokens: [BacklogBackfillSource: String] = [:]

    func hasStoredToken(for source: BacklogBackfillSource) -> Bool {
        lock.withLock { tokens[source] != nil }
    }

    func saveToken(_ token: String, for source: BacklogBackfillSource) throws {
        lock.withLock { tokens[source] = token }
    }

    func deleteToken(for source: BacklogBackfillSource) throws {
        _ = lock.withLock { tokens.removeValue(forKey: source) }
    }

    func runBackfill(
        _ request: BacklogBackfillRequest,
        in store: ItemStore,
        onProgress: @escaping @Sendable (BacklogBackfillProgress) -> Void
    ) async throws -> ImportReport {
        onProgress(BacklogBackfillProgress(pagesFetched: 1, entriesDiscovered: 3, statusMessage: "Fetched page 1…"))
        return ImportReport(totalCandidates: 3, leftOutCount: 0, importedCount: 2, skippedDuplicateCount: 1)
    }
}
