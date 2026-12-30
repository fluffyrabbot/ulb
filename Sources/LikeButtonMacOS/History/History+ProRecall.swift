// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

extension History {
    // MARK: - Offline Snapshots & Smart Searches

    /// Whether `item` is a durable offline Markdown link snapshot.
    func isOfflineSnapshot(_ item: Item) -> Bool {
        item.provenance.method == .offlineSnapshot
    }

    /// Returns an existing offline Markdown snapshot in the same reaction folder as `item`, if any.
    func offlineSnapshot(for item: Item) -> Item? {
        contents.index.offlineSnapshot(for: item)
    }

    /// Saves a durable offline Markdown snapshot beside `item` inside its reaction folder.
    @discardableResult
    func saveOfflineSnapshot(
        of item: Item,
        sessionID expectedSessionID: UUID? = nil
    ) async throws -> LinkSnapshotResult {
        try await runSerializedMutation(sessionID: expectedSessionID) {
            guard !self.isMutating else { throw MutationInProgress() }
            guard let reaction = self.reaction(of: item)
                ?? self.store.reactions().first(where: { $0.id == item.reactionIdentifier })
            else {
                throw ItemStore.StoreError.unknownReaction(item.reactionIdentifier)
            }
            try self.beginMutation()
            let activeStore = self.store
            let snapshotter = self.linkSnapshotting
            let enrichmentReader = self.enrichment
            let currentSession = self.sessionID
            defer { self.endMutation(of: currentSession) }
            let result = try await Task.detached(priority: .userInitiated) {
                try await snapshotter.saveOfflineSnapshot(
                    of: item,
                    reaction: reaction,
                    in: activeStore,
                    enrichment: enrichmentReader
                )
            }.value
            if self.sessionID == currentSession, !result.alreadyExisted {
                self.reload()
            }
            return result
        }
    }

    /// Saves an offline snapshot and presents any non-cancellation error through `desktop`.
    func saveOfflineSnapshotPresentingErrors(of item: Item) async {
        let session = sessionID
        do {
            _ = try await saveOfflineSnapshot(of: item, sessionID: session)
        } catch is CancellationError {
            return
        } catch {
            desktop.presentError(error)
        }
    }

    func smartSearch(id: UUID) -> SavedSmartSearch? {
        savedSmartSearches.first { $0.id == id }
    }

    func saveSmartSearch(_ search: SavedSmartSearch) {
        let clean = search.sanitized()
        if let existingIndex = savedSmartSearches.firstIndex(where: { $0.id == clean.id }) {
            savedSmartSearches[existingIndex] = clean
        } else {
            savedSmartSearches.append(clean)
        }
        persistSmartSearches()
        refreshQuery()
    }

    func deleteSmartSearch(id: UUID) {
        guard savedSmartSearches.contains(where: { $0.id == id }) else { return }
        savedSmartSearches.removeAll { $0.id == id }
        persistSmartSearches()
        if section == .smartSearch(id) {
            section = .all
        } else {
            refreshQuery()
        }
    }

    func beginNewSmartSearch(fromCurrentState: Bool = false) {
        let draft: SavedSmartSearch
        if fromCurrentState {
            var reactionID: ReactionID?
            var kind: ItemKind?
            var site: String?
            var productsOnly = false
            switch section {
            case .all, .incomplete, .group, .smartSearch, .rediscover: break
            case .products: productsOnly = true
            case .reaction(let id): reactionID = id
            case .kind(let itemKind): kind = itemKind
            case .site(let host): site = host
            }
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let activeVisualFilter = hasActiveVisualFilter ? visualFilter : nil
            let activeEntityFilter = hasActiveEntityFilter ? entityFilter : nil
            let suggestedName: String
            if !trimmedSearch.isEmpty {
                suggestedName = String(trimmedSearch.prefix(40))
            } else if let entityVal = activeEntityFilter?.value {
                suggestedName = String(entityVal.prefix(40))
            } else if let entityKind = activeEntityFilter?.kind {
                suggestedName = String(localized: "\(entityKind.localizedTitle) Items", bundle: .module)
            } else if let scene = activeVisualFilter?.sceneLabel {
                suggestedName = scene.capitalized
            } else if let aspect = activeVisualFilter?.aspectRatio {
                suggestedName = String(localized: "\(aspect.localizedTitle) Images", bundle: .module)
            } else if let hex = activeVisualFilter?.targetColorHex {
                suggestedName = String(localized: "Color \(hex)", bundle: .module)
            } else if let site {
                suggestedName = site
            } else if let kind {
                suggestedName = kind.title
            } else if productsOnly {
                suggestedName = String(localized: "Products", bundle: .module)
            } else {
                suggestedName = String(localized: "Saved Search", bundle: .module)
            }
            draft = SavedSmartSearch(
                name: suggestedName,
                symbolName: kind?.symbolName ?? (activeVisualFilter != nil ? "photo" : (productsOnly ? "bag" : SavedSmartSearch.defaultSymbolName)),
                searchText: trimmedSearch,
                ranking: searchRanking,
                reactionIdentifier: reactionID,
                kind: kind,
                site: site,
                productsOnly: productsOnly,
                visualFilter: activeVisualFilter,
                entityFilter: activeEntityFilter
            )
        } else {
            draft = SavedSmartSearch(name: "")
        }
        activeSheet = .smartSearch(SmartSearchEditRequest(existingID: nil, initialDraft: draft))
    }

    func beginEditSmartSearch(_ search: SavedSmartSearch) {
        activeSheet = .smartSearch(SmartSearchEditRequest(existingID: search.id, initialDraft: search))
    }

    private func persistSmartSearches() {
        let snapshot = savedSmartSearches
        settings?.mutateLoggingFailure { $0.savedSmartSearches = snapshot }
    }

    // MARK: - Discord Outbound Sheets

    func beginDiscordSend(for items: [Item]) {
        guard webhooks != nil, !items.isEmpty else { return }
        pendingDiscordSend = DiscordSendRequest(sessionID: sessionID, store: store, content: .items(items))
    }

    @discardableResult
    func beginDiscordSendForReviewedFile() -> Bool {
        guard webhooks != nil, let file = reviewedFile ?? reviewedItem else { return false }
        beginDiscordSend(for: [file])
        return true
    }

    func beginDiscordDigestSend(for items: [Item], heading: String? = nil) {
        guard webhooks != nil, !items.isEmpty else { return }
        let digest = HistoryActions.discordDigest(
            for: items,
            heading: heading,
            in: self,
            target: .webhook
        )
        guard !digest.parts.isEmpty else { return }
        pendingDiscordSend = DiscordSendRequest(sessionID: sessionID, store: store, content: .digest(digest, heading: heading))
    }

    // MARK: - Pro Recall, Inspector Payloads & Enrichment

    /// Builds an O(1) lookup map of live near-duplicate peers from raw semantic clusters.
    private nonisolated static func buildNearDuplicateIndex(
        from clusters: [[ItemID]],
        validIDs: Set<ItemID>
    ) -> [ItemID: [ItemID]] {
        var result: [ItemID: [ItemID]] = [:]
        for cluster in clusters {
            let live = cluster.filter { validIDs.contains($0) }
            guard live.count > 1 else { continue }
            for member in live {
                var peers = result[member] ?? []
                for other in live where other != member && !peers.contains(other) {
                    peers.append(other)
                }
                if !peers.isEmpty { result[member] = peers }
            }
        }
        return result
    }

    /// Looks up precomputed near duplicates that still belong to the current store, caching the
    /// per-snapshot cluster index so repeated checks during Review or menus are O(1).
    func nearDuplicateItemIDs(for itemID: ItemID, maximumDistance: Int = 6) -> [ItemID] {
        guard features.isSemanticSearchAvailable else { return [] }
        let itemsByID = index.itemsByID
        guard itemsByID[itemID] != nil else { return [] }
        let cacheKey = NearDuplicateCacheKey(
            sessionID: sessionID,
            storeGeneration: storeGeneration,
            enrichmentGeneration: enrichmentGeneration,
            maximumDistance: maximumDistance
        )
        if nearDuplicateCacheKey != cacheKey {
            let clusters = semantic.nearDuplicateClusters(maximumDistance: maximumDistance)
            nearDuplicateIndex = Self.buildNearDuplicateIndex(from: clusters, validIDs: Set(itemsByID.keys))
            nearDuplicateCacheKey = cacheKey
        }
        return nearDuplicateIndex[itemID] ?? []
    }

    /// Batched payload loaded in a single off-main detached task for `ItemInspectorView`.
    struct InspectorPayload: Sendable {
        let enrichment: ItemEnrichmentDetail
        let visualMetadata: VisualMetadata?
        let entitySummary: ItemEntitySummary
        let priceHistory: ProductPriceHistory?
        let related: [ResolvedRelatedItem]
        let nearDuplicateCount: Int
        let inertWebExtraction: InertWebExtraction?
    }

    /// Loads all inspector metadata, extracted texts, visual details, entities, price history,
    /// related items, near-duplicate counts, and inert web extraction in one detached task.
    func loadInspectorPayload(for item: Item) async -> InspectorPayload? {
        let targetSession = sessionID
        let targetStoreGeneration = storeGeneration
        let targetEnrichmentGeneration = enrichmentGeneration
        let itemID = item.id
        let isSemanticAvailable = features.isSemanticSearchAvailable
        let isVisualAvailable = features.isVisualIntelligenceAvailable
        let isEntityAvailable = features.isEntityExtractionAvailable
        let reader = enrichment
        let scorer = semantic
        let provider = entities
        let isProduct = item.isProduct
        let validItemIDs = Set(index.itemsByID.keys)
        let cacheKey = NearDuplicateCacheKey(
            sessionID: targetSession,
            storeGeneration: targetStoreGeneration,
            enrichmentGeneration: targetEnrichmentGeneration,
            maximumDistance: 6
        )
        let cachedNearDuplicates: [ItemID: [ItemID]]? = (nearDuplicateCacheKey == cacheKey) ? nearDuplicateIndex : nil
        let inertTargetURL: URL? = (PreviewSafety.isExcludedFromSystemPreview(item: item) && !isDataless(item))
            ? fileURL(of: item)
            : nil

        let raw = await Task.detached(priority: .userInitiated) {
            let ocr = reader.ocrText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let link = reader.linkText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let transcript = reader.transcriptText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cues = reader.transcriptCues(for: itemID)
            let coverage = reader.coverage(for: itemID)
            let detail = ItemEnrichmentDetail(
                ocrText: ocr?.isEmpty == false ? ocr : nil,
                linkText: link?.isEmpty == false ? link : nil,
                transcriptText: transcript?.isEmpty == false ? transcript : nil,
                transcriptCues: cues,
                coverage: coverage
            )
            let visual = isVisualAvailable ? scorer.visualMetadata(for: itemID) : nil
            let entitySummary = isEntityAvailable ? provider.entitySummary(for: itemID) : .empty
            let priceHistory = (isEntityAvailable && isProduct) ? provider.priceHistory(for: item) : nil
            let relatedMatches = isSemanticAvailable ? scorer.relatedItems(to: itemID, limit: 10) : []
            let computedDuplicates: [ItemID: [ItemID]]?
            if isSemanticAvailable, cachedNearDuplicates == nil {
                let clusters = scorer.nearDuplicateClusters(maximumDistance: 6)
                computedDuplicates = Self.buildNearDuplicateIndex(from: clusters, validIDs: validItemIDs)
            } else {
                computedDuplicates = nil
            }
            let inertWeb = inertTargetURL.flatMap { InertWebArchiveExtractor.extract(from: $0) }
            return (detail, visual, entitySummary, priceHistory, relatedMatches, computedDuplicates, inertWeb)
        }.value

        guard !Task.isCancelled, sessionID == targetSession else { return nil }
        let effectiveDuplicates: [ItemID: [ItemID]]
        if let computed = raw.5 {
            if storeGeneration == targetStoreGeneration && enrichmentGeneration == targetEnrichmentGeneration {
                nearDuplicateIndex = computed
                nearDuplicateCacheKey = cacheKey
            }
            effectiveDuplicates = computed
        } else {
            effectiveDuplicates = cachedNearDuplicates ?? [:]
        }
        return InspectorPayload(
            enrichment: raw.0,
            visualMetadata: raw.1,
            entitySummary: raw.2,
            priceHistory: raw.3,
            related: resolveRelatedMatches(raw.4, excluding: itemID),
            nearDuplicateCount: effectiveDuplicates[itemID]?.count ?? 0,
            inertWebExtraction: raw.6
        )
    }

    /// Resolves related items off the main actor so SQLite/vector scoring never blocks UI updates.
    func loadRelatedItems(for itemID: ItemID, limit: Int = 12) async -> [ResolvedRelatedItem] {
        guard features.isSemanticSearchAvailable, limit > 0 else { return [] }
        let scorer = semantic
        let targetSession = sessionID
        let matches = await Task.detached(priority: .userInitiated) {
            scorer.relatedItems(to: itemID, limit: limit)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return [] }
        return resolveRelatedMatches(matches, excluding: itemID)
    }

    private func resolveRelatedMatches(_ matches: [RelatedItemMatch], excluding anchorID: ItemID) -> [ResolvedRelatedItem] {
        let itemsByID = index.itemsByID
        var seen: Set<ItemID> = [anchorID]
        var resolved: [ResolvedRelatedItem] = []
        resolved.reserveCapacity(matches.count)
        for match in matches {
            guard seen.insert(match.itemID).inserted, let item = itemsByID[match.itemID] else { continue }
            resolved.append(ResolvedRelatedItem(item: item, score: match.score, reason: match.reason))
        }
        return resolved
    }

    /// Loads OCR, extracted link text, and timestamped transcript cues for an item off the main actor.
    func loadEnrichment(for itemID: ItemID) async -> ItemEnrichmentDetail {
        let reader = enrichment
        let targetSession = sessionID
        let detail = await Task.detached(priority: .userInitiated) {
            let ocr = reader.ocrText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let link = reader.linkText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let transcript = reader.transcriptText(for: itemID)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cues = reader.transcriptCues(for: itemID)
            let coverage = reader.coverage(for: itemID)
            return ItemEnrichmentDetail(
                ocrText: ocr?.isEmpty == false ? ocr : nil,
                linkText: link?.isEmpty == false ? link : nil,
                transcriptText: transcript?.isEmpty == false ? transcript : nil,
                transcriptCues: cues,
                coverage: coverage
            )
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return .empty }
        return detail
    }

    /// Jumps to a timestamped cue: opens timestamped YouTube URLs or seeks local media inside Review.
    func seekMedia(item: Item, to seconds: Double) {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        switch item.payload {
        case .link(let url):
            if let jumpURL = YouTubeURL.timestampURL(for: url, seconds: clamped) {
                desktop.openURL(jumpURL)
            } else {
                desktop.openURL(url)
            }
        case .file(let fileName) where AudioFormat.isTranscribableMedia(fileName: fileName):
            pendingMediaSeek = MediaSeekRequest(itemID: item.id, seconds: clamped)
            if !isReviewing {
                beginReview(at: item)
            } else if reviewedItem?.id != item.id {
                select(item.id)
            }
        case .file, .image, .text:
            break
        }
    }

    /// Loads derived visual metadata (dimensions, OKLab swatches, Vision scene labels) off the main actor.
    func loadVisualMetadata(for itemID: ItemID) async -> VisualMetadata? {
        guard features.isVisualIntelligenceAvailable else { return nil }
        let scorer = semantic
        let targetSession = sessionID
        let metadata = await Task.detached(priority: .userInitiated) {
            scorer.visualMetadata(for: itemID)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return nil }
        return metadata
    }

    /// Loads frequent Vision scene labels in the current store off the main actor.
    func loadAvailableSceneLabels(limit: Int = 24) async -> [(label: String, count: Int)] {
        guard features.isVisualIntelligenceAvailable, limit > 0 else { return [] }
        let scorer = semantic
        let targetSession = sessionID
        let labels = await Task.detached(priority: .userInitiated) {
            scorer.availableSceneLabels(limit: limit)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return [] }
        return labels
    }

    /// Loads extracted structured entities and PDF bibliographic metadata off the main actor.
    func loadEntitySummary(for itemID: ItemID) async -> ItemEntitySummary {
        guard features.isEntityExtractionAvailable else { return .empty }
        let provider = entities
        let targetSession = sessionID
        let summary = await Task.detached(priority: .userInitiated) {
            provider.entitySummary(for: itemID)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return .empty }
        return summary
    }

    /// Loads durable manual price history for a single product item off the main actor.
    func loadPriceHistory(for item: Item) async -> ProductPriceHistory? {
        guard features.isEntityExtractionAvailable, item.isProduct else { return nil }
        let provider = entities
        let targetSession = sessionID
        let history = await Task.detached(priority: .userInitiated) {
            provider.priceHistory(for: item)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return nil }
        return history
    }

    /// Loads durable manual price histories for a batch of product items off the main actor.
    func loadPriceHistories(for items: [Item]) async -> [ItemID: ProductPriceHistory] {
        guard features.isEntityExtractionAvailable, !items.isEmpty else { return [:] }
        let provider = entities
        let targetSession = sessionID
        let histories = await Task.detached(priority: .userInitiated) {
            provider.priceHistories(for: items)
        }.value
        guard !Task.isCancelled, sessionID == targetSession else { return [:] }
        return histories
    }

    /// Runs an explicit, user-triggered product price refresh batch over `SafeWebFetcher`.
    func refreshProductPrices(
        for items: [Item],
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async throws -> PriceRefreshSummary {
        guard features.isEntityExtractionAvailable else {
            throw ProCapabilityError.unconfigured
        }
        let provider = entities
        let targetSession = sessionID
        let summary = try await provider.refreshPrices(for: items, onProgress: onProgress)
        if sessionID == targetSession {
            enrichmentGeneration &+= 1
        }
        return summary
    }

    /// Toggles filtering the History window by a specific extracted entity facet.
    func filterByEntity(_ entity: ExtractedEntity) {
        guard features.isEntityExtractionAvailable else { return }
        if entityFilter.kind == entity.kind,
           entityFilter.value?.caseInsensitiveCompare(entity.value) == .orderedSame
        {
            entityFilter = EntityFilter()
        } else {
            entityFilter = EntityFilter(kind: entity.kind, value: entity.value)
        }
    }

    /// Opens the side-by-side Product Comparison Workbench sheet.
    func beginProductComparison(initialReactionID: ReactionID? = nil) {
        guard features.isEntityExtractionAvailable else { return }
        activeSheet = .productComparison(
            ProductComparisonRequest(sessionID: sessionID, initialReactionID: initialReactionID)
        )
    }

    /// Opens the side-by-side near-duplicate comparison sheet for `item` and its cluster.
    @discardableResult
    func beginDuplicateComparison(for item: Item) -> Bool {
        let duplicateIDs = nearDuplicateItemIDs(for: item.id)
        guard !duplicateIDs.isEmpty else { return false }
        let clusterIDs = [item.id] + duplicateIDs
        pendingDuplicateComparison = DuplicateComparisonRequest(
            sessionID: sessionID,
            anchorID: item.id,
            clusterIDs: clusterIDs
        )
        return true
    }
}
