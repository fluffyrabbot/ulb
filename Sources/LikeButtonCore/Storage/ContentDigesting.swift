// SPDX-License-Identifier: MIT

import Foundation

extension ContentDigest {
    /// The largest picture read whole to take its digest. A larger one is left without.
    static let maximumPictureByteCount = 256 * 1024 * 1024

    /// The digest of what a file of the store holds. A picture's is taken of its bytes
    /// less the record the store embeds in them, which differs from save to save. Reads
    /// only what is on this machine: a file left in the cloud is an error.
    static func ofFile(_ file: URL, isPicture: Bool) throws -> ContentDigest {
        if isPicture {
            let data = try VerifiedPath.localData(file, limit: maximumPictureByteCount)
            return ContentDigest(of: ImageMetadata.strippingULBRecord(from: data))
        }
        return try VerifiedPath.withLocalFileAccess {
            guard !FileAvailability.isDataless(file) else { throw LocalFileReadError.datalessCloudFile }
            let input = try VerifiedPath.reader(file)
            defer { try? input.close() }
            var digester = ContentDigester()
            var isAtEnd = false
            while !isAtEnd {
                let readChunk = {
                    guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else {
                        isAtEnd = true
                        return
                    }
                    digester.update(chunk)
                }
                #if canImport(ObjectiveC)
                try autoreleasepool(invoking: readChunk)
                #else
                try readChunk()
                #endif
            }
            return digester.finalized()
        }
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
        let (_, cached) = snapshotCache.snapshotEntries()
        var countsBySize: [Int: Int] = [:]
        for entry in cached.values where Self.isDigestedWhenAsLargeAsAnother(entry) {
            countsBySize[entry.fileSize ?? 0, default: 0] += 1
        }
        var digests: [ItemID: ContentDigest] = [:]
        var taken: [SnapshotEntryCache.Key: (fingerprint: SnapshotEntryCache.FileFingerprint, digest: ContentDigest)] = [:]
        for (key, entry) in cached {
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
            let file = rootDirectory
                .appending(path: key.folderName, directoryHint: .isDirectory)
                .appending(path: key.fileName, directoryHint: .notDirectory)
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
