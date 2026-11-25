import Foundation
import LikeButtonCore
import Observation

/// Manages OCR index status actions and deduplicated personal archive imports in Settings -> Archive.
@MainActor
@Observable
final class ArchiveSettingsController {
    let store: ItemStore
    let catalog: ReactionCatalog
    let isArchiveImportUnlocked: Bool
    let isOCRAvailable: Bool

    var enrichmentStatus: EnrichmentStatus
    var selectedFormat: ArchiveImportFormat = .bookmarksHTML
    var selectedFileURL: URL?
    var previewReport: ImportReport?
    var lastImportReport: ImportReport?
    var lastError: String?
    var isImporting = false

    @ObservationIgnored private let onRebuildIndex: () -> Void
    @ObservationIgnored private let onPauseWatcher: () -> Void
    @ObservationIgnored private let onResumeWatcher: (Bool) -> Void
    @ObservationIgnored private let onDidImport: () -> Void

    init(
        store: ItemStore,
        catalog: ReactionCatalog,
        isArchiveImportUnlocked: Bool = false,
        isOCRAvailable: Bool = false,
        enrichmentStatus: EnrichmentStatus = .idle,
        onRebuildIndex: @escaping () -> Void = {},
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {}
    ) {
        self.store = store
        self.catalog = catalog
        self.isArchiveImportUnlocked = isArchiveImportUnlocked
        self.isOCRAvailable = isOCRAvailable
        self.enrichmentStatus = enrichmentStatus
        self.onRebuildIndex = onRebuildIndex
        self.onPauseWatcher = onPauseWatcher
        self.onResumeWatcher = onResumeWatcher
        self.onDidImport = onDidImport
    }

    var effectiveImportLimit: Int? {
        isArchiveImportUnlocked ? nil : ArchiveImportCoordinator.freeSampleLimit
    }

    var indexStatusSummary: String {
        guard isOCRAvailable else { return "Available in Pro" }
        if enrichmentStatus.isIndexing {
            return "Indexing \(enrichmentStatus.pendingOCRCount) remaining…"
        }
        return "Indexed \(enrichmentStatus.ocrIndexedCount) of \(enrichmentStatus.catalogItemCount) items"
    }

    var previewSummary: String? {
        guard let report = previewReport else { return nil }
        let limit = effectiveImportLimit
        let planned = limit.map { min(report.importedCount, $0) } ?? report.importedCount
        if planned == 0 {
            return "All \(report.totalCandidates) entries are already saved."
        }
        if let limit, report.importedCount > limit {
            return "Ready to import \(planned) of \(report.importedCount) new items (free sample limit: \(limit); \(report.skippedDuplicateCount) already saved)."
        }
        return "Ready to import \(planned) new \(planned == 1 ? "item" : "items") (\(report.skippedDuplicateCount) already saved)."
    }

    var importResultSummary: String? {
        guard let report = lastImportReport else { return nil }
        var summary = "Imported \(report.importedCount) of \(report.totalCandidates) (\(report.skippedDuplicateCount) already saved"
        if report.failedCount > 0 {
            summary += ", \(report.failedCount) failed"
        }
        summary += ")"
        if report.wasCappedByLimit, let limit = effectiveImportLimit {
            summary += " — capped at free sample limit of \(limit)."
        }
        return summary
    }

    func selectFile(_ url: URL) {
        lastError = nil
        lastImportReport = nil
        selectedFileURL = url
        do {
            let data = try Data(contentsOf: url)
            if let detected = ArchiveImporter.detectFormat(fileName: url.lastPathComponent, data: data) {
                selectedFormat = detected
            }
            let entries = try ArchiveImporter.parse(data, format: selectedFormat)
            previewReport = ArchiveImportCoordinator().preview(entries: entries, in: store)
        } catch {
            previewReport = nil
            lastError = error.localizedDescription
        }
    }

    func runImport() {
        guard let url = selectedFileURL, !isImporting else { return }
        lastError = nil
        isImporting = true
        onPauseWatcher()
        var shouldFlushWatcher = false
        defer {
            isImporting = false
            onResumeWatcher(shouldFlushWatcher)
        }
        do {
            let data = try Data(contentsOf: url)
            let entries = try ArchiveImporter.parse(data, format: selectedFormat)
            let report = try ArchiveImportCoordinator().run(
                entries: entries,
                in: store,
                options: ImportOptions(itemLimit: effectiveImportLimit, dryRun: false)
            )
            lastImportReport = report
            previewReport = nil
            shouldFlushWatcher = false
            onDidImport()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func rebuildIndex() {
        onRebuildIndex()
    }
}
