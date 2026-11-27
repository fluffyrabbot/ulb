// SPDX-License-Identifier: MIT

import Foundation

/// Saves an archive's entries into the store's folders, leaving out those already
/// saved. Bookmarks go into the store's first non-external reaction; external site
/// reactions are recorded into their dedicated external reaction folders in `O(N)`.
public struct ArchiveImportCoordinator: Sendable {
    public init() {}

    /// - Parameter dryRun: counts what would be saved without mutating disk state.
    public func run(_ archive: ParsedArchive, in store: ItemStore, dryRun: Bool = false) throws -> ImportReport {
        guard archive.entries.count <= ArchiveImporter.maximumRecords else { throw ArchiveImportError.malformedArchive("Too many records.") }
        var deduplicator = try ImportDeduplicator(store: store)
        var report = ImportReport(totalCandidates: archive.entries.count, leftOutCount: archive.leftOutCount)
        let currentReactions = dryRun
            ? (store.reactionsIfPrepared() ?? Reaction.standard)
            : try store.prepareReactions()
        let bookmarkReaction = currentReactions.first { !$0.isExternal }
        var externalState: [ExternalReaction: (reaction: Reaction, keys: Set<String>)] = [:]

        for entry in archive.entries {
            guard WebURL(entry.url) != nil, entry.url.absoluteString.utf8.count <= LinkFile.maximumURLByteLength,
                  abs(entry.captureDate.timeIntervalSince1970) < 9e15 else { report.leftOutCount += 1; continue }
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
                let saved = try save(
                    entry,
                    in: store,
                    bookmarkReaction: bookmarkReaction,
                    externalState: &externalState
                )
                if saved.isEmpty {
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

    private func save(
        _ entry: ImportedEntry,
        in store: ItemStore,
        bookmarkReaction: Reaction?,
        externalState: inout [ExternalReaction: (reaction: Reaction, keys: Set<String>)]
    ) throws -> [Item] {
        if let external = entry.external {
            return try store.withStoreLock {
                var cached = externalState[external.reaction]
                if cached == nil {
                    let reaction = try store.externalLedger.reaction(holding: external.reaction)
                        ?? store.externalLedger.makeReaction(holding: external.reaction)
                    let keys = store.externalLedger.subjectKeys(in: reaction, of: external.reaction)
                    cached = (reaction, keys)
                }
                var state = cached!
                let saved = try store.externalLedger.recordInBatch(
                    external.reaction,
                    in: state.reaction,
                    knownKeys: &state.keys,
                    givenTo: external.subject,
                    title: entry.title,
                    copies: entry.text.map { [.words($0)] } ?? [],
                    method: .archiveImport,
                    date: entry.captureDate
                )
                externalState[external.reaction] = state
                return saved
            }
        }
        guard let bookmarkReaction else { throw ArchiveImportError.noReactionsInStore }
        return [try store.itemRepository.save(
            Capture(content: .link(entry.url), title: entry.title),
            reaction: bookmarkReaction,
            verifiedReaction: bookmarkReaction,
            method: .archiveImport,
            date: entry.captureDate
        )]
    }
}
