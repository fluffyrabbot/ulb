import Foundation

/// Coordinates deduplicated dry-run preview and folder writes for personal archive imports.
public struct ArchiveImportCoordinator: Sendable {
    public static let freeSampleLimit = 50

    public init() {}

    public func preview(
        entries: [ImportedEntry],
        in store: ItemStore,
        destinationReactionID: ReactionID? = nil,
        limit: Int? = nil
    ) -> ImportReport {
        (try? run(
            entries: entries,
            in: store,
            options: ImportOptions(destinationReactionID: destinationReactionID, itemLimit: limit, dryRun: true)
        )) ?? ImportReport(totalCandidates: entries.count)
    }

    public func run(
        entries: [ImportedEntry],
        in store: ItemStore,
        options: ImportOptions = ImportOptions()
    ) throws -> ImportReport {
        var deduplicator = ImportDeduplicator(store: store)
        var report = ImportReport(totalCandidates: entries.count)
        let destinationOverride: Reaction? = if let targetID = options.destinationReactionID {
            store.reactions().first { $0.id == targetID }
        } else {
            nil
        }
        let defaultReaction = store.reactions().first { !$0.isExternal } ?? store.reactions().first
        var ensuredExternalReactions: [ExternalReaction: Reaction] = [:]

        for entry in entries {
            if deduplicator.isDuplicate(entry) {
                report.skippedDuplicateCount += 1
                continue
            }
            if let limit = options.itemLimit, report.importedCount >= limit {
                report.wasCappedByLimit = true
                break
            }

            deduplicator.markImported(entry)
            if options.dryRun {
                report.importedCount += 1
                continue
            }

            let reaction: Reaction
            if let destinationOverride {
                reaction = destinationOverride
            } else if let external = entry.externalReaction {
                if let cached = ensuredExternalReactions[external] {
                    reaction = cached
                } else {
                    let prepared = try store.ensureReactionFolder(holding: external)
                    ensuredExternalReactions[external] = prepared
                    reaction = prepared
                }
            } else if let defaultReaction {
                reaction = defaultReaction
            } else {
                throw ArchiveImportError.noReactionsInStore
            }

            let capture: Capture
            if let text = entry.text, !text.isEmpty {
                capture = Capture(content: .text(text), title: entry.title, pageURL: entry.url, pageTitle: entry.title)
            } else {
                capture = Capture(content: .link(entry.url), title: entry.title)
            }

            do {
                let saved = try store.save(
                    capture,
                    reaction: reaction,
                    method: .archiveImport,
                    externalReaction: entry.externalReaction,
                    date: entry.captureDate
                )
                report.importedCount += 1
                report.importedItemIDs.append(saved.id)
            } catch {
                report.failedCount += 1
            }
        }

        return report
    }
}
