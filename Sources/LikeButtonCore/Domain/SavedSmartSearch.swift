// SPDX-License-Identifier: MIT

import Foundation

/// A user-saved composable filter and search definition stored outside the Finder vault
/// (in `settings.json`, never inside reaction folders).
public struct SavedSmartSearch: Identifiable, Codable, Sendable, Equatable, Hashable {
    public static let defaultSymbolName = "magnifyingglass"
    public static let availableSymbolNames: [String] = [
        "magnifyingglass",
        "bookmark",
        "sparkles",
        "doc.text",
        "photo",
        "link",
        "bag",
        "clock",
        "star",
        "tray.full",
    ]

    public var id: UUID
    public var name: String
    public var symbolName: String
    public var searchText: String
    public var ranking: QueryRanking
    public var reactionIdentifier: ReactionID?
    public var kind: ItemKind?
    public var site: String?
    public var productsOnly: Bool
    /// Optional maximum parsed product price amount (compared against `ProductSnapshot.priceAmount`).
    public var maximumPriceAmount: Decimal?
    /// Optional trailing calendar-day window ending now (for example, `7` for the past week).
    public var recentDays: Int?
    /// Optional required Pro enrichment stage (`ocr` or `link_markdown`).
    public var requiredEnrichmentStage: IndexedTextStage?
    /// When `true`, limits results to durable `.md` offline link snapshots.
    public var offlineSnapshotsOnly: Bool
    /// Optional `v2` visual filter (dominant color, scene, aspect ratio, minimum resolution).
    public var visualFilter: VisualFilter?
    /// Optional `v2` structured entity filter (entity kind and/or normalized value).
    public var entityFilter: EntityFilter?

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = Self.defaultSymbolName,
        searchText: String = "",
        ranking: QueryRanking = .newestFirst,
        reactionIdentifier: ReactionID? = nil,
        kind: ItemKind? = nil,
        site: String? = nil,
        productsOnly: Bool = false,
        maximumPriceAmount: Decimal? = nil,
        recentDays: Int? = nil,
        requiredEnrichmentStage: IndexedTextStage? = nil,
        offlineSnapshotsOnly: Bool = false,
        visualFilter: VisualFilter? = nil,
        entityFilter: EntityFilter? = nil
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.searchText = searchText
        self.ranking = ranking
        self.reactionIdentifier = reactionIdentifier
        self.kind = kind
        self.site = site
        self.productsOnly = productsOnly
        self.maximumPriceAmount = maximumPriceAmount
        self.recentDays = recentDays
        self.requiredEnrichmentStage = requiredEnrichmentStage
        self.offlineSnapshotsOnly = offlineSnapshotsOnly
        self.visualFilter = visualFilter.flatMap { $0.isEmpty ? nil : $0 }
        self.entityFilter = entityFilter.flatMap { $0.isEmpty ? nil : $0 }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbolName, searchText, ranking, reactionIdentifier, kind, site
        case productsOnly, maximumPriceAmount, recentDays, requiredEnrichmentStage, offlineSnapshotsOnly, visualFilter, entityFilter
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let name = try container.decode(String.self, forKey: .name)
        let symbolName = try container.decodeIfPresent(String.self, forKey: .symbolName) ?? Self.defaultSymbolName
        let searchText = try container.decodeIfPresent(String.self, forKey: .searchText) ?? ""
        let ranking = (try? container.decodeIfPresent(QueryRanking.self, forKey: .ranking)) ?? .newestFirst
        let reactionIdentifier = try container.decodeIfPresent(ReactionID.self, forKey: .reactionIdentifier)
        let kind = try? container.decodeIfPresent(ItemKind.self, forKey: .kind)
        let site = try container.decodeIfPresent(String.self, forKey: .site)
        let productsOnly = try container.decodeIfPresent(Bool.self, forKey: .productsOnly) ?? false
        let maximumPriceAmount = try container.decodeIfPresent(Decimal.self, forKey: .maximumPriceAmount)
        let recentDays = try container.decodeIfPresent(Int.self, forKey: .recentDays)
        let requiredEnrichmentStage = try? container.decodeIfPresent(IndexedTextStage.self, forKey: .requiredEnrichmentStage)
        let offlineSnapshotsOnly = try container.decodeIfPresent(Bool.self, forKey: .offlineSnapshotsOnly) ?? false
        let visualFilter = try? container.decodeIfPresent(VisualFilter.self, forKey: .visualFilter)
        let entityFilter = try? container.decodeIfPresent(EntityFilter.self, forKey: .entityFilter)
        self = SavedSmartSearch(
            id: id,
            name: name,
            symbolName: symbolName,
            searchText: searchText,
            ranking: ranking,
            reactionIdentifier: reactionIdentifier,
            kind: kind,
            site: site,
            productsOnly: productsOnly,
            maximumPriceAmount: maximumPriceAmount,
            recentDays: recentDays,
            requiredEnrichmentStage: requiredEnrichmentStage,
            offlineSnapshotsOnly: offlineSnapshotsOnly,
            visualFilter: visualFilter,
            entityFilter: entityFilter
        ).sanitized()
    }

    /// Returns a normalized copy with safe defaults and trimmed fields.
    public func sanitized() -> SavedSmartSearch {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Smart Search" : String(trimmedName.prefix(80))
        let trimmedSymbol = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSymbol = Self.availableSymbolNames.contains(trimmedSymbol) ? trimmedSymbol : Self.defaultSymbolName
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSite: String? = site.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return WebURL.normalizeSiteHost(trimmed)
        }
        let resolvedPrice: Decimal? = if let maximumPriceAmount, !maximumPriceAmount.isNaN, maximumPriceAmount >= 0 {
            maximumPriceAmount
        } else {
            nil
        }
        let resolvedDays: Int? = recentDays.map { max(1, min($0, 3650)) }
        let effectiveProductsOnly = productsOnly || resolvedPrice != nil
        return SavedSmartSearch(
            id: id,
            name: resolvedName,
            symbolName: resolvedSymbol,
            searchText: trimmedSearch,
            ranking: ranking,
            reactionIdentifier: reactionIdentifier,
            kind: kind,
            site: resolvedSite,
            productsOnly: effectiveProductsOnly,
            maximumPriceAmount: resolvedPrice,
            recentDays: resolvedDays,
            requiredEnrichmentStage: requiredEnrichmentStage,
            offlineSnapshotsOnly: offlineSnapshotsOnly,
            visualFilter: visualFilter.flatMap { $0.isEmpty ? nil : $0 },
            entityFilter: entityFilter.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Builds an executable `ItemQuery` combining this smart search's rules with optional live search words.
    public func makeItemQuery(
        additionalWords: [String] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ItemQuery {
        let savedWords = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        let extraWords = additionalWords.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let earliestDate: Date? = recentDays.flatMap { days in
            calendar.date(byAdding: .day, value: -max(1, days), to: now)
        }
        return ItemQuery(
            words: savedWords + extraWords,
            reactionIdentifier: reactionIdentifier,
            kind: kind,
            site: site,
            earliestDate: earliestDate,
            productsOnly: productsOnly || maximumPriceAmount != nil,
            maximumPriceAmount: maximumPriceAmount,
            requiredEnrichmentStage: requiredEnrichmentStage,
            offlineSnapshotsOnly: offlineSnapshotsOnly,
            visualFilter: visualFilter,
            entityFilter: entityFilter
        )
    }

    /// Starter smart search templates offered when creating a new saved search.
    public static func starterTemplates(reactions: [Reaction] = []) -> [SavedSmartSearch] {
        var templates: [SavedSmartSearch] = [
            SavedSmartSearch(
                name: "Saved This Week",
                symbolName: "clock",
                recentDays: 7
            ),
            SavedSmartSearch(
                name: "Images with Text",
                symbolName: "photo",
                kind: .images,
                requiredEnrichmentStage: .ocr
            ),
            SavedSmartSearch(
                name: "Readable Links",
                symbolName: "link",
                kind: .links,
                requiredEnrichmentStage: .linkMarkdown
            ),
            SavedSmartSearch(
                name: "Offline Snapshots",
                symbolName: "doc.text",
                offlineSnapshotsOnly: true
            ),
            SavedSmartSearch(
                name: "Products Under $100",
                symbolName: "bag",
                productsOnly: true,
                maximumPriceAmount: Decimal(100)
            ),
        ]
        if let gitHub = reactions.first(where: { $0.externalIdentifier == ExternalReaction.starOnGitHub.rawValue }) {
            templates.append(
                SavedSmartSearch(
                    name: "Starred GitHub Repos",
                    symbolName: "star",
                    ranking: .relevance,
                    reactionIdentifier: gitHub.id
                )
            )
        }
        return templates
    }
}
