// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension ItemStore {
    private static let maximumProvenanceRepairImageBytes = 64 * 1024 * 1024

    /// Computes a local, `SF_DATALESS`-safe storage breakdown, cloud-eviction readiness audit,
    /// and APFS copy-on-write duplicate block-sharing preview without modifying or downloading files.
    public func storageHygieneReport(snapshot: StoreSnapshot) -> StorageHygieneReport {
        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let datalessSet = snapshot.datalessItems

        var totalBytes: Int64 = 0
        var localCount = 0
        var datalessIDs: [ItemID] = []

        var reactionStats: [ReactionID: (count: Int, bytes: Int64, dataless: Int)] = [:]
        var kindStats: [ItemKind: (count: Int, bytes: Int64, dataless: Int)] = [:]
        var siteStats: [String: (count: Int, bytes: Int64, dataless: Int)] = [:]
        var localItemsBySize: [Int: [Item]] = [:]

        for item in snapshot.items {
            let size = snapshot.fileSizes[item.id] ?? 0
            let byteCount = Int64(max(0, size))
            let isDataless = datalessSet.contains(item.id)
            totalBytes += byteCount
            if isDataless {
                datalessIDs.append(item.id)
            } else {
                localCount += 1
                if size > 0 {
                    switch item.payload {
                    case .file, .text, .image:
                        localItemsBySize[size, default: []].append(item)
                    case .link:
                        break
                    }
                }
            }

            let reactionEntry = reactionStats[item.reactionIdentifier] ?? (0, 0, 0)
            reactionStats[item.reactionIdentifier] = (
                reactionEntry.count + 1,
                reactionEntry.bytes + byteCount,
                reactionEntry.dataless + (isDataless ? 1 : 0)
            )

            let kind = ItemKind(of: item)
            let kindEntry = kindStats[kind] ?? (0, 0, 0)
            kindStats[kind] = (
                kindEntry.count + 1,
                kindEntry.bytes + byteCount,
                kindEntry.dataless + (isDataless ? 1 : 0)
            )

            if let site = item.site?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty {
                let siteEntry = siteStats[site] ?? (0, 0, 0)
                siteStats[site] = (
                    siteEntry.count + 1,
                    siteEntry.bytes + byteCount,
                    siteEntry.dataless + (isDataless ? 1 : 0)
                )
            }
        }

        // Only compute content digests for local non-dataless files that share an identical byte size.
        var duplicateGroupCount = 0
        var reclaimableFileCount = 0
        var reclaimableBytes: Int64 = 0
        var alreadySharedCount = 0

        for (size, candidates) in localItemsBySize where candidates.count > 1 {
            var groupsByDigest: [ContentDigest: [Item]] = [:]
            for item in candidates {
                let url = fileURL(of: item)
                guard !itemRepository.isFileDataless(url), !FileAvailability.hasCloudPlaceholder(for: url) else { continue }
                let isPicture: Bool
                if case .image = item.payload {
                    isPicture = true
                } else {
                    isPicture = false
                }
                // APFS block sharing compares exact raw file bytes; cached image digests strip the embedded
                // ULB record and therefore cannot stand in for raw-byte equality.
                let digest: ContentDigest?
                if !isPicture, let cached = snapshot.contentDigests[item.id] {
                    digest = cached
                } else {
                    digest = try? ContentDigest.ofFile(url, isPicture: false)
                }
                if let digest {
                    groupsByDigest[digest, default: []].append(item)
                }
            }

            for (_, group) in groupsByDigest where group.count > 1 {
                duplicateGroupCount += 1
                let (reclaimable, alreadyShared) = classifyStorageSharingCandidates(group)
                reclaimableFileCount += reclaimable
                reclaimableBytes += Int64(reclaimable) * Int64(size)
                alreadySharedCount += alreadyShared
            }
        }

        let byReaction = reactionStats.map { id, entry in
            StorageBreakdownBucket(
                id: id.rawValue,
                label: reactionsByID[id]?.title ?? id.rawValue,
                itemCount: entry.count,
                totalBytes: entry.bytes,
                datalessCount: entry.dataless
            )
        }.sorted { left, right in
            left.totalBytes != right.totalBytes ? left.totalBytes > right.totalBytes : left.label < right.label
        }

        let byKind = kindStats.map { kind, entry in
            StorageBreakdownBucket(
                id: kind.name,
                label: kind.name.capitalized,
                itemCount: entry.count,
                totalBytes: entry.bytes,
                datalessCount: entry.dataless
            )
        }.sorted { left, right in
            left.totalBytes != right.totalBytes ? left.totalBytes > right.totalBytes : left.label < right.label
        }

        let bySite = siteStats.map { site, entry in
            StorageBreakdownBucket(
                id: site,
                label: site,
                itemCount: entry.count,
                totalBytes: entry.bytes,
                datalessCount: entry.dataless
            )
        }.sorted { left, right in
            left.totalBytes != right.totalBytes ? left.totalBytes > right.totalBytes : left.label < right.label
        }

        return StorageHygieneReport(
            totalItems: snapshot.items.count,
            totalBytes: totalBytes,
            localItemCount: localCount,
            datalessItemCount: datalessIDs.count,
            datalessItemIDs: datalessIDs.sorted { $0.rawValue < $1.rawValue },
            duplicateGroupCount: duplicateGroupCount,
            reclaimableDuplicateFileCount: reclaimableFileCount,
            reclaimableDuplicateBytes: reclaimableBytes,
            alreadySharedDuplicateFileCount: alreadySharedCount,
            byReaction: byReaction,
            byKind: byKind,
            bySite: Array(bySite.prefix(12))
        )
    }

    /// Audits local non-dataless PNG and JPEG images for consistency between filesystem extended
    /// attributes (`StoreCodec.recordAttributeName`) and lossless embedded image provenance chunks
    /// (`ImageMetadata` PNG `iTXt` / JPEG `COM`), never modifying files or faulting cloud bytes.
    public func auditImageProvenance(snapshot: StoreSnapshot) -> ProvenanceAuditReport {
        var scannedCount = 0
        var healthyCount = 0
        var skippedDatalessCount = 0
        var issues: [ProvenanceIssue] = []

        for item in snapshot.items {
            guard case .image(let fileName) = item.payload,
                  Self.provenanceTypeIdentifier(forFileName: fileName) != nil
            else { continue }

            let url = fileURL(of: item)
            if snapshot.datalessItems.contains(item.id)
                || itemRepository.isFileDataless(url)
                || FileAvailability.hasCloudPlaceholder(for: url)
            {
                skippedDatalessCount += 1
                continue
            }

            scannedCount += 1
            let xattrRecord = StoreCodec.readRecord(of: url)
            let embeddedRecord = ImageMetadata.readRecord(of: url)

            switch (xattrRecord, embeddedRecord) {
            case (nil, nil):
                healthyCount += 1
            case (let xattr?, let embedded?) where xattr == embedded:
                healthyCount += 1
            case (.some, nil):
                issues.append(ProvenanceIssue(
                    itemID: item.id,
                    kind: .missingEmbeddedChunk,
                    detail: "File extended attribute is present, but the image lacks its lossless embedded provenance chunk."
                ))
            case (nil, .some):
                issues.append(ProvenanceIssue(
                    itemID: item.id,
                    kind: .missingExtendedAttribute,
                    detail: "Embedded image provenance is intact, but the filesystem extended attribute was stripped."
                ))
            case (.some, .some):
                issues.append(ProvenanceIssue(
                    itemID: item.id,
                    kind: .divergent,
                    detail: "Extended attribute and embedded image provenance differ."
                ))
            }
        }

        issues.sort { $0.itemID.rawValue < $1.itemID.rawValue }
        return ProvenanceAuditReport(
            scannedImageCount: scannedCount,
            healthyImageCount: healthyCount,
            skippedDatalessCount: skippedDatalessCount,
            issues: issues
        )
    }

    /// Explicitly repairs mismatched PNG/JPEG provenance metadata for `itemIDs` without re-encoding
    /// pixels or materializing cloud-evicted (`SF_DATALESS`) files. Preserves original file timestamps.
    public func repairImageProvenance(for itemIDs: [ItemID]) throws -> ProvenanceRepairReport {
        guard !itemIDs.isEmpty else { return ProvenanceRepairReport() }
        try lock.ensureNotBeingMoved()

        var repairedCount = 0
        var skippedCount = 0
        var failedCount = 0

        let authSnapshot = rootAuthorization.snapshot()
        try lock.withStagingDirectory { staging in
            try lock.withLock {
                var seen: Set<ItemID> = []
                for itemID in itemIDs where seen.insert(itemID).inserted {
                    guard authSnapshot.capabilities(for: itemID).allowsMetadataMutation else {
                        skippedCount += 1
                        continue
                    }
                    guard let found = itemRepository.item(id: itemID),
                          case .image(let fileName) = found.item.payload,
                          let typeIdentifier = Self.provenanceTypeIdentifier(forFileName: fileName)
                    else {
                        skippedCount += 1
                        continue
                    }

                    guard let fileURL = try? itemRepository.validatedFileURL(of: found.item, authSnapshot: authSnapshot, requireExisting: false) else {
                        skippedCount += 1
                        continue
                    }
                    guard !itemRepository.isFileDataless(fileURL),
                          !FileAvailability.hasCloudPlaceholder(for: fileURL)
                    else {
                        skippedCount += 1
                        continue
                    }

                    let xattrRecord = StoreCodec.readRecord(of: fileURL)
                    let embeddedRecord = ImageMetadata.readRecord(of: fileURL)

                    switch (xattrRecord, embeddedRecord) {
                    case (nil, nil):
                        skippedCount += 1
                    case (let xattr?, let embedded?) where xattr == embedded:
                        skippedCount += 1
                    case (nil, let embedded?):
                        do {
                            try StoreCodec.writeMetadata(record: embedded, on: fileURL, allowLackOfRoom: false)
                            repairedCount += 1
                        } catch {
                            failedCount += 1
                        }
                    case (let xattr?, let embedded):
                        let canonical = Self.reconciledRecord(xattr: xattr, embedded: embedded)
                        do {
                            let originalBytes = try FileAvailability.readLocalFileWithoutMaterializing(
                                fileURL,
                                maximumBytes: Self.maximumProvenanceRepairImageBytes
                            )
                            let updatedBytes = ImageMetadata.embedding(
                                record: canonical,
                                into: originalBytes,
                                typeIdentifier: typeIdentifier
                            )
                            guard ImageMetadata.readRecord(from: updatedBytes) == canonical else {
                                failedCount += 1
                                continue
                            }

                            let originalAttrs = try? FileManager.default.attributesOfItem(atPath: fileURL.nativePath)
                            let staged = staging.appending(path: "prov-\(UUID().uuidString).\(fileURL.pathExtension)")
                            try VerifiedPath.write(updatedBytes, to: staged)
                            if let permissions = originalAttrs?[.posixPermissions] {
                                try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: staged.nativePath)
                            }
                            if let modDate = originalAttrs?[.modificationDate] as? Date {
                                try? FileManager.default.setAttributes([.modificationDate: modDate], ofItemAtPath: staged.nativePath)
                            }
                            if let createDate = originalAttrs?[.creationDate] as? Date {
                                try? FileManager.default.setAttributes([.creationDate: createDate], ofItemAtPath: staged.nativePath)
                            }
                            try StoreCodec.writeMetadata(record: canonical, on: staged, allowLackOfRoom: false)

                            try replaceFileAtomically(staged, inPlaceOf: fileURL)
                            repairedCount += 1
                        } catch LocalFileReadError.datalessCloudFile {
                            skippedCount += 1
                        } catch {
                            failedCount += 1
                        }
                    }
                }
            }
        }

        return ProvenanceRepairReport(
            repairedCount: repairedCount,
            skippedCount: skippedCount,
            failedCount: failedCount
        )
    }

    // MARK: - Helpers

    private func classifyStorageSharingCandidates(_ items: [Item]) -> (reclaimable: Int, alreadyShared: Int) {
        #if canImport(Darwin)
        struct CloneBucket: Hashable {
            let deviceID: Int64
            let cloneID: UInt64
        }
        struct InodeBucket: Hashable {
            let deviceID: Int64
            let inode: UInt64
        }
        var seenClones: Set<CloneBucket> = []
        var seenInodes: Set<InodeBucket> = []
        var uniqueBackingCount = 0
        var alreadyShared = 0

        for item in items {
            let url = fileURL(of: item)
            let stats: (deviceID: Int64, inode: UInt64, cloneID: UInt64?)? = try? VerifiedPath.withLocalFileAccess {
                let fd = try VerifiedPath.openFile(url)
                defer { close(fd) }
                var info = stat()
                guard fstat(fd, &info) == 0, (info.st_flags & UInt32(SF_DATALESS)) == 0 else { return nil }
                return (Int64(info.st_dev), UInt64(info.st_ino), StorageSharing.cloneIdentifier(of: fd))
            }
            guard let stats else { continue }
            if let cloneID = stats.cloneID {
                if seenClones.insert(CloneBucket(deviceID: stats.deviceID, cloneID: cloneID)).inserted {
                    uniqueBackingCount += 1
                } else {
                    alreadyShared += 1
                }
            } else if seenInodes.insert(InodeBucket(deviceID: stats.deviceID, inode: stats.inode)).inserted {
                uniqueBackingCount += 1
            } else {
                alreadyShared += 1
            }
        }

        let reclaimable = max(0, uniqueBackingCount - 1)
        return (reclaimable: reclaimable, alreadyShared: alreadyShared)
        #else
        return (reclaimable: max(0, items.count - 1), alreadyShared: 0)
        #endif
    }

    private func replaceFileAtomically(_ replacement: URL, inPlaceOf target: URL) throws {
        #if canImport(Darwin)
        if FileAvailability.isUbiquitous(rootDirectory) {
            var coordinatorError: NSError?
            var innerError: (any Error)?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &coordinatorError) { coordinatedTarget in
                do {
                    _ = try FileManager.default.replaceItemAt(coordinatedTarget, withItemAt: replacement)
                } catch {
                    innerError = error
                }
            }
            if let innerError { throw innerError }
            if let coordinatorError { throw coordinatorError }
            return
        }
        _ = try FileManager.default.replaceItemAt(target, withItemAt: replacement)
        #elseif os(Windows)
        // Foundation has no replacement of one file by another on Windows (the call stops
        // the program), and the store has none of its own there, so the repair of an
        // image's embedded record fails for that item and is counted as failed.
        throw CocoaError(.featureUnsupported)
        #else
        _ = try FileManager.default.replaceItemAt(target, withItemAt: replacement)
        #endif
    }

    private static func provenanceTypeIdentifier(forFileName fileName: String) -> String? {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "png": "public.png"
        case "jpg", "jpeg", "jpe": "public.jpeg"
        default: nil
        }
    }

    private static func reconciledRecord(xattr: StoreCodec.Record, embedded: StoreCodec.Record?) -> StoreCodec.Record {
        guard let embedded else { return xattr }
        var merged = xattr
        if merged.itemUUID == nil { merged.itemUUID = embedded.itemUUID }
        if merged.linkURL == nil { merged.linkURL = embedded.linkURL }
        if merged.provenance.method == nil { merged.provenance.method = embedded.provenance.method }
        if merged.provenance.externalReaction == nil { merged.provenance.externalReaction = embedded.provenance.externalReaction }
        if merged.provenance.application == nil { merged.provenance.application = embedded.provenance.application }
        if merged.provenance.sourceURL == nil { merged.provenance.sourceURL = embedded.provenance.sourceURL }
        if merged.provenance.title == nil { merged.provenance.title = embedded.provenance.title }
        if merged.provenance.pageURL == nil { merged.provenance.pageURL = embedded.provenance.pageURL }
        if merged.provenance.pageTitle == nil { merged.provenance.pageTitle = embedded.provenance.pageTitle }
        if merged.provenance.product == nil { merged.provenance.product = embedded.provenance.product }
        return merged
    }
}
