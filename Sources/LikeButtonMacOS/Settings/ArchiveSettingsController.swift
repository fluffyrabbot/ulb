import Foundation
import LikeButtonCore
import Observation

/// Imports a personal archive into the store's folders, leaving out what is already saved (Settings, Archive).
@MainActor
@Observable
final class ArchiveSettingsController {
    @ObservationIgnored private let storeProvider: () -> ItemStore
    var store: ItemStore { storeProvider() }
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
        storeProvider: @escaping () -> ItemStore,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {}
    ) {
        self.storeProvider = storeProvider
        self.onPauseWatcher = onPauseWatcher
        self.onResumeWatcher = onResumeWatcher
        self.onDidImport = onDidImport
    }

    convenience init(
        store: ItemStore,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {}
    ) {
        self.init(
            storeProvider: { store },
            onPauseWatcher: onPauseWatcher,
            onResumeWatcher: onResumeWatcher,
            onDidImport: onDidImport
        )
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
            summary += ". \(failure.url.absoluteString) was not saved: \(failure.reason)"
        }
        return summary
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
        selectedFileURL = url
        do {
            let data = try Data(contentsOf: url)
            if let detected = ArchiveImporter.detectFormat(fileName: url.lastPathComponent, data: data) {
                selectedFormat = detected
            }
            let archive = try ArchiveImporter.parse(data, format: selectedFormat)
            previewReport = try ArchiveImportCoordinator().run(archive, in: store, dryRun: true)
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
        // An import that stopped partway may have saved some entries: the watcher
        // passes on the changes it held back, so the history shows them.
        var shouldFlushWatcher = true
        defer {
            isImporting = false
            onResumeWatcher(shouldFlushWatcher)
        }
        do {
            let data = try Data(contentsOf: url)
            let archive = try ArchiveImporter.parse(data, format: selectedFormat)
            lastImportReport = try ArchiveImportCoordinator().run(archive, in: store)
            previewReport = nil
            shouldFlushWatcher = false
            onDidImport()
        } catch {
            lastError = error.localizedDescription
        }
    }
}
