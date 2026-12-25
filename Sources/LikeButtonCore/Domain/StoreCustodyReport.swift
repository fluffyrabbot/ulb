// SPDX-License-Identifier: MIT

import Foundation

/// The three custody classes presented by Storage & Custody views and CLI `status`/`inspect`.
public enum StorageCustodyClass: String, Codable, Sendable, Equatable {
    /// User-owned archive files, records, and durable unresolved operational work.
    case canonicalDurable = "canonical-durable"
    /// Host-local settings, site checks, bindings, and credential labels.
    case durableConfiguration = "durable-configuration"
    /// Reconstructible caches and bounded historical activity logs.
    case rebuildableDisposable = "rebuildable-disposable"

    public var title: String {
        switch self {
        case .canonicalDurable: "Canonical & Durable"
        case .durableConfiguration: "Durable Local Configuration"
        case .rebuildableDisposable: "Rebuildable & Disposable"
        }
    }
}

/// One filesystem location or logical credential store reported by Storage & Custody.
public struct CustodyLocation: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let path: String
    public let custodyClass: StorageCustodyClass
    public let exists: Bool
    public let byteCount: Int64
    public let itemCount: Int?
    public let datalessCount: Int?
    public let note: String?

    public init(
        id: String,
        label: String,
        path: String,
        custodyClass: StorageCustodyClass,
        exists: Bool,
        byteCount: Int64 = 0,
        itemCount: Int? = nil,
        datalessCount: Int? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.label = label
        self.path = path
        self.custodyClass = custodyClass
        self.exists = exists
        self.byteCount = max(0, byteCount)
        self.itemCount = itemCount
        self.datalessCount = datalessCount
        self.note = note
    }
}

/// Status of one reaction folder with explicit readability reporting (never collapsing
/// unreadable directory errors into `0`).
public struct ReactionStatusSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: ReactionID
    public let title: String
    public let folderName: String
    public let folderPath: String
    public let isExternal: Bool
    public let isDetachOnly: Bool
    public let itemCount: Int?
    public let unreadableReason: String?

    public init(
        id: ReactionID,
        title: String,
        folderName: String,
        folderPath: String,
        isExternal: Bool,
        isDetachOnly: Bool,
        itemCount: Int?,
        unreadableReason: String? = nil
    ) {
        self.id = id
        self.title = title
        self.folderName = folderName
        self.folderPath = folderPath
        self.isExternal = isExternal
        self.isDetachOnly = isDetachOnly
        self.itemCount = itemCount
        self.unreadableReason = unreadableReason
    }
}

/// Per-site preservation contract combining `SitePreservationPolicy`, active recording switches,
/// resolved destination folder, and live site-check health.
public struct SiteContractReport: Codable, Sendable, Equatable, Identifiable {
    public var id: String { site }
    public let site: String
    public let name: String
    public let tier: PreservationTier
    public let maximumMediaCount: Int
    public let keepsWordsAlongsideMedia: Bool
    public let summary: String
    public let availableGestures: [String]
    public let recordedGestures: [String]
    public let folderPaths: [String: String]
    public let notFoundSince: String?

    public init(
        site: String,
        name: String,
        tier: PreservationTier,
        maximumMediaCount: Int,
        keepsWordsAlongsideMedia: Bool,
        summary: String,
        availableGestures: [String],
        recordedGestures: [String],
        folderPaths: [String: String],
        notFoundSince: String? = nil
    ) {
        self.site = site
        self.name = name
        self.tier = tier
        self.maximumMediaCount = maximumMediaCount
        self.keepsWordsAlongsideMedia = keepsWordsAlongsideMedia
        self.summary = summary
        self.availableGestures = availableGestures
        self.recordedGestures = recordedGestures
        self.folderPaths = folderPaths
        self.notFoundSince = notFoundSince
    }
}

/// Aggregate status and custody projection for CLI `status`/`inspect` and Settings → General.
public struct StoreCustodyReport: Codable, Sendable, Equatable {
    public let storePath: String
    public let storeIdentity: String?
    public let totalItems: Int
    public let localItems: Int
    public let datalessItems: Int
    public let totalBytes: Int64
    public let incompleteItemCount: Int
    public let pendingMediaJobCount: Int
    public let givenUpMediaJobCount: Int
    public let reactions: [ReactionStatusSummary]
    public let unreadableFolders: [String: String]
    public let provenanceScannedImages: Int
    public let provenanceHealthyImages: Int
    public let provenanceIssueCount: Int
    public let locations: [CustodyLocation]
    public let siteContracts: [SiteContractReport]

    public init(
        storePath: String,
        storeIdentity: String?,
        totalItems: Int,
        localItems: Int,
        datalessItems: Int,
        totalBytes: Int64,
        incompleteItemCount: Int,
        pendingMediaJobCount: Int,
        givenUpMediaJobCount: Int,
        reactions: [ReactionStatusSummary],
        unreadableFolders: [String: String],
        provenanceScannedImages: Int,
        provenanceHealthyImages: Int,
        provenanceIssueCount: Int,
        locations: [CustodyLocation],
        siteContracts: [SiteContractReport]
    ) {
        self.storePath = storePath
        self.storeIdentity = storeIdentity
        self.totalItems = totalItems
        self.localItems = localItems
        self.datalessItems = datalessItems
        self.totalBytes = totalBytes
        self.incompleteItemCount = incompleteItemCount
        self.pendingMediaJobCount = pendingMediaJobCount
        self.givenUpMediaJobCount = givenUpMediaJobCount
        self.reactions = reactions
        self.unreadableFolders = unreadableFolders
        self.provenanceScannedImages = provenanceScannedImages
        self.provenanceHealthyImages = provenanceHealthyImages
        self.provenanceIssueCount = provenanceIssueCount
        self.locations = locations
        self.siteContracts = siteContracts
    }
}
