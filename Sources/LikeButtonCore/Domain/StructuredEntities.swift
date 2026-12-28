// SPDX-License-Identifier: MIT

import Foundation

/// Structured facet kind derived locally from saved URLs, text, OCR, link Markdown, transcripts, and PDFs.
public enum EntityKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case url
    case githubRepo = "github_repo"
    case handle
    case arxivID = "arxiv_id"
    case isbn
    case doi
    case programmingLanguage = "programming_language"

    public var title: String {
        switch self {
        case .url: "URL"
        case .githubRepo: "GitHub Repo"
        case .handle: "Handle"
        case .arxivID: "arXiv"
        case .isbn: "ISBN"
        case .doi: "DOI"
        case .programmingLanguage: "Language"
        }
    }

    public var symbolName: String {
        switch self {
        case .url: "link"
        case .githubRepo: "chevron.left.forwardslash.chevron.right"
        case .handle: "at"
        case .arxivID: "doc.text.magnifyingglass"
        case .isbn: "book.closed"
        case .doi: "text.book.closed"
        case .programmingLanguage: "terminal"
        }
    }

    /// Returns a safe clickable HTTPS destination URL when this entity kind resolves to one.
    public func actionURL(normalizedValue: String, displayValue: String) -> URL? {
        switch self {
        case .url:
            guard let parsed = URL(string: displayValue),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "https" || scheme == "http"
            else { return nil }
            return parsed
        case .githubRepo:
            let parts = normalizedValue.split(separator: "/")
            guard parts.count == 2 else { return nil }
            return URL(string: "https://github.com/\(parts[0])/\(parts[1])")
        case .arxivID:
            return URL(string: "https://arxiv.org/abs/\(normalizedValue)")
        case .doi:
            return URL(string: "https://doi.org/\(normalizedValue)")
        case .handle, .isbn, .programmingLanguage:
            return nil
        }
    }
}

/// A single extracted entity facet stored in rebuildable `enrichment.sqlite`.
public struct ExtractedEntity: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var kind: EntityKind
    public var value: String
    public var normalizedValue: String

    public var id: String { "\(kind.rawValue):\(normalizedValue)" }

    public var openableURL: URL? {
        kind.actionURL(normalizedValue: normalizedValue, displayValue: value)
    }

    public init(kind: EntityKind, value: String, normalizedValue: String? = nil) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        self.value = trimmed
        let normalized = (normalizedValue ?? trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.normalizedValue = normalized
    }
}

/// Bibliographic fields extracted locally from downloaded PDFs (stored in rebuildable `enrichment.sqlite`).
public struct PDFBibliography: Codable, Sendable, Equatable, Hashable {
    public var title: String?
    public var authors: [String]
    public var abstract: String?
    public var doi: String?
    public var pageCount: Int

    public init(
        title: String? = nil,
        authors: [String] = [],
        abstract: String? = nil,
        doi: String? = nil,
        pageCount: Int = 0
    ) {
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (cleanTitle?.isEmpty == false) ? cleanTitle : nil
        self.authors = authors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanAbstract = abstract?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.abstract = (cleanAbstract?.isEmpty == false) ? cleanAbstract : nil
        let cleanDOI = doi?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.doi = (cleanDOI?.isEmpty == false) ? cleanDOI : nil
        self.pageCount = max(0, pageCount)
    }

    public var isEmpty: Bool {
        title == nil && authors.isEmpty && abstract == nil && doi == nil && pageCount == 0
    }
}

/// Combined structured entity and optional PDF bibliographic summary for a single item.
public struct ItemEntitySummary: Codable, Sendable, Equatable {
    public static let empty = ItemEntitySummary(entities: [], bibliography: nil)

    public var entities: [ExtractedEntity]
    public var bibliography: PDFBibliography?

    public init(entities: [ExtractedEntity] = [], bibliography: PDFBibliography? = nil) {
        self.entities = entities
        self.bibliography = bibliography.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var isEmpty: Bool {
        entities.isEmpty && bibliography == nil
    }
}

/// Filter restricting query results to items containing a matching extracted entity facet.
public struct EntityFilter: Codable, Sendable, Equatable, Hashable {
    public var kind: EntityKind?
    public var value: String?

    public init(kind: EntityKind? = nil, value: String? = nil) {
        self.kind = kind
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.value = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public var isEmpty: Bool {
        kind == nil && value == nil
    }

    public func matches(_ entity: ExtractedEntity) -> Bool {
        if let kind, entity.kind != kind { return false }
        if let value {
            let foldedTarget = SearchTextFolding.fold(value)
            let foldedNorm = SearchTextFolding.fold(entity.normalizedValue)
            let foldedVal = SearchTextFolding.fold(entity.value)
            guard foldedNorm.contains(foldedTarget) || foldedVal.contains(foldedTarget) else {
                return false
            }
        }
        return true
    }
}

/// A point-in-time product price observation recorded by an explicit user-triggered price refresh
/// and persisted durably outside purgeable `Caches` (`Application Support/price-history.json`).
public struct PriceObservation: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var observedAt: Date
    public var price: String
    public var currency: String?
    public var priceAmount: Decimal?
    public var availability: String?
    public var sourceURL: URL?

    public var id: String {
        let ms = Int64((observedAt.timeIntervalSince1970 * 1000).rounded())
        return "\(ms)-\(price)"
    }

    public init(
        observedAt: Date = Date(),
        price: String,
        currency: String? = nil,
        priceAmount: Decimal? = nil,
        availability: String? = nil,
        sourceURL: URL? = nil
    ) {
        self.observedAt = observedAt
        let trimmedPrice = price.trimmingCharacters(in: .whitespacesAndNewlines)
        self.price = trimmedPrice
        let cleanCurrency = currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.currency = (cleanCurrency?.isEmpty == false) ? cleanCurrency : nil
        self.priceAmount = priceAmount ?? ProductSnapshot.parsePriceAmount(trimmedPrice, currency: self.currency)
        let cleanAvail = availability?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.availability = (cleanAvail?.isEmpty == false) ? cleanAvail : nil
        self.sourceURL = sourceURL
    }
}

/// Durable chronological price observation series for a saved product item.
public struct ProductPriceHistory: Codable, Sendable, Equatable {
    public var itemKey: String
    public var observations: [PriceObservation]

    public init(itemKey: String, observations: [PriceObservation] = []) {
        self.itemKey = itemKey
        self.observations = observations.sorted { $0.observedAt < $1.observedAt }
    }

    public var latestObservation: PriceObservation? { observations.last }

    public var lowestPriceAmount: Decimal? {
        observations.compactMap(\.priceAmount).min()
    }

    public var highestPriceAmount: Decimal? {
        observations.compactMap(\.priceAmount).max()
    }

    /// Difference between the latest observed price and `baselineAmount` (negative indicates a price drop).
    public func priceDelta(from baselineAmount: Decimal?) -> Decimal? {
        guard let baselineAmount, let latest = latestObservation?.priceAmount else { return nil }
        return latest - baselineAmount
    }

    /// Canonical key anchoring durable price history to a product item across folder moves.
    public static func canonicalKey(for item: Item) -> String {
        if let url = productURL(for: item) {
            return "url:\(ImportDeduplicator.canonicalURLString(for: url))"
        }
        return "item:\(PortableFileName.composed(item.id.rawValue))"
    }

    /// The web address to refresh for a saved product item, if it has an HTTPS/HTTP URL.
    public static func productURL(for item: Item) -> URL? {
        let candidates: [URL?] = [
            {
                if case .link(let url) = item.payload { return url }
                return nil
            }(),
            item.provenance.pageURL,
            item.provenance.sourceURL,
        ]
        for candidate in candidates {
            guard let url = candidate,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http"
            else { continue }
            return url
        }
        return nil
    }
}

/// Summary returned after an explicit user-triggered manual price refresh batch.
public struct PriceRefreshSummary: Sendable, Equatable {
    public var checkedCount: Int
    public var updatedCount: Int
    public var unchangedCount: Int
    public var failedCount: Int
    public var observationsByItemID: [ItemID: PriceObservation]

    public init(
        checkedCount: Int = 0,
        updatedCount: Int = 0,
        unchangedCount: Int = 0,
        failedCount: Int = 0,
        observationsByItemID: [ItemID: PriceObservation] = [:]
    ) {
        self.checkedCount = checkedCount
        self.updatedCount = updatedCount
        self.unchangedCount = unchangedCount
        self.failedCount = failedCount
        self.observationsByItemID = observationsByItemID
    }
}

/// Per-folder wishlist total aggregated strictly within one reaction folder and one currency.
public struct WishlistFolderTotal: Identifiable, Sendable, Equatable {
    public var reactionID: ReactionID
    public var reactionTitle: String
    public var currency: String
    public var itemCount: Int
    public var totalAmount: Decimal

    public var id: String { "\(reactionID.rawValue):\(currency)" }

    private enum Formatters {
        private static let lock = NSLock()
        private static let twoFraction: NumberFormatter = {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.minimumFractionDigits = 2
            f.maximumFractionDigits = 2
            return f
        }()
        private static let zeroFraction: NumberFormatter = {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.minimumFractionDigits = 0
            f.maximumFractionDigits = 0
            return f
        }()

        static func format(_ amount: Decimal, zeroDecimals: Bool) -> String {
            let ns = NSDecimalNumber(decimal: amount)
            return lock.withLock {
                (zeroDecimals ? zeroFraction : twoFraction).string(from: ns)
            } ?? ns.stringValue
        }
    }

    public var formattedTotal: String {
        if currency == "JPY" {
            return "¥\(Formatters.format(totalAmount, zeroDecimals: true))"
        }
        let number = Formatters.format(totalAmount, zeroDecimals: false)
        if currency == "USD" { return "$\(number)" }
        if currency == "EUR" { return "€\(number)" }
        if currency == "GBP" { return "£\(number)" }
        return currency == "—" ? number : "\(currency) \(number)"
    }

    public init(
        reactionID: ReactionID,
        reactionTitle: String,
        currency: String,
        itemCount: Int,
        totalAmount: Decimal
    ) {
        self.reactionID = reactionID
        self.reactionTitle = reactionTitle
        self.currency = currency
        self.itemCount = itemCount
        self.totalAmount = totalAmount
    }

    /// Aggregates numeric product prices per reaction folder and currency (never summing across currencies).
    public static func totals(
        for items: [Item],
        reactionsByID: [ReactionID: Reaction],
        latestObservationsByID: [ItemID: PriceObservation] = [:]
    ) -> [WishlistFolderTotal] {
        struct BucketKey: Hashable {
            let reactionID: ReactionID
            let currency: String
        }
        var totalsByKey: [BucketKey: (count: Int, sum: Decimal)] = [:]
        for item in items where item.isProduct {
            let latest = latestObservationsByID[item.id]
            let amount = latest?.priceAmount ?? item.provenance.product?.priceAmount
            guard let amount else { continue }
            let currency = resolvedCurrency(
                explicit: latest?.currency ?? item.provenance.product?.currency,
                displayPrice: latest?.price ?? item.provenance.product?.price
            )
            let key = BucketKey(reactionID: item.reactionIdentifier, currency: currency)
            let current = totalsByKey[key] ?? (0, 0)
            totalsByKey[key] = (current.count + 1, current.sum + amount)
        }
        return totalsByKey.map { key, value in
            let title = reactionsByID[key.reactionID]?.title ?? key.reactionID.rawValue
            return WishlistFolderTotal(
                reactionID: key.reactionID,
                reactionTitle: title,
                currency: key.currency,
                itemCount: value.count,
                totalAmount: value.sum
            )
        }.sorted { left, right in
            if left.reactionTitle != right.reactionTitle {
                return left.reactionTitle.localizedStandardCompare(right.reactionTitle) == .orderedAscending
            }
            return left.currency < right.currency
        }
    }

    public static func resolvedCurrency(explicit: String?, displayPrice: String?) -> String {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !explicit.isEmpty
        {
            return explicit
        }
        if let displayPrice {
            if displayPrice.contains("€") { return "EUR" }
            if displayPrice.contains("£") { return "GBP" }
            if displayPrice.contains("¥") { return "JPY" }
            if displayPrice.contains("$") { return "USD" }
        }
        return "—"
    }
}
