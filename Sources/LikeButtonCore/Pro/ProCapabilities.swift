import Foundation

/// Fine-grained capability keys unlocked by a license, kept decoupled from marketing tiers.
public enum ProCapability: String, Sendable, CaseIterable {
    case ocr
    case archiveImport
    case semanticSearch
    case transcripts
    case mcpAdvanced
    case exportBridge
}

/// Current licensing state observed by both the macOS app and headless tools.
public enum LicenseStatus: Sendable, Equatable {
    case openSource
    case unlicensed
    case licensed(edition: String, email: String?)
}

/// Read-only access to derived enrichment data stored outside the user's folder store.
public protocol EnrichmentReading: Sendable {
    func ocrText(for itemID: ItemID) -> String?
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID>
    func proOnlyOCRMatchCount(forWords words: [String], excluding: Set<ItemID>) -> Int
}

public struct NoOpEnrichmentReader: EnrichmentReading {
    public init() {}
    public func ocrText(for itemID: ItemID) -> String? { nil }
    public func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
    public func proOnlyOCRMatchCount(forWords words: [String], excluding: Set<ItemID>) -> Int { 0 }
}

/// Capability provider for on-device OCR indexing.
public protocol OCRProviding: Sendable {
    var isAvailable: Bool { get }
    func recognizeText(at fileURL: URL) async throws -> String?
}

public struct NoOpOCRProvider: OCRProviding {
    public init() {}
    public var isAvailable: Bool { false }
    public func recognizeText(at fileURL: URL) async throws -> String? { nil }
}

/// Capability provider for personal archive import workflows.
public protocol ArchiveImporting: Sendable {
    var isAvailable: Bool { get }
}

public struct NoOpArchiveImporter: ArchiveImporting {
    public init() {}
    public var isAvailable: Bool { false }
}

/// Capability provider for local semantic / vector search.
public protocol SemanticSearchProviding: Sendable {
    var isAvailable: Bool { get }
}

public struct NoOpSemanticSearchProvider: SemanticSearchProviding {
    public init() {}
    public var isAvailable: Bool { false }
}

/// Capability provider for on-device audio/video transcription.
public protocol TranscriptProviding: Sendable {
    var isAvailable: Bool { get }
}

public struct NoOpTranscriptProvider: TranscriptProviding {
    public init() {}
    public var isAvailable: Bool { false }
}

/// Capability provider for PKM / Markdown vault bridges and offline snapshots.
public protocol ExportBridging: Sendable {
    var isAvailable: Bool { get }
}

public struct NoOpExportBridge: ExportBridging {
    public init() {}
    public var isAvailable: Bool { false }
}

/// Offline or platform-backed license status and entitlement evaluator.
public protocol LicenseProviding: Sendable {
    var isConfigured: Bool { get }
    var status: LicenseStatus { get }
    func isUnlocked(_ capability: ProCapability) -> Bool
    @discardableResult
    func activate(key: String) throws -> LicenseStatus
    func clear() throws
}

public struct NoOpLicenseProvider: LicenseProviding {
    public init() {}
    public var isConfigured: Bool { false }
    public var status: LicenseStatus { .openSource }
    public func isUnlocked(_ capability: ProCapability) -> Bool { false }
    @discardableResult
    public func activate(key: String) throws -> LicenseStatus { .openSource }
    public func clear() throws {}
}

/// Capability-scoped container injected at the composition root for both GUI and headless runs.
public struct ProCapabilities: Sendable {
    public var enrichment: any EnrichmentReading
    public var ocr: any OCRProviding
    public var archiveImport: any ArchiveImporting
    public var semanticSearch: any SemanticSearchProviding
    public var transcripts: any TranscriptProviding
    public var exportBridge: any ExportBridging
    public var license: any LicenseProviding

    public static let openSource = ProCapabilities()

    public init(
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        ocr: any OCRProviding = NoOpOCRProvider(),
        archiveImport: any ArchiveImporting = NoOpArchiveImporter(),
        semanticSearch: any SemanticSearchProviding = NoOpSemanticSearchProvider(),
        transcripts: any TranscriptProviding = NoOpTranscriptProvider(),
        exportBridge: any ExportBridging = NoOpExportBridge(),
        license: any LicenseProviding = NoOpLicenseProvider()
    ) {
        self.enrichment = enrichment
        self.ocr = ocr
        self.archiveImport = archiveImport
        self.semanticSearch = semanticSearch
        self.transcripts = transcripts
        self.exportBridge = exportBridge
        self.license = license
    }

    public func isUnlocked(_ capability: ProCapability) -> Bool {
        license.isUnlocked(capability)
    }
}
