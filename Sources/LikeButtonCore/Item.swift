import Foundation

/// The application content was captured from.
public struct SourceApplication: Codable, Sendable, Equatable {
    /// The bundle identifier, for example `com.apple.Safari`.
    public var identifier: String?
    public var name: String?

    public init(identifier: String?, name: String?) {
        self.identifier = identifier
        self.name = name
    }
}

/// Where an item came from and how it was captured.
public struct Provenance: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        /// Content was dragged onto the reaction button.
        case drop
        /// Content was read from the clipboard.
        case clipboard
        /// Content was sent by the browser extension.
        case browserExtension = "browser-extension"
        /// The person reacted with a site's own control, and the browser extension
        /// recorded it (see `ExternalReaction`).
        case externalReaction = "external-reaction"
    }

    /// How the item was captured, or nil for a file put into the store by other means,
    /// such as the Finder.
    public var method: Method?
    /// The external reaction the item is the record of, by its identifier (see
    /// `ExternalReaction`), or nil for anything else. It stays with the item wherever
    /// the item is moved, so a like moved to a reaction of the button is still known
    /// for one. Kept as it was read: one a later version recorded is not lost.
    public var externalReaction: String?
    public var application: SourceApplication?
    /// The web address of the content itself, for example of an image.
    public var sourceURL: URL?
    public var title: String?
    /// The web address of the page the content was on, when it differs from the content.
    public var pageURL: URL?
    public var pageTitle: String?

    public init(
        method: Method?,
        externalReaction: String? = nil,
        application: SourceApplication? = nil,
        sourceURL: URL? = nil,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil
    ) {
        self.method = method
        self.externalReaction = externalReaction
        self.application = application
        self.sourceURL = sourceURL
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
    }
}

/// One entry of the history: a file in a reaction's folder, read as captured content,
/// with the reaction that folder stands for and the provenance recorded on the file.
public struct Item: Identifiable, Sendable, Equatable {
    public enum Payload: Codable, Sendable, Equatable {
        /// An image file.
        case image(fileName: String)
        /// Any other file, or a folder.
        case file(fileName: String)
        /// A link, kept as a link file: `.webloc` or `.url`.
        case link(URL)
        /// Text, kept as a `.txt` file.
        case text(String)
    }

    /// The item's path relative to the store's root: its reaction's folder and its file name.
    public let id: String
    public var reactionIdentifier: String
    public let payload: Payload
    public let provenance: Provenance
    public let captureDate: Date

    public init(id: String, reactionIdentifier: String, payload: Payload, provenance: Provenance, captureDate: Date) {
        self.id = id
        self.reactionIdentifier = reactionIdentifier
        self.payload = payload
        self.provenance = provenance
        self.captureDate = captureDate
    }
}
