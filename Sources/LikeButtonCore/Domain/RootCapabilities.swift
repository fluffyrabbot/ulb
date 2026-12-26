// SPDX-License-Identifier: MIT

import Foundation

/// Role of a storage root attached to a store or reaction.
public enum RootKind: String, Codable, Sendable, Equatable {
    /// The canonical plain-folder reaction directory inside `ItemStore.rootDirectory`.
    case primary
    /// Read-only adopted external folder tree: ULB writes zero bytes and zero dotfiles.
    case library
    /// Verified managed external copy destination (retaining the canonical primary copy).
    case replica
    /// Explicitly opted-in destination allowing retirement of the primary copy after verification.
    case migration
}

/// High-level access mode of a storage root.
public enum RootAccessMode: String, Codable, Sendable, Equatable {
    case readWrite = "read-write"
    case readOnly = "read-only"
}

/// Centralized capability contract enforced by Core write, metadata, storage-sharing, and
/// repair APIs so read-only `library` immutability can never be bypassed by any consumer.
public struct RootCapabilities: Codable, Sendable, Equatable {
    public let kind: RootKind
    public let accessMode: RootAccessMode
    /// Whether ULB may create or write payload files into this root.
    public let allowsWrite: Bool
    /// Whether ULB may write metadata (xattrs, `ensureItemUUID`, embedded provenance repair, Finder tags).
    public let allowsMetadataMutation: Bool
    /// Whether ULB may move files out of or trash files inside this root.
    public let allowsDestructiveMutation: Bool
    /// Whether `share-storage` may replace files with copy-on-write clones inside this root.
    public let allowsStorageSharing: Bool
    /// Whether automatic background content digesting (`ContentDigesting`) runs on this root.
    public let allowsAutoDigesting: Bool
    /// Whether filesystem operations must execute on an isolated per-root I/O lane rather than the
    /// primary `LocalFileWorker.shared` pool.
    public let requiresIsolatedIO: Bool

    public init(
        kind: RootKind,
        accessMode: RootAccessMode,
        allowsWrite: Bool,
        allowsMetadataMutation: Bool,
        allowsDestructiveMutation: Bool,
        allowsStorageSharing: Bool,
        allowsAutoDigesting: Bool,
        requiresIsolatedIO: Bool
    ) {
        self.kind = kind
        self.accessMode = accessMode
        self.allowsWrite = allowsWrite
        self.allowsMetadataMutation = allowsMetadataMutation
        self.allowsDestructiveMutation = allowsDestructiveMutation
        self.allowsStorageSharing = allowsStorageSharing
        self.allowsAutoDigesting = allowsAutoDigesting
        self.requiresIsolatedIO = requiresIsolatedIO
    }

    /// Full read-write capabilities for the canonical primary store root.
    public static let primaryStore = RootCapabilities(
        kind: .primary,
        accessMode: .readWrite,
        allowsWrite: true,
        allowsMetadataMutation: true,
        allowsDestructiveMutation: true,
        allowsStorageSharing: true,
        allowsAutoDigesting: true,
        requiresIsolatedIO: false
    )

    /// Strict zero-write capabilities for mounted read-only `library` roots.
    public static let readOnlyLibrary = RootCapabilities(
        kind: .library,
        accessMode: .readOnly,
        allowsWrite: false,
        allowsMetadataMutation: false,
        allowsDestructiveMutation: false,
        allowsStorageSharing: false,
        allowsAutoDigesting: false,
        requiresIsolatedIO: true
    )

    /// Managed external replica destination: writable for verified delivery, isolated I/O, no auto-digesting.
    public static let managedReplica = RootCapabilities(
        kind: .replica,
        accessMode: .readWrite,
        allowsWrite: true,
        allowsMetadataMutation: true,
        allowsDestructiveMutation: false,
        allowsStorageSharing: false,
        allowsAutoDigesting: false,
        requiresIsolatedIO: true
    )
}

/// Explicit per-root scan completeness status carried on every `StoreSnapshot` so caches,
/// Pro indexers, MCP, and exports never prune entries or pretend a partial scan is complete.
public enum RootCoverageStatus: String, Codable, Sendable, Equatable {
    case current
    case scanning
    case stale
    case unavailable
    case denied
    case replaced
    case truncated
    case failed

    public var isComplete: Bool { self == .current }
}

/// Coverage record for one root (primary or mounted) within a `StoreSnapshot`.
public struct RootCoverage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { bindingID?.rawValue ?? "primary" }
    public let bindingID: RootBindingID?
    public let bindingGeneration: UInt64
    public let kind: RootKind
    public let status: RootCoverageStatus
    public let reason: String?
    public let truncatedEntryCount: Int

    public var isComplete: Bool { status.isComplete }

    public init(
        bindingID: RootBindingID? = nil,
        bindingGeneration: UInt64 = 0,
        kind: RootKind = .primary,
        status: RootCoverageStatus = .current,
        reason: String? = nil,
        truncatedEntryCount: Int = 0
    ) {
        self.bindingID = bindingID
        self.bindingGeneration = bindingGeneration
        self.kind = kind
        self.status = status
        self.reason = reason
        self.truncatedEntryCount = max(0, truncatedEntryCount)
    }

    public static let primaryCurrent = RootCoverage(
        bindingID: nil,
        bindingGeneration: 0,
        kind: .primary,
        status: .current
    )
}

/// Errors raised when an operation violates a root's capabilities or encounters an unavailable/ambiguous root.
public enum RootOperationError: Error, LocalizedError, Equatable, Sendable {
    case readOnlyRoot(bindingID: RootBindingID?, operation: String)
    case rootUnavailable(bindingID: RootBindingID?, reason: String)
    case ambiguousOccurrence(ItemID)

    public var errorDescription: String? {
        switch self {
        case .readOnlyRoot(_, let operation):
            "Cannot \(operation) inside a read-only library folder. Copy the item into a reaction folder first."
        case .rootUnavailable(_, let reason):
            reason
        case .ambiguousOccurrence(let id):
            "Multiple case- or Unicode-colliding files match '\(id.rawValue)'; resolve the collision before modifying."
        }
    }
}
