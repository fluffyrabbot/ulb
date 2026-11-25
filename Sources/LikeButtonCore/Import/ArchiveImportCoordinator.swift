import Foundation

/// Saves an archive's entries into the store's folders, leaving out those already
/// saved. A bookmark goes into the store's first reaction of its own; a reaction
/// given on a site is recorded as the browser records one, in that reaction's folder.
public struct ArchiveImportCoordinator: Sendable {
    public init() {}

    /// - Parameter dryRun: counts what would be saved and saves nothing, as a preview.
    public func run(_ archive: ParsedArchive, in store: ItemStore, dryRun: Bool = false) throws -> ImportReport {
        var deduplicator = try ImportDeduplicator(store: store)
        var report = ImportReport(totalCandidates: archive.entries.count, leftOutCount: archive.leftOutCount)
        let bookmarkReaction = store.reactions().first { !$0.isExternal }

        for entry in archive.entries {
            if deduplicator.isDuplicate(entry) {
                report.skippedDuplicateCount += 1
                continue
            }
            deduplicator.markImported(entry)
            if entry.external == nil, bookmarkReaction == nil {
                throw ArchiveImportError.noReactionsInStore
            }
            if dryRun {
                report.importedCount += 1
                continue
            }
            do {
                let saved = try save(entry, in: store, bookmarkReaction: bookmarkReaction)
                if saved.isEmpty {
                    // Recorded since the store was read, as by the browser meanwhile.
                    report.skippedDuplicateCount += 1
                } else {
                    report.importedCount += 1
                    report.importedItemIDs += saved.map(\.id)
                }
            } catch {
                report.failures.append(ImportReport.Failure(url: entry.url, reason: error.localizedDescription))
            }
        }
        return report
    }

    /// The items `entry` is saved as; none when its reaction on a site is already on record.
    private func save(_ entry: ImportedEntry, in store: ItemStore, bookmarkReaction: Reaction?) throws -> [Item] {
        if let external = entry.external {
            return try store.record(
                external.reaction,
                givenTo: external.subject,
                title: entry.title,
                copies: entry.text.map { [.words($0)] } ?? [],
                method: .archiveImport,
                date: entry.captureDate
            )
        }
        guard let bookmarkReaction else { throw ArchiveImportError.noReactionsInStore }
        return [try store.save(
            Capture(content: .link(entry.url), title: entry.title),
            reaction: bookmarkReaction,
            method: .archiveImport,
            date: entry.captureDate
        )]
    }
}
