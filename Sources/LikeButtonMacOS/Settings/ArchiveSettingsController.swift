import Foundation
import LikeButtonCore
import Observation

/// Imports a personal archive into the store's folders, leaving out what is already saved (Settings, Archive).
@MainActor
@Observable
final class ArchiveSettingsController {
    let store: ItemStore
    var selectedFormat: ArchiveImportFormat = .bookmarksHTML
    var selectedFileURL: URL?
    var previewReport: ImportReport?
    var lastImportReport: ImportReport?
    var lastError: String?
    var isImporting = false

    @ObservationIgnored private let onPauseWatcher: () -> Void
    @ObservationIgnored private let onResumeWatcher: (Bool) -> Void
    @ObservationIgnored private let onDidImport: () -> Void

    init(
        store: ItemStore,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onPauseWatcher = onPauseWatcher
        self.onResumeWatcher = onResumeWatcher
        self.onDidImport = onDidImport
    }

    var previewSummary: String? {
        guard let report = previewReport else { return nil }
        let planned = report.importedCount
        if planned == 0 {
            return "All \(report.totalCandidates) entries are already saved."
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
                options: ImportOptions(dryRun: false)
            )
            lastImportReport = report
            previewReport = nil
            shouldFlushWatcher = false
            onDidImport()
        } catch {
            lastError = error.localizedDescription
        }
    }
}
