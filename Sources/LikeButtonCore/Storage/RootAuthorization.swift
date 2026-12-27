// SPDX-License-Identifier: MIT

import Foundation

/// One mounted external root registered with an `ItemStore`, carrying its immutable binding ID,
/// generation counter, resolved root directory, disjoint projections, and enforced `RootCapabilities`.
public struct MountedRootBinding: Equatable, Sendable {
    public let bindingID: RootBindingID
    public let generation: UInt64
    public let reactionID: ReactionID
    public let rootDirectory: URL
    public let capabilities: RootCapabilities
    public let maxDepth: Int
    public let allowUnscopedLocalMCP: Bool
    public let expectedVolumeIdentity: PhysicalVolumeIdentity?
    public let projections: [LibraryProjection]

    public init(
        bindingID: RootBindingID,
        generation: UInt64 = 1,
        reactionID: ReactionID,
        rootDirectory: URL,
        capabilities: RootCapabilities,
        maxDepth: Int = DirectoryWalker.defaultMaxDepth,
        allowUnscopedLocalMCP: Bool = false,
        expectedVolumeIdentity: PhysicalVolumeIdentity? = nil,
        projections: [LibraryProjection]? = nil
    ) {
        self.bindingID = bindingID
        self.generation = generation
        self.reactionID = reactionID
        self.rootDirectory = rootDirectory
        self.capabilities = capabilities
        self.maxDepth = max(0, maxDepth)
        self.allowUnscopedLocalMCP = allowUnscopedLocalMCP
        self.expectedVolumeIdentity = expectedVolumeIdentity
        self.projections = projections ?? [
            LibraryProjection(scope: .entireTree, reactionID: reactionID),
        ]
    }

    public var partitionKey: RootPartitionKey {
        .mounted(bindingID: bindingID, generation: generation)
    }
}

/// Centralized Core capability lookup and enforcement gate shared across `ItemRepository`,
/// `ArchiveDiagnostics`, `ContentDigesting`, `FinderTagStore`, and `ItemStore`.
package struct RootAuthorization: Sendable {
    /// Immutable per-operation snapshot of resolved mounted root bindings so hot loops
    /// checking thousands of items never repeatedly re-read and decode `root-bindings.json`.
    package struct Snapshot: Sendable {
        package let bindingsByID: [RootBindingID: MountedRootBinding]

        package var bindings: [MountedRootBinding] {
            Array(bindingsByID.values).sorted { $0.bindingID.rawValue < $1.bindingID.rawValue }
        }

        package func binding(for id: RootBindingID) -> MountedRootBinding? {
            bindingsByID[id]
        }

        package func capabilities(for itemID: ItemID) -> RootCapabilities {
            guard let locator = ItemLocator(itemID: itemID) else { return .readOnlyLibrary }
            switch locator {
            case .primary: return .primaryStore
            case .mounted(_, let bindingID, _):
                return bindingsByID[bindingID]?.capabilities ?? .readOnlyLibrary
            }
        }

        package func allowsUnscopedLocalMCP(for itemID: ItemID) -> Bool {
            guard let locator = ItemLocator(itemID: itemID) else { return false }
            switch locator {
            case .primary: return true
            case .mounted(_, let bindingID, _):
                return bindingsByID[bindingID]?.allowUnscopedLocalMCP == true
            }
        }
    }

    private let staticBindings: [MountedRootBinding]
    private let bindingStore: RootBindingStore?
    private let storeIdentity: @Sendable () -> StoreID?

    package static let primaryOnly = RootAuthorization(bindings: [])

    package init(
        bindings: [MountedRootBinding],
        bindingStore: RootBindingStore? = nil,
        storeIdentity: @escaping @Sendable () -> StoreID? = { nil }
    ) {
        self.staticBindings = bindings
        self.bindingStore = bindingStore
        self.storeIdentity = storeIdentity
    }

    /// Resolves and freezes the current binding map once for an entire scan, export, or digest pass.
    package func snapshot() -> Snapshot {
        Snapshot(bindingsByID: resolvedBindingsByID())
    }

    private func resolvedBindingsByID() -> [RootBindingID: MountedRootBinding] {
        var map: [RootBindingID: MountedRootBinding] = [:]
        if let bindingStore, let id = storeIdentity() {
            for binding in bindingStore.mountedBindings(for: id) {
                map[binding.bindingID] = binding
            }
        }
        for binding in staticBindings {
            map[binding.bindingID] = binding
        }
        return map
    }

    package var bindings: [MountedRootBinding] {
        Array(resolvedBindingsByID().values).sorted { $0.bindingID.rawValue < $1.bindingID.rawValue }
    }

    package var generationsByBindingID: [RootBindingID: UInt64] {
        resolvedBindingsByID().mapValues(\.generation)
    }

    package func binding(for id: RootBindingID) -> MountedRootBinding? {
        resolvedBindingsByID()[id]
    }

    package func rootDirectory(for id: RootBindingID) -> URL? {
        resolvedBindingsByID()[id]?.rootDirectory
    }

    /// Returns true if `itemID` is allowed in unscoped local `serve-mcp` (all primary items;
    /// mounted items ONLY when their binding explicitly opted into `allowUnscopedLocalMCP`).
    package func allowsUnscopedLocalMCP(for itemID: ItemID) -> Bool {
        guard let locator = ItemLocator(itemID: itemID) else { return false }
        switch locator {
        case .primary:
            return true
        case .mounted(_, let bindingID, _):
            return resolvedBindingsByID()[bindingID]?.allowUnscopedLocalMCP == true
        }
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
            return resolvedBindingsByID()[bindingID]?.capabilities ?? .readOnlyLibrary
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
