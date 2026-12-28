// SPDX-License-Identifier: MIT

import Foundation

/// An item as programs outside the application read it: an export's line, or what the
/// Model Context Protocol server answers with.
///
/// It says in one plain record what the history knows of the item and its file, so a
/// reader needs neither the file's extended attributes, which most programs never see
/// and which are lost on upload, in an archive or in many synchronised folders, nor a
/// link file's format. Fields with nothing to say are left out.
public struct ItemDescription: Codable, Sendable, Equatable {
    /// The reaction an item is under.
    public struct ReactionName: Codable, Sendable, Equatable {
        public var identifier: String
        public var title: String
        public var emoji: String?
        /// Whether the reaction holds the record of a reaction given on a site with its
        /// own control, rather than being one of the button's.
        public var isExternal: Bool

        public init(_ reaction: Reaction) {
            identifier = reaction.id.rawValue
            title = reaction.title
            emoji = reaction.emoji
            isExternal = reaction.isExternal
        }
    }

    /// The item's path relative to the store's root: its reaction's folder and its file name.
    public var id: String
    /// The item's file, as a path in the platform's own form, omitted by MCP if its
    /// hand-placed filename contains prompt-injection delimiter markers.
    public var file: String?
    public var reaction: ReactionName
    /// What one item of its kind is called (see `ItemKind.name`).
    public var kind: String
    /// When the item was saved, in ISO 8601 with milliseconds, in UTC.
    public var captureDate: String
    /// How the item was saved (see `Provenance.Method`), when that is on record.
    public var method: String?
    /// The reaction given on a site that the item is the record of (see `ExternalReaction`).
    public var externalReaction: String?
    public var applicationName: String?
    public var applicationIdentifier: String?
    public var title: String?
    /// The web address of the content itself, for example of an image.
    public var sourceURL: String?
    /// The web address of the page the content was on.
    public var pageURL: String?
    public var pageTitle: String?
    /// Point-in-time product metadata snapshot captured with the item, when present.
    public var product: ProductSnapshot?
    /// The site the item came from (see `Item.site`).
    public var site: String?
    /// The address a link leads to.
    public var url: String?
    /// The text of a text item, whole or up to the limit it was described with.
    public var text: String?
    /// Present, and true, when `text` stops short of the item's text.
    public var isTextShortened: Bool?
    /// The size of the item's file in bytes; not given for a folder.
    public var fileSize: Int?
    /// Text extracted via OCR from an image item, when available.
    public var ocrText: String?
    /// Markdown/text extracted from a link item's fetched page, whole or up to `linkTextLimit`.
    public var extractedLinkText: String?
    /// Present, and true, when `extractedLinkText` stops short of the full extracted link text.
    public var isLinkTextShortened: Bool?
    /// Speech, keyframe OCR, or YouTube caption transcript extracted for a media or video item, when available.
    public var transcriptText: String?
    /// Present, and true, when `transcriptText` stops short of the full transcript text.
    public var isTranscriptShortened: Bool?
    /// Local macOS Finder tag names attached to the item's file, when present.
    public var finderTags: [String]?
    /// Strictly attributed read-only sidecar metadata (`gallery-dl` / `yt-dlp`), when present.
    public var sidecar: ItemSidecarOverlay?

    /// Describes an item under one of the store's reactions.
    ///
    /// - Parameters:
    ///   - textLimit: the most characters of a text item's text given, or nil for all of it.
    ///   - ocrText: optional OCR text extracted for the item.
    ///   - extractedLinkText: optional extracted markdown/text for a link item.
    ///   - linkTextLimit: the most characters of `extractedLinkText` given, or nil for all of it.
    ///   - transcriptText: optional audio/video or YouTube transcript extracted for the item.
    ///   - transcriptLimit: the most characters of `transcriptText` given, or nil for all of it.
    public init(
        item: Item,
        reaction: Reaction,
        store: ItemStore,
        fileSize: Int?,
        textLimit: Int? = nil,
        ocrText: String? = nil,
        extractedLinkText: String? = nil,
        linkTextLimit: Int? = nil,
        transcriptText: String? = nil,
        transcriptLimit: Int? = nil
    ) {
        self.init(
            item: item,
            reaction: reaction,
            store: store,
            prevalidatedFileURL: nil,
            fileSize: fileSize,
            textLimit: textLimit,
            ocrText: ocrText,
            extractedLinkText: extractedLinkText,
            linkTextLimit: linkTextLimit,
            transcriptText: transcriptText,
            transcriptLimit: transcriptLimit
        )
    }

    package init(
        item: Item,
        reaction: Reaction,
        store: ItemStore,
        prevalidatedFileURL: URL?,
        fileSize: Int?,
        textLimit: Int? = nil,
        ocrText: String? = nil,
        extractedLinkText: String? = nil,
        linkTextLimit: Int? = nil,
        transcriptText: String? = nil,
        transcriptLimit: Int? = nil
    ) {
        id = item.id.rawValue
        file = (prevalidatedFileURL ?? store.fileURL(of: item)).nativePath
        self.reaction = ReactionName(reaction)
        kind = ItemKind(of: item).name
        captureDate = Self.text(of: item.captureDate)
        method = item.provenance.method?.rawValue
        externalReaction = item.provenance.externalReaction
        applicationName = item.provenance.application?.name
        applicationIdentifier = item.provenance.application?.identifier
        title = item.provenance.title
        sourceURL = item.provenance.sourceURL?.absoluteString
        pageURL = item.provenance.pageURL?.absoluteString
        pageTitle = item.provenance.pageTitle
        product = item.provenance.product
        site = item.site
        switch item.payload {
        case .link(let address):
            url = address.absoluteString
        case .text(let preview):
            let mayBeTruncated = (fileSize ?? Int.max) > preview.utf8.count
            if let textLimit {
                if preview.count > textLimit {
                    text = String(preview.prefix(textLimit))
                    isTextShortened = true
                } else if mayBeTruncated {
                    let whole = store.fullText(of: item) ?? preview
                    if whole.count > textLimit {
                        text = String(whole.prefix(textLimit))
                        isTextShortened = true
                    } else {
                        text = whole
                    }
                } else {
                    text = preview
                }
            } else {
                text = mayBeTruncated ? (store.fullText(of: item) ?? preview) : preview
            }
        case .image, .file:
            break
        }
        self.fileSize = fileSize
        self.ocrText = ocrText
        if let extractedLinkText {
            if let linkTextLimit, extractedLinkText.count > linkTextLimit {
                self.extractedLinkText = String(extractedLinkText.prefix(max(0, linkTextLimit)))
                self.isLinkTextShortened = true
            } else {
                self.extractedLinkText = extractedLinkText
            }
        }
        if let transcriptText {
            if let transcriptLimit, transcriptText.count > transcriptLimit {
                self.transcriptText = String(transcriptText.prefix(max(0, transcriptLimit)))
                self.isTranscriptShortened = true
            } else {
                self.transcriptText = transcriptText
            }
        }
        finderTags = item.finderTags.isEmpty ? nil : item.finderTags
        sidecar = item.sidecar
    }

    /// A date as a description gives it: ISO 8601 with milliseconds, in UTC.
    public static func text(of date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// Which items a search of the history asks for. Every condition given must hold.
public struct ItemQuery: Sendable, Equatable {
    /// Words each of which an item's searchable text holds, whatever their case and
    /// accents (see `Item.searchableText`), as the history's search finds them.
    public var words: [String]
    public var reactionIdentifier: ReactionID?
    /// Multiple reactions to include (for example, a reaction group's members); ignored
    /// when `reactionIdentifier` is set.
    public var reactionIdentifiers: Set<ReactionID>?
    public var excludedReactions: Set<ReactionID>
    public var kind: ItemKind?
    /// The site an item came from (see `Item.site`), with or without a leading `www.`.
    public var site: String?
    public var excludedSites: Set<String>
    /// Normalized application name (or `"Clipboard"`), matched via `Item.sourceApplicationLabel`.
    public var sourceApplication: String?
    /// The earliest moment an item may have been saved at.
    public var earliestDate: Date?
    /// The moment before which an item must have been saved.
    public var dateLimit: Date?
    /// When `true`, limits results to items carrying structured product provenance.
    public var productsOnly: Bool
    /// Optional maximum parsed product price amount (compared against `ProductSnapshot.priceAmount`).
    public var maximumPriceAmount: Decimal?
    /// Optional required Pro enrichment stage (`ocr` or `link_markdown`).
    public var requiredEnrichmentStage: IndexedTextStage?
    /// When `true`, limits results to durable offline link snapshots (`.offlineSnapshot`).
    public var offlineSnapshotsOnly: Bool
    /// Optional `v2` visual filter (dominant OKLab color, Vision scene label, aspect ratio, minimum resolution).
    public var visualFilter: VisualFilter?
    /// Optional `v2` structured entity facet filter (GitHub repo, `@handle`, arXiv ID, ISBN, DOI, URL, language).
    public var entityFilter: EntityFilter?
    /// When `true`, limits results to items with incomplete/unfetched media (`Item.hasIncompleteMedia`).
    public var incompleteMediaOnly: Bool
    /// When `true` with no specific reaction filter, keeps external reaction records even
    /// if a copy was filed under a button reaction.
    public var includeFiledExternalRecords: Bool?

    public init(
        words: [String] = [],
        reactionIdentifier: ReactionID? = nil,
        reactionIdentifiers: Set<ReactionID>? = nil,
        excludedReactions: Set<ReactionID> = [],
        kind: ItemKind? = nil,
        site: String? = nil,
        excludedSites: Set<String> = [],
        sourceApplication: String? = nil,
        earliestDate: Date? = nil,
        dateLimit: Date? = nil,
        productsOnly: Bool = false,
        maximumPriceAmount: Decimal? = nil,
        requiredEnrichmentStage: IndexedTextStage? = nil,
        offlineSnapshotsOnly: Bool = false,
        visualFilter: VisualFilter? = nil,
        entityFilter: EntityFilter? = nil,
        incompleteMediaOnly: Bool = false,
        includeFiledExternalRecords: Bool? = nil
    ) {
        self.words = words
        self.reactionIdentifier = reactionIdentifier
        self.reactionIdentifiers = reactionIdentifiers
        self.excludedReactions = excludedReactions
        self.kind = kind
        self.site = site
        self.excludedSites = excludedSites
        self.sourceApplication = sourceApplication
        self.earliestDate = earliestDate
        self.dateLimit = dateLimit
        self.productsOnly = productsOnly
        self.maximumPriceAmount = maximumPriceAmount
        self.requiredEnrichmentStage = requiredEnrichmentStage
        self.offlineSnapshotsOnly = offlineSnapshotsOnly
        self.visualFilter = visualFilter.flatMap { $0.isEmpty ? nil : $0 }
        self.entityFilter = entityFilter.flatMap { $0.isEmpty ? nil : $0 }
        self.incompleteMediaOnly = incompleteMediaOnly
        self.includeFiledExternalRecords = includeFiledExternalRecords
    }

    /// The items of a snapshot that the query asks for, newest first.
    ///
    /// Asked of no reaction, the record of a reaction given on a site that was copied
    /// under a reaction of the button is given once, as the copy, as All Items in the
    /// history shows it.
    public func items(of snapshot: StoreSnapshot, store: ItemStore? = nil) -> [Item] {
        QueryService(store: store).items(matching: self, in: snapshot)
    }
}
