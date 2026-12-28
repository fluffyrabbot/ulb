// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension ItemRepository {
    func items() throws -> [Item] {
        readEntries(for: reactions.reactions()).map(\.item)
    }

    func readEntries(for reactionList: [Reaction]) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        var unreadableFolders: [String: String] = [:]
        return readEntries(for: reactionList, unreadableFolders: &unreadableFolders)
    }

    /// The items of `reactionList`'s folders (plus any active mounted `library` projections),
    /// recording unreadable primary folders in `unreadableFolders`, mounted root coverage
    /// statuses in `mountedRootCoverages`, and nested primary truncation in `primaryTruncatedCount`.
    func readEntries(
        for reactionList: [Reaction],
        unreadableFolders: inout [String: String],
        mountedRootCoverages: inout [RootCoverage],
        primaryTruncatedCount: inout Int
    ) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        let (revision, cachedEntries) = snapshotCache.snapshotEntries()
        var updatedPrimaryEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        updatedPrimaryEntries.reserveCapacity(cachedEntries.count)
        var entries: [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] = []
        entries.reserveCapacity(cachedEntries.count)
        var didChangePrimary = false
        var remainingSidecarBudget = SidecarOverlayReader.defaultScanBudgetBytes

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let isUbiquitous = FileAvailability.isUbiquitous(rootDirectory)
        if !isUbiquitous {
            let fileManager = FileManager.default
            for reaction in reactionList {
                let folder: URL
                do {
                    folder = try reactions.checkedFolder(of: reaction)
                } catch {
                    unreadableFolders[reaction.folderName] = Self.reason(error)
                    continue
                }
                if reaction.readsRecursively {
                    readRecursivePrimaryReaction(
                        reaction: reaction,
                        folder: folder,
                        cachedEntries: cachedEntries,
                        remainingSidecarBudget: &remainingSidecarBudget,
                        unreadableFolders: &unreadableFolders,
                        primaryTruncatedCount: &primaryTruncatedCount,
                        didChangePrimary: &didChangePrimary,
                        updatedPrimaryEntries: &updatedPrimaryEntries,
                        entries: &entries
                    )
                    continue
                }
                var folderEntries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)] = []
                do {
                    try fileManager.forEachVisibleEntry(in: folder) { name, info in
                        let fileStat = SnapshotEntryCache.FileStat.from(info)
                        let url = folder.appending(path: name, directoryHint: fileStat.isDirectory ? .isDirectory : .notDirectory)
                        let isDataless = usesDefaultDatalessCheck ? fileStat.hasDatalessFlag : isFileDataless(url)
                        folderEntries.append((name: name, url: url, stat: fileStat, isDataless: isDataless))
                    }
                } catch {
                    unreadableFolders[reaction.folderName] = Self.reason(error)
                    continue
                }

                let resolved = resolveDirectoryCandidates(
                    folderEntries.map {
                        DirectoryCandidate(
                            leafName: $0.name,
                            url: $0.url,
                            relativeComponents: [$0.name],
                            stat: $0.stat,
                            isDataless: $0.isDataless,
                            metadata: nil
                        )
                    },
                    reaction: reaction,
                    partition: .primary,
                    bindingID: nil,
                    cachedEntries: cachedEntries,
                    remainingSidecarBudget: &remainingSidecarBudget
                )
                if resolved.didChange { didChangePrimary = true }
                for (key, cachedEntry) in resolved.entries {
                    entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                    updatedPrimaryEntries[key] = cachedEntry
                }
            }
            let previousPrimaryCount = cachedEntries.keys.count { $0.partition == .primary }
            if updatedPrimaryEntries.count != previousPrimaryCount { didChangePrimary = true }
            snapshotCache.replaceAll(with: updatedPrimaryEntries, from: revision, changed: didChangePrimary)
        } else {
            readUbiquitousPrimaryEntries(
                for: reactionList,
                cachedEntries: cachedEntries,
                revision: revision,
                remainingSidecarBudget: &remainingSidecarBudget,
                unreadableFolders: &unreadableFolders,
                primaryTruncatedCount: &primaryTruncatedCount,
                entries: &entries
            )
        }
        #else
        readUbiquitousPrimaryEntries(
            for: reactionList,
            cachedEntries: cachedEntries,
            revision: revision,
            remainingSidecarBudget: &remainingSidecarBudget,
            unreadableFolders: &unreadableFolders,
            primaryTruncatedCount: &primaryTruncatedCount,
            entries: &entries
        )
        #endif

        // Scan mounted external roots on isolated per-binding I/O lanes outside the primary store lock.
        let authSnapshot = rootAuthorization.snapshot()
        let mountedBindings = authSnapshot.bindings
        if !mountedBindings.isEmpty {
            let reactionsByID = Dictionary(reactionList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            readMountedEntries(
                bindings: mountedBindings,
                reactionsByID: reactionsByID,
                cachedEntries: cachedEntries,
                remainingSidecarBudget: &remainingSidecarBudget,
                mountedRootCoverages: &mountedRootCoverages,
                entries: &entries
            )
        }
        let activeMountedPartitions = Set(mountedBindings.map(\.partitionKey))
        snapshotCache.pruneOrphanedMountedPartitions(keeping: activeMountedPartitions)

        entries.sort { left, right in (left.item.captureDate, left.item.id) > (right.item.captureDate, right.item.id) }
        return entries
    }

    func readEntries(
        for reactionList: [Reaction], unreadableFolders: inout [String: String]
    ) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        var coverages: [RootCoverage] = []
        var primaryTruncatedCount = 0
        return readEntries(
            for: reactionList,
            unreadableFolders: &unreadableFolders,
            mountedRootCoverages: &coverages,
            primaryTruncatedCount: &primaryTruncatedCount
        )
    }

    private func readRecursivePrimaryReaction(
        reaction: Reaction,
        folder: URL,
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        remainingSidecarBudget: inout Int,
        unreadableFolders: inout [String: String],
        primaryTruncatedCount: inout Int,
        didChangePrimary: inout Bool,
        updatedPrimaryEntries: inout [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        entries: inout [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)]
    ) {
        let datalessChecker: (@Sendable (URL) -> Bool)? = usesDefaultDatalessCheck ? nil : isFileDataless
        let walked = DirectoryWalker.walk(
            rootDirectory: folder,
            relativePrefix: [],
            bindingID: nil,
            options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
            isFileDataless: datalessChecker
        )
        if !walked.isComplete {
            if walked.coverageStatus == .truncated {
                primaryTruncatedCount += walked.truncatedEntryCount
            } else {
                unreadableFolders[reaction.folderName] = walked.errorReason ?? "Folder could not be read."
                return
            }
        }
        var entriesByParent: [String: [DirectoryWalker.Entry]] = [:]
        for walkedEntry in walked.entries {
            let parent = walkedEntry.relativeComponents.dropLast().joined(separator: "/")
            entriesByParent[parent, default: []].append(walkedEntry)
        }
        for parent in entriesByParent.keys.sorted() {
            guard let group = entriesByParent[parent] else { continue }
            let resolved = resolveDirectoryCandidates(
                group.compactMap { walkedEntry in
                    guard let leafName = walkedEntry.relativeComponents.last else { return nil }
                    return DirectoryCandidate(
                        leafName: leafName,
                        url: walkedEntry.url,
                        relativeComponents: walkedEntry.relativeComponents,
                        stat: walkedEntry.stat,
                        isDataless: walkedEntry.isDataless,
                        metadata: nil
                    )
                },
                reaction: reaction,
                partition: .primary,
                bindingID: nil,
                cachedEntries: cachedEntries,
                remainingSidecarBudget: &remainingSidecarBudget
            )
            if resolved.didChange { didChangePrimary = true }
            for (key, cachedEntry) in resolved.entries {
                entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                updatedPrimaryEntries[key] = cachedEntry
            }
        }
    }

    private struct DirectoryCandidate {
        let leafName: String
        let url: URL
        let relativeComponents: [String]
        let stat: SnapshotEntryCache.FileStat
        let isDataless: Bool
        let metadata: PlatformFileMetadata?
    }

    /// Unified single-directory entry resolver shared across flat primary, recursive primary,
    /// ubiquitous primary, and mounted external library scans.
    private func resolveDirectoryCandidates(
        _ candidates: [DirectoryCandidate],
        reaction: Reaction,
        partition: RootPartitionKey,
        bindingID: RootBindingID?,
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        remainingSidecarBudget: inout Int
    ) -> (entries: [(SnapshotEntryCache.Key, SnapshotEntryCache.Entry)], didChange: Bool) {
        let sidecarInputs = candidates.map {
            (name: $0.leafName, url: $0.url, stat: $0.stat, isDataless: $0.isDataless)
        }
        let sidecars = SidecarOverlayReader.resolveDirectory(
            entries: sidecarInputs,
            remainingBudgetBytes: &remainingSidecarBudget
        )
        let companions = Self.resolveCompanions(in: sidecarInputs)
        var built: [(SnapshotEntryCache.Key, SnapshotEntryCache.Entry)] = []
        built.reserveCapacity(candidates.count)
        var didChange = false

        for candidate in candidates
            where !sidecars.hiddenSidecarNames.contains(candidate.leafName)
            && !companions.hiddenCompanionNames.contains(candidate.leafName)
        {
            let locator: ItemLocator = if let bindingID {
                .mounted(
                    reactionFolder: reaction.folderName,
                    bindingID: bindingID,
                    relativeComponents: candidate.relativeComponents
                )
            } else {
                .primary(
                    reactionFolder: reaction.folderName,
                    relativeComponents: candidate.relativeComponents
                )
            }
            let key = SnapshotEntryCache.Key(
                partition: partition,
                reactionID: reaction.id,
                folderName: reaction.folderName,
                fileName: locator.relativePath
            )
            let expectedSidecars = (sidecars.candidateFingerprintsByMediaName[candidate.leafName] ?? [])
                + (companions.fingerprintsByPayloadName[candidate.leafName].map { [$0] } ?? [])

            if let cached = cachedEntries[key],
               cached.fingerprint == candidate.stat.fingerprint,
               cached.isDataless == candidate.isDataless,
               cached.sidecarFingerprints == expectedSidecars
            {
                built.append((key, cached))
                continue
            }

            let overlay = sidecars.overlaysByMediaName[candidate.leafName]
            let companion = companions.companionsByPayloadName[candidate.leafName]
            let finderTags = candidate.isDataless ? [] : FinderTagStore.readTagNames(of: candidate.url)
            guard let metadata = candidate.metadata
                ?? (try? PlatformFileMetadata.of(candidate.url, isFileDataless: { _ in candidate.isDataless }))
            else { continue }

            let decoded: (item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String)?
            if bindingID != nil {
                decoded = try? mountedItemEntry(
                    at: candidate.url,
                    locator: locator,
                    metadata: metadata,
                    reaction: reaction,
                    sidecar: overlay,
                    finderTags: finderTags
                )
            } else {
                decoded = try? itemEntry(
                    at: candidate.url,
                    relativeComponents: candidate.relativeComponents,
                    metadata: metadata,
                    reaction: reaction,
                    sidecar: overlay,
                    finderTags: finderTags,
                    companion: companion
                )
            }
            guard let decoded else { continue }
            didChange = true
            let cachedEntry = SnapshotEntryCache.Entry(
                fingerprint: candidate.stat.fingerprint,
                isDataless: decoded.isDataless,
                item: decoded.item,
                fileSize: decoded.fileSize,
                modificationDate: decoded.modificationDate,
                rawSearchableText: decoded.rawSearchableText,
                sidecarFingerprints: expectedSidecars
            )
            built.append((key, cachedEntry))
        }
        return (built, didChange)
    }

    private func readUbiquitousPrimaryEntries(
        for reactionList: [Reaction],
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        revision: UInt64,
        remainingSidecarBudget: inout Int,
        unreadableFolders: inout [String: String],
        primaryTruncatedCount: inout Int,
        entries: inout [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)]
    ) {
        var updatedPrimaryEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        updatedPrimaryEntries.reserveCapacity(cachedEntries.count)
        var didChange = false
        for reaction in reactionList {
            let folder: URL
            do {
                folder = try reactions.checkedFolder(of: reaction)
            } catch {
                unreadableFolders[reaction.folderName] = Self.reason(error)
                continue
            }
            if reaction.readsRecursively {
                readRecursivePrimaryReaction(
                    reaction: reaction,
                    folder: folder,
                    cachedEntries: cachedEntries,
                    remainingSidecarBudget: &remainingSidecarBudget,
                    unreadableFolders: &unreadableFolders,
                    primaryTruncatedCount: &primaryTruncatedCount,
                    didChangePrimary: &didChange,
                    updatedPrimaryEntries: &updatedPrimaryEntries,
                    entries: &entries
                )
                continue
            }
            let visibleItems: [VisibleItemEntry]
            do {
                visibleItems = try listVisibleItems(of: reaction)
            } catch {
                unreadableFolders[reaction.folderName] = Self.reason(error)
                continue
            }

            var candidates: [DirectoryCandidate] = []
            candidates.reserveCapacity(visibleItems.count)
            var unstatable: [VisibleItemEntry] = []
            for visible in visibleItems {
                let name = visible.url.lastPathComponent
                if let stat = SnapshotEntryCache.FileStat.of(visible.url) {
                    candidates.append(DirectoryCandidate(
                        leafName: name,
                        url: visible.url,
                        relativeComponents: [name],
                        stat: stat,
                        isDataless: visible.metadata.isDataless,
                        metadata: visible.metadata
                    ))
                } else {
                    unstatable.append(visible)
                }
            }

            let resolved = resolveDirectoryCandidates(
                candidates,
                reaction: reaction,
                partition: .primary,
                bindingID: nil,
                cachedEntries: cachedEntries,
                remainingSidecarBudget: &remainingSidecarBudget
            )
            if resolved.didChange { didChange = true }
            for (key, cachedEntry) in resolved.entries {
                entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                updatedPrimaryEntries[key] = cachedEntry
            }
            for visible in unstatable {
                let name = visible.url.lastPathComponent
                let finderTags = visible.metadata.isDataless ? [] : FinderTagStore.readTagNames(of: visible.url)
                if let entry = try? itemEntry(
                    at: visible.url,
                    relativeComponents: [name],
                    metadata: visible.metadata,
                    reaction: reaction,
                    finderTags: finderTags
                ) {
                    didChange = true
                    let raw = entry.rawSearchableText
                    entries.append((entry.item, entry.fileSize, entry.modificationDate, entry.isDataless, raw, SearchTextFolding.fold(raw)))
                }
            }
        }
        let previousPrimaryCount = cachedEntries.keys.count { $0.partition == .primary }
        if updatedPrimaryEntries.count != previousPrimaryCount { didChange = true }
        snapshotCache.replaceAll(with: updatedPrimaryEntries, from: revision, changed: didChange)
    }

    private func readMountedEntries(
        bindings: [MountedRootBinding],
        reactionsByID: [ReactionID: Reaction],
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        remainingSidecarBudget: inout Int,
        mountedRootCoverages: inout [RootCoverage],
        entries: inout [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)]
    ) {
        let datalessChecker: (@Sendable (URL) -> Bool)? = usesDefaultDatalessCheck ? nil : isFileDataless

        for binding in bindings {
            let (currentRevision, _) = snapshotCache.snapshotEntries()
            // Probe root availability, readability, and expected volume identity on isolated I/O lane.
            let preflight: (status: RootCoverageStatus, reason: String?) = {
                do {
                    return try RootIOExecutor.shared.perform(for: binding.bindingID) {
                        do {
                            try VerifiedPath.ensureDirectory(binding.rootDirectory)
                        } catch {
                            return (DirectoryWalker.classifyError(error), Self.reason(error))
                        }
                        if let expectedVolume = binding.expectedVolumeIdentity,
                           let currentVolume = PhysicalVolumeIdentity.of(binding.rootDirectory),
                           currentVolume != expectedVolume
                        {
                            return (.replaced, "Mounted folder volume identity changed since adoption.")
                        }
                        return (.current, nil)
                    }
                } catch {
                    return (.unavailable, error.localizedDescription)
                }
            }()

            if preflight.status != .current {
                mountedRootCoverages.append(RootCoverage(
                    bindingID: binding.bindingID,
                    bindingGeneration: binding.generation,
                    kind: binding.capabilities.kind,
                    status: preflight.status,
                    reason: preflight.reason
                ))
                // Preserve cached partition entries when root is unavailable/denied/replaced.
                snapshotCache.reconcilePartition(
                    binding.partitionKey,
                    coverage: preflight.status,
                    updates: [:],
                    from: currentRevision
                )
                continue
            }

            var partitionUpdates: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
            var bindingStatus: RootCoverageStatus = .current
            var bindingReason: String?
            var totalTruncated = 0

            for projection in binding.projections {
                guard let reaction = reactionsByID[projection.reactionID] else { continue }
                let walkRoot: URL
                let relativePrefix: [String]
                let filesOnly: Bool
                switch projection.scope {
                case .entireTree:
                    walkRoot = binding.rootDirectory
                    relativePrefix = []
                    filesOnly = false
                case .topLevelFilesOnly:
                    walkRoot = binding.rootDirectory
                    relativePrefix = []
                    filesOnly = true
                case .subdirectory(let components):
                    var target = binding.rootDirectory
                    for component in components {
                        target = target.appending(path: component, directoryHint: .isDirectory)
                    }
                    walkRoot = target
                    relativePrefix = components
                    filesOnly = false
                }

                let walked = DirectoryWalker.walk(
                    rootDirectory: walkRoot,
                    relativePrefix: relativePrefix,
                    bindingID: binding.bindingID,
                    options: DirectoryWalker.Options(maxDepth: binding.maxDepth, filesOnly: filesOnly),
                    isFileDataless: datalessChecker
                )
                totalTruncated += walked.truncatedEntryCount
                if !walked.isComplete {
                    if bindingStatus == .current || walked.coverageStatus == .denied || walked.coverageStatus == .unavailable {
                        bindingStatus = walked.coverageStatus
                        bindingReason = walked.errorReason
                    }
                }

                // Group walked entries by parent relative directory for per-directory sidecar resolution.
                var entriesByParent: [String: [DirectoryWalker.Entry]] = [:]
                for walkedEntry in walked.entries {
                    let parent = walkedEntry.relativeComponents.dropLast().joined(separator: "/")
                    entriesByParent[parent, default: []].append(walkedEntry)
                }

                var hitIOFailure = false
                for parent in entriesByParent.keys.sorted() {
                    guard let group = entriesByParent[parent] else { continue }
                    let currentBudget = remainingSidecarBudget
                    let directoryOutcome: (
                        entries: [(SnapshotEntryCache.Key, SnapshotEntryCache.Entry)],
                        remainingBudget: Int
                    )
                    do {
                        directoryOutcome = try RootIOExecutor.shared.perform(for: binding.bindingID) {
                            var localBudget = currentBudget
                            let resolved = self.resolveDirectoryCandidates(
                                group.compactMap { walkedEntry in
                                    guard let leafName = walkedEntry.relativeComponents.last else { return nil }
                                    return DirectoryCandidate(
                                        leafName: leafName,
                                        url: walkedEntry.url,
                                        relativeComponents: walkedEntry.relativeComponents,
                                        stat: walkedEntry.stat,
                                        isDataless: walkedEntry.isDataless,
                                        metadata: nil
                                    )
                                },
                                reaction: reaction,
                                partition: binding.partitionKey,
                                bindingID: binding.bindingID,
                                cachedEntries: cachedEntries,
                                remainingSidecarBudget: &localBudget
                            )
                            return (resolved.entries, localBudget)
                        }
                    } catch {
                        bindingStatus = .unavailable
                        bindingReason = error.localizedDescription
                        hitIOFailure = true
                        break
                    }
                    remainingSidecarBudget = directoryOutcome.remainingBudget
                    for (key, cachedEntry) in directoryOutcome.entries {
                        entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                        partitionUpdates[key] = cachedEntry
                    }
                }
                if hitIOFailure { break }
            }

            snapshotCache.reconcilePartition(
                binding.partitionKey,
                coverage: bindingStatus,
                updates: partitionUpdates,
                from: currentRevision
            )
            mountedRootCoverages.append(RootCoverage(
                bindingID: binding.bindingID,
                bindingGeneration: binding.generation,
                kind: binding.capabilities.kind,
                status: bindingStatus,
                reason: bindingReason,
                truncatedEntryCount: totalTruncated
            ))
        }
    }

    func listVisibleItems(of reaction: Reaction) throws -> [VisibleItemEntry] {
        try FileManager.default.listVisibleItemEntries(in: reactions.folder(of: reaction), isFileDataless: isFileDataless)
            .filter { !Self.isHiddenItem($0.url) }
    }

    /// Why a folder could not be read, in the system's words.
    static func reason(_ error: any Error) -> String {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, let code = Int32(exactly: error.code) {
            return String(cString: strerror(code))
        }
        return error.localizedDescription
    }

    func itemFiles(of reaction: Reaction) -> [URL] {
        if reaction.readsRecursively {
            let walked = DirectoryWalker.walk(
                rootDirectory: reactions.folder(of: reaction),
                bindingID: nil,
                options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
            )
            return walked.entries.map(\.url)
        }
        return FileManager.default.visibleEntries(of: reactions.folder(of: reaction), properties: PlatformFileMetadata.itemResourceKeys)
            .filter { !Self.isHiddenItem($0) }
    }

    /// Enumerates every item to relocate out of `reaction`, failing closed if the walk was
    /// truncated by depth limits or encountered unreadable subdirectories so un-enumerated
    /// descendants can never be trashed when retiring the folder.
    func itemFilesForRelocation(of reaction: Reaction) throws -> [URL] {
        let folder = try reactions.checkedFolder(of: reaction)
        if reaction.readsRecursively {
            let walked = DirectoryWalker.walk(
                rootDirectory: folder,
                bindingID: nil,
                options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
            )
            guard walked.isComplete else {
                throw StoreError.incompleteEnumeration(
                    walked.errorReason ?? "Reaction folder '\(reaction.folderName)' could not be completely enumerated."
                )
            }
            return walked.entries.map(\.url)
        }
        return try listVisibleItems(of: reaction).map(\.url)
    }

    /// Removes empty organizational subdirectories left inside `reaction` after relocating items.
    /// Directories that still contain hidden dotfiles, symlinks, or un-moved files fail
    /// `deleteEmptyDirectory` and remain intact so `isPhysicallyEmpty` refuses to trash the folder.
    func pruneEmptyNestedSubdirectories(in reaction: Reaction) {
        guard reaction.readsRecursively else { return }
        let root = reactions.folder(of: reaction)
        var directories: [(url: URL, depth: Int)] = []
        func collect(_ dir: URL, depth: Int) {
            let children = FileManager.default.visibleDirectoryEntries(of: dir)
            for child in children where !child.url.lastPathComponent.hasPrefix(".") && child.isDirectory && !child.isPackage {
                directories.append((child.url, depth))
                if depth < DirectoryWalker.defaultMaxDepth {
                    collect(child.url, depth: depth + 1)
                }
            }
        }
        collect(root, depth: 1)
        for entry in directories.sorted(by: { $0.depth > $1.depth }) {
            try? VerifiedPath.deleteEmptyDirectory(entry.url)
        }
    }

    /// Known ULB/OS metadata filenames permitted inside an otherwise empty reaction folder.
    private static let permittedEmptyFolderMetadataNames: Set<String> = [
        ".", "..",
        ReactionRepository.reactionRecordFileName,
        ReactionRepository.reactionImageFileName,
        ReactionRepository.reactionDisplayFileName,
        ".DS_Store",
    ]

    /// Returns `true` strictly when every physical directory entry (including hidden dotfiles,
    /// `UF_HIDDEN`, symlinks, and non-component names) is absent or a recognized ULB metadata file.
    /// Throws on unreadable directories so unreadability is never mistaken for emptiness.
    func isPhysicallyEmpty(of reaction: Reaction) throws -> Bool {
        let folder = try reactions.checkedFolder(of: reaction)
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let descriptor: Int32
        do {
            descriptor = try VerifiedPath.directory(folder, readable: true)
        } catch let error as POSIXError where error.code == .ENOENT {
            return true
        } catch where VerifiedPath.isMissingFileError(error) {
            return true
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }) else {
                return false
            }
            if !Self.permittedEmptyFolderMetadataNames.contains(name) {
                return false
            }
        }
        return true
        #else
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.nativePath)
            return names.allSatisfy { Self.permittedEmptyFolderMetadataNames.contains($0) }
        } catch where VerifiedPath.isMissingFileError(error) {
            return true
        }
        #endif
    }

    func itemCount(of reaction: Reaction) throws -> Int {
        let folder = try reactions.checkedFolder(of: reaction)
        var primaryCount = 0
        if reaction.readsRecursively {
            if FileManager.default.fileExists(atPath: folder.nativePath) {
                let walked = DirectoryWalker.walk(
                    rootDirectory: folder,
                    bindingID: nil,
                    options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                    isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
                )
                if !walked.isComplete, walked.coverageStatus != .truncated {
                    throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: folder])
                }
                primaryCount = walked.entries.count
            }
        } else {
            do {
                #if canImport(Darwin)
                try FileManager.default.forEachVisibleEntry(in: folder) { _, _ in primaryCount += 1 }
                #else
                primaryCount = try listVisibleItems(of: reaction).count
                #endif
            } catch let error as POSIXError where error.code == .ENOENT {
                primaryCount = 0
            } catch where VerifiedPath.isMissingFileError(error) {
                primaryCount = 0
            }
        }

        // Include mounted library projections targeting this reaction without faulting cloud files.
        let bindings = rootAuthorization.snapshot().bindings
        guard !bindings.isEmpty else { return primaryCount }
        var mountedCount = 0
        let datalessChecker: (@Sendable (URL) -> Bool)? = usesDefaultDatalessCheck ? nil : isFileDataless
        for binding in bindings {
            for projection in binding.projections where projection.reactionID == reaction.id {
                let walkRoot: URL
                let filesOnly: Bool
                switch projection.scope {
                case .entireTree:
                    walkRoot = binding.rootDirectory
                    filesOnly = false
                case .topLevelFilesOnly:
                    walkRoot = binding.rootDirectory
                    filesOnly = true
                case .subdirectory(let components):
                    var target = binding.rootDirectory
                    for component in components {
                        target = target.appending(path: component, directoryHint: .isDirectory)
                    }
                    walkRoot = target
                    filesOnly = false
                }
                let walked = DirectoryWalker.walk(
                    rootDirectory: walkRoot,
                    bindingID: binding.bindingID,
                    options: DirectoryWalker.Options(maxDepth: binding.maxDepth, filesOnly: filesOnly),
                    isFileDataless: datalessChecker
                )
                mountedCount += walked.entries.count
            }
        }
        return primaryCount + mountedCount
    }

}
