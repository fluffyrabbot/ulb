import Foundation

/// Supported personal archive file formats for `ArchiveImportCoordinator`.
public enum ArchiveImportFormat: String, CaseIterable, Sendable, Identifiable {
    case bookmarksHTML
    case xLikesJS
    case githubStarsJSON
    case blueskyLikesJSON

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bookmarksHTML: "Browser Bookmarks (HTML)"
        case .xLikesJS: "X Likes Archive (like.js)"
        case .githubStarsJSON: "GitHub Stars (JSON)"
        case .blueskyLikesJSON: "Bluesky Likes (JSON)"
        }
    }

    public var acceptedExtensions: [String] {
        switch self {
        case .bookmarksHTML: ["html", "htm"]
        case .xLikesJS: ["js", "json"]
        case .githubStarsJSON: ["json"]
        case .blueskyLikesJSON: ["json"]
        }
    }
}

/// Errors raised while parsing or importing a personal archive file.
public enum ArchiveImportError: Error, LocalizedError, Equatable {
    case invalidEncoding
    case malformedArchive(String)
    case noReactionsInStore

    public var errorDescription: String? {
        switch self {
        case .invalidEncoding: "The archive file is not valid UTF-8 text."
        case .malformedArchive(let reason): "The archive file could not be read: \(reason)"
        case .noReactionsInStore: "No reaction folder is available to import into."
        }
    }
}

/// One normalized entry parsed from a bookmarks HTML or social archive export.
public struct ImportedEntry: Sendable, Equatable {
    public let externalReaction: ExternalReaction?
    public let subjectKey: String?
    public let url: URL
    public let title: String?
    public let text: String?
    public let captureDate: Date
    public let sourceName: String
    public let canonicalURL: String

    public init(
        externalReaction: ExternalReaction? = nil,
        subjectKey: String? = nil,
        url: URL,
        title: String? = nil,
        text: String? = nil,
        captureDate: Date,
        sourceName: String
    ) {
        self.externalReaction = externalReaction
        self.subjectKey = subjectKey
        self.url = url
        self.title = title
        self.text = text
        self.captureDate = captureDate
        self.sourceName = sourceName
        self.canonicalURL = ImportDeduplicator.canonicalURLString(for: url)
    }
}

/// Options governing `ArchiveImportCoordinator.run(...)`.
public struct ImportOptions: Sendable, Equatable {
    public var destinationReactionID: ReactionID?
    public var itemLimit: Int?
    public var dryRun: Bool

    public init(destinationReactionID: ReactionID? = nil, itemLimit: Int? = nil, dryRun: Bool = false) {
        self.destinationReactionID = destinationReactionID
        self.itemLimit = itemLimit
        self.dryRun = dryRun
    }
}

/// Honest outcome counts from a preview or real import run.
public struct ImportReport: Sendable, Equatable {
    public var totalCandidates: Int
    public var importedCount: Int
    public var skippedDuplicateCount: Int
    public var failedCount: Int
    public var wasCappedByLimit: Bool
    public var importedItemIDs: [ItemID]

    public init(
        totalCandidates: Int = 0,
        importedCount: Int = 0,
        skippedDuplicateCount: Int = 0,
        failedCount: Int = 0,
        wasCappedByLimit: Bool = false,
        importedItemIDs: [ItemID] = []
    ) {
        self.totalCandidates = totalCandidates
        self.importedCount = importedCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.failedCount = failedCount
        self.wasCappedByLimit = wasCappedByLimit
        self.importedItemIDs = importedItemIDs
    }
}
