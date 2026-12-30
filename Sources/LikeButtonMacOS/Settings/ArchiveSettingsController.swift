// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation

/// Imports a personal archive into the store's folders, exports Markdown vaults, and
/// coordinates opt-in content indexing (Settings, Import & Export).
@MainActor
@Observable
final class ArchiveSettingsController {
    @ObservationIgnored private let storeProvider: () -> ItemStore
    @ObservationIgnored private let sessionProvider: () -> StoreSession?
    @ObservationIgnored private let reactionsProvider: (() -> [Reaction])?
    @ObservationIgnored private var previewRevision: UInt64 = 0
    @ObservationIgnored private let settings: HostSettingsStore?
    /// What the paid capabilities offer now; the settings ask it, never the license.
    let features: ProFeatures
    @ObservationIgnored let indexing: any StoreIndexing
    private var enrichment: any EnrichmentReading { features.capabilities.enrichment }
    private var semantic: any SemanticScoring { features.capabilities.semantic }
    private var markdownExport: any MarkdownExporting { features.capabilities.markdownExport }
    private var backlogRescue: any BacklogRescuing { features.capabilities.backlogRescue }

    var store: ItemStore { storeProvider() }
    var selectedFormat: ArchiveImportFormat = .bookmarksHTML {
        didSet { if selectedFormat != oldValue { invalidatePreview() } }
    }
    var selectedTargetReactionID: ReactionID? {
        didSet { if selectedTargetReactionID != oldValue { invalidatePreview() } }
    }
    var selectedFileURL: URL? {
        didSet { if selectedFileURL != oldValue { invalidatePreview() } }
    }
    var previewReport: ImportReport?
    var previewSourceNotice: String?
    var lastImportReport: ImportReport?
    var lastError: String?
    var isImporting = false

    /// Non-external button reactions available as explicit destinations for bookmark and Discord imports.
    var availableDestinationReactions: [Reaction] {
        let existing = reactionsProvider?() ?? store.reactions()
        return (existing.isEmpty ? Reaction.standard : existing).filter { !$0.isExternal }
    }

    var exportDestinationURL: URL?
    var exportMediaMode: MarkdownExportMediaMode = .cloneOrCopy
    var exportReactionSubfolders = false
    var exportRelatedWikilinks = true
    var exportIncrementalManagedBlocks = true
    var exportFileNameTemplate = ""
    var isExporting = false
    var lastExportReport: MarkdownExportReport?
    var exportError: String?

    var selectedBackfillSource: BacklogBackfillSource = .githubStars {
        didSet {
            if selectedBackfillSource != oldValue {
                backfillTokenInput = ""
                backfillTokenStatusMessage = nil
                backfillError = nil
                lastBackfillReport = nil
                refreshBackfillTokenStatus()
            }
        }
    }
    var backfillAccountIdentifier = ""
    var backfillTokenInput = ""
    private(set) var hasStoredBackfillToken = false
    var isRunningBackfill = false
    var backfillProgressMessage: String?
    var lastBackfillReport: ImportReport?
    var lastBackfillWasDryRun = false
    var backfillError: String?
    var backfillTokenStatusMessage: String?

    var copyMediaOnExport: Bool {
        get { exportMediaMode != .none }
        set { exportMediaMode = newValue ? .cloneOrCopy : .none }
    }

    private(set) var indexStatus: StoreIndexStatus = .idle
    @ObservationIgnored private var cachedLinkIndexingEnabled = false
    @ObservationIgnored private var cachedAutoSaveLinkSnapshots = false
    @ObservationIgnored private var didReceiveIndexStatusUpdate = false
    @ObservationIgnored private nonisolated(unsafe) var indexingObserverID: UUID?

    @ObservationIgnored private let onPauseWatcher: () -> Void
    @ObservationIgnored private let onResumeWatcher: (Bool) -> Void
    @ObservationIgnored private let onDidImport: () -> Void
    @ObservationIgnored var receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog? = {
        CaptureReceiptLog.defaultLog(for: $0)
    }

    init(
        storeProvider: @escaping () -> ItemStore,
        sessionProvider: @escaping () -> StoreSession? = { nil },
        reactionsProvider: (() -> [Reaction])? = nil,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {},
        settings: HostSettingsStore? = nil,
        features: ProFeatures
    ) {
        self.storeProvider = storeProvider
        self.sessionProvider = sessionProvider
        self.reactionsProvider = reactionsProvider
        self.onPauseWatcher = onPauseWatcher
        self.onResumeWatcher = onResumeWatcher
        self.onDidImport = onDidImport
        self.settings = settings
        self.features = features
        self.indexing = features.capabilities.indexing
        let initialSettings = settings?.read()
        self.cachedLinkIndexingEnabled = initialSettings?.linkIndexingEnabled ?? false
        self.cachedAutoSaveLinkSnapshots = initialSettings?.autoSaveLinkSnapshots ?? false
        self.hasStoredBackfillToken = features.capabilities.backlogRescue.hasStoredToken(for: selectedBackfillSource)

        features.observe { [weak self] in self?.refreshBackfillTokenStatus() }
        self.indexingObserverID = indexing.addStatusObserver { [weak self] nextStatus in
            deliverToMainActor {
                guard let self else { return }
                self.didReceiveIndexStatusUpdate = true
                self.indexStatus = nextStatus
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let initialStatus = await self.indexing.currentStatus
            if !self.didReceiveIndexStatusUpdate {
                self.indexStatus = initialStatus
            }
        }
    }

    deinit {
        if let indexingObserverID {
            indexing.removeStatusObserver(indexingObserverID)
        }
    }

    var linkIndexingEnabled: Bool {
        get {
            access(keyPath: \.linkIndexingEnabled)
            return cachedLinkIndexingEnabled
        }
        set {
            guard newValue != cachedLinkIndexingEnabled else { return }
            withMutation(keyPath: \.linkIndexingEnabled) {
                if let settings {
                    settings.mutateLoggingFailure { $0.linkIndexingEnabled = newValue }
                    cachedLinkIndexingEnabled = settings.read().linkIndexingEnabled
                } else {
                    cachedLinkIndexingEnabled = newValue
                }
            }
            let indexing = self.indexing
            Task { await indexing.refreshPolicy() }
        }
    }

    var autoSaveLinkSnapshots: Bool {
        get {
            access(keyPath: \.autoSaveLinkSnapshots)
            return cachedAutoSaveLinkSnapshots
        }
        set {
            guard newValue != cachedAutoSaveLinkSnapshots else { return }
            withMutation(keyPath: \.autoSaveLinkSnapshots) {
                if let settings {
                    settings.mutateLoggingFailure { $0.autoSaveLinkSnapshots = newValue }
                    cachedAutoSaveLinkSnapshots = settings.read().autoSaveLinkSnapshots
                } else {
                    cachedAutoSaveLinkSnapshots = newValue
                }
            }
            let indexing = self.indexing
            Task { await indexing.refreshPolicy() }
        }
    }

    var previewSummary: String? {
        guard let report = previewReport else { return nil }
        let saved = report.skippedDuplicateCount
        let ready = switch report.importedCount {
        case 0: String(localized: "All \(report.totalCandidates) entries are already saved.", bundle: .module)
        case 1: String(localized: "Ready to import 1 new item (\(saved) already saved).", bundle: .module)
        case let planned: String(localized: "Ready to import \(planned) new items (\(saved) already saved).", bundle: .module)
        }
        return [ready, Self.leftOutSentence(report)].compactMap { $0 }.joined(separator: " ")
    }

    var importResultSummary: String? {
        guard let report = lastImportReport else { return nil }
        let result = report.failedCount > 0
            ? String(localized: "Imported \(report.importedCount) of \(report.totalCandidates) (\(report.skippedDuplicateCount) already saved, \(report.failedCount) failed)", bundle: .module)
            : String(localized: "Imported \(report.importedCount) of \(report.totalCandidates) (\(report.skippedDuplicateCount) already saved)", bundle: .module)
        return [result, Self.leftOutSentence(report), Self.firstFailureSentence(report)].compactMap { $0 }.joined(separator: ". ")
    }

    var exportResultSummary: String? {
        guard let report = lastExportReport else { return nil }
        let folder = report.destinationDirectory.lastPathComponent
        let notDownloaded: String? = switch report.notDownloadedCount {
        case 0: nil
        case 1: String(localized: "1 item was not on this Mac, and is exported once it is.", bundle: .module)
        case let count: String(localized: "\(count) items were not on this Mac, and are exported once they are.", bundle: .module)
        }
        return [summary(of: report, in: folder), notDownloaded].compactMap { $0 }.joined(separator: " ")
    }

    private func summary(of report: MarkdownExportReport, in folder: String) -> String {
        if report.updatedCount == 0 && report.skippedCount == 0 && report.mediaClonedCount == 0 {
            let items = LocalizedCount.items(report.writtenCount)
            if report.mediaCopiedCount > 0 {
                let media = report.mediaCopiedCount == 1 ? String(localized: "1 media file", bundle: .module) : String(localized: "\(report.mediaCopiedCount) media files", bundle: .module)
                return String(localized: "Exported \(items) and \(media) to \(folder).", bundle: .module)
            }
            return String(localized: "Exported \(items) to \(folder).", bundle: .module)
        }

        var noteParts: [String] = []
        if report.writtenCount > 0 { noteParts.append(String(localized: "\(report.writtenCount) created", bundle: .module)) }
        if report.updatedCount > 0 { noteParts.append(String(localized: "\(report.updatedCount) updated", bundle: .module)) }
        if report.skippedCount > 0 { noteParts.append(String(localized: "\(report.skippedCount) unchanged", bundle: .module)) }
        if noteParts.isEmpty { noteParts.append(LocalizedCount.items(0)) }

        var mediaParts: [String] = []
        if report.mediaClonedCount > 0 { mediaParts.append(String(localized: "\(report.mediaClonedCount) cloned", bundle: .module)) }
        if report.mediaCopiedCount > 0 { mediaParts.append(String(localized: "\(report.mediaCopiedCount) copied", bundle: .module)) }

        let notes = noteParts.joined(separator: ", ")
        guard !mediaParts.isEmpty else { return String(localized: "Exported to \(folder): \(notes).", bundle: .module) }
        return String(localized: "Exported to \(folder): \(notes) (\(mediaParts.joined(separator: ", ")) media).", bundle: .module)
    }

    var backfillResultSummary: String? {
        guard let report = lastBackfillReport else { return nil }
        let saved = report.skippedDuplicateCount
        if lastBackfillWasDryRun {
            return switch report.importedCount {
            case 0: String(localized: "All \(report.totalCandidates) entries are already saved.", bundle: .module)
            case 1: String(localized: "Ready to save 1 new item (\(saved) already saved).", bundle: .module)
            case let planned: String(localized: "Ready to save \(planned) new items (\(saved) already saved).", bundle: .module)
            }
        }
        let result = report.failedCount > 0
            ? String(localized: "Saved \(report.importedCount) of \(report.totalCandidates) (\(saved) already saved, \(report.failedCount) failed).", bundle: .module)
            : String(localized: "Saved \(report.importedCount) of \(report.totalCandidates) (\(saved) already saved).", bundle: .module)
        return [result, Self.firstFailureSentence(report)].compactMap { $0 }.joined(separator: " ")
    }

    private static func firstFailureSentence(_ report: ImportReport) -> String? {
        report.failures.first.map { String(localized: "\($0.label) was not saved: \($0.reason)", bundle: .module) }
    }

    var ocrIndexSummary: String {
        Self.indexCountSummary(indexed: indexStatus.ocrIndexedCount, pending: indexStatus.pendingOCRCount)
    }

    var linkIndexSummary: String {
        Self.indexCountSummary(indexed: indexStatus.linkIndexedCount, pending: indexStatus.pendingLinkCount)
    }

    private static func indexCountSummary(indexed: Int, pending: Int) -> String {
        if pending > 0 {
            return String(localized: "\(indexed) indexed, \(pending) remaining", bundle: .module)
        }
        return String(localized: "\(indexed) indexed", bundle: .module)
    }

    /// How many of the archive's records were left out, if any were.
    private static func leftOutSentence(_ report: ImportReport) -> String? {
        let count = report.leftOutCount
        guard count > 0 else { return nil }
        return count == 1
            ? String(localized: "1 entry was left out: not a web page, or unreadable.", bundle: .module)
            : String(localized: "\(count) entries were left out: not a web page, or unreadable.", bundle: .module)
    }

    func storeDidChange() {
        selectedTargetReactionID = nil
        selectedFileURL = nil
        invalidatePreview()
    }

    private func invalidatePreview() {
        previewRevision &+= 1
        previewReport = nil
        previewSourceNotice = nil
        lastImportReport = nil
        lastError = nil
    }

    func selectFile(_ url: URL) async {
        selectedFileURL = url
        await previewSelectedArchive()
    }

    func previewSelectedArchive() async {
        guard let url = selectedFileURL, !isImporting else { return }
        invalidatePreview()
        let revision = previewRevision
        let sessionID = sessionProvider()?.id
        do {
            let result = try await processArchive(url, in: store, dryRun: true)
            guard previewRevision == revision, sessionProvider()?.id == sessionID else { return }
            selectedFormat = result.format
            previewSourceNotice = result.sourceNotice
            previewReport = result.report
        } catch {
            guard previewRevision == revision, sessionProvider()?.id == sessionID else { return }
            lastError = error.localizedDescription
        }
    }

    func runImport() async {
        guard let url = selectedFileURL, !isImporting else { return }
        invalidatePreview()
        let revision = previewRevision
        let session = sessionProvider()
        let store = self.store
        isImporting = true
        if let session { session.pauseWatcher() } else { onPauseWatcher() }
        var flushChanges = true
        defer {
            isImporting = false
            if let session {
                session.resumeWatcher(flushChanges: true)
                // This is needed even if the watcher could not run or an import threw
                // after earlier entries were committed.
                session.requestReload(preparing: true)
            } else {
                onResumeWatcher(flushChanges)
            }
        }
        do {
            let result = try await processArchive(url, in: store, dryRun: false)
            if let log = receiptLogProvider(store.rootDirectory) {
                let targetReaction = selectedTargetReactionID ?? Reaction.standard.first?.id ?? ReactionID("heart")
                log.append(
                    CaptureReceipt(
                        method: .archiveImport,
                        reactionID: targetReaction,
                        itemKind: "archive",
                        itemCount: result.report.importedCount,
                        outcome: .importedSummary,
                        omittedMediaCount: result.report.failedCount,
                        skippedCount: result.report.skippedDuplicateCount
                    ),
                    storeID: store.identity,
                    sessionKey: NativeMessagingHost.storePath(of: store.rootDirectory)
                )
            }
            if session == nil {
                flushChanges = false
                onDidImport()
            }
            guard previewRevision == revision, sessionProvider()?.id == session?.id else { return }
            selectedFormat = result.format
            lastImportReport = result.report
        } catch {
            guard previewRevision == revision, sessionProvider()?.id == session?.id else { return }
            lastError = error.localizedDescription
        }
    }

    private func processArchive(
        _ source: URL, in store: ItemStore, dryRun: Bool
    ) async throws -> (format: ArchiveImportFormat, sourceNotice: String?, report: ImportReport) {
        let format = selectedFormat
        let target = selectedTargetReactionID
        return try await Task.detached(priority: .userInitiated) {
            let (detected, archive) = try ArchiveImporter.load(from: source, preferredFormat: format)
            let report = try ArchiveImportCoordinator().run(archive, in: store, targetReactionID: target, dryRun: dryRun)
            return (detected, archive.sourceNotice, report)
        }.value
    }

    func selectExportDestination(_ url: URL) {
        exportError = nil
        lastExportReport = nil
        exportDestinationURL = url
    }

    func runMarkdownExport() async {
        guard let destination = exportDestinationURL, !isExporting else { return }
        guard features.isMarkdownExportAvailable else {
            exportError = ProCapabilityError.unconfigured.localizedDescription
            return
        }
        exportError = nil
        lastExportReport = nil
        isExporting = true
        defer { isExporting = false }

        let store = self.store
        let enrichment = self.enrichment
        let semantic = self.semantic
        let markdownExport = self.markdownExport
        let trimmedTemplate = self.exportFileNameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = MarkdownExportOptions(
            mediaMode: self.exportMediaMode,
            preserveReactionSubfolders: self.exportReactionSubfolders,
            includeRelatedWikilinks: self.exportRelatedWikilinks,
            incrementalManagedBlocks: self.exportIncrementalManagedBlocks,
            fileNameTemplate: trimmedTemplate.isEmpty ? nil : trimmedTemplate
        )
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try StoreLocation.prepareExportDirectory(
                    destination,
                    outside: store.rootDirectory,
                    additionalProtectedRoots: store.mountedBindings().map(\.rootDirectory)
                )
                let snapshot = store.snapshot(preparing: false)
                return try markdownExport.exportVault(
                    snapshot: snapshot,
                    store: store,
                    enrichment: enrichment,
                    semantic: semantic,
                    to: destination,
                    options: options
                )
            }.value
            lastExportReport = report
        } catch {
            exportError = error.localizedDescription
        }
    }

    func refreshBackfillTokenStatus() {
        hasStoredBackfillToken = backlogRescue.hasStoredToken(for: selectedBackfillSource)
    }

    func saveBackfillToken() {
        backfillError = nil
        backfillTokenStatusMessage = nil
        do {
            try backlogRescue.saveToken(backfillTokenInput, for: selectedBackfillSource)
            backfillTokenInput = ""
            hasStoredBackfillToken = backlogRescue.hasStoredToken(for: selectedBackfillSource)
            backfillTokenStatusMessage = String(localized: "Token saved in Keychain.", bundle: .module)
        } catch {
            backfillError = error.localizedDescription
        }
    }

    func removeBackfillToken() {
        backfillError = nil
        backfillTokenStatusMessage = nil
        do {
            try backlogRescue.deleteToken(for: selectedBackfillSource)
            hasStoredBackfillToken = backlogRescue.hasStoredToken(for: selectedBackfillSource)
            backfillTokenStatusMessage = String(localized: "Token removed from Keychain.", bundle: .module)
        } catch {
            backfillError = error.localizedDescription
        }
    }

    func runBackfill(dryRun: Bool) async {
        guard !isRunningBackfill else { return }
        guard features.isBacklogRescueAvailable else {
            backfillError = ProCapabilityError.unconfigured.localizedDescription
            return
        }

        let request = BacklogBackfillRequest(
            source: selectedBackfillSource,
            accountIdentifier: backfillAccountIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
            dryRun: dryRun
        )
        let store = self.store
        let session = dryRun ? nil : sessionProvider()
        let rescuer = self.backlogRescue

        backfillError = nil
        lastBackfillReport = nil
        lastBackfillWasDryRun = dryRun
        backfillProgressMessage = dryRun ? String(localized: "Fetching preview…", bundle: .module) : String(localized: "Starting backfill…", bundle: .module)
        isRunningBackfill = true

        if !dryRun {
            if let session { session.pauseWatcher() } else { onPauseWatcher() }
        }
        var flushChanges = true
        defer {
            isRunningBackfill = false
            backfillProgressMessage = nil
            if !dryRun {
                if let session {
                    session.resumeWatcher(flushChanges: true)
                    session.requestReload(preparing: true)
                } else {
                    onResumeWatcher(flushChanges)
                }
            }
        }

        do {
            let report = try await Task.detached(priority: .userInitiated) { [weak self] in
                try await rescuer.runBackfill(request, in: store) { progress in
                    deliverToMainActor {
                        self?.backfillProgressMessage = progress.statusMessage
                    }
                }
            }.value
            if !dryRun, session == nil {
                flushChanges = false
                onDidImport()
            }
            lastBackfillReport = report
        } catch {
            backfillError = error.localizedDescription
        }
    }
}
