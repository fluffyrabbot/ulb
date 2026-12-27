// SPDX-License-Identifier: MIT

import Foundation

/// Lifecycle disposition of a captured member recorded durably inside the primary store so
/// offline drives, cache clears, and secondary devices (including iOS) never mistake a
/// migrated capture for "never existed".
public enum CaptureLifecycleDisposition: String, Codable, Sendable, Equatable {
    case activePrimary = "active-primary"
    case replicated
    case migratedPrimaryRetired = "migrated-primary-retired"
    case withdrawnPendingRemote = "withdrawn-pending-remote"
    case withdrawnReplayed = "withdrawn-replayed"

    /// Whether this record still counts as an active archived copy for external-reaction deduplication.
    public var isActiveForDeduplication: Bool {
        switch self {
        case .activePrimary, .replicated, .migratedPrimaryRetired: true
        case .withdrawnPendingRemote, .withdrawnReplayed: false
        }
    }
}

/// Small versioned lifecycle record persisted inside `<store>/.ulb-lifecycle/<captureID>.json`.
/// Moves with the store via `StoreRelocator` and syncs across iCloud/Syncthing alongside the archive.
public struct CaptureLifecycleRecord: Codable, Sendable, Equatable, Identifiable {
    public static let schemaVersion = 1

    public var id: UUID { memberID }
    public var schemaVersion: Int
    public var captureID: UUID
    public var memberID: UUID
    public var itemUUID: UUID?
    public var reactionID: ReactionID
    public var externalReaction: String?
    public var subjectKey: String?
    public var deliveryGeneration: UInt64
    public var destinationBindingID: RootBindingID
    public var destinationRelativePath: String
    public var verifiedRawSHA256: String
    public var disposition: CaptureLifecycleDisposition
    public var updatedAt: Date

    public init(
        schemaVersion: Int = CaptureLifecycleRecord.schemaVersion,
        captureID: UUID = UUID(),
        memberID: UUID = UUID(),
        itemUUID: UUID? = nil,
        reactionID: ReactionID,
        externalReaction: String? = nil,
        subjectKey: String? = nil,
        deliveryGeneration: UInt64 = 1,
        destinationBindingID: RootBindingID,
        destinationRelativePath: String,
        verifiedRawSHA256: String,
        disposition: CaptureLifecycleDisposition,
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.captureID = captureID
        self.memberID = memberID
        self.itemUUID = itemUUID
        self.reactionID = reactionID
        self.externalReaction = externalReaction
        self.subjectKey = subjectKey
        self.deliveryGeneration = deliveryGeneration
        self.destinationBindingID = destinationBindingID
        self.destinationRelativePath = destinationRelativePath
        self.verifiedRawSHA256 = verifiedRawSHA256
        self.disposition = disposition
        self.updatedAt = updatedAt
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(record)
        let target = recordFile(for: record.memberID)
        try FileCoordination.write(data, to: target, coordinate: FileAvailability.isUbiquitous(rootDirectory))
    }

    /// Reads all local non-dataless lifecycle records currently present in `.ulb-lifecycle/`.
    public func allRecords() -> [CaptureLifecycleRecord] {
        guard FileManager.default.fileExists(atPath: directory.nativePath),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
        else { return [] }
        var records: [CaptureLifecycleRecord] = []
        for name in names.sorted() where name.hasSuffix(".json") && VerifiedPath.isComponent(name) {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            guard !FileAvailability.isDataless(file),
                  !FileAvailability.hasCloudPlaceholder(for: file),
                  let data = try? VerifiedPath.localData(file, limit: Self.maximumRecordBytes),
                  let decoded = try? JSONDecoder().decode(CaptureLifecycleRecord.self, from: data),
                  decoded.schemaVersion == CaptureLifecycleRecord.schemaVersion
            else { continue }
            records.append(decoded)
        }
        return records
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

    /// Marks active migrated lifecycle records matching `(external, subject)` as `.withdrawnPendingRemote`
    /// so offline withdrawals replay automatically once the destination drive reconnects.
    @discardableResult
    public func markExternalRecordsPendingWithdrawal(
        external: ExternalReaction,
        subject: ExternalReaction.Subject
    ) throws -> [CaptureLifecycleRecord] {
        let matching = allRecords().filter { record in
            record.disposition == .migratedPrimaryRetired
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
        let pending = allRecords().filter { record in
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
