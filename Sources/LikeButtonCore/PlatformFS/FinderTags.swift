// SPDX-License-Identifier: MIT

import Foundation

/// Reads, writes, and safely mirrors macOS Finder tags (`com.apple.metadata:_kMDItemUserTags`)
/// onto local non-dataless files for Spotlight, Alfred, and Finder Smart Folders.
///
/// Always skips cloud-evicted (`SF_DATALESS` / `.icloud`) files without materializing them,
/// preserves any existing user-authored Finder tags outside the managed namespace, and skips
/// redundant writes when tag lists are already identical so file `ctime` does not churn.
public enum FinderTagStore: Sendable {
    public static let userTagsAttributeName = "com.apple.metadata:_kMDItemUserTags"

    /// Reads the raw Finder tag entries on `file`, or `nil` when absent, unreadable, or dataless.
    /// Entries preserve macOS color suffixes (e.g. `"Research\n4"`).
    public static func readRawTags(of file: URL) -> [String]? {
        #if canImport(Darwin)
        guard !FileAvailability.isDataless(file), !FileAvailability.hasCloudPlaceholder(for: file) else {
            return nil
        }
        guard let data = try? VerifiedPath.withLocalFileAccess({
            ExtendedAttribute.value(userTagsAttributeName, of: file)
        }) else {
            return nil
        }
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else {
            return nil
        }
        return list
        #else
        return nil
        #endif
    }

    /// Reads plain display tag names (stripping any `\n<color>` suffix) on `file`.
    public static func readTagNames(of file: URL) -> [String] {
        (readRawTags(of: file) ?? []).map(Self.displayName(of:))
    }

    /// Writes `rawTags` to `com.apple.metadata:_kMDItemUserTags` as a binary Property List.
    /// Refuses to write to cloud-evicted (`SF_DATALESS`) files.
    public static func writeRawTags(_ rawTags: [String], on file: URL) throws {
        #if canImport(Darwin)
        guard !FileAvailability.isDataless(file), !FileAvailability.hasCloudPlaceholder(for: file) else {
            throw LocalFileReadError.datalessCloudFile
        }
        let cleaned = deduplicatedRawTags(rawTags)
        let data = try PropertyListSerialization.data(fromPropertyList: cleaned, format: .binary, options: 0)
        try VerifiedPath.withLocalFileAccess {
            try ExtendedAttribute.set(userTagsAttributeName, to: data, on: file)
        }
        #else
        _ = rawTags
        _ = file
        #endif
    }

    /// Computes the merged Finder tag list when applying `desiredManagedTags` while replacing any
    /// obsolete tags in `managedNamespace` and strictly preserving all other user-authored tags.
    public static func mergedRawTags(
        existingRawTags: [String],
        desiredManagedTags: [String],
        managedNamespace: Set<String>
    ) -> [String] {
        let managedLower = Set(managedNamespace.map { $0.lowercased() })
        let desiredClean = FinderTagMirrorSettings.normalizedTags(desiredManagedTags)
        let desiredLower = Set(desiredClean.map { $0.lowercased() })

        // Preserve any existing color label attached to a desired tag (e.g. "ULB/Read\n4").
        var existingByLower: [String: String] = [:]
        for entry in existingRawTags {
            let name = displayName(of: entry)
            let key = name.lowercased()
            if existingByLower[key] == nil {
                existingByLower[key] = entry
            }
        }

        var output: [String] = []
        var emittedLower: Set<String> = []

        // Keep all user-authored tags outside the managed namespace, plus already-present desired tags in place.
        for entry in existingRawTags {
            let name = displayName(of: entry)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            if managedLower.contains(key), !desiredLower.contains(key) {
                continue
            }
            if emittedLower.insert(key).inserted {
                output.append(entry)
            }
        }

        // Append newly added managed tags cleanly.
        for tag in desiredClean {
            let key = tag.lowercased()
            if emittedLower.insert(key).inserted {
                output.append(existingByLower[key] ?? tag)
            }
        }
        return output
    }

    /// Strips any `\n<colorIndex>` suffix from a Finder tag entry.
    public static func displayName(of rawTag: String) -> String {
        let head = rawTag.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawTag
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Formats a reaction title into its mirrored Finder tag using `settings.tagPrefix`.
    public static func mirroredTag(for reaction: Reaction, prefix: String) -> String? {
        let cleanTitle = reaction.title
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }
        let cleanPrefix = prefix
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        return "\(cleanPrefix)\(cleanTitle)"
    }

    private static func deduplicatedRawTags(_ rawTags: [String]) -> [String] {
        var seen: Set<String> = []
        var output: [String] = []
        for entry in rawTags {
            let name = displayName(of: entry)
            guard !name.isEmpty else { continue }
            if seen.insert(name.lowercased()).inserted {
                output.append(entry)
            }
        }
        return output
    }
}

extension ItemStore {
    /// Previews or mirrors reaction titles (plus optional per-item rule tags) to macOS Finder tags
    /// (`com.apple.metadata:_kMDItemUserTags`) across local non-dataless items in `snapshot`.
    public func syncFinderTags(
        snapshot: StoreSnapshot,
        settings: FinderTagMirrorSettings,
        extraTagsByItemID: [ItemID: [String]] = [:],
        dryRun: Bool
    ) -> FinderTagSyncReport {
        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var managedReactionNamespace: Set<String> = []
        if settings.mirrorReactionTitles {
            for reaction in snapshot.reactions {
                if let tag = FinderTagStore.mirroredTag(for: reaction, prefix: settings.tagPrefix) {
                    managedReactionNamespace.insert(tag)
                }
            }
        }

        var scannedCount = 0
        var updatedCount = 0
        var unchangedCount = 0
        var skippedDatalessCount = 0
        var failedCount = 0
        var samples: [FinderTagSyncReport.SampleChange] = []

        let authSnapshot = rootAuthorizationSnapshot()
        for item in snapshot.items {
            // Never mutate extended attributes on read-only mounted library roots.
            guard authSnapshot.capabilities(for: item.id).allowsMetadataMutation else {
                continue
            }
            guard let url = try? itemRepository.validatedFileURL(of: item, authSnapshot: authSnapshot, requireExisting: false) else {
                continue
            }
            if snapshot.datalessItems.contains(item.id)
                || itemRepository.isFileDataless(url)
                || FileAvailability.hasCloudPlaceholder(for: url)
            {
                skippedDatalessCount += 1
                continue
            }

            scannedCount += 1
            var desiredTags: [String] = []
            if settings.mirrorReactionTitles,
               let reaction = reactionsByID[item.reactionIdentifier],
               let reactionTag = FinderTagStore.mirroredTag(for: reaction, prefix: settings.tagPrefix)
            {
                desiredTags.append(reactionTag)
            }
            if let extras = extraTagsByItemID[item.id] {
                desiredTags.append(contentsOf: extras)
            }

            let existing = FinderTagStore.readRawTags(of: url) ?? []
            let merged = FinderTagStore.mergedRawTags(
                existingRawTags: existing,
                desiredManagedTags: desiredTags,
                managedNamespace: managedReactionNamespace
            )

            if existing == merged {
                unchangedCount += 1
                continue
            }

            if !dryRun {
                do {
                    try FinderTagStore.writeRawTags(merged, on: url)
                } catch LocalFileReadError.datalessCloudFile {
                    skippedDatalessCount += 1
                    continue
                } catch {
                    failedCount += 1
                    continue
                }
            }

            updatedCount += 1
            if samples.count < 25 {
                samples.append(
                    FinderTagSyncReport.SampleChange(
                        itemID: item.id,
                        previousTags: existing.map(FinderTagStore.displayName(of:)),
                        resultingTags: merged.map(FinderTagStore.displayName(of:))
                    )
                )
            }
        }

        return FinderTagSyncReport(
            dryRun: dryRun,
            scannedCount: scannedCount,
            updatedCount: updatedCount,
            unchangedCount: unchangedCount,
            skippedDatalessCount: skippedDatalessCount,
            failedCount: failedCount,
            sampleChanges: samples
        )
    }
}
