// SPDX-License-Identifier: MIT

import Foundation

/// Lifecycle disposition of a captured member recorded durably inside the primary store so
/// captures, deferred media retries, live withdrawals, replicas, offline drives, cache clears,
/// and secondary devices (including iOS) share one durable source of custody truth.
public enum CaptureLifecycleDisposition: String, Codable, Sendable, Equatable {
    case activePrimary = "active-primary"
    case pendingMedia = "pending-media"
    case replicated
    /// Intermediate crash-safe state persisted BEFORE retiring the primary copy during migration.
    case retiringPrimary = "retiring-primary"
    case migratedPrimaryRetired = "migrated-primary-retired"
    case withdrawnLocal = "withdrawn-local"
    case withdrawnPendingRemote = "withdrawn-pending-remote"
    case withdrawnReplayed = "withdrawn-replayed"

    /// Whether this record still counts as an active archived copy for external-reaction deduplication.
    public var isActiveForDeduplication: Bool {
        switch self {
        case .activePrimary, .pendingMedia, .replicated, .retiringPrimary, .migratedPrimaryRetired: true
        case .withdrawnLocal, .withdrawnPendingRemote, .withdrawnReplayed: false
        }
    }

    /// Whether this record represents a live primary-store member authorized for local withdrawal.
    public var isLivePrimaryMember: Bool {
        switch self {
        case .activePrimary, .pendingMedia, .replicated: true
        case .retiringPrimary, .migratedPrimaryRetired, .withdrawnLocal, .withdrawnPendingRemote, .withdrawnReplayed: false
        }
    }
}

/// Small versioned lifecycle record persisted inside `<store>/.ulb-lifecycle/<memberID>.json`.
/// Moves with the store via `StoreRelocator` and syncs across iCloud/Syncthing alongside the archive.
public struct CaptureLifecycleRecord: Codable, Sendable, Equatable, Identifiable {
    public static let schemaVersion = 1

    public var id: UUID { memberID }
    public var schemaVersion: Int
    public var captureID: UUID
    public var memberID: UUID
    public var itemUUID: UUID?
    public var reactionID: ReactionID
    /// Exact primary occurrence identifier (`"<reactionFolder>/<relative...>"`), distinguishing the
    /// registered live capture from any independent Finder duplicate sharing the same `itemUUID`.
    public var primaryItemID: ItemID?
    public var externalReaction: String?
    public var subjectKey: String?
    /// Monotonic cross-process generation stamped when this external reaction was recorded.
    public var reactionGeneration: UInt64?
    /// Active `PendingMediaJob.id` while deferred media downloads remain unresolved.
    public var pendingMediaJobID: String?
    public var deliveryGeneration: UInt64
    public var destinationBindingID: RootBindingID?
    public var destinationRelativePath: String?
    public var verifiedRawSHA256: String?
    public var disposition: CaptureLifecycleDisposition
    public var updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, captureID, memberID, itemUUID, reactionID, primaryItemID
        case externalReaction, subjectKey, reactionGeneration, pendingMediaJobID
        case deliveryGeneration, destinationBindingID, destinationRelativePath, verifiedRawSHA256
        case disposition, updatedAt
    }

    public init(
        schemaVersion: Int = CaptureLifecycleRecord.schemaVersion,
        captureID: UUID = UUID(),
        memberID: UUID = UUID(),
        itemUUID: UUID? = nil,
        reactionID: ReactionID,
        primaryItemID: ItemID? = nil,
        externalReaction: String? = nil,
        subjectKey: String? = nil,
        reactionGeneration: UInt64? = nil,
        pendingMediaJobID: String? = nil,
        deliveryGeneration: UInt64 = 1,
        destinationBindingID: RootBindingID? = nil,
        destinationRelativePath: String? = nil,
        verifiedRawSHA256: String? = nil,
        disposition: CaptureLifecycleDisposition,
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.captureID = captureID
        self.memberID = memberID
        self.itemUUID = itemUUID
        self.reactionID = reactionID
        self.primaryItemID = primaryItemID
        self.externalReaction = externalReaction
        self.subjectKey = subjectKey
        self.reactionGeneration = reactionGeneration
        self.pendingMediaJobID = pendingMediaJobID
        self.deliveryGeneration = deliveryGeneration
        self.destinationBindingID = destinationBindingID
        self.destinationRelativePath = destinationRelativePath
        self.verifiedRawSHA256 = verifiedRawSHA256
        self.disposition = disposition
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        captureID = try container.decode(UUID.self, forKey: .captureID)
        memberID = try container.decode(UUID.self, forKey: .memberID)
        itemUUID = try container.decodeIfPresent(UUID.self, forKey: .itemUUID)
        reactionID = try container.decode(ReactionID.self, forKey: .reactionID)
        primaryItemID = try container.decodeIfPresent(ItemID.self, forKey: .primaryItemID)
        externalReaction = try container.decodeIfPresent(String.self, forKey: .externalReaction)
        subjectKey = try container.decodeIfPresent(String.self, forKey: .subjectKey)
        reactionGeneration = try container.decodeIfPresent(UInt64.self, forKey: .reactionGeneration)
        pendingMediaJobID = try container.decodeIfPresent(String.self, forKey: .pendingMediaJobID)
        deliveryGeneration = try container.decodeIfPresent(UInt64.self, forKey: .deliveryGeneration) ?? 1
        destinationBindingID = try container.decodeIfPresent(RootBindingID.self, forKey: .destinationBindingID)
        destinationRelativePath = try container.decodeIfPresent(String.self, forKey: .destinationRelativePath)
        verifiedRawSHA256 = try container.decodeIfPresent(String.self, forKey: .verifiedRawSHA256)
        disposition = try container.decode(CaptureLifecycleDisposition.self, forKey: .disposition)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

/// Durable primary-store repository for `CaptureLifecycleRecord`s stored under
/// `<storeRoot>/.ulb-lifecycle/` (dot-prefixed so ordinary folder scans skip it while
/// cloud sync and store relocation carry it alongside canonical user files).
public struct CaptureLifecycleStore: Sendable {
    public static let directoryName = ".ulb-lifecycle"
    public static let maximumRecordBytes = 256 * 1024

    public let rootDirectory: URL
    public var directory: URL {
        rootDirectory.appending(path: Self.directoryName, directoryHint: .isDirectory)
    }

    public init(storeRootDirectory: URL) {
        self.rootDirectory = storeRootDirectory
    }

    public func recordFile(for memberID: UUID) -> URL {
        directory.appending(path: "\(memberID.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }

    /// Writes `record` atomically inside `<storeRoot>/.ulb-lifecycle/` (`O_NOFOLLOW`, `0o600`).
    public func write(_ record: CaptureLifecycleRecord) throws {
        try VerifiedPath.ensureDirectory(directory, create: true)
        let data = try StoreCodec.exportEncoder.encode(record)
        let target = recordFile(for: record.memberID)
        try FileCoordination.write(data, to: target, coordinate: FileAvailability.isUbiquitous(rootDirectory))
    }

    /// Reads all local non-dataless lifecycle records currently present in `.ulb-lifecycle/`.
    public func allRecords() -> [CaptureLifecycleRecord] {
        (try? allRecordsDetailed().records) ?? []
    }

    /// Reads all local non-dataless lifecycle records alongside counts of unreadable or
    /// cloud-evicted records so destructive operations can fail closed on incomplete state.
    public func allRecordsDetailed() throws -> (records: [CaptureLifecycleRecord], unreadableCount: Int) {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
        } catch where VerifiedPath.isMissingFileError(error) {
            return ([], 0)
        }
        var records: [CaptureLifecycleRecord] = []
        var unreadableCount = 0
        for name in names.sorted() where name.hasSuffix(".json") && VerifiedPath.isComponent(name) {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            guard !FileAvailability.isDataless(file),
                  !FileAvailability.hasCloudPlaceholder(for: file)
            else {
                unreadableCount += 1
                continue
            }
            guard let data = try? VerifiedPath.localData(file, limit: Self.maximumRecordBytes),
                  let decoded = try? StoreCodec.decoder.decode(CaptureLifecycleRecord.self, from: data),
                  decoded.schemaVersion == CaptureLifecycleRecord.schemaVersion
            else {
                unreadableCount += 1
                continue
            }
            records.append(decoded)
        }
        return (records, unreadableCount)
    }

    /// In-memory O(1) index of lifecycle records loaded once for a batch operation
    /// (preventing O(M * N) `.ulb-lifecycle/` directory rescans in replication and migration).
    package struct RecordIndex: Sendable {
        private var latestByPrimaryID: [ItemID: CaptureLifecycleRecord] = [:]
        private var latestByUUID: [UUID: CaptureLifecycleRecord] = [:]
        package private(set) var pendingMediaItemIDs: Set<ItemID> = []

        package init(records: [CaptureLifecycleRecord]) {
            for record in records {
                insert(record)
            }
        }

        package mutating func insert(_ record: CaptureLifecycleRecord) {
            if let id = record.primaryItemID {
                if let existing = latestByPrimaryID[id] {
                    if record.updatedAt >= existing.updatedAt {
                        latestByPrimaryID[id] = record
                    }
                } else {
                    latestByPrimaryID[id] = record
                }
                if record.disposition == .pendingMedia {
                    pendingMediaItemIDs.insert(id)
                } else {
                    pendingMediaItemIDs.remove(id)
                }
            }
            if let uuid = record.itemUUID {
                if let existing = latestByUUID[uuid] {
                    if record.updatedAt >= existing.updatedAt {
                        latestByUUID[uuid] = record
                    }
                } else {
                    latestByUUID[uuid] = record
                }
            }
        }

        package func latestRecord(forItemUUID itemUUID: UUID?, primaryItemID: ItemID?) -> CaptureLifecycleRecord? {
            if let primaryItemID, let byPath = latestByPrimaryID[primaryItemID] {
                return byPath
            }
            if let itemUUID, let byUUID = latestByUUID[itemUUID] {
                return byUUID
            }
            return nil
        }
    }

    package func loadIndex() -> RecordIndex {
        RecordIndex(records: allRecords())
    }

    /// Looks up the most recently updated lifecycle record matching `itemUUID` or `primaryItemID`.
    public func latestRecord(forItemUUID itemUUID: UUID?, primaryItemID: ItemID?) -> CaptureLifecycleRecord? {
        let records = allRecords()
        if let primaryItemID,
           let byPath = records
            .filter({ $0.primaryItemID == primaryItemID })
            .max(by: { $0.updatedAt < $1.updatedAt })
        {
            return byPath
        }
        if let itemUUID {
            return records
                .filter { $0.itemUUID == itemUUID }
                .max(by: { $0.updatedAt < $1.updatedAt })
        }
        return nil
    }

    /// Registers a newly saved primary-store capture member inside `.ulb-lifecycle/`.
    @discardableResult
    public func registerPrimaryMember(
        captureID: UUID = UUID(),
        memberID: UUID = UUID(),
        itemUUID: UUID?,
        primaryItemID: ItemID,
        reactionID: ReactionID,
        externalReaction: String? = nil,
        subjectKey: String? = nil,
        reactionGeneration: UInt64? = nil,
        pendingMediaJobID: String? = nil,
        disposition: CaptureLifecycleDisposition = .activePrimary,
        now: Date = Date()
    ) throws -> CaptureLifecycleRecord {
        let record = CaptureLifecycleRecord(
            captureID: captureID,
            memberID: memberID,
            itemUUID: itemUUID,
            reactionID: reactionID,
            primaryItemID: primaryItemID,
            externalReaction: externalReaction,
            subjectKey: subjectKey,
            reactionGeneration: reactionGeneration,
            pendingMediaJobID: pendingMediaJobID,
            deliveryGeneration: 0,
            disposition: disposition,
            updatedAt: now
        )
        try write(record)
        return record
    }

    /// Updates the pending-media link on an existing primary capture member (or creates one if absent).
    public func markPendingMedia(
        itemUUID: UUID?,
        primaryItemID: ItemID,
        reactionID: ReactionID,
        captureID: UUID,
        jobID: String?,
        externalReaction: String? = nil,
        subjectKey: String? = nil,
        now: Date = Date()
    ) throws {
        if var existing = latestRecord(forItemUUID: itemUUID, primaryItemID: primaryItemID) {
            existing.primaryItemID = primaryItemID
            existing.pendingMediaJobID = jobID
            existing.disposition = jobID != nil ? .pendingMedia : .activePrimary
            existing.updatedAt = now
            try write(existing)
        } else if let jobID {
            _ = try registerPrimaryMember(
                captureID: captureID,
                itemUUID: itemUUID,
                primaryItemID: primaryItemID,
                reactionID: reactionID,
                externalReaction: externalReaction,
                subjectKey: subjectKey,
                pendingMediaJobID: jobID,
                disposition: .pendingMedia,
                now: now
            )
        }
    }

    /// Returns primary `ItemID`s whose durable lifecycle record still awaits pending media completion.
    public func pendingMediaItemIDs() -> Set<ItemID> {
        Set(allRecords().compactMap { record in
            guard record.disposition == .pendingMedia, let id = record.primaryItemID else { return nil }
            return id
        })
    }

    /// Returns whether an active (non-withdrawn) migrated or replicated lifecycle record matches `(external, subject)`.
    public func hasActiveExternalRecord(
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) -> Bool {
        allRecords().contains { record in
            record.disposition.isActiveForDeduplication
                && record.externalReaction == external.rawValue
                && record.subjectKey.map { external.matchesSubjectKey($0, subject.key) } == true
        }
    }

    /// Returns whether an active migrated-away (primary retired) record matches `(external, subject)`.
    public func hasActiveMigratedExternalRecord(
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) -> Bool {
        Self.hasActiveMigratedExternalRecord(in: allRecords(), external: external, subject: subject)
    }

    package static func hasActiveMigratedExternalRecord(
        in records: [CaptureLifecycleRecord],
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) -> Bool {
        records.contains { record in
            (record.disposition == .migratedPrimaryRetired || record.disposition == .retiringPrimary)
                && record.externalReaction == external.rawValue
                && record.subjectKey.map { external.matchesSubjectKey($0, subject.key) } == true
        }
    }

    /// Returns all live primary-store capture members matching `(external, subject)`.
    public func livePrimaryExternalMembers(
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) -> [CaptureLifecycleRecord] {
        Self.livePrimaryExternalMembers(in: allRecords(), external: external, subject: subject)
    }

    package static func livePrimaryExternalMembers(
        in records: [CaptureLifecycleRecord],
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) -> [CaptureLifecycleRecord] {
        records.filter { record in
            record.disposition.isLivePrimaryMember
                && record.externalReaction == external.rawValue
                && record.subjectKey.map { external.matchesSubjectKey($0, subject.key) } == true
        }
    }

    /// Returns active subject keys retained in durable lifecycle records for `external`.
    public func activeExternalSubjectKeys(of external: ExternalReaction) -> [String] {
        allRecords().compactMap { record in
            guard record.disposition.isActiveForDeduplication,
                  record.externalReaction == external.rawValue,
                  let key = record.subjectKey, !key.isEmpty
            else { return nil }
            return key
        }
    }

    /// Marks withdrawn local primary records as `.withdrawnLocal`.
    public func markWithdrawnLocal(_ records: [CaptureLifecycleRecord], now: Date = Date()) throws {
        for var record in records {
            record.disposition = .withdrawnLocal
            record.pendingMediaJobID = nil
            record.updatedAt = now
            try write(record)
        }
    }

    /// Marks active migrated lifecycle records matching `(external, subject)` as `.withdrawnPendingRemote`
    /// so offline withdrawals replay automatically once the destination drive reconnects.
    @discardableResult
    public func markExternalRecordsPendingWithdrawal(
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) throws -> [CaptureLifecycleRecord] {
        try markExternalRecordsPendingWithdrawal(in: allRecords(), external: external, subject: subject)
    }

    @discardableResult
    package func markExternalRecordsPendingWithdrawal(
        in records: [CaptureLifecycleRecord],
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) throws -> [CaptureLifecycleRecord] {
        let matching = records.filter { record in
            (record.disposition == .migratedPrimaryRetired || record.disposition == .retiringPrimary)
                && record.externalReaction == external.rawValue
                && record.subjectKey.map { external.matchesSubjectKey($0, subject.key) } == true
        }
        var updated: [CaptureLifecycleRecord] = []
        for var record in matching {
            record.disposition = .withdrawnPendingRemote
            record.updatedAt = Date()
            try write(record)
            updated.append(record)
        }
        return updated
    }

    /// Cancels any `.withdrawnPendingRemote` records for `(external, subject)` when the user re-likes
    /// the same subject before the offline withdrawal replays.
    public func supersedePendingWithdrawals(
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) throws {
        try supersedePendingWithdrawals(in: allRecords(), external: external, subject: subject)
    }

    package func supersedePendingWithdrawals(
        in records: [CaptureLifecycleRecord],
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) throws {
        let pending = records.filter { record in
            record.disposition == .withdrawnPendingRemote
                && record.externalReaction == external.rawValue
                && record.subjectKey.map { external.matchesSubjectKey($0, subject.key) } == true
        }
        for var record in pending {
            record.disposition = .withdrawnReplayed
            record.updatedAt = Date()
            try write(record)
        }
    }

    /// Returns all records awaiting remote withdrawal replay for `bindingID`.
    public func pendingWithdrawals(for bindingID: RootBindingID) -> [CaptureLifecycleRecord] {
        allRecords().filter {
            $0.destinationBindingID == bindingID && $0.disposition == .withdrawnPendingRemote
        }
    }
}
