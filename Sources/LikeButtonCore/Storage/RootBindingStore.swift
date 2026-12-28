// SPDX-License-Identifier: MIT

import Foundation

/// Logical slice of a single physical mounted `library` root projected into a reaction or bucket.
/// Disjoint projections allow mounting one existing folder tree (e.g. `~/Archive` with subfolders
/// and loose top-level files) without parent/child overlap or redundant watchers.
public enum LibraryProjectionScope: Codable, Sendable, Equatable, Hashable {
    /// Recursively projects the entire physical library root into one reaction/bucket.
    case entireTree
    /// Projects only direct leaf files in the physical library root (never descending into subfolders).
    case topLevelFilesOnly
    /// Recursively projects one named subfolder (relative components) inside the physical library root.
    case subdirectory(relativeComponents: [String])

    /// Validates that subdirectory components are safe visible path segments.
    public var isValid: Bool {
        switch self {
        case .entireTree, .topLevelFilesOnly:
            return true
        case .subdirectory(let components):
            return !components.isEmpty && components.allSatisfy {
                VerifiedPath.isComponent($0) && !$0.hasPrefix(".")
            }
        }
    }

    /// Returns true if two scopes on the SAME physical root could ever yield overlapping files.
    public func overlaps(_ other: LibraryProjectionScope) -> Bool {
        switch (self, other) {
        case (.entireTree, _), (_, .entireTree):
            return true
        case (.topLevelFilesOnly, .topLevelFilesOnly):
            return true
        case (.topLevelFilesOnly, .subdirectory), (.subdirectory, .topLevelFilesOnly):
            return false
        case (.subdirectory(let lhs), .subdirectory(let rhs)):
            let leftFolded = lhs.map { PortableFileName.composed($0).lowercased() }
            let rightFolded = rhs.map { PortableFileName.composed($0).lowercased() }
            let common = min(leftFolded.count, rightFolded.count)
            return Array(leftFolded.prefix(common)) == Array(rightFolded.prefix(common))
        }
    }

    public var displayPath: String {
        switch self {
        case .entireTree: "Entire folder"
        case .topLevelFilesOnly: "Top-level files only"
        case .subdirectory(let components): components.joined(separator: "/")
        }
    }
}

/// One disjoint logical projection of a physical mounted library root into a ULB reaction or bucket.
public struct LibraryProjection: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var scope: LibraryProjectionScope
    public var reactionID: ReactionID
    public var label: String?

    public init(
        id: UUID = UUID(),
        scope: LibraryProjectionScope,
        reactionID: ReactionID,
        label: String? = nil
    ) {
        self.id = id
        self.scope = scope
        self.reactionID = reactionID
        self.label = label
    }
}

/// Durable host-local record of one read-only physical `library` root mounted into a store.
/// Stored exclusively outside archive folders in Application Support (`root-bindings.json`, `0o600`).
public struct LibraryRootRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: RootBindingID { bindingID }
    public var bindingID: RootBindingID
    public var generation: UInt64
    public var storeID: StoreID
    public var rootPath: String
    public var volumeIdentity: PhysicalVolumeIdentity?
    public var maxDepth: Int
    public var allowUnscopedLocalMCP: Bool
    public var createdAt: Date
    public var projections: [LibraryProjection]

    public var rootDirectory: URL {
        URL(fileURLWithPath: rootPath, isDirectory: true)
    }

    public init(
        bindingID: RootBindingID,
        generation: UInt64 = 1,
        storeID: StoreID,
        rootPath: String,
        volumeIdentity: PhysicalVolumeIdentity? = nil,
        maxDepth: Int = DirectoryWalker.defaultMaxDepth,
        allowUnscopedLocalMCP: Bool = false,
        createdAt: Date = Date(),
        projections: [LibraryProjection]
    ) {
        self.bindingID = bindingID
        self.generation = max(1, generation)
        self.storeID = storeID
        self.rootPath = rootPath
        self.volumeIdentity = volumeIdentity
        self.maxDepth = max(0, maxDepth)
        self.allowUnscopedLocalMCP = allowUnscopedLocalMCP
        self.createdAt = createdAt
        self.projections = projections
    }

    /// Converts this persisted host-local record into a Core `MountedRootBinding` enforcing `.readOnlyLibrary`.
    public func toMountedBinding() -> MountedRootBinding {
        let primaryReaction = projections.first?.reactionID ?? ReactionID("heart")
        return MountedRootBinding(
            bindingID: bindingID,
            generation: generation,
            reactionID: primaryReaction,
            rootDirectory: rootDirectory,
            capabilities: .readOnlyLibrary,
            maxDepth: maxDepth,
            allowUnscopedLocalMCP: allowUnscopedLocalMCP,
            expectedVolumeIdentity: volumeIdentity,
            projections: projections
        )
    }
}

/// Validation and persistence errors raised by `RootBindingStore`.
public enum RootBindingError: Error, LocalizedError, Equatable, Sendable {
    case storeIdentityRequired
    case uncPathNotSupported(String)
    case invalidDirectory(String)
    case overlapsProtectedDirectory(String)
    case emptyProjections
    case invalidProjectionScope(String)
    case overlappingProjections
    case bindingNotFound(RootBindingID)
    case corruptOrUnreadableDocument(String)
    case unsupportedSchemaVersion(Int)
    case documentByteLimitExceeded(Int)

    public var errorDescription: String? {
        switch self {
        case .storeIdentityRequired:
            "This archive must have a verified store identity before external folders can be mounted."
        case .uncPathNotSupported(let path):
            "Direct Windows UNC paths ('\(path)') are not supported. Map the network share to a drive letter first."
        case .invalidDirectory(let path):
            "'\(path)' is not an accessible, non-symlink folder that can be mounted."
        case .overlapsProtectedDirectory(let path):
            "'\(path)' overlaps the archive store, another known store, or an already-mounted library root."
        case .emptyProjections:
            "Choose at least one folder or top-level file projection to mount."
        case .invalidProjectionScope(let detail):
            "Invalid projection path: \(detail)"
        case .overlappingProjections:
            "Selected subfolders or projections overlap within the same library folder. Choose disjoint subfolders."
        case .bindingNotFound(let id):
            "Mounted library binding '\(id.rawValue)' was not found."
        case .corruptOrUnreadableDocument(let detail):
            "Root bindings file could not be read safely (\(detail)); refusing to overwrite existing configuration."
        case .unsupportedSchemaVersion(let version):
            "Root bindings schema version \(version) is unsupported by this version of Universal Like Button."
        case .documentByteLimitExceeded(let limit):
            "Root bindings document exceeded its \(limit)-byte safety limit."
        }
    }
}

/// Summary of an existing directory discovered during folder adoption preview (zero writes).
public struct FolderAdoptionPreview: Sendable, Equatable {
    public struct SubfolderSummary: Identifiable, Sendable, Equatable {
        public var id: String { name }
        public let name: String
        public let directFileCount: Int
        public let hasNestedSubfolders: Bool
    }

    public let rootDirectory: URL
    public let topLevelFileCount: Int
    public let subfolders: [SubfolderSummary]
    public let volumeIdentity: PhysicalVolumeIdentity?
}

/// Host-local, `FileLock`-protected durable store of external `library` root bindings (`root-bindings.json`).
///
/// Never writes inside archive folders or inside mounted library roots. Tracks `retiredBindingIDs`
/// so detached `RootBindingID`s are never reused across future bindings.
public final class RootBindingStore: Sendable {
    public static let schemaVersion = 1
    public static let maximumDocumentBytes = 8 * 1024 * 1024

    private struct StorageDocument: Codable, Sendable {
        var version: Int = RootBindingStore.schemaVersion
        var libraries: [LibraryRootRecord] = []
        var replicas: [ReplicaBindingRecord] = []
        var retiredBindingIDs: [RootBindingID] = []

        init(
            version: Int = RootBindingStore.schemaVersion,
            libraries: [LibraryRootRecord] = [],
            replicas: [ReplicaBindingRecord] = [],
            retiredBindingIDs: [RootBindingID] = []
        ) {
            self.version = version
            self.libraries = libraries
            self.replicas = replicas
            self.retiredBindingIDs = retiredBindingIDs
        }

        private enum CodingKeys: String, CodingKey {
            case version, libraries, replicas, retiredBindingIDs
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? RootBindingStore.schemaVersion
            libraries = try container.decodeIfPresent([LibraryRootRecord].self, forKey: .libraries) ?? []
            replicas = try container.decodeIfPresent([ReplicaBindingRecord].self, forKey: .replicas) ?? []
            retiredBindingIDs = try container.decodeIfPresent([RootBindingID].self, forKey: .retiredBindingIDs) ?? []
        }
    }

    public let file: URL
    private let lockFile: URL

    public init(file: URL) {
        self.file = file
        self.lockFile = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock")
    }

    public static func defaultFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        StoreLocation.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "root-bindings.json", directoryHint: .notDirectory)
    }

    public static func defaultStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RootBindingStore {
        RootBindingStore(file: defaultFile(environment: environment))
    }

    /// Returns all mounted `LibraryRootRecord`s bound to `storeID`.
    public func libraries(for storeID: StoreID?) -> [LibraryRootRecord] {
        guard let storeID else { return [] }
        return readDocument().libraries.filter { $0.storeID == storeID }
    }

    /// Returns all Core `MountedRootBinding`s bound to `storeID`.
    public func mountedBindings(for storeID: StoreID?) -> [MountedRootBinding] {
        libraries(for: storeID).map { $0.toMountedBinding() }
    }

    /// Returns all protected physical root directories across all stores (for export overlap checks).
    public func allProtectedRootDirectories() -> [URL] {
        let doc = readDocument()
        return doc.libraries.map(\.rootDirectory) + doc.replicas.map(\.destinationRootDirectory)
    }

    /// Returns all active `ReplicaBindingRecord`s bound to `storeID`.
    public func replicas(for storeID: StoreID?) -> [ReplicaBindingRecord] {
        guard let storeID else { return [] }
        return readDocument().replicas.filter { $0.storeID == storeID }
    }

    /// Validates that `directory` is selectable, non-UNC, non-symlink, and does NOT overlap the
    /// primary store, any known store, any read-only mounted library, or any existing replica root.
    /// Must run BEFORE active filesystem probing (`ReplicaCapabilityProbe`) so a read-only library
    /// never receives temporary probe files or xattrs.
    public func validateNonProtectedReplicaDirectory(
        _ directory: URL,
        primaryStoreDirectory: URL,
        knownStoreDirectories: [URL] = [],
        additionalProtectedRoots: [URL] = []
    ) throws {
        let rawPath = directory.nativePath
        if Self.isUNCPath(rawPath) {
            throw RootBindingError.uncPathNotSupported(rawPath)
        }
        guard StoreLocation.isSelectableDirectory(directory) else {
            throw RootBindingError.invalidDirectory(rawPath)
        }
        let normalizedURL = directory.resolvingSymlinksInPath().standardizedFileURL
        let document = try readDocumentThrowing()
        let protected = [primaryStoreDirectory]
            + knownStoreDirectories
            + additionalProtectedRoots
            + document.libraries.map(\.rootDirectory)
            + document.replicas.map(\.destinationRootDirectory)
        for existing in protected {
            if StoreLocation.directoriesOverlap(normalizedURL, existing) {
                throw RootBindingError.overlapsProtectedDirectory(normalizedURL.nativePath)
            }
        }
    }

    /// Returns `true` if `targetFileOrDirectory` resides inside or overlaps any registered
    /// read-only `library` root. Fails closed (returns `true`) if bindings cannot be read.
    public func overlapsReadOnlyLibrary(_ targetFileOrDirectory: URL) -> Bool {
        guard let document = try? readDocumentThrowing() else { return true }
        let candidateDir = targetFileOrDirectory.hasDirectoryPath
            ? targetFileOrDirectory
            : targetFileOrDirectory.deletingLastPathComponent()
        let normalized = candidateDir.resolvingSymlinksInPath().standardizedFileURL
        return document.libraries.contains { library in
            StoreLocation.directoriesOverlap(normalized, library.rootDirectory)
        }
    }

    /// Attaches a verified external replica destination after checking protected-root isolation
    /// and actively probing native atomic no-replace placement, volume identity, and xattrs.
    @discardableResult
    public func attachReplica(
        directory: URL,
        to storeID: StoreID?,
        reactionID: ReactionID,
        primaryStoreDirectory: URL,
        knownStoreDirectories: [URL] = [],
        additionalProtectedRoots: [URL] = [],
        scope: ReplicaScope = .default,
        metadataMode: ReplicaMetadataMode? = nil,
        activatedAt: Date = Date(),
        autoReplicateOnCapture: Bool = false
    ) throws -> (record: ReplicaBindingRecord, capabilities: ReplicaTargetCapabilities) {
        guard let storeID else { throw RootBindingError.storeIdentityRequired }
        guard scope.isValid else {
            throw RootBindingError.invalidProjectionScope(scope.displayDescription)
        }
        // Validate protected-root and read-only library non-overlap BEFORE running any write probe!
        try validateNonProtectedReplicaDirectory(
            directory,
            primaryStoreDirectory: primaryStoreDirectory,
            knownStoreDirectories: knownStoreDirectories,
            additionalProtectedRoots: additionalProtectedRoots
        )
        let capabilities = ReplicaCapabilityProbe.probe(directory: directory)
        guard capabilities.isEligibleForReplica else {
            throw ReplicaDeliveryError.capabilityProbeFailed(
                capabilities.failureReason ?? "Destination failed native atomic no-replace capability probe."
            )
        }
        let chosenMetadataMode = metadataMode ?? capabilities.recommendedMetadataMode
        if chosenMetadataMode == .nativeXattr && !capabilities.supportsExtendedAttributes {
            throw ReplicaDeliveryError.companionUnsupportedOnFilesystem
        }

        let normalizedPath = capabilities.directoryPath
        let normalizedURL = URL(fileURLWithPath: normalizedPath, isDirectory: true)

        let record = try withLockedDocument { document -> ReplicaBindingRecord in
            let protected = [primaryStoreDirectory]
                + knownStoreDirectories
                + additionalProtectedRoots
                + document.libraries.map(\.rootDirectory)
                + document.replicas.map(\.destinationRootDirectory)
            for existing in protected {
                if StoreLocation.directoriesOverlap(normalizedURL, existing) {
                    throw RootBindingError.overlapsProtectedDirectory(normalizedPath)
                }
            }
            let retired = Set(document.retiredBindingIDs)
            let active = Set(document.libraries.map(\.bindingID) + document.replicas.map(\.bindingID))
            var candidate = RootBindingID.generate()
            while retired.contains(candidate) || active.contains(candidate) {
                candidate = RootBindingID.generate()
            }

            let created = ReplicaBindingRecord(
                bindingID: candidate,
                generation: 1,
                storeID: storeID,
                reactionID: reactionID,
                destinationPath: normalizedPath,
                scope: scope,
                metadataMode: chosenMetadataMode,
                volumeIdentity: capabilities.volumeIdentity,
                supportsExtendedAttributes: capabilities.supportsExtendedAttributes,
                supportsReliableTrash: capabilities.supportsReliableTrash,
                activatedAt: activatedAt,
                isPaused: false,
                autoReplicateOnCapture: autoReplicateOnCapture,
                retiresPrimaryAfterCommit: false
            )
            document.replicas.append(created)
            return created
        }
        return (record, capabilities)
    }

    /// Updates mutable configuration on an existing replica binding.
    /// Structural changes (`metadataMode`, `retiresPrimaryAfterCommit`, `recoveryDirectoryPath`)
    /// increment `generation`; operational toggles (`isPaused`, `autoReplicateOnCapture`) do not
    /// invalidate previously committed replica ledger entries.
    @discardableResult
    public func updateReplica(
        bindingID: RootBindingID,
        isPaused: Bool? = nil,
        autoReplicateOnCapture: Bool? = nil,
        metadataMode: ReplicaMetadataMode? = nil,
        retiresPrimaryAfterCommit: Bool? = nil,
        recoveryDirectoryPath: String?? = nil
    ) throws -> ReplicaBindingRecord {
        try withLockedDocument { document in
            guard let index = document.replicas.firstIndex(where: { $0.bindingID == bindingID }) else {
                throw RootBindingError.bindingNotFound(bindingID)
            }
            var updated = document.replicas[index]
            var structuralChange = false
            if let isPaused { updated.isPaused = isPaused }
            if let autoReplicateOnCapture { updated.autoReplicateOnCapture = autoReplicateOnCapture }
            if let metadataMode {
                if metadataMode == .nativeXattr && !updated.supportsExtendedAttributes {
                    throw ReplicaDeliveryError.companionUnsupportedOnFilesystem
                }
                if updated.metadataMode != metadataMode {
                    updated.metadataMode = metadataMode
                    structuralChange = true
                }
            }
            if let retiresPrimaryAfterCommit {
                if updated.retiresPrimaryAfterCommit != retiresPrimaryAfterCommit {
                    updated.retiresPrimaryAfterCommit = retiresPrimaryAfterCommit
                    structuralChange = true
                }
            }
            if let recoveryDirectoryPath {
                if updated.recoveryDirectoryPath != recoveryDirectoryPath {
                    updated.recoveryDirectoryPath = recoveryDirectoryPath
                    structuralChange = true
                }
            }
            if structuralChange {
                updated.generation &+= 1
            }
            document.replicas[index] = updated
            return updated
        }
    }

    /// Detaches a replica binding, permanently retiring its `RootBindingID` without deleting any files.
    @discardableResult
    public func detachReplica(bindingID: RootBindingID) throws -> ReplicaBindingRecord {
        try withLockedDocument { document in
            guard let index = document.replicas.firstIndex(where: { $0.bindingID == bindingID }) else {
                throw RootBindingError.bindingNotFound(bindingID)
            }
            let removed = document.replicas.remove(at: index)
            if !document.retiredBindingIDs.contains(bindingID) {
                document.retiredBindingIDs.append(bindingID)
            }
            return removed
        }
    }

    /// Pre-validates a planned read-only library attachment (selectable non-UNC directory,
    /// disjoint projection scopes, and zero overlap with the primary store, known stores,
    /// existing libraries, or existing replicas) BEFORE any Archive-Only folders are created.
    public func validateLibraryAttachment(
        directory: URL,
        to storeID: StoreID?,
        primaryStoreDirectory: URL,
        knownStoreDirectories: [URL] = [],
        additionalProtectedRoots: [URL] = [],
        projections: [LibraryProjection]
    ) throws {
        guard storeID != nil else { throw RootBindingError.storeIdentityRequired }
        let rawPath = directory.nativePath
        if Self.isUNCPath(rawPath) {
            throw RootBindingError.uncPathNotSupported(rawPath)
        }
        guard StoreLocation.isSelectableDirectory(directory) else {
            throw RootBindingError.invalidDirectory(rawPath)
        }
        try Self.validateProjections(projections)
        let normalizedPath = StoreLocation.comparablePath(of: directory.standardizedFileURL)
        let normalizedURL = URL(fileURLWithPath: normalizedPath, isDirectory: true)
        let document = try readDocumentThrowing()
        let protected = [primaryStoreDirectory]
            + knownStoreDirectories
            + additionalProtectedRoots
            + document.libraries.map(\.rootDirectory)
            + document.replicas.map(\.destinationRootDirectory)
        for existing in protected {
            if StoreLocation.directoriesOverlap(normalizedURL, existing) {
                throw RootBindingError.overlapsProtectedDirectory(normalizedPath)
            }
        }
    }

    /// Attaches a new read-only physical `library` root with disjoint logical projections.
    @discardableResult
    public func attachLibrary(
        directory: URL,
        to storeID: StoreID?,
        primaryStoreDirectory: URL,
        knownStoreDirectories: [URL] = [],
        additionalProtectedRoots: [URL] = [],
        projections: [LibraryProjection],
        maxDepth: Int = DirectoryWalker.defaultMaxDepth,
        allowUnscopedLocalMCP: Bool = false
    ) throws -> LibraryRootRecord {
        guard let storeID else { throw RootBindingError.storeIdentityRequired }
        let rawPath = directory.nativePath
        if Self.isUNCPath(rawPath) {
            throw RootBindingError.uncPathNotSupported(rawPath)
        }
        guard StoreLocation.isSelectableDirectory(directory) else {
            throw RootBindingError.invalidDirectory(rawPath)
        }
        try Self.validateProjections(projections)

        let normalizedPath = StoreLocation.comparablePath(of: directory.standardizedFileURL)
        let normalizedURL = URL(fileURLWithPath: normalizedPath, isDirectory: true)
        let volumeIdentity = PhysicalVolumeIdentity.of(normalizedURL)

        return try withLockedDocument { document in
            let protected = [primaryStoreDirectory]
                + knownStoreDirectories
                + additionalProtectedRoots
                + document.libraries.map(\.rootDirectory)
                + document.replicas.map(\.destinationRootDirectory)
            for existing in protected {
                if StoreLocation.directoriesOverlap(normalizedURL, existing) {
                    throw RootBindingError.overlapsProtectedDirectory(normalizedPath)
                }
            }

            let retired = Set(document.retiredBindingIDs)
            let active = Set(document.libraries.map(\.bindingID) + document.replicas.map(\.bindingID))
            var candidate = RootBindingID.generate()
            while retired.contains(candidate) || active.contains(candidate) {
                candidate = RootBindingID.generate()
            }

            let record = LibraryRootRecord(
                bindingID: candidate,
                generation: 1,
                storeID: storeID,
                rootPath: normalizedPath,
                volumeIdentity: volumeIdentity,
                maxDepth: maxDepth,
                allowUnscopedLocalMCP: allowUnscopedLocalMCP,
                createdAt: Date(),
                projections: projections
            )
            document.libraries.append(record)
            return record
        }
    }

    /// Updates projections, max depth, or unscoped local MCP opt-in on an existing physical library root.
    /// Structural/content changes (`projections` or `maxDepth`) increment `generation` so existing
    /// Context Pack grants and cached partitions require fresh consent. Toggling operational
    /// `allowUnscopedLocalMCP` alone preserves `generation` so explicit Context Pack grants stay valid.
    @discardableResult
    public func updateLibrary(
        bindingID: RootBindingID,
        projections: [LibraryProjection]? = nil,
        maxDepth: Int? = nil,
        allowUnscopedLocalMCP: Bool? = nil
    ) throws -> LibraryRootRecord {
        if let projections {
            try Self.validateProjections(projections)
        }
        return try withLockedDocument { document in
            guard let index = document.libraries.firstIndex(where: { $0.bindingID == bindingID }) else {
                throw RootBindingError.bindingNotFound(bindingID)
            }
            var updated = document.libraries[index]
            var contentChanged = false
            if let projections, updated.projections != projections {
                updated.projections = projections
                contentChanged = true
            }
            if let maxDepth {
                let clamped = max(0, maxDepth)
                if updated.maxDepth != clamped {
                    updated.maxDepth = clamped
                    contentChanged = true
                }
            }
            if let allowUnscopedLocalMCP { updated.allowUnscopedLocalMCP = allowUnscopedLocalMCP }
            if contentChanged {
                updated.generation &+= 1
            }
            document.libraries[index] = updated
            return updated
        }
    }

    /// Detaches a mounted library root, permanently retiring its `RootBindingID` (never reused)
    /// without touching a single byte in the external directory.
    @discardableResult
    public func detachLibrary(bindingID: RootBindingID) throws -> LibraryRootRecord {
        try withLockedDocument { document in
            guard let index = document.libraries.firstIndex(where: { $0.bindingID == bindingID }) else {
                throw RootBindingError.bindingNotFound(bindingID)
            }
            let removed = document.libraries.remove(at: index)
            if !document.retiredBindingIDs.contains(bindingID) {
                document.retiredBindingIDs.append(bindingID)
            }
            return removed
        }
    }

    /// Removes projections referencing a deleted reaction; detaches the physical binding if no projections remain.
    public func removeProjections(for reactionIDs: [ReactionID], in storeID: StoreID?) throws {
        guard let storeID, !reactionIDs.isEmpty else { return }
        let removedSet = Set(reactionIDs)
        try withLockedDocument { document in
            var remaining: [LibraryRootRecord] = []
            for var library in document.libraries {
                guard library.storeID == storeID else {
                    remaining.append(library)
                    continue
                }
                let kept = library.projections.filter { !removedSet.contains($0.reactionID) }
                if kept.count == library.projections.count {
                    remaining.append(library)
                } else if kept.isEmpty {
                    if !document.retiredBindingIDs.contains(library.bindingID) {
                        document.retiredBindingIDs.append(library.bindingID)
                    }
                } else {
                    library.projections = kept
                    library.generation &+= 1
                    remaining.append(library)
                }
            }
            document.libraries = remaining
        }
    }

    /// Validates that a candidate projection list is non-empty, syntactically safe, and pairwise disjoint.
    public static func validateProjections(_ projections: [LibraryProjection]) throws {
        guard !projections.isEmpty else { throw RootBindingError.emptyProjections }
        for projection in projections {
            guard projection.scope.isValid else {
                throw RootBindingError.invalidProjectionScope(projection.scope.displayPath)
            }
        }
        for i in 0..<projections.count {
            for j in (i + 1)..<projections.count {
                if projections[i].scope.overlaps(projections[j].scope) {
                    throw RootBindingError.overlappingProjections
                }
            }
        }
    }

    /// Inspects a candidate directory for the Adoption Wizard (read-only, zero writes, no cloud faulting).
    public static func previewDirectory(_ directory: URL) throws -> FolderAdoptionPreview {
        let rawPath = directory.nativePath
        if isUNCPath(rawPath) {
            throw RootBindingError.uncPathNotSupported(rawPath)
        }
        guard StoreLocation.isSelectableDirectory(directory) else {
            throw RootBindingError.invalidDirectory(rawPath)
        }
        let normalizedURL = URL(
            fileURLWithPath: StoreLocation.comparablePath(of: directory.standardizedFileURL),
            isDirectory: true
        )
        let volume = PhysicalVolumeIdentity.of(normalizedURL)

        let topLevel = DirectoryWalker.walk(
            rootDirectory: normalizedURL,
            bindingID: nil,
            options: DirectoryWalker.Options(maxDepth: 0, filesOnly: true)
        )
        let directSubfolders = try listDirectNonPackageSubfolders(in: normalizedURL)
        var summaries: [FolderAdoptionPreview.SubfolderSummary] = []
        summaries.reserveCapacity(directSubfolders.count)
        for name in directSubfolders {
            let subURL = normalizedURL.appending(path: name, directoryHint: .isDirectory)
            let directFiles = DirectoryWalker.walk(
                rootDirectory: subURL,
                bindingID: nil,
                options: DirectoryWalker.Options(maxDepth: 0, filesOnly: true)
            )
            let hasNested = (try? !listDirectNonPackageSubfolders(in: subURL).isEmpty) ?? false
            summaries.append(FolderAdoptionPreview.SubfolderSummary(
                name: name,
                directFileCount: directFiles.entries.count,
                hasNestedSubfolders: hasNested
            ))
        }

        return FolderAdoptionPreview(
            rootDirectory: normalizedURL,
            topLevelFileCount: topLevel.entries.count,
            subfolders: summaries,
            volumeIdentity: volume
        )
    }

    /// Returns true for Windows UNC network paths (`\\server\share` or `//server/share`).
    public static func isUNCPath(_ path: String) -> Bool {
        path.hasPrefix("\\\\") || path.hasPrefix("//")
    }

    private static func listDirectNonPackageSubfolders(in directory: URL) throws -> [String] {
        let entries = try FileManager.default.listVisibleDirectoryEntries(of: directory)
        var folders: [String] = []
        for entry in entries {
            let url = entry.url
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), VerifiedPath.isComponent(name) else { continue }
            guard let stat = SnapshotEntryCache.FileStat.of(url), stat.isDirectory else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            if !ext.isEmpty, DirectoryWalker.defaultPackageExtensions.contains(ext) { continue }
            #if canImport(Darwin)
            if (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { continue }
            #endif
            folders.append(name)
        }
        return folders.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    // MARK: - Persistence

    private final class DocumentCache: @unchecked Sendable {
        static let shared = DocumentCache()
        private let lock = NSLock()
        private var entries: [String: (fingerprint: SnapshotEntryCache.FileFingerprint, document: StorageDocument)] = [:]

        func get(path: String, fingerprint: SnapshotEntryCache.FileFingerprint) -> StorageDocument? {
            lock.withLock {
                guard let cached = entries[path], cached.fingerprint == fingerprint else { return nil }
                return cached.document
            }
        }

        func set(_ document: StorageDocument, path: String, fingerprint: SnapshotEntryCache.FileFingerprint) {
            lock.withLock {
                if entries.count > 32 { entries.removeAll(keepingCapacity: true) }
                entries[path] = (fingerprint, document)
            }
        }

        func invalidate(path: String) {
            lock.withLock { _ = entries.removeValue(forKey: path) }
        }
    }

    private func readDocument() -> StorageDocument {
        let cachePath = file.nativePath
        guard let fingerprint = SnapshotEntryCache.FileFingerprint.of(file) else {
            DocumentCache.shared.invalidate(path: cachePath)
            return StorageDocument()
        }
        if let cached = DocumentCache.shared.get(path: cachePath, fingerprint: fingerprint) {
            return cached
        }
        guard let decoded = try? readDocumentThrowing() else { return StorageDocument() }
        DocumentCache.shared.set(decoded, path: cachePath, fingerprint: fingerprint)
        return decoded
    }

    private func readDocumentThrowing() throws -> StorageDocument {
        do {
            let data = try VerifiedPath.localData(file, limit: Self.maximumDocumentBytes)
            let decoded: StorageDocument
            do {
                decoded = try StoreCodec.decoder.decode(StorageDocument.self, from: data)
            } catch {
                throw RootBindingError.corruptOrUnreadableDocument(error.localizedDescription)
            }
            guard decoded.version == Self.schemaVersion else {
                throw RootBindingError.unsupportedSchemaVersion(decoded.version)
            }
            return decoded
        } catch let error as RootBindingError {
            throw error
        } catch LocalFileReadError.fileTooLarge {
            throw RootBindingError.documentByteLimitExceeded(Self.maximumDocumentBytes)
        } catch let error as POSIXError where error.code == .EFBIG {
            throw RootBindingError.documentByteLimitExceeded(Self.maximumDocumentBytes)
        } catch where VerifiedPath.isMissingFileError(error) && !FileAvailability.hasCloudPlaceholder(for: file) {
            return StorageDocument()
        } catch {
            throw RootBindingError.corruptOrUnreadableDocument(error.localizedDescription)
        }
    }

    private func withLockedDocument<Result>(_ body: (inout StorageDocument) throws -> Result) throws -> Result {
        try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
        return try FileLock.withLock(at: lockFile) {
            var document = try readDocumentThrowing()
            let result = try body(&document)
            let data = try StoreCodec.prettyExportEncoder.encode(document)
            guard data.count <= Self.maximumDocumentBytes else {
                throw RootBindingError.documentByteLimitExceeded(Self.maximumDocumentBytes)
            }
            try VerifiedPath.write(data, to: file)
            let cachePath = file.nativePath
            if let fingerprint = SnapshotEntryCache.FileFingerprint.of(file) {
                DocumentCache.shared.set(document, path: cachePath, fingerprint: fingerprint)
            } else {
                DocumentCache.shared.invalidate(path: cachePath)
            }
            return result
        }
    }
}
