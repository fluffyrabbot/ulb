// SPDX-License-Identifier: MIT

import Foundation

/// Saves an archive's entries into the store's folders, leaving out those already
/// saved. Bookmarks go into the store's first non-external reaction; external site
/// reactions are recorded into their dedicated external reaction folders in `O(N)`.
public struct ArchiveImportCoordinator: Sendable {
    public init() {}

    /// - Parameters:
    ///   - archive: parsed entries to import.
    ///   - store: destination store.
    ///   - targetReactionID: optional explicit non-external reaction destination; defaults to the
    ///     store's first non-external reaction when `nil`.
    ///   - dryRun: counts what would be saved without mutating disk state.
    public func run(
        _ archive: ParsedArchive,
        in store: ItemStore,
        targetReactionID: ReactionID? = nil,
        dryRun: Bool = false
    ) throws -> ImportReport {
        guard archive.entries.count <= ArchiveImporter.maximumRecords else { throw ArchiveImportError.malformedArchive("Too many records.") }
        var deduplicator = try ImportDeduplicator(store: store)
        var report = ImportReport(totalCandidates: archive.entries.count, leftOutCount: archive.leftOutCount)
        let currentReactions = dryRun
            ? (store.reactionsIfPrepared() ?? Reaction.standard)
            : try store.prepareReactions()
        let bookmarkReaction: Reaction? = if let targetReactionID {
            currentReactions.first { !$0.isExternal && $0.id == targetReactionID }
        } else {
            currentReactions.first { !$0.isExternal }
        }
        var externalState: [ExternalReaction: (reaction: Reaction, keys: Set<String>)] = [:]

        for entry in archive.entries {
            let trimmedText = entry.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasText = trimmedText.map { !$0.isEmpty } ?? false
            let hasValidURL: Bool = if let url = entry.url {
                WebURL(url) != nil
                    && url.absoluteString.utf8.count <= LinkFile.maximumURLByteLength
                    && !DiscordAddress.containsSignedAttachmentToken(url)
            } else {
                false
            }
            if entry.url != nil && !hasValidURL {
                report.leftOutCount += 1
                continue
            }
            guard (hasValidURL || hasText),
                  abs(entry.captureDate.timeIntervalSince1970) < 9e15
            else {
                report.leftOutCount += 1
                continue
            }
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
                report.failures.append(ImportReport.Failure(
                    url: entry.url,
                    label: entry.title ?? entry.url?.absoluteString ?? "entry",
                    reason: error.localizedDescription
                ))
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
        let safePageURL = (entry.pageURL ?? entry.url).map(DiscordAddress.sanitizingProvenanceURL)
        let safeSourceURL = entry.url.map(DiscordAddress.sanitizingProvenanceURL)
        let capture: Capture
        if let text = entry.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            capture = Capture(
                content: .text(text),
                sourceURL: safeSourceURL,
                title: entry.title,
                pageURL: safePageURL
            )
        } else if let url = entry.url {
            capture = Capture(
                content: .link(url),
                sourceURL: safeSourceURL,
                title: entry.title,
                pageURL: entry.pageURL.map(DiscordAddress.sanitizingProvenanceURL)
            )
        } else {
            throw ArchiveImportError.malformedArchive("Entry has neither URL nor text.")
        }
        return [try store.itemRepository.save(
            capture,
            reaction: bookmarkReaction,
            verifiedReaction: bookmarkReaction,
            method: .archiveImport,
            date: entry.captureDate
        )]
    }
}
