// SPDX-License-Identifier: MIT

import Foundation

/// What a store is, apart from the folder it is in.
///
/// A store keeps its identifier in `.store.json` at its root, so the identifier moves,
/// syncs and is backed up with the store, and what is kept outside the store for it (its
/// Context Packs, its webhook bindings, the private build's enrichment) follows it to
/// another folder. A copy carries the file too, so each computer notes the folder it last
/// opened each store in (`KnownStores`): a store holding the identifier of a store still in
/// another folder is a copy. A copy has no identity until the application opens it and
/// gives it one of its own (`ItemStore.establishIdentity()`), and nothing kept for the
/// original is used for it. The folder is noted when the application opens the store or
/// moves it, so a store moved in Finder and copied before the application opens either
/// folder is known as a copy only once it has opened one of them: the first it opens keeps
/// the identity.
public struct StoreID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The identifier in lower case, as it names folders and keys.
    public var description: String { rawValue.uuidString.lowercased() }
}

/// The folder this computer last opened each store in, kept apart from every store.
///
/// A store found holding the identifier of a store in another folder is a copy of it while
/// that folder still holds the same identifier; when the folder is gone, the store was moved.
public struct KnownStores: Sendable {
    public static let environmentKey = "LIKE_BUTTON_KNOWN_STORES_FILE"
    public static let disableEnvironmentKey = "LIKE_BUTTON_DISABLE_KNOWN_STORES"
    static let version = 1

    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    /// The list kept for the store in `directory`: none when disabled, or for a store in a
    /// temporary folder, as a test's is, unless a file is named in the environment.
    public static func `default`(
        for directory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> KnownStores? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return KnownStores(file: URL(fileURLWithPath: explicit, isDirectory: false))
        }
        let path = StoreLocation.comparablePath(of: directory.resolvingSymlinksInPath())
        if StoreCatalogCache.isTemporaryDirectoryPath(path, environment: environment) { return nil }
        return KnownStores(file: defaultFile(environment: environment))
    }

    /// Beside the settings the application and the browser's host share.
    public static func defaultFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        StoreLocation.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "known-stores.json")
    }

    private struct Contents: Codable {
        var version: Int
        /// Each store's identifier and the comparable path of its folder.
        var stores: [String: String]
    }

    /// The comparable path of the folder the store of `id` was last opened in.
    func folder(of id: StoreID) -> String? {
        stores()[id.description]
    }

    /// Notes that the store of `id` is in the folder of comparable path `folder`.
    func note(_ id: StoreID, isIn folder: String) throws {
        guard self.folder(of: id) != folder else { return }
        try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
        try FileLock.withLock(at: lockFile) {
            var stores = stores()
            stores[id.description] = folder
            let data = try StoreCodec.encoder.encode(Contents(version: Self.version, stores: stores))
            try data.write(to: file, options: .atomic)
        }
    }

    private var lockFile: URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock")
    }

    private func stores() -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let contents = try? StoreCodec.decoder.decode(Contents.self, from: data) else { return [:] }
        return contents.stores
    }
}

/// The store's identity record, `.store.json`, and what this computer knows of the folders
/// holding the same identifier.
final class StoreIdentityRepository: @unchecked Sendable {
    static let fileName = ".store.json"
    static let version = 1

    let rootDirectory: URL
    let lock: StoreLock
    let isFileDataless: @Sendable (URL) -> Bool
    let knownStores: KnownStores?

    /// The identity last found, kept while the record is the same file unchanged, so that
    /// asking for it, as a list of reactions does for each, reads nothing more.
    private let cacheLock = NSLock()
    private var cached: (record: SnapshotEntryCache.FileFingerprint, identity: StoreID?)?

    init(rootDirectory: URL, lock: StoreLock, isFileDataless: @escaping @Sendable (URL) -> Bool, knownStores: KnownStores?) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.isFileDataless = isFileDataless
        self.knownStores = knownStores
    }

    var file: URL { Self.file(in: rootDirectory) }

    static func file(in directory: URL) -> URL {
        directory.appending(path: fileName, directoryHint: .notDirectory)
    }

    enum Recorded: Equatable {
        case loaded(StoreID)
        case missing
        case unavailable
        case damaged
    }

    static func recorded(in directory: URL, isDataless: (URL) -> Bool) -> Recorded {
        switch StoreMetadataRead<StoreCodec.StoreRecord>.read(file(in: directory), isDataless: isDataless, decode: { data in
            guard let record = try? StoreCodec.decoder.decode(StoreCodec.StoreRecord.self, from: data) else {
                return .damaged
            }
            return .loaded(record)
        }) {
        case .loaded(let record): .loaded(record.id)
        case .confirmedAbsent: .missing
        case .unavailable, .unsupported: .unavailable
        case .damaged: .damaged
        }
    }

    /// The store's identity: none while its record is missing, unreadable or in the cloud,
    /// or while it is a copy of a store in another folder on this computer.
    func identity() -> StoreID? {
        let record = SnapshotEntryCache.FileFingerprint.of(file)
        if let record, let cached = cacheLock.withLock({ cached }), cached.record == record {
            return cached.identity
        }
        let identity = uncachedIdentity()
        if let record { cacheLock.withLock { cached = (record, identity) } }
        return identity
    }

    private func uncachedIdentity() -> StoreID? {
        guard case .loaded(let id) = Self.recorded(in: rootDirectory, isDataless: isFileDataless),
              !isCopy(of: id) else { return nil }
        return id
    }

    /// Gives the store an identity if it has none, or one of its own if it is a copy of a
    /// store still in another folder, and notes on this computer the folder it is in. A
    /// record in the cloud is left alone, and the store has no identity until it is here.
    func establish() throws -> StoreID? {
        try lock.ensureNotBeingMoved()
        let identity: StoreID? = try lock.withLock {
            let id: StoreID
            switch Self.recorded(in: rootDirectory, isDataless: isFileDataless) {
            case .unavailable:
                return nil
            case .loaded(let recorded) where !isCopy(of: recorded):
                id = recorded
            case .loaded, .missing, .damaged:
                id = StoreID(UUID())
                try FileCoordination.write(
                    try StoreCodec.encoder.encode(StoreCodec.StoreRecord(version: Self.version, id: id)),
                    to: file,
                    coordinate: FileAvailability.isUbiquitous(rootDirectory)
                )
            }
            try note(id, isIn: rootDirectory)
            return id
        }
        cacheLock.withLock { cached = nil }
        return identity
    }

    /// Notes on this computer that the store of `id` is in `directory`.
    func note(_ id: StoreID, isIn directory: URL) throws {
        try knownStores?.note(id, isIn: Self.comparablePath(of: directory))
    }

    /// Whether this store holds the identifier of a store in another folder on this
    /// computer: one that still holds it, or is in the cloud and may.
    private func isCopy(of id: StoreID) -> Bool {
        guard let knownStores, let path = knownStores.folder(of: id), path != Self.comparablePath(of: rootDirectory) else {
            return false
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        // The same folder by another spelling that resolving a path keeps (a case, or a short
        // name, on Windows) is this store, not a copy.
        if let here = PlatformFileIdentity.of(rootDirectory.resolvingSymlinksInPath()),
           PlatformFileIdentity.of(folder.resolvingSymlinksInPath()) == here {
            return false
        }
        switch Self.recorded(in: folder, isDataless: isFileDataless) {
        case .loaded(let other): return other == id
        case .unavailable: return true
        case .missing, .damaged: return false
        }
    }

    private static func comparablePath(of directory: URL) -> String {
        StoreLocation.comparablePath(of: directory.resolvingSymlinksInPath())
    }
}
