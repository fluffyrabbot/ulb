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
    }

    public var method: Method
    public var application: SourceApplication?
    public var sourceURL: URL?
    public var title: String?

    public init(method: Method, application: SourceApplication? = nil, sourceURL: URL? = nil, title: String? = nil) {
        self.method = method
        self.application = application
        self.sourceURL = sourceURL
        self.title = title
    }
}

/// One stored entry of the history: captured content, the reaction given to it, and its provenance.
public struct Item: Codable, Identifiable, Sendable, Equatable {
    public enum Payload: Codable, Sendable, Equatable {
        /// An image file stored beside the item record.
        case image(fileName: String)
        /// Any other file stored beside the item record.
        case file(fileName: String)
        case link(URL)
        case text(String)
    }

    public let id: UUID
    public var reactionIdentifier: String
    public let payload: Payload
    public let provenance: Provenance
    public let captureDate: Date

    public init(id: UUID, reactionIdentifier: String, payload: Payload, provenance: Provenance, captureDate: Date) {
        self.id = id
        self.reactionIdentifier = reactionIdentifier
        self.payload = payload
        self.provenance = provenance
        self.captureDate = captureDate
    }
}
