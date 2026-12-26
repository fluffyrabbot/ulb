// SPDX-License-Identifier: MIT

import Foundation

/// One mounted external root registered with an `ItemStore`, carrying its immutable binding ID,
/// generation counter, resolved root directory, and enforced `RootCapabilities`.
public struct MountedRootBinding: Equatable, Sendable {
    public let bindingID: RootBindingID
    public let generation: UInt64
    public let reactionID: ReactionID
    public let rootDirectory: URL
    public let capabilities: RootCapabilities

    public init(
        bindingID: RootBindingID,
        generation: UInt64 = 1,
        reactionID: ReactionID,
        rootDirectory: URL,
        capabilities: RootCapabilities
    ) {
        self.bindingID = bindingID
        self.generation = generation
        self.reactionID = reactionID
        self.rootDirectory = rootDirectory
        self.capabilities = capabilities
    }

    public var partitionKey: RootPartitionKey {
        .mounted(bindingID: bindingID, generation: generation)
    }
}

/// Centralized Core capability lookup and enforcement gate shared across `ItemRepository`,
/// `ArchiveDiagnostics`, `ContentDigesting`, and `ItemStore`.
package struct RootAuthorization: Sendable {
    private let bindingsByID: [RootBindingID: MountedRootBinding]

    package static let primaryOnly = RootAuthorization(bindings: [])

    package init(bindings: [MountedRootBinding]) {
        self.bindingsByID = Dictionary(bindings.map { ($0.bindingID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    package var bindings: [MountedRootBinding] {
        Array(bindingsByID.values).sorted { $0.bindingID.rawValue < $1.bindingID.rawValue }
    }

    package var generationsByBindingID: [RootBindingID: UInt64] {
        bindingsByID.mapValues(\.generation)
    }

    package func binding(for id: RootBindingID) -> MountedRootBinding? {
        bindingsByID[id]
    }

    package func rootDirectory(for id: RootBindingID) -> URL? {
        bindingsByID[id]?.rootDirectory
    }

    /// Resolves capabilities for `itemID`. Unknown/unregistered mounted bindings fail closed as read-only.
    package func capabilities(for itemID: ItemID) -> RootCapabilities {
        guard let locator = ItemLocator(itemID: itemID) else {
            return .readOnlyLibrary
        }
        switch locator {
        case .primary:
            return .primaryStore
        case .mounted(_, let bindingID, _):
            return bindingsByID[bindingID]?.capabilities ?? .readOnlyLibrary
        }
    }

    package func requireWrite(for itemID: ItemID, operation: String) throws {
        let caps = capabilities(for: itemID)
        guard caps.allowsWrite else {
            throw RootOperationError.readOnlyRoot(bindingID: ItemLocator(itemID: itemID)?.bindingID, operation: operation)
        }
    }

    package func requireMetadataMutation(for itemID: ItemID, operation: String) throws {
        let caps = capabilities(for: itemID)
        guard caps.allowsMetadataMutation else {
            throw RootOperationError.readOnlyRoot(bindingID: ItemLocator(itemID: itemID)?.bindingID, operation: operation)
        }
    }

    package func requireDestructiveMutation(for itemID: ItemID, operation: String) throws {
        let caps = capabilities(for: itemID)
        guard caps.allowsDestructiveMutation else {
            throw RootOperationError.readOnlyRoot(bindingID: ItemLocator(itemID: itemID)?.bindingID, operation: operation)
        }
    }

    package func requireStorageSharing(for itemID: ItemID) throws {
        let caps = capabilities(for: itemID)
        guard caps.allowsStorageSharing else {
            throw RootOperationError.readOnlyRoot(bindingID: ItemLocator(itemID: itemID)?.bindingID, operation: "share storage")
        }
    }
}
