// SPDX-License-Identifier: MIT

import Foundation

/// Explicit three-identity model separating:
/// 1. `OccurrenceIdentity`: exact location spelling inside a store/binding (for collision detection),
/// 2. `PhysicalFileVersion`: volume-stable physical file identity + metadata version (preventing
///    `st_dev` remount churn without conflating hard-linked occurrences),
/// 3. `LogicalMemberIdentity`: logical capture membership and stable item UUID.

/// Exact occurrence of a file within a store or mounted root binding.
public struct OccurrenceIdentity: Hashable, Codable, Sendable {
    public let storeID: StoreID?
    public let bindingID: RootBindingID?
    public let exactRelativeSpelling: String

    public init(storeID: StoreID?, bindingID: RootBindingID?, exactRelativeSpelling: String) {
        self.storeID = storeID
        self.bindingID = bindingID
        self.exactRelativeSpelling = exactRelativeSpelling
    }

    /// Canonical case- and Unicode-folded key used strictly for collision detection before
    /// inserting occurrences into lookup tables.
    public var canonicalCollisionKey: String {
        PortableFileName.composed(exactRelativeSpelling).lowercased()
    }
}

/// Detects case- and Unicode-equivalent occurrence collisions before dictionary insertion so
/// ambiguous pairs are explicitly surfaced and excluded from lookup, export, and mutation.
public struct CanonicalCollisionDetector<Value>: Sendable where Value: Sendable {
    public struct Result: Sendable {
        public let unique: [ItemID: Value]
        public let ambiguousIDs: Set<ItemID>

        public init(unique: [ItemID: Value], ambiguousIDs: Set<ItemID>) {
            self.unique = unique
            self.ambiguousIDs = ambiguousIDs
        }
    }

    private struct BucketKey: Hashable {
        let bindingID: RootBindingID?
        let reactionFolderFolded: String
        let relativeFolded: String
    }

    private var entriesByBucket: [BucketKey: [(id: ItemID, value: Value)]] = [:]

    public init() {}

    public mutating func insert(id: ItemID, value: Value) {
        let key: BucketKey
        if let locator = ItemLocator(itemID: id) {
            key = BucketKey(
                bindingID: locator.bindingID,
                reactionFolderFolded: PortableFileName.composed(locator.reactionFolder).lowercased(),
                relativeFolded: PortableFileName.composed(locator.relativePath).lowercased()
            )
        } else {
            key = BucketKey(
                bindingID: nil,
                reactionFolderFolded: "",
                relativeFolded: PortableFileName.composed(id.rawValue).lowercased()
            )
        }
        entriesByBucket[key, default: []].append((id, value))
    }

    public func finalize() -> Result {
        var unique: [ItemID: Value] = [:]
        var ambiguousIDs: Set<ItemID> = []
        unique.reserveCapacity(entriesByBucket.count)
        for bucket in entriesByBucket.values {
            if bucket.count == 1, let only = bucket.first {
                unique[only.id] = only.value
            } else {
                for entry in bucket {
                    ambiguousIDs.insert(entry.id)
                }
            }
        }
        return Result(unique: unique, ambiguousIDs: ambiguousIDs)
    }
}

/// Stable volume identity resistant to ephemeral POSIX `st_dev` remount churn across external drives and SMB mounts.
public enum PhysicalVolumeIdentity: Hashable, Codable, Sendable {
    case local(volumeUUID: String)
    case network(server: String, share: String, fsType: String)
    case deviceFallback(deviceID: Int64)

    /// Resolves a stable volume identity for `url` without faulting cloud-evicted file contents.
    public static func of(_ url: URL) -> PhysicalVolumeIdentity? {
        #if canImport(Darwin)
        let keys: Set<URLResourceKey> = [
            .volumeUUIDStringKey,
            .volumeIsLocalKey,
            .volumeURLForRemountingKey,
            .volumeLocalizedFormatDescriptionKey,
        ]
        if let values = try? url.resourceValues(forKeys: keys) {
            if values.volumeIsLocal == false, let remount = values.volumeURLForRemounting {
                let server = remount.host(percentEncoded: false)?.lowercased() ?? ""
                let share = remount.path(percentEncoded: false)
                let fsType = values.volumeLocalizedFormatDescription ?? remount.scheme?.lowercased() ?? "network"
                if !server.isEmpty || !share.isEmpty {
                    return .network(server: server, share: share, fsType: fsType)
                }
            }
            if let uuid = values.volumeUUIDString, !uuid.isEmpty {
                return .local(volumeUUID: uuid.uppercased())
            }
        }
        #endif
        guard let stat = SnapshotEntryCache.FileStat.of(url) else { return nil }
        return .deviceFallback(deviceID: stat.fingerprint.deviceID)
    }
}

/// Physical file version combining stable volume identity, inode/file index, byte size, and timestamps.
public struct PhysicalFileVersion: Hashable, Codable, Sendable {
    public let volume: PhysicalVolumeIdentity
    public let fileID: Int64
    public let fileSize: Int64
    public let mtimeNs: Int64
    public let ctimeNs: Int64

    public init(
        volume: PhysicalVolumeIdentity,
        fileID: Int64,
        fileSize: Int64,
        mtimeNs: Int64,
        ctimeNs: Int64
    ) {
        self.volume = volume
        self.fileID = fileID
        self.fileSize = fileSize
        self.mtimeNs = mtimeNs
        self.ctimeNs = ctimeNs
    }

    /// Reads the physical file version of `url` without following symlinks or materializing cloud bytes.
    public static func of(_ url: URL) -> PhysicalFileVersion? {
        guard let stat = SnapshotEntryCache.FileStat.of(url) else { return nil }
        let volume = PhysicalVolumeIdentity.of(url) ?? .deviceFallback(deviceID: stat.fingerprint.deviceID)
        return PhysicalFileVersion(
            volume: volume,
            fileID: stat.fingerprint.inode,
            fileSize: stat.fingerprint.fileSize,
            mtimeNs: stat.fingerprint.mtimeNs,
            ctimeNs: stat.fingerprint.ctimeNs
        )
    }

    public func matchesContentIdentity(of other: PhysicalFileVersion) -> Bool {
        volume == other.volume
            && fileID == other.fileID
            && fileSize == other.fileSize
            && mtimeNs == other.mtimeNs
    }
}

/// Logical capture membership linking saved files across retries, copies, and replicas.
public struct LogicalMemberIdentity: Hashable, Codable, Sendable {
    public let captureID: UUID?
    public let memberID: UUID?
    public let itemUUID: UUID?

    public init(captureID: UUID? = nil, memberID: UUID? = nil, itemUUID: UUID? = nil) {
        self.captureID = captureID
        self.memberID = memberID
        self.itemUUID = itemUUID
    }
}

/// Old-to-new occurrence mapping emitted when an item moves or migrates across roots so
/// `HistoryUndoStack` can rebase inverses and Pro `StoreIndexing` (`enrichment.sqlite`) can
/// re-key derived OCR/embeddings/transcripts without silent loss or redundant re-indexing.
public struct OccurrenceMapping: Codable, Sendable, Equatable {
    public let oldLocator: ItemLocator
    public let newLocator: ItemLocator
    public let itemUUID: UUID?
    public let oldFileVersion: PhysicalFileVersion?
    public let newFileVersion: PhysicalFileVersion?
    public let verifiedRawSHA256: String
    public let logicalContentSHA256: String?
    public let migratedAt: Date

    public init(
        oldLocator: ItemLocator,
        newLocator: ItemLocator,
        itemUUID: UUID?,
        oldFileVersion: PhysicalFileVersion?,
        newFileVersion: PhysicalFileVersion?,
        verifiedRawSHA256: String,
        logicalContentSHA256: String? = nil,
        migratedAt: Date = Date()
    ) {
        self.oldLocator = oldLocator
        self.newLocator = newLocator
        self.itemUUID = itemUUID
        self.oldFileVersion = oldFileVersion
        self.newFileVersion = newFileVersion
        self.verifiedRawSHA256 = verifiedRawSHA256
        self.logicalContentSHA256 = logicalContentSHA256
        self.migratedAt = migratedAt
    }
}
