// SPDX-License-Identifier: MIT

import Foundation

extension ContentDigest {
    /// The largest picture read whole to take its digest. A larger one is left without.
    static let maximumPictureByteCount = 256 * 1024 * 1024

    /// Streams raw bytes from an open-without-symlink-follow regular file in 1 MiB chunks on the
    /// calling thread, returning exact byte count and raw SHA-256 digest.
    package static func streamRawFileCurrentThread(
        at file: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.isDataless
    ) throws -> (byteLength: Int64, digest: ContentDigest) {
        guard !isFileDataless(file) else { throw LocalFileReadError.datalessCloudFile }
        let input = try VerifiedPath.reader(file)
        defer { try? input.close() }
        var digester = ContentDigester()
        var totalBytes: Int64 = 0
        var isAtEnd = false
        while !isAtEnd {
            let readChunk = {
                guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else {
                    isAtEnd = true
                    return
                }
                totalBytes += Int64(chunk.count)
                digester.update(chunk)
            }
            #if canImport(ObjectiveC)
            try autoreleasepool(invoking: readChunk)
            #else
            try readChunk()
            #endif
        }
        return (totalBytes, digester.finalized())
    }

    /// Streams raw bytes from `source` to a fresh non-replacing regular file at `destination` in
    /// 1 MiB chunks, calling `fsync` before returning exact byte count and raw SHA-256 digest.
    package static func streamCopyAndHash(
        from source: URL,
        to destination: URL
    ) throws -> (byteLength: Int64, digest: ContentDigest) {
        guard !FileAvailability.isDataless(source) else {
            throw LocalFileReadError.datalessCloudFile
        }
        let reader = try VerifiedPath.reader(source)
        defer { try? reader.close() }
        var digester = ContentDigester()
        var totalBytes: Int64 = 0

        #if !os(Windows)
        let destFD = try VerifiedPath.openFile(destination, flags: O_WRONLY | O_CREAT | O_EXCL)
        var succeeded = false
        defer {
            close(destFD)
            if !succeeded { try? FileManager.default.removeItem(at: destination) }
        }
        var isAtEnd = false
        while !isAtEnd {
            let step: () throws -> Void = {
                guard let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty else {
                    isAtEnd = true
                    return
                }
                digester.update(chunk)
                totalBytes += Int64(chunk.count)
                try chunk.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return }
                    var written = 0
                    while written < rawBuffer.count {
                        #if canImport(Darwin)
                        let n = Darwin.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                        #elseif canImport(Glibc)
                        let n = Glibc.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                        #else
                        let n = Musl.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                        #endif
                        if n < 0 {
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        written += n
                    }
                }
            }
            #if canImport(ObjectiveC)
            try autoreleasepool(invoking: step)
            #else
            try step()
            #endif
        }
        _ = fsync(destFD)
        succeeded = true
        #else
        FileManager.default.createFile(atPath: destination.nativePath, contents: nil)
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: destination) } }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
            digester.update(chunk)
            totalBytes += Int64(chunk.count)
            try writer.write(contentsOf: chunk)
        }
        try writer.synchronize()
        succeeded = true
        #endif
        return (totalBytes, digester.finalized())
    }

    /// The digest of what a file of the store holds. A picture's is taken of its bytes
    /// less the record the store embeds in them, which differs from save to save. Reads
    /// only what is on this machine: a file left in the cloud is an error.
    static func ofFile(_ file: URL, isPicture: Bool) throws -> ContentDigest {
        if isPicture {
            let data = try VerifiedPath.localData(file, limit: maximumPictureByteCount)
            return ContentDigest(of: ImageMetadata.strippingULBRecord(from: data))
        }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return try VerifiedPath.withLocalFileAccess(reading: size) {
            try streamRawFileCurrentThread(at: file).digest
        }
    }
}

extension ContentDigest {
    /// The digest of what an item's file holds, as the store tells it (see `SubjectKey`
    /// and `StoreSnapshot.contentDigests`): a picture's bytes less the record embedded in
    /// them, and any other file's bytes. Whatever is kept of an item's content, by any
    /// build, is kept under this. Reads only what is on this computer: a file in the cloud
    /// is an error.
    public static func ofContent(at file: URL, kind: ItemKind) throws -> ContentDigest {
        try ofFile(file, isPicture: kind == .images)
    }

    /// The same, of a file's bytes already read.
    public static func ofContent(_ data: Data, kind: ItemKind) -> ContentDigest {
        ContentDigest(of: kind == .images ? ImageMetadata.strippingULBRecord(from: data) : data)
    }
}

extension ItemRepository {
    /// The digests of what the store's files hold, as far as telling one subject from
    /// another needs them: of every picture, since each save of a picture differs in the
    /// record embedded in it, and of any other file exactly as large as another. A link is
    /// told by its address, and a folder, an empty file and a file left in the cloud by
    /// nothing. Each digest is taken once and kept with the file's entry until the file
    /// changes; `readEntries(for:)` must have run first.
    func contentDigests() -> [ItemID: ContentDigest] {
        let authSnapshot = rootAuthorization.snapshot()
        let (_, cached) = snapshotCache.snapshotEntries()
        var countsBySize: [Int: Int] = [:]
        for entry in cached.values
            where Self.isDigestedWhenAsLargeAsAnother(entry)
                && authSnapshot.capabilities(for: entry.item.id).allowsAutoDigesting
        {
            countsBySize[entry.fileSize ?? 0, default: 0] += 1
        }
        var digests: [ItemID: ContentDigest] = [:]
        var taken: [SnapshotEntryCache.Key: (fingerprint: SnapshotEntryCache.FileFingerprint, digest: ContentDigest)] = [:]
        for (key, entry) in cached {
            guard authSnapshot.capabilities(for: entry.item.id).allowsAutoDigesting else { continue }
            if let digest = entry.contentDigest {
                digests[entry.item.id] = digest
                continue
            }
            let isPicture: Bool
            if Self.isDigestedPicture(entry) {
                isPicture = true
            } else if Self.isDigestedWhenAsLargeAsAnother(entry), countsBySize[entry.fileSize ?? 0, default: 0] > 1 {
                isPicture = false
            } else {
                continue
            }
            let file = fileURL(of: key)
            // The digest is kept under the fingerprint the entry was read with, so the file
            // must be the same one before and after it is read.
            guard SnapshotEntryCache.FileFingerprint.of(file) == entry.fingerprint,
                  let digest = try? ContentDigest.ofFile(file, isPicture: isPicture),
                  SnapshotEntryCache.FileFingerprint.of(file) == entry.fingerprint
            else { continue }
            digests[entry.item.id] = digest
            taken[key] = (entry.fingerprint, digest)
        }
        snapshotCache.recordContentDigests(taken)
        return digests
    }

    private static func isDigestedPicture(_ entry: SnapshotEntryCache.Entry) -> Bool {
        guard !entry.isDataless, let size = entry.fileSize, size > 0, case .image = entry.item.payload else { return false }
        return true
    }

    private static func isDigestedWhenAsLargeAsAnother(_ entry: SnapshotEntryCache.Entry) -> Bool {
        guard !entry.isDataless, let size = entry.fileSize, size > 0 else { return false }
        switch entry.item.payload {
        case .file, .text: return true
        case .image, .link: return false
        }
    }
}

// MARK: - Sharing the storage of files that hold the same bytes

/// What a pass that makes the store's duplicate files share storage did.
public struct StorageSharingReport: Sendable, Equatable {
    /// The files the pass made share another file's storage.
    public var sharedFileCount = 0
    /// What those files hold in bytes, which the store no longer keeps a second time.
    public var sharedByteCount: Int64 = 0
    /// The files that shared another file's storage before the pass. Only APFS says
    /// which do: elsewhere such a file is made to share again and counted as shared.
    public var alreadySharedFileCount = 0
    /// False where the store's file system cannot make files share storage, or the store
    /// is kept in iCloud Drive, which holds every file whole.
    public var isSupported = true

    public init() {}
}

extension ItemRepository {
    /// The most items a file being saved is compared with.
    private static let maximumSharingCandidateCount = 4

    /// Makes a file being saved share the storage of an item that already holds the same
    /// bytes, when there is one. The save is the same with or without this, so a file
    /// that cannot be compared or shared is saved whole.
    func shareStorage(ofStaged file: URL, in staging: URL) {
        guard !FileAvailability.isUbiquitous(rootDirectory),
              let size = SnapshotEntryCache.FileFingerprint.of(file)?.fileSize, size > 0
        else { return }
        let (_, cached) = snapshotCache.snapshotEntries()
        var comparedCount = 0
        for (key, entry) in cached where entry.fingerprint.fileSize == size && !entry.isDataless && entry.fileSize != nil {
            let candidate = fileURL(of: key)
            // The entry may be older than the file: only one that still describes it is a candidate.
            guard SnapshotEntryCache.FileFingerprint.of(candidate) == entry.fingerprint else { continue }
            comparedCount += 1
            switch try? StorageSharing.share(file, with: candidate, staging: staging) {
            case .shared, .alreadyShared, .unsupported: return
            case .notDuplicates, nil: break
            }
            if comparedCount == Self.maximumSharingCandidateCount { return }
        }
    }

    /// Makes every file of the store that holds the same bytes as another share that
    /// one's storage. No file is removed, renamed or given another record or date; a
    /// picture saved twice differs in the record embedded in it and is left whole.
    func shareStorageOfDuplicates(among reactionList: [Reaction]) throws -> StorageSharingReport {
        try lock.ensureNotBeingMoved()
        var report = StorageSharingReport()
        guard !FileAvailability.isUbiquitous(rootDirectory) else {
            report.isSupported = false
            return report
        }
        _ = readEntries(for: reactionList)
        _ = contentDigests()
        let authSnapshot = rootAuthorization.snapshot()
        let (_, cached) = snapshotCache.snapshotEntries()
        var keysByContent: [VolumeContentAndSize: [SnapshotEntryCache.Key]] = [:]
        for (key, entry) in cached {
            guard let digest = entry.contentDigest,
                  !entry.isDataless,
                  authSnapshot.capabilities(for: entry.item.id).allowsStorageSharing
            else { continue }
            let bucket = VolumeContentAndSize(
                deviceID: entry.fingerprint.deviceID,
                digest: digest,
                byteCount: entry.fingerprint.fileSize
            )
            keysByContent[bucket, default: []].append(key)
        }
        return try lock.withStagingDirectory { staging in
            for (content, keys) in keysByContent where keys.count > 1 {
                // Pre-bucket by raw file SHA-256 OUTSIDE the store lock so pictures with identical
                // logical pixel digests but distinct embedded records never trigger O(K^2) locked
                // pairwise byte comparisons.
                var keysByRawDigest: [ContentDigest: [SnapshotEntryCache.Key]] = [:]
                for key in keys.sorted(by: { ($0.folderName, $0.fileName) < ($1.folderName, $1.fileName) }) {
                    guard let entry = cached[key] else { continue }
                    let rawDigest: ContentDigest
                    if case .image = entry.item.payload {
                        let file = fileURL(of: key)
                        guard !FileAvailability.isDataless(file),
                              let hashed = try? ContentDigest.ofFile(file, isPicture: false)
                        else { continue }
                        rawDigest = hashed
                    } else if let existing = entry.contentDigest {
                        // Non-picture `contentDigest` is already the raw file SHA-256.
                        rawDigest = existing
                    } else {
                        continue
                    }
                    keysByRawDigest[rawDigest, default: []].append(key)
                }
                for groupKeys in keysByRawDigest.values where groupKeys.count > 1 {
                    let files = groupKeys.map { fileURL(of: $0) }
                    if try !shareStorageWithinGroup(files, byteCount: content.byteCount, staging: staging, report: &report) {
                        return report
                    }
                }
            }
            return report
        }
    }

    /// Makes byte-identical files strictly within `items` share storage on copy-on-write
    /// file systems without scanning the rest of the store.
    func shareStorage(of items: [Item]) throws -> StorageSharingReport {
        try lock.ensureNotBeingMoved()
        var report = StorageSharingReport()
        guard !FileAvailability.isUbiquitous(rootDirectory) else {
            report.isSupported = false
            return report
        }
        let authSnapshot = rootAuthorization.snapshot()
        var seen: Set<ItemID> = []
        let candidates: [(item: Item, file: URL, deviceID: Int64, byteCount: Int64)] = items.compactMap { item in
            guard seen.insert(item.id).inserted,
                  authSnapshot.capabilities(for: item.id).allowsStorageSharing,
                  let file = try? validatedFileURL(of: item, authSnapshot: authSnapshot)
            else { return nil }
            guard !FileAvailability.isDataless(file),
                  let fingerprint = SnapshotEntryCache.FileFingerprint.of(file),
                  fingerprint.fileSize > 0
            else { return nil }
            return (item, file, fingerprint.deviceID, fingerprint.fileSize)
        }
        var byVolumeAndSize: [VolumeAndSize: [(item: Item, file: URL)]] = [:]
        for candidate in candidates {
            byVolumeAndSize[VolumeAndSize(deviceID: candidate.deviceID, byteCount: candidate.byteCount), default: []]
                .append((candidate.item, candidate.file))
        }
        return try lock.withStagingDirectory { staging in
            for (bucket, group) in byVolumeAndSize where group.count > 1 {
                var byRawDigest: [ContentDigest: [URL]] = [:]
                for entry in group.sorted(by: { $0.item.id.rawValue < $1.item.id.rawValue }) {
                    guard let rawDigest = try? ContentDigest.ofFile(entry.file, isPicture: false) else { continue }
                    byRawDigest[rawDigest, default: []].append(entry.file)
                }
                for files in byRawDigest.values where files.count > 1 {
                    if try !shareStorageWithinGroup(files, byteCount: bucket.byteCount, staging: staging, report: &report) {
                        return report
                    }
                }
            }
            return report
        }
    }

    /// Returns `false` if copy-on-write cloning is unsupported on this volume so the caller exits early.
    private func shareStorageWithinGroup(
        _ files: [URL],
        byteCount: Int64,
        staging: URL,
        report: inout StorageSharingReport
    ) throws -> Bool {
        var originals: [URL] = []
        for file in files {
            var isDuplicate = false
            var index = 0
            while index < originals.count {
                let original = originals[index]
                let outcome: StorageSharing.Outcome
                do {
                    outcome = try lock.withLock {
                        try StorageSharing.share(file, with: original, staging: staging)
                    }
                } catch where Self.isTransientSharingError(error) {
                    if !FileManager.default.fileExists(atPath: original.nativePath)
                        || FileAvailability.isDataless(original)
                    {
                        originals.remove(at: index)
                        continue
                    }
                    isDuplicate = true
                    break
                }
                switch outcome {
                case .shared:
                    report.sharedFileCount += 1
                    report.sharedByteCount += byteCount
                    isDuplicate = true
                case .alreadyShared:
                    report.alreadySharedFileCount += 1
                    isDuplicate = true
                case .notDuplicates:
                    index += 1
                    continue
                case .unsupported:
                    report.isSupported = false
                    return false
                }
                break
            }
            if !isDuplicate,
               FileManager.default.fileExists(atPath: file.nativePath),
               !FileAvailability.isDataless(file)
            {
                originals.append(file)
            }
        }
        return true
    }

    private static func isTransientSharingError(_ error: any Error) -> Bool {
        if VerifiedPath.isMissingFileError(error) { return true }
        #if !os(Windows)
        if (error as? POSIXError)?.code == .ESTALE { return true }
        #endif
        if (error as? LocalFileReadError) == .datalessCloudFile { return true }
        return false
    }

    private struct VolumeContentAndSize: Hashable {
        let deviceID: Int64
        let digest: ContentDigest
        let byteCount: Int64
    }

    private struct VolumeAndSize: Hashable {
        let deviceID: Int64
        let byteCount: Int64
    }

    private func fileURL(of key: SnapshotEntryCache.Key) -> URL {
        rootDirectory
            .appending(path: key.folderName, directoryHint: .isDirectory)
            .appending(path: key.fileName, directoryHint: .notDirectory)
    }
}

extension ItemStore {
    /// Makes every file of the store that holds the same bytes as another share that
    /// one's storage, on a file system that can (see `StorageSharing`). Every item stays
    /// as it is to look at: its name, its record and its dates.
    @discardableResult
    public func shareStorageOfDuplicates() throws -> StorageSharingReport {
        try itemRepository.shareStorageOfDuplicates(among: reactions())
    }

    /// Shares copy-on-write storage strictly among byte-identical files within `items`.
    @discardableResult
    public func shareStorage(of items: [Item]) throws -> StorageSharingReport {
        try itemRepository.shareStorage(of: items)
    }
}
