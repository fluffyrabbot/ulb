// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation

/// Runs `work` synchronously on `@MainActor` when already on the main thread, or hops
/// to `@MainActor` asynchronously from background threads.
func deliverToMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(work)
    } else {
        Task { @MainActor in work() }
    }
}

/// Imports a personal archive into the store's folders, exports Markdown vaults, and
/// coordinates opt-in content indexing (Settings, Import & Export).
@MainActor
@Observable
final class ArchiveSettingsController {
    @ObservationIgnored private let storeProvider: () -> ItemStore
    @ObservationIgnored private let settings: HostSettingsStore?
    @ObservationIgnored let enrichment: any EnrichmentReading
    @ObservationIgnored let indexing: any StoreIndexing
    @ObservationIgnored let markdownExport: any MarkdownExporting
    @ObservationIgnored let license: any LicenseProviding

    var store: ItemStore { storeProvider() }
    var selectedFormat: ArchiveImportFormat = .bookmarksHTML
    var selectedTargetReactionID: ReactionID?
    var selectedFileURL: URL?
    var previewReport: ImportReport?
    var previewSourceNotice: String?
    var lastImportReport: ImportReport?
    var lastError: String?
    var isImporting = false

    /// Non-external button reactions available as explicit destinations for bookmark and Discord imports.
    var availableDestinationReactions: [Reaction] {
        let existing = store.reactions()
        return (existing.isEmpty ? Reaction.standard : existing).filter { !$0.isExternal }
    }

    var exportDestinationURL: URL?
    var copyMediaOnExport = true
    var isExporting = false
    var lastExportReport: MarkdownExportReport?
    var exportError: String?

    private(set) var licenseStatus: LicenseStatus
    private(set) var indexStatus: StoreIndexStatus = .idle
    @ObservationIgnored private var fallbackLinkIndexingEnabled = false
    @ObservationIgnored private var didReceiveIndexStatusUpdate = false
    @ObservationIgnored private nonisolated(unsafe) var licenseObserverID: UUID?
    @ObservationIgnored private nonisolated(unsafe) var indexingObserverID: UUID?

    @ObservationIgnored private let onPauseWatcher: () -> Void
    @ObservationIgnored private let onResumeWatcher: (Bool) -> Void
    @ObservationIgnored private let onDidImport: () -> Void

    init(
        storeProvider: @escaping () -> ItemStore,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {},
        settings: HostSettingsStore? = nil,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        license: any LicenseProviding = NoOpLicenseProvider()
    ) {
        self.storeProvider = storeProvider
        self.onPauseWatcher = onPauseWatcher
        self.onResumeWatcher = onResumeWatcher
        self.onDidImport = onDidImport
        self.settings = settings
        self.enrichment = enrichment
        self.indexing = indexing
        self.markdownExport = markdownExport
        self.license = license
        self.licenseStatus = license.status

        self.licenseObserverID = license.addStatusObserver { [weak self] nextStatus in
            deliverToMainActor {
                self?.licenseStatus = nextStatus
            }
        }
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

    convenience init(
        store: ItemStore,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {},
        settings: HostSettingsStore? = nil,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        license: any LicenseProviding = NoOpLicenseProvider()
    ) {
        self.init(
            storeProvider: { store },
            onPauseWatcher: onPauseWatcher,
            onResumeWatcher: onResumeWatcher,
            onDidImport: onDidImport,
            settings: settings,
            enrichment: enrichment,
            indexing: indexing,
            markdownExport: markdownExport,
            license: license
        )
    }

    deinit {
        if let licenseObserverID {
            license.removeStatusObserver(licenseObserverID)
        }
        if let indexingObserverID {
            indexing.removeStatusObserver(indexingObserverID)
        }
    }

    var isLicensed: Bool {
        if case .licensed = licenseStatus { return true }
        return false
    }

    var linkIndexingEnabled: Bool {
        get {
            access(keyPath: \.linkIndexingEnabled)
            return settings?.read().linkIndexingEnabled ?? fallbackLinkIndexingEnabled
        }
        set {
            let current = settings?.read().linkIndexingEnabled ?? fallbackLinkIndexingEnabled
            guard newValue != current else { return }
            withMutation(keyPath: \.linkIndexingEnabled) {
                if let settings {
                    settings.mutateLoggingFailure { $0.linkIndexingEnabled = newValue }
                } else {
                    fallbackLinkIndexingEnabled = newValue
                }
            }
            let indexing = self.indexing
            Task { await indexing.refreshPolicy() }
        }
    }

    var previewSummary: String? {
        guard let report = previewReport else { return nil }
        let planned = report.importedCount
        var summary = planned == 0
            ? "All \(report.totalCandidates) entries are already saved."
            : "Ready to import \(planned) new \(planned == 1 ? "item" : "items") (\(report.skippedDuplicateCount) already saved)."
        if let leftOut = Self.leftOutSentence(report) {
            summary += " " + leftOut
        }
        return summary
    }

    var importResultSummary: String? {
        guard let report = lastImportReport else { return nil }
        var summary = "Imported \(report.importedCount) of \(report.totalCandidates) (\(report.skippedDuplicateCount) already saved"
        if report.failedCount > 0 {
            summary += ", \(report.failedCount) failed"
        }
        summary += ")"
        if let leftOut = Self.leftOutSentence(report) {
            summary += ". " + leftOut
        }
        if let failure = report.failures.first {
            summary += ". \(failure.label) was not saved: \(failure.reason)"
        }
        return summary
    }

    var exportResultSummary: String? {
        guard let report = lastExportReport else { return nil }
        let itemsWord = report.writtenCount == 1 ? "item" : "items"
        let folder = report.destinationDirectory.lastPathComponent
        if report.mediaCopiedCount > 0 {
            let mediaWord = report.mediaCopiedCount == 1 ? "media file" : "media files"
            return "Exported \(report.writtenCount) \(itemsWord) and \(report.mediaCopiedCount) \(mediaWord) to \(folder)."
        }
        return "Exported \(report.writtenCount) \(itemsWord) to \(folder)."
    }

    var ocrIndexSummary: String {
        Self.indexCountSummary(indexed: indexStatus.ocrIndexedCount, pending: indexStatus.pendingOCRCount)
    }

    var linkIndexSummary: String {
        Self.indexCountSummary(indexed: indexStatus.linkIndexedCount, pending: indexStatus.pendingLinkCount)
    }

    private static func indexCountSummary(indexed: Int, pending: Int) -> String {
        if pending > 0 {
            return "\(indexed) indexed, \(pending) remaining"
        }
        return "\(indexed) indexed"
    }

    /// How many of the archive's records were left out, if any were.
    private static func leftOutSentence(_ report: ImportReport) -> String? {
        let count = report.leftOutCount
        guard count > 0 else { return nil }
        return "\(count) \(count == 1 ? "entry was" : "entries were") left out: not a web page, or unreadable."
    }

    func selectFile(_ url: URL) {
        lastError = nil
        lastImportReport = nil
        previewSourceNotice = nil
        selectedFileURL = url
        do {
            let (detected, archive) = try ArchiveImporter.load(from: url, preferredFormat: selectedFormat)
            selectedFormat = detected
            previewSourceNotice = archive.sourceNotice
            previewReport = try ArchiveImportCoordinator().run(
                archive,
                in: store,
                targetReactionID: selectedTargetReactionID,
                dryRun: true
            )
        } catch {
            previewReport = nil
            previewSourceNotice = nil
            lastError = error.localizedDescription
        }
    }

    func runImport() {
        guard let url = selectedFileURL, !isImporting else { return }
        lastError = nil
        isImporting = true
        onPauseWatcher()
        // An import that stopped partway may have saved some entries: the watcher
        // passes on the changes it held back, so the history shows them.
        var shouldFlushWatcher = true
        defer {
            isImporting = false
            onResumeWatcher(shouldFlushWatcher)
        }
        do {
            let (detected, archive) = try ArchiveImporter.load(from: url, preferredFormat: selectedFormat)
            selectedFormat = detected
            lastImportReport = try ArchiveImportCoordinator().run(
                archive,
                in: store,
                targetReactionID: selectedTargetReactionID
            )
            previewReport = nil
            previewSourceNotice = nil
            shouldFlushWatcher = false
            onDidImport()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func selectExportDestination(_ url: URL) {
        exportError = nil
        lastExportReport = nil
        exportDestinationURL = url
    }

    func runMarkdownExport() async {
        guard let destination = exportDestinationURL, !isExporting else { return }
        guard markdownExport.isAvailable else {
            exportError = ProCapabilityError.unconfigured.localizedDescription
            return
        }
        exportError = nil
        lastExportReport = nil
        isExporting = true
        defer { isExporting = false }

        let store = self.store
        let enrichment = self.enrichment
        let markdownExport = self.markdownExport
        let copyMedia = self.copyMediaOnExport
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try StoreLocation.prepareExportDirectory(destination, outside: store.rootDirectory)
                let snapshot = store.snapshot(preparing: false)
                return try markdownExport.exportVault(
                    snapshot: snapshot,
                    store: store,
                    enrichment: enrichment,
                    to: destination,
                    copyMedia: copyMedia
                )
            }.value
            lastExportReport = report
        } catch {
            exportError = error.localizedDescription
        }
    }
}
