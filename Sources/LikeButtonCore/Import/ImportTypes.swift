// SPDX-License-Identifier: MIT

import Foundation

/// Supported personal archive file formats for `ArchiveImportCoordinator`.
public enum ArchiveImportFormat: String, CaseIterable, Sendable, Identifiable {
    case bookmarksHTML
    case xLikesJS
    case githubStarsJSON
    case blueskyLikesJSON
    case discordArchiveJSON

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bookmarksHTML: "Browser Bookmarks (HTML)"
        case .xLikesJS: "X Likes Archive (like.js)"
        case .githubStarsJSON: "GitHub Stars (JSON)"
        case .blueskyLikesJSON: "Bluesky Likes (JSON)"
        case .discordArchiveJSON: "Discord Channel Export (JSON/CSV)"
        }
    }

    public var acceptedExtensions: [String] {
        switch self {
        case .bookmarksHTML: ["html", "htm"]
        case .xLikesJS: ["js", "json"]
        case .githubStarsJSON: ["json"]
        case .blueskyLikesJSON: ["json"]
        case .discordArchiveJSON: ["json", "csv"]
        }
    }

    /// Whether the user may select an archive directory (such as a Discord Data Package channel folder).
    public var acceptsDirectories: Bool {
        self == .discordArchiveJSON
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

/// One entry read from an archive: a web page, text message, or reaction given on a site.
public struct ImportedEntry: Sendable, Equatable {
    /// A reaction given on a site, and what it was given to as the site's own reader
    /// of addresses names it (see `ExternalReaction.subject(at:)`).
    public struct External: Sendable, Equatable {
        public let reaction: ExternalReaction
        public let subject: ExternalReaction.Subject
    }

    public let external: External?
    /// Primary web address of the item, or `nil` for pure text entries lacking a verified permalink.
    public let url: URL?
    /// Optional origin page URL (for example, a canonical Discord message permalink for a link-only message).
    public let pageURL: URL?
    /// Optional deterministic key for non-external entries (for example, `discord:<channel>/<message>`).
    public let deduplicationKey: String?
    public let title: String?
    /// The words of a post or message, saved as `.txt` when non-empty.
    public let text: String?
    public let captureDate: Date
    /// The canonicalized address as it is compared with those already saved, or `nil` when `url == nil`.
    public let canonicalURL: String?

    /// A bookmark or archived message with no external site reaction.
    public init(
        url: URL?,
        pageURL: URL? = nil,
        deduplicationKey: String? = nil,
        title: String? = nil,
        text: String? = nil,
        captureDate: Date
    ) {
        self.init(
            external: nil,
            url: url,
            pageURL: pageURL,
            deduplicationKey: deduplicationKey,
            title: title,
            text: text,
            captureDate: captureDate
        )
    }

    /// A reaction given on a site to what is at `address`; nil when the address is
    /// not one of what that reaction is given to.
    public init?(recording reaction: ExternalReaction, at address: URL, title: String? = nil, text: String? = nil, captureDate: Date) {
        guard WebURL(address) != nil, let subject = reaction.subject(at: address) else { return nil }
        self.init(
            external: External(reaction: reaction, subject: subject),
            url: subject.address,
            pageURL: nil,
            deduplicationKey: nil,
            title: title,
            text: text,
            captureDate: captureDate
        )
    }

    private init(
        external: External?,
        url: URL?,
        pageURL: URL?,
        deduplicationKey: String?,
        title: String?,
        text: String?,
        captureDate: Date
    ) {
        self.external = external
        self.url = url
        self.pageURL = pageURL
        self.deduplicationKey = deduplicationKey
        self.title = title?.components(separatedBy: .controlCharacters).joined(separator: " ")
        self.text = text?.components(separatedBy: CharacterSet.controlCharacters.subtracting(.newlines)).joined(separator: " ")
        self.captureDate = captureDate
        self.canonicalURL = url.map(ImportDeduplicator.canonicalURLString(for:))
    }
}

/// What was read from an archive: its entries, and how many of its records were left
/// out because they name no web page or lack what an entry needs.
public struct ParsedArchive: Sendable, Equatable {
    public var entries: [ImportedEntry]
    public var leftOutCount: Int
    /// Optional suggested destination folder name inferred from the archive (such as a channel name).
    public var suggestedFolderName: String?
    /// Optional provenance notice distinguishing archive producers (for example, Data Package vs. channel export).
    public var sourceNotice: String?

    public init(
        entries: [ImportedEntry] = [],
        leftOutCount: Int = 0,
        suggestedFolderName: String? = nil,
        sourceNotice: String? = nil
    ) {
        self.entries = entries
        self.leftOutCount = leftOutCount
        self.suggestedFolderName = suggestedFolderName
        self.sourceNotice = sourceNotice
    }
}

/// What an import did, or would do in a preview, with each entry of an archive.
public struct ImportReport: Sendable, Equatable {
    /// An entry that could not be saved, and why.
    public struct Failure: Sendable, Equatable {
        public let url: URL?
        public let label: String
        public let reason: String

        public init(url: URL?, label: String? = nil, reason: String) {
            self.url = url
            self.label = label ?? url?.absoluteString ?? "entry"
            self.reason = reason
        }
    }

    /// The archive's entries, not counting those left out.
    public var totalCandidates: Int
    public var leftOutCount: Int
    public var importedCount: Int
    public var skippedDuplicateCount: Int
    public var failures: [Failure]
    public var importedItemIDs: [ItemID]

    public var failedCount: Int { failures.count }

    public init(
        totalCandidates: Int = 0,
        leftOutCount: Int = 0,
        importedCount: Int = 0,
        skippedDuplicateCount: Int = 0,
        failures: [Failure] = [],
        importedItemIDs: [ItemID] = []
    ) {
        self.totalCandidates = totalCandidates
        self.leftOutCount = leftOutCount
        self.importedCount = importedCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.failures = failures
        self.importedItemIDs = importedItemIDs
    }
}
