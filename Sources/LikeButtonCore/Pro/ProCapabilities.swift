import Foundation

/// The license a build holds, as General settings shows it.
public enum LicenseStatus: Sendable, Equatable {
    case openSource
    case unlicensed
    case licensed(edition: String, email: String?)
}

/// Text found in the content of items, such as the words in a picture, that a search
/// matches besides an item's own words. The open build finds none.
public protocol EnrichmentReading: Sendable {
    func ocrText(for itemID: ItemID) -> String?
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID>
}

public struct NoOpEnrichmentReader: EnrichmentReading {
    public init() {}
    public func ocrText(for itemID: ItemID) -> String? { nil }
    public func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
}

/// The license a build holds and whether one is configured at all.
public protocol LicenseProviding: Sendable {
    var isConfigured: Bool { get }
    var status: LicenseStatus { get }
}

public struct NoOpLicenseProvider: LicenseProviding {
    public init() {}
    public var isConfigured: Bool { false }
    public var status: LicenseStatus { .openSource }
}

/// An index of what the store holds, kept up to date with it, as the words a paid
/// build reads in pictures are. The open build keeps none.
public protocol StoreIndexing: Sendable {
    /// Brings the index up to what `store` holds now, as `snapshot` reads it. It is
    /// called after every reading of the store.
    func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws
    /// Stops indexing until `resume`, as while an import writes many items at once.
    func pause() async
    func resume() async
    /// Stops indexing for good, as when the application quits.
    func stop() async
}

public struct NoOpStoreIndexer: StoreIndexing {
    public init() {}
    public func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
    public func pause() async {}
    public func resume() async {}
    public func stop() async {}
}

/// What a private build is told when it is asked for its capabilities: the folder
/// the application keeps its settings in, and the store's folder as the settings
/// name it at the moment of asking.
public struct ProContext: Sendable {
    public let supportDirectory: URL
    public let storeDirectory: @Sendable () -> URL

    public init(supportDirectory: URL, storeDirectory: @escaping @Sendable () -> URL) {
        self.supportDirectory = supportDirectory
        self.storeDirectory = storeDirectory
    }
}

/// What a private build adds to the application and to its headless commands: the
/// text it finds in items, the index it keeps of them, and its license. It is given
/// at the composition root (`runApplication(makeProCapabilities:)`); the open build
/// gives none of them.
public struct ProCapabilities: Sendable {
    public var enrichment: any EnrichmentReading
    public var indexing: any StoreIndexing
    public var license: any LicenseProviding

    public static let openSource = ProCapabilities()

    public init(
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        license: any LicenseProviding = NoOpLicenseProvider()
    ) {
        self.enrichment = enrichment
        self.indexing = indexing
        self.license = license
    }
}
