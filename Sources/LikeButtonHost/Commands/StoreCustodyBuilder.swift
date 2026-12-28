// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Builds a three-class `StoreCustodyReport` combining canonical archive folders, durable local
/// configuration/operational queues, and rebuildable OS caches, plus per-site `SitePreservationPolicy`
/// contracts and read-only provenance health counts.
package enum StoreCustodyBuilder {
    package static func build(
        store: ItemStore,
        settings: HostSettingsStore = .resolved(),
        queue: PendingMediaQueue? = nil,
        receiptLog: CaptureReceiptLog? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        preloadedSnapshot: StoreSnapshot? = nil,
        bindingStore: RootBindingStore? = nil,
        replicaJournal: ReplicaJournalStore? = nil,
        preloadedQueueSnapshot: (active: [PendingMediaJob], givenUp: [PendingMediaJob])? = nil
    ) -> StoreCustodyReport {
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        let snapshot = preloadedSnapshot ?? store.snapshot(preparing: false, digestingContent: false)
        let hygiene = store.storageHygieneReport(snapshot: snapshot)
        let provenanceAudit = store.auditImageProvenance(snapshot: snapshot)
        let loadedSettings = settings.read()
        let recording = loadedSettings.recordingChoice
        let siteChecks = settings.siteChecksFile.sitesNotFound(among: recording.recordedSites)
        let notFoundBySite = Dictionary(uniqueKeysWithValues: siteChecks.map { ($0.site, $0.evidence.since.description) })

        let resolvedQueue = queue ?? PendingMediaQueue.defaultQueue(for: store.rootDirectory, environment: environment)
        let queueSnapshot = preloadedQueueSnapshot ?? resolvedQueue?.snapshot(storePath: storePath) ?? ([], [])
        let activeJobs = queueSnapshot.active
        let givenUpJobs = queueSnapshot.givenUp
        let queuedItemIDs = Set(activeJobs.map(\.placeholderItemIdentifier))
        let incompleteItemCount = snapshot.items.count { item in
            item.hasIncompleteMedia || queuedItemIDs.contains(item.id)
        }

        // Compute per-reaction counts in memory from `snapshot.items` so status/inspect/doctor
        // never re-walk every primary folder and mounted library tree a second time.
        var itemCountsByReaction: [ReactionID: Int] = [:]
        for item in snapshot.items {
            itemCountsByReaction[item.reactionIdentifier, default: 0] += 1
        }
        let reactionSummaries = snapshot.reactions.map { reaction -> ReactionStatusSummary in
            let folder = store.folder(of: reaction)
            let unreadable = snapshot.unreadableFolders[reaction.folderName]
            return ReactionStatusSummary(
                id: reaction.id,
                title: reaction.title,
                folderName: reaction.folderName,
                folderPath: folder.nativePath,
                isExternal: reaction.isExternal,
                isDetachOnly: reaction.isDetachOnly,
                itemCount: unreadable == nil ? (itemCountsByReaction[reaction.id] ?? 0) : nil,
                unreadableReason: unreadable
            )
        }

        let siteContracts = ExternalReaction.Site.allCases.map { site -> SiteContractReport in
            let policy = SitePreservationPolicy.policy(for: site)
            let externals = ExternalReaction.reactions(on: site)
            var folderPaths: [String: String] = [:]
            for external in externals {
                if let reaction = snapshot.reactions.first(where: { $0.externalIdentifier == external.rawValue }) {
                    folderPaths[external.rawValue] = store.folder(of: reaction).nativePath
                } else {
                    let defaultFolder = store.rootDirectory.appending(
                        path: Reaction.folderName(emoji: external.emoji, title: external.title),
                        directoryHint: .isDirectory
                    )
                    folderPaths[external.rawValue] = defaultFolder.nativePath
                }
            }
            return SiteContractReport(
                site: site.rawValue,
                name: site.name,
                tier: policy.tier,
                maximumMediaCount: policy.maximumMediaCount,
                keepsWordsAlongsideMedia: policy.keepsWordsAlongsideMedia,
                summary: policy.summary,
                availableGestures: externals.map(\.rawValue),
                recordedGestures: externals.filter { recording.records($0) }.map(\.rawValue),
                folderPaths: folderPaths,
                notFoundSince: notFoundBySite[site]
            )
        }

        // Compute accurate per-root item, dataless, and byte totals so the primary store row
        // never silently absorbs mounted library bytes and mounted/replica rows never report 0.
        var primaryItemCount = 0
        var primaryDatalessCount = 0
        var primaryBytes: Int64 = 0
        var mountedItemCounts: [RootBindingID: Int] = [:]
        var mountedDatalessCounts: [RootBindingID: Int] = [:]
        var mountedBytes: [RootBindingID: Int64] = [:]
        for item in snapshot.items {
            let size = Int64(snapshot.fileSizes[item.id] ?? 0)
            let isDataless = snapshot.datalessItems.contains(item.id)
            if let bindingID = ItemLocator(itemID: item.id)?.bindingID {
                mountedItemCounts[bindingID, default: 0] += 1
                if isDataless { mountedDatalessCounts[bindingID, default: 0] += 1 }
                mountedBytes[bindingID, default: 0] += size
            } else {
                primaryItemCount += 1
                if isDataless { primaryDatalessCount += 1 }
                primaryBytes += size
            }
        }

        var locations: [CustodyLocation] = []
        // 1. Canonical & Durable
        locations.append(CustodyLocation(
            id: "canonical-store",
            label: "Archive folder",
            path: store.rootDirectory.nativePath,
            custodyClass: .canonicalDurable,
            exists: FileManager.default.fileExists(atPath: store.rootDirectory.nativePath),
            byteCount: primaryBytes,
            itemCount: primaryItemCount,
            datalessCount: primaryDatalessCount,
            note: "Plain user-owned folders and files. Sole canonical source of truth."
        ))
        if let queueFile = resolvedQueue?.file ?? PendingMediaQueue.defaultFile(environment: environment) {
            locations.append(CustodyLocation(
                id: "durable-pending-queue",
                label: "Pending media queue",
                path: queueFile.nativePath,
                custodyClass: .canonicalDurable,
                exists: FileManager.default.fileExists(atPath: queueFile.nativePath),
                byteCount: fileSize(of: queueFile),
                itemCount: activeJobs.count,
                note: "Unresolved media retries kept outside OS Caches so cache rebuilds never drop pending downloads."
            ))
        }
        let coveragesByBinding = Dictionary(
            snapshot.rootCoverages.compactMap { cov in cov.bindingID.map { ($0, cov) } },
            uniquingKeysWith: { first, _ in first }
        )
        for binding in store.mountedBindings() {
            let cov = coveragesByBinding[binding.bindingID]
            let mountedCount = mountedItemCounts[binding.bindingID] ?? 0
            let mountedDataless = mountedDatalessCounts[binding.bindingID] ?? 0
            let mountedByteTotal = mountedBytes[binding.bindingID] ?? 0
            let statusNote: String
            if let cov, !cov.isComplete {
                statusNote = "Read-only library (\(cov.status.rawValue): \(cov.reason ?? "incomplete")). Zero bytes written by ULB."
            } else {
                let projectionDesc = binding.projections.count == 1
                    ? binding.projections[0].scope.displayPath
                    : "\(binding.projections.count) disjoint projections"
                statusNote = "Read-only external library (\(projectionDesc)). Zero bytes and zero dotfiles written by ULB."
            }
            let libraryReachable = (cov?.status != .unavailable)
                && FileManager.default.fileExists(atPath: binding.rootDirectory.nativePath)
            locations.append(CustodyLocation(
                id: "mounted-library-\(binding.bindingID.rawValue)",
                label: "Library: \(binding.rootDirectory.lastPathComponent)",
                path: binding.rootDirectory.nativePath,
                custodyClass: .canonicalDurable,
                exists: libraryReachable,
                byteCount: mountedByteTotal,
                itemCount: mountedCount,
                datalessCount: mountedDataless,
                note: statusNote
            ))
        }
        let resolvedBindings = bindingStore ?? RootBindingStore.defaultStore(environment: environment)
        let resolvedJournal = replicaJournal ?? ReplicaJournalStore.defaultStore(environment: environment)
        for replica in resolvedBindings.replicas(for: store.identity) {
            let ledgerEntries = resolvedJournal.ledgerEntries(for: store.identity, bindingID: replica.bindingID)
            let committedCount = ledgerEntries.count
            let committedBytes = ledgerEntries.reduce(Int64(0)) { $0 + $1.byteLength }
            let modeLabel = replica.retiresPrimaryAfterCommit ? "Opt-in migration" : "Verified replica (primary retained)"
            let pauseLabel = replica.isPaused ? " · Paused" : ""
            locations.append(CustodyLocation(
                id: "replica-\(replica.bindingID.rawValue)",
                label: "Replica: \(replica.destinationRootDirectory.lastPathComponent)",
                path: replica.targetDirectory.nativePath,
                custodyClass: .canonicalDurable,
                exists: FileManager.default.fileExists(atPath: replica.destinationPath),
                byteCount: committedBytes,
                itemCount: committedCount,
                note: "\(modeLabel) · \(replica.scope.displayDescription)\(pauseLabel)."
            ))
        }

        // 2. Durable Local Configuration
        let configItems: [(String, String, URL, String)] = [
            ("config-settings", "Host settings", settings.file, "Shared app and browser settings."),
            ("config-root-bindings", "External root bindings", RootBindingStore.defaultFile(environment: environment), "Host-local read-only library folder mounts and verified replica targets (never written into archive folders)."),
            ("config-replica-journal", "Replica transaction journal", ReplicaJournalStore.defaultFile(environment: environment), "Durable 6-state transfer journal and committed replica ledger for crash recovery."),
            ("config-known-stores", "Known store identities", KnownStores.defaultFile(environment: environment), "Tracks StoreID paths so copied stores never inherit bindings."),
            ("config-site-checks", "Site button checks", settings.siteChecksFile.url, "Calendar days only; never stores page addresses."),
            ("config-reaction-rates", "Daily reaction rates", ReactionRateFile.located(in: settings.file.deletingLastPathComponent()).url, "Optional aggregate daily tallies when post counting is enabled."),
            ("config-generations", "Reaction generation ledger", ExternalReactionGenerationLedger.defaultFile(environment: environment), "Serializes cross-process record and withdrawal ordering."),
        ]
        for (id, label, url, note) in configItems {
            locations.append(CustodyLocation(
                id: id,
                label: label,
                path: url.nativePath,
                custodyClass: .durableConfiguration,
                exists: FileManager.default.fileExists(atPath: url.nativePath),
                byteCount: fileSize(of: url),
                note: note
            ))
        }
        #if canImport(Darwin)
        locations.append(CustodyLocation(
            id: "config-keychain",
            label: "macOS Login Keychain",
            path: "com.memorysynchub.universal-like-button.{discord-webhooks,backlog-token}",
            custodyClass: .durableConfiguration,
            exists: true,
            byteCount: 0,
            note: "Optional Discord webhook URLs and Pro backfill tokens (labels only; never stored in archive folders)."
        ))
        #endif

        // 3. Rebuildable & Disposable
        let catalogDir = StoreCatalogCache.defaultDirectory(environment: environment)
        locations.append(CustodyLocation(
            id: "cache-catalog",
            label: "Store catalog cache",
            path: catalogDir.nativePath,
            custodyClass: .rebuildableDisposable,
            exists: FileManager.default.fileExists(atPath: catalogDir.nativePath),
            byteCount: directorySize(of: catalogDir),
            note: "Safe to delete and rebuild; zero saved items are lost."
        ))
        let receiptFile = receiptLog?.file ?? CaptureReceiptLog.defaultFile(environment: environment)
        locations.append(CustodyLocation(
            id: "cache-receipts",
            label: "Capture activity log",
            path: receiptFile.nativePath,
            custodyClass: .rebuildableDisposable,
            exists: FileManager.default.fileExists(atPath: receiptFile.nativePath),
            byteCount: fileSize(of: receiptFile),
            note: "Device-local historical activity ring buffer (cannot be reconstructed from archive files)."
        ))
        let proIndexFile = catalogDir.deletingLastPathComponent().appending(path: "enrichment.sqlite")
        if FileManager.default.fileExists(atPath: proIndexFile.nativePath) {
            locations.append(CustodyLocation(
                id: "cache-pro-enrichment",
                label: "Pro search & OCR index",
                path: proIndexFile.nativePath,
                custodyClass: .rebuildableDisposable,
                exists: true,
                byteCount: fileSize(of: proIndexFile),
                note: "Rebuildable derived OCR, semantic, and perceptual index (persists on disk even when Pro is inactive)."
            ))
        }

        return StoreCustodyReport(
            storePath: store.rootDirectory.nativePath,
            storeIdentity: store.identity?.description,
            totalItems: hygiene.totalItems,
            localItems: hygiene.localItemCount,
            datalessItems: hygiene.datalessItemCount,
            totalBytes: hygiene.totalBytes,
            incompleteItemCount: incompleteItemCount,
            pendingMediaJobCount: activeJobs.count,
            givenUpMediaJobCount: givenUpJobs.count,
            reactions: reactionSummaries,
            unreadableFolders: snapshot.unreadableFolders,
            provenanceScannedImages: provenanceAudit.scannedImageCount,
            provenanceHealthyImages: provenanceAudit.healthyImageCount,
            provenanceIssueCount: provenanceAudit.issues.count,
            locations: locations,
            siteContracts: siteContracts
        )
    }

    private static func fileSize(of url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.nativePath),
              let size = attrs[.size] as? NSNumber
        else { return 0 }
        return size.int64Value
    }

    private static func directorySize(of url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsPackageDescendants]
        ) else { return 0 }
        var total: Int64 = 0
        for case let entry as URL in enumerator {
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize
            else { continue }
            total += Int64(size)
        }
        return total
    }
}
