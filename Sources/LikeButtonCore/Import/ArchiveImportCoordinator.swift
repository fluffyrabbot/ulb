// SPDX-License-Identifier: MIT

import Foundation

/// Saves an archive's entries into the store's folders, leaving out those already
/// saved. Bookmarks go into the store's first non-external reaction; external site
/// reactions are recorded into their dedicated external reaction folders.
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
        var report = ImportReport(totalCandidates: archive.entries.count, leftOutCount: archive.leftOutCount)
        if !dryRun { _ = try store.prepareReactions() }
        var importedBookmarkKeys: Set<String> = []

        func process(_ batch: ArraySlice<ImportedEntry>) throws {
            // A recorder or another importer may have changed the store between batches.
            var deduplicator = try ImportDeduplicator(store: store)
            let reactions = dryRun ? (store.reactionsIfPrepared() ?? Reaction.standard) : store.reactions()
            let bookmarkReaction = reactions.first { !$0.isExternal && (targetReactionID == nil || $0.id == targetReactionID) }
            var externalFolders: [ExternalReaction: (reaction: Reaction, uncachedKeys: [String])] = [:]

            for entry in batch {
                guard Self.isValid(entry) else {
                    report.leftOutCount += 1
                    continue
                }
                let bookmarkKey = entry.external == nil ? entry.deduplicationKey : nil
                if deduplicator.isDuplicate(entry) || bookmarkKey.map(importedBookmarkKeys.contains) == true {
                    report.skippedDuplicateCount += 1
                    continue
                }
                if entry.external == nil, bookmarkReaction == nil {
                    throw ArchiveImportError.noReactionsInStore
                }
                if dryRun {
                    deduplicator.markImported(entry)
                    report.importedCount += 1
                    continue
                }

                do {
                    let saved: [Item]
                    if let external = entry.external {
                        let ledger = store.externalLedger
                        let state: (reaction: Reaction, uncachedKeys: [String])
                        if let existing = externalFolders[external.reaction] {
                            state = existing
                        } else {
                            let reaction = try ledger.reaction(holding: external.reaction)
                                ?? ledger.makeReaction(holding: external.reaction)
                            state = (reaction, ledger.reconcile(under: reaction, of: external.reaction).values.compactMap(\.subjectKey))
                            externalFolders[external.reaction] = state
                        }
                        let present = !ledger.matchingFileNames(
                            in: state.reaction, subject: external.subject, external: external.reaction
                        ).isEmpty || state.uncachedKeys.contains {
                            external.reaction.matchesSubjectKey($0, external.subject.key)
                        }
                        if present {
                            report.skippedDuplicateCount += 1
                            continue
                        }
                        saved = try ledger.recordInBatch(
                            external.reaction, in: state.reaction, givenTo: external.subject, title: entry.title,
                            copies: entry.text.map { [.words($0)] } ?? [], date: entry.captureDate
                        )
                    } else if let bookmarkReaction {
                        saved = [try saveBookmark(entry, in: store, reaction: bookmarkReaction)]
                    } else {
                        throw ArchiveImportError.noReactionsInStore
                    }
                    guard !saved.isEmpty else {
                        report.skippedDuplicateCount += 1
                        continue
                    }
                    deduplicator.markImported(entry)
                    if let bookmarkKey { importedBookmarkKeys.insert(bookmarkKey) }
                    report.importedCount += 1
                    report.importedItemIDs += saved.map(\.id)
                } catch {
                    report.failures.append(ImportReport.Failure(
                        url: entry.url,
                        label: entry.title ?? entry.url?.absoluteString ?? "entry",
                        reason: error.localizedDescription
                    ))
                }
            }
        }

        if dryRun {
            try process(archive.entries[...])
        } else {
            for start in stride(from: 0, to: archive.entries.count, by: 64) {
                let batch = archive.entries[start..<min(start + 64, archive.entries.count)]
                try store.withStoreLock { try process(batch) }
            }
        }
        return report
    }

    private static func isValid(_ entry: ImportedEntry) -> Bool {
        guard abs(entry.captureDate.timeIntervalSince1970) < 9e15 else { return false }
        if let url = entry.url {
            return WebURL(url) != nil
                && url.absoluteString.utf8.count <= LinkFile.maximumURLByteLength
                && !DiscordAddress.containsSignedAttachmentToken(url)
        }
        return entry.text.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    }

    private func saveBookmark(_ entry: ImportedEntry, in store: ItemStore, reaction: Reaction) throws -> Item {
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
        return try store.itemRepository.save(
            capture,
            reaction: reaction,
            verifiedReaction: reaction,
            method: .archiveImport,
            date: entry.captureDate
        )
    }
}
