// SPDX-License-Identifier: MIT

import Foundation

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
