// SPDX-License-Identifier: MIT

import Foundation

extension Date {
    /// Whole milliseconds since 1970, matching the store's extended-attribute timestamp precision.
    package var unixMilliseconds: Int64 {
        Int64((timeIntervalSince1970 * 1000).rounded())
    }

    package static func fromUnixMilliseconds(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}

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
        /// Imported from a user's personal bookmarks HTML or platform export archive.
        case archiveImport = "archive-import"
        /// Content was received from the system Share Sheet or Services menu.
        case shareSheet = "share-sheet"
        /// Durable offline Markdown snapshot materialized from a saved web link.
        case offlineSnapshot = "offline-snapshot"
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
    public var product: ProductSnapshot?
    /// The web addresses of the images or videos the item was saved to keep, which could
    /// not be fetched however often they were tried, so the item is their link or text in
    /// their place (or holds the sibling attachments that succeeded); nil when nothing was given up.
    public var mediaNotFetched: [URL]?
    /// Optional media kind (`"image"` or `"video"`) keyed by address string for entries in
    /// `mediaNotFetched`, enabling explicit retries without guessing the attachment kind.
    public var mediaNotFetchedKinds: [String: String]?
    /// Token-free count of attachments that could not be fetched when source URLs must not
    /// be persisted (for example, expiring signed Discord CDN attachments); nil when zero.
    public var mediaNotFetchedCount: Int?

    /// The most addresses kept in `mediaNotFetched`.
    public static let maximumMediaNotFetchedCount = 16

    public init(
        method: Method?,
        externalReaction: String? = nil,
        application: SourceApplication? = nil,
        sourceURL: URL? = nil,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        product: ProductSnapshot? = nil,
        mediaNotFetched: [URL]? = nil,
        mediaNotFetchedKinds: [String: String]? = nil,
        mediaNotFetchedCount: Int? = nil
    ) {
        self.method = method
        self.externalReaction = externalReaction
        self.application = application
        self.sourceURL = sourceURL
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.product = product
        let keptAddresses = Self.webAddresses(mediaNotFetched)
        self.mediaNotFetched = keptAddresses
        self.mediaNotFetchedKinds = Self.sanitizedMediaKinds(mediaNotFetchedKinds, for: keptAddresses)
        self.mediaNotFetchedCount = Self.sanitizedMediaNotFetchedCount(mediaNotFetchedCount)
    }

    static func sanitizedMediaNotFetchedCount(_ count: Int?) -> Int? {
        guard let count, count > 0 else { return nil }
        return min(count, maximumMediaNotFetchedCount)
    }

    /// The web addresses of `addresses`, each once, as many as are kept; nil when none is.
    static func webAddresses(_ addresses: [URL]?) -> [URL]? {
        var kept: [URL] = []
        for address in addresses ?? [] where kept.count < maximumMediaNotFetchedCount {
            guard let scheme = address.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  address.host != nil, !kept.contains(address) else { continue }
            kept.append(address)
        }
        return kept.isEmpty ? nil : kept
    }

    static func sanitizedMediaKinds(_ kinds: [String: String]?, for addresses: [URL]?) -> [String: String]? {
        guard let kinds, let addresses, !addresses.isEmpty else { return nil }
        let allowedAddresses = Set(addresses.map(\.absoluteString))
        var kept: [String: String] = [:]
        for (address, rawKind) in kinds where allowedAddresses.contains(address) {
            let normalized = rawKind.lowercased()
            if normalized == BrowserMedia.image.rawValue || normalized == BrowserMedia.video.rawValue {
                kept[address] = normalized
            }
        }
        return kept.isEmpty ? nil : kept
    }

    private enum CodingKeys: String, CodingKey {
        case method, externalReaction, application, sourceURL, title, pageURL, pageTitle, product
        case mediaNotFetched, mediaNotFetchedKinds, mediaNotFetchedCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawMethod = try container.decodeIfPresent(String.self, forKey: .method)
        self.method = rawMethod.flatMap(Method.init(rawValue:))
        self.externalReaction = try container.decodeIfPresent(String.self, forKey: .externalReaction)
        self.application = try container.decodeIfPresent(SourceApplication.self, forKey: .application)
        self.sourceURL = try container.decodeIfPresent(URL.self, forKey: .sourceURL)
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.pageURL = try container.decodeIfPresent(URL.self, forKey: .pageURL)
        self.pageTitle = try container.decodeIfPresent(String.self, forKey: .pageTitle)
        let decodedProduct = try container.decodeIfPresent(ProductSnapshot.self, forKey: .product)?.sanitized()
        self.product = (decodedProduct?.isEmpty == false) ? decodedProduct : nil
        // Read leniently: a damaged list costs only itself, never the rest of the record.
        let addresses = (try? container.decodeIfPresent([String].self, forKey: .mediaNotFetched)) ?? nil
        let keptAddresses = Self.webAddresses(addresses?.compactMap { URL(string: $0) })
        self.mediaNotFetched = keptAddresses
        let rawKinds = (try? container.decodeIfPresent([String: String].self, forKey: .mediaNotFetchedKinds)) ?? nil
        self.mediaNotFetchedKinds = Self.sanitizedMediaKinds(rawKinds, for: keptAddresses)
        let rawCount = (try? container.decodeIfPresent(Int.self, forKey: .mediaNotFetchedCount)) ?? nil
        self.mediaNotFetchedCount = Self.sanitizedMediaNotFetchedCount(rawCount)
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
    public let id: ItemID
    public var reactionIdentifier: ReactionID
    public let payload: Payload
    public let provenance: Provenance
    public let captureDate: Date
    /// Strictly attributed read-only sidecar metadata (`gallery-dl` / `yt-dlp`), when present.
    /// Never flattened into ULB canonical records and never used for Context Pack admission or withdrawal.
    public let sidecar: ItemSidecarOverlay?
    /// Local macOS Finder tag display names (`com.apple.metadata:_kMDItemUserTags`), read without faulting cloud files.
    public let finderTags: [String]

    /// Whether this item has recorded media that could not be fetched (either explicit
    /// URLs or a token-free omitted attachment count such as expired Discord CDN media).
    public var hasIncompleteMedia: Bool {
        !(provenance.mediaNotFetched ?? []).isEmpty || (provenance.mediaNotFetchedCount ?? 0) > 0
    }

    public init(
        id: ItemID,
        reactionIdentifier: ReactionID,
        payload: Payload,
        provenance: Provenance,
        captureDate: Date,
        sidecar: ItemSidecarOverlay? = nil,
        finderTags: [String] = []
    ) {
        self.id = id
        self.reactionIdentifier = reactionIdentifier
        self.payload = payload
        self.provenance = provenance
        self.captureDate = captureDate
        self.sidecar = sidecar
        self.finderTags = finderTags
    }
}

/// What an item is, as the history's sidebar sorts items by it and as programs outside
/// the application are told it.
public enum ItemKind: String, Codable, CaseIterable, Hashable, Sendable {
    case images, videos, links, text, files

    /// The kind of an item: a file is a video when its name says it is one.
    public init(of item: Item) {
        switch item.payload {
        case .image: self = .images
        case .file(let fileName): self = VideoFormat.isVideo(fileName: fileName) ? .videos : .files
        case .link: self = .links
        case .text: self = .text
        }
    }

    /// The kind named by what one item of it is called (see `name`).
    public init?(name: String) {
        guard let kind = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = kind
    }

    /// What one item of the kind is called, in lower case, as an export and the
    /// Model Context Protocol server write it: `image`, `video`, `link`, `text`, `file`.
    public var name: String {
        switch self {
        case .images: "image"
        case .videos: "video"
        case .links: "link"
        case .text: "text"
        case .files: "file"
        }
    }
}

extension Item {
    /// Whether this item carries non-empty structured product provenance.
    public var isProduct: Bool {
        provenance.product?.isEmpty == false
    }

    /// URLs directly associated with this item in link-then-page-then-source precedence order.
    package var candidateURLs: [URL] {
        var urls: [URL] = []
        urls.reserveCapacity(3)
        if case .link(let url) = payload { urls.append(url) }
        if let pageURL = provenance.pageURL { urls.append(pageURL) }
        if let sourceURL = provenance.sourceURL { urls.append(sourceURL) }
        return urls
    }

    /// Whether any associated URL points to a Discord Direct Message (`discord.com/channels/@me/...`).
    package var isDiscordDirectMessage: Bool {
        candidateURLs.contains { DiscordAddress.message(from: $0)?.isDirectMessage == true }
    }

    /// The site an item came from: the host of the page it was on, else of its own
    /// address, else of the address a link leads to (see `site(of:)`). So an image
    /// saved from a post is of the site of the post, not of the server that holds its file.
    public var site: String? {
        var link: URL?
        if case .link(let url) = payload { link = url }
        return [provenance.pageURL, provenance.sourceURL, link].lazy.compactMap { $0.flatMap(Item.site(of:)) }.first
    }

    /// The site an address is of: its host in lower case, without a leading `www.`.
    public static func site(of address: URL) -> String? {
        guard let host = address.host(), !host.isEmpty else { return nil }
        return WebURL.normalizeSiteHost(host)
    }

    /// The words a search looks in: the item's path, title, page, application, web
    /// addresses and text.
    public var searchableText: String {
        var parts = [id.rawValue, provenance.title, provenance.pageTitle, provenance.application?.name]
        if let productText = provenance.product?.searchableText, !productText.isEmpty {
            parts.append(productText)
        }
        parts += [provenance.sourceURL?.absoluteString, provenance.pageURL?.absoluteString]
        switch payload {
        case .link(let url): parts.append(url.absoluteString)
        case .text(let text): parts.append(text)
        case .image, .file: break
        }
        if let sidecarText = sidecar?.searchableText, !sidecarText.isEmpty {
            parts.append(sidecarText)
        }
        if !finderTags.isEmpty {
            parts.append(finderTags.joined(separator: " "))
        }
        return parts.compactMap { $0 }.joined(separator: "\n")
    }
}
