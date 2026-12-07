// SPDX-License-Identifier: MIT

import Foundation

/// Reachability classification produced by an explicit user-triggered link-rot audit.
public enum LinkHealthState: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case healthy
    case dying
    case restricted
    case unreachable

    public var title: String {
        switch self {
        case .healthy: "Healthy"
        case .dying: "Dying"
        case .restricted: "Restricted"
        case .unreachable: "Unreachable"
        }
    }

    public var symbolName: String {
        switch self {
        case .healthy: "checkmark.circle.fill"
        case .dying: "exclamationmark.triangle.fill"
        case .restricted: "lock.fill"
        case .unreachable: "wifi.slash"
        }
    }

    /// `true` when the saved link is broken (`404`/`410`/`451`) or unreachable and needs archival attention.
    public var needsAttention: Bool {
        self == .dying || self == .unreachable
    }
}

/// Cached point-in-time health status for a saved `.webloc`/`.url` link in rebuildable `enrichment.sqlite`.
public struct LinkHealthRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var itemID: ItemID
    public var url: URL
    public var state: LinkHealthState
    public var httpStatusCode: Int?
    public var finalURL: URL?
    public var errorSummary: String?
    public var checkedAt: Date
    public var waybackURL: URL?
    public var waybackCapturedAt: String?

    public var id: String { itemID.rawValue }

    public init(
        itemID: ItemID,
        url: URL,
        state: LinkHealthState,
        httpStatusCode: Int? = nil,
        finalURL: URL? = nil,
        errorSummary: String? = nil,
        checkedAt: Date = Date(),
        waybackURL: URL? = nil,
        waybackCapturedAt: String? = nil
    ) {
        self.itemID = itemID
        self.url = url
        self.state = state
        self.httpStatusCode = httpStatusCode
        self.finalURL = finalURL
        let cleanError = errorSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.errorSummary = (cleanError?.isEmpty == false) ? cleanError : nil
        self.checkedAt = checkedAt
        self.waybackURL = waybackURL
        let cleanWaybackDate = waybackCapturedAt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.waybackCapturedAt = (cleanWaybackDate?.isEmpty == false) ? cleanWaybackDate : nil
    }
}

/// Summary returned after an explicit user-triggered link-rot audit batch.
public struct LinkAuditSummary: Sendable, Equatable {
    public var checkedCount: Int
    public var healthyCount: Int
    public var dyingCount: Int
    public var restrictedCount: Int
    public var unreachableCount: Int
    public var records: [LinkHealthRecord]

    public init(
        checkedCount: Int = 0,
        healthyCount: Int = 0,
        dyingCount: Int = 0,
        restrictedCount: Int = 0,
        unreachableCount: Int = 0,
        records: [LinkHealthRecord] = []
    ) {
        self.checkedCount = checkedCount
        self.healthyCount = healthyCount
        self.dyingCount = dyingCount
        self.restrictedCount = restrictedCount
        self.unreachableCount = unreachableCount
        self.records = records
    }
}

/// Closest archived capture returned by an explicit opt-in Wayback Machine lookup.
public struct WaybackSnapshot: Codable, Sendable, Equatable {
    public var originalURL: URL
    public var archiveURL: URL
    public var timestamp: String
    public var formattedDate: String

    public init(originalURL: URL, archiveURL: URL, timestamp: String) {
        self.originalURL = originalURL
        self.archiveURL = archiveURL
        self.timestamp = timestamp
        self.formattedDate = Self.formatTimestamp(timestamp)
    }

    public static func formatTimestamp(_ timestamp: String) -> String {
        let digits = timestamp.filter(\.isNumber)
        guard digits.count >= 8 else { return timestamp }
        let year = digits.prefix(4)
        let monthStart = digits.index(digits.startIndex, offsetBy: 4)
        let dayStart = digits.index(digits.startIndex, offsetBy: 6)
        let dayEnd = digits.index(digits.startIndex, offsetBy: 8)
        return "\(year)-\(digits[monthStart..<dayStart])-\(digits[dayStart..<dayEnd])"
    }
}

/// Storage usage rollup row grouped by reaction folder, item kind, or source site.
public struct StorageBreakdownBucket: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var label: String
    public var itemCount: Int
    public var totalBytes: Int64
    public var datalessCount: Int

    public init(id: String, label: String, itemCount: Int, totalBytes: Int64, datalessCount: Int = 0) {
        self.id = id
        self.label = label
        self.itemCount = itemCount
        self.totalBytes = totalBytes
        self.datalessCount = datalessCount
    }
}

/// Offline-safe storage, APFS duplicate block-sharing preview, and iCloud `SF_DATALESS` readiness summary.
public struct StorageHygieneReport: Codable, Sendable, Equatable {
    public var totalItems: Int
    public var totalBytes: Int64
    public var localItemCount: Int
    public var datalessItemCount: Int
    public var datalessItemIDs: [ItemID]
    public var duplicateGroupCount: Int
    public var reclaimableDuplicateFileCount: Int
    public var reclaimableDuplicateBytes: Int64
    public var alreadySharedDuplicateFileCount: Int
    public var byReaction: [StorageBreakdownBucket]
    public var byKind: [StorageBreakdownBucket]
    public var bySite: [StorageBreakdownBucket]

    public static let empty = StorageHygieneReport()

    public init(
        totalItems: Int = 0,
        totalBytes: Int64 = 0,
        localItemCount: Int = 0,
        datalessItemCount: Int = 0,
        datalessItemIDs: [ItemID] = [],
        duplicateGroupCount: Int = 0,
        reclaimableDuplicateFileCount: Int = 0,
        reclaimableDuplicateBytes: Int64 = 0,
        alreadySharedDuplicateFileCount: Int = 0,
        byReaction: [StorageBreakdownBucket] = [],
        byKind: [StorageBreakdownBucket] = [],
        bySite: [StorageBreakdownBucket] = []
    ) {
        self.totalItems = totalItems
        self.totalBytes = totalBytes
        self.localItemCount = localItemCount
        self.datalessItemCount = datalessItemCount
        self.datalessItemIDs = datalessItemIDs
        self.duplicateGroupCount = duplicateGroupCount
        self.reclaimableDuplicateFileCount = reclaimableDuplicateFileCount
        self.reclaimableDuplicateBytes = reclaimableDuplicateBytes
        self.alreadySharedDuplicateFileCount = alreadySharedDuplicateFileCount
        self.byReaction = byReaction
        self.byKind = byKind
        self.bySite = bySite
    }
}

/// Classification of provenance metadata drift between filesystem extended attributes (`#S`)
/// and lossless PNG `iTXt` / JPEG `COM` chunks.
public enum ProvenanceIssueKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case missingEmbeddedChunk = "missing_embedded_chunk"
    case missingExtendedAttribute = "missing_extended_attribute"
    case divergent

    public var title: String {
        switch self {
        case .missingEmbeddedChunk: "Missing Image Chunk"
        case .missingExtendedAttribute: "Missing File Attribute"
        case .divergent: "Mismatched Metadata"
        }
    }
}

/// A single local PNG/JPEG item whose extended attribute and embedded provenance chunk are out of sync.
public struct ProvenanceIssue: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var itemID: ItemID
    public var kind: ProvenanceIssueKind
    public var detail: String

    public var id: String { itemID.rawValue }

    public init(itemID: ItemID, kind: ProvenanceIssueKind, detail: String) {
        self.itemID = itemID
        self.kind = kind
        self.detail = detail
    }
}

/// Result of auditing local PNG/JPEG items for `ImageMetadata` ↔ extended attribute consistency.
public struct ProvenanceAuditReport: Codable, Sendable, Equatable {
    public var scannedImageCount: Int
    public var healthyImageCount: Int
    public var skippedDatalessCount: Int
    public var issues: [ProvenanceIssue]

    public static let empty = ProvenanceAuditReport()

    public init(
        scannedImageCount: Int = 0,
        healthyImageCount: Int = 0,
        skippedDatalessCount: Int = 0,
        issues: [ProvenanceIssue] = []
    ) {
        self.scannedImageCount = scannedImageCount
        self.healthyImageCount = healthyImageCount
        self.skippedDatalessCount = skippedDatalessCount
        self.issues = issues
    }
}

/// Result of explicitly repairing mismatched PNG/JPEG provenance metadata.
public struct ProvenanceRepairReport: Codable, Sendable, Equatable {
    public var repairedCount: Int
    public var skippedCount: Int
    public var failedCount: Int

    public init(repairedCount: Int = 0, skippedCount: Int = 0, failedCount: Int = 0) {
        self.repairedCount = repairedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
    }
}

/// Combined read-only Archive Health Cockpit overview combining local storage, cloud readiness,
/// image provenance audit, and cached link-rot records (zero network I/O).
public struct ArchiveHealthOverview: Codable, Sendable, Equatable {
    public var storage: StorageHygieneReport
    public var provenance: ProvenanceAuditReport
    public var cachedLinkHealth: [LinkHealthRecord]

    public static let empty = ArchiveHealthOverview(
        storage: .empty,
        provenance: .empty,
        cachedLinkHealth: []
    )

    public init(
        storage: StorageHygieneReport = .empty,
        provenance: ProvenanceAuditReport = .empty,
        cachedLinkHealth: [LinkHealthRecord] = []
    ) {
        self.storage = storage
        self.provenance = provenance
        self.cachedLinkHealth = cachedLinkHealth
    }
}
