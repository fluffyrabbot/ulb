// SPDX-License-Identifier: MIT

import Foundation

/// Canonical text folding shared across macOS History search and `ModelContextServer`.
public enum SearchTextFolding: Sendable {
    /// Folds text case-insensitively, diacritic-insensitively, and width-insensitively.
    public static func fold(_ text: String, locale: Locale? = .current) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }
}

/// Identifies which field(s) of an item satisfied a query.
public enum MatchField: String, Codable, Sendable, Hashable, CaseIterable {
    case fileName
    case title
    case pageTitle
    case url
    case application
    case product
    case textBody
    case ocr
    case linkText
}

/// Ordering strategy applied to matches returned by `QueryService.execute(...)`.
public enum QueryRanking: String, Codable, Sendable, Equatable, CaseIterable {
    case newestFirst
    case relevance
}

/// A single matching item returned by `QueryService` with matched fields and excerpts.
public struct QueryMatch: Sendable, Equatable {
    public let item: Item
    public let matchedFields: Set<MatchField>
    public let snippets: [MatchField: String]
    public let relevanceScore: Double?

    public init(
        item: Item,
        matchedFields: Set<MatchField> = [],
        snippets: [MatchField: String] = [:],
        relevanceScore: Double? = nil
    ) {
        self.item = item
        self.matchedFields = matchedFields
        self.snippets = snippets
        self.relevanceScore = relevanceScore
    }
}

/// Result returned by `QueryService.execute(...)`.
public struct QueryResult: Sendable, Equatable {
    public let totalCount: Int
    public let matches: [QueryMatch]

    public init(totalCount: Int, matches: [QueryMatch]) {
        self.totalCount = totalCount
        self.matches = matches
    }
}

/// Unified search and filtering engine shared by `LikeButtonMacOS` History and `ModelContextServer`.
public struct QueryService: Sendable {
    public let store: ItemStore?
    public let enrichment: any EnrichmentReading

    public init(store: ItemStore? = nil, enrichment: any EnrichmentReading = NoOpEnrichmentReader()) {
        self.store = store
        self.enrichment = enrichment
    }

    public func items(matching query: ItemQuery, in snapshot: StoreSnapshot) -> [Item] {
        execute(query, in: snapshot).matches.map(\.item)
    }

    public func execute(
        _ query: ItemQuery,
        in snapshot: StoreSnapshot,
        prefoldedSearchTextByID: [Item.ID: String] = [:],
        rawSearchTextByID: [Item.ID: String] = [:],
        offset: Int = 0,
        limit: Int? = nil,
        ranking: QueryRanking = .newestFirst
    ) -> QueryResult {
        let externalIDs = Set(snapshot.reactions.filter(\.isExternal).map(\.id))
        let hasWords = query.words.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let usesSnapshotText = prefoldedSearchTextByID.isEmpty && rawSearchTextByID.isEmpty
        let searchIndex = hasWords && usesSnapshotText ? snapshot.searchIndex : nil
        return execute(
            query,
            among: snapshot.items,
            externalReactionIDs: externalIDs,
            fileSizes: snapshot.fileSizes,
            prefoldedSearchTextByID: prefoldedSearchTextByID.isEmpty
                ? (searchIndex?.foldedTextByID ?? snapshot.foldedSearchTextByID) : prefoldedSearchTextByID,
            rawSearchTextByID: rawSearchTextByID.isEmpty
                ? (searchIndex?.rawTextByID ?? snapshot.rawSearchTextByID) : rawSearchTextByID,
            searchIndex: searchIndex,
            snapshotID: snapshot.identity,
            offset: offset,
            limit: limit,
            ranking: ranking
        )
    }

    /// Searches an arbitrary item array. Ordinals from an index require a bound snapshot.
    public func execute(
        _ query: ItemQuery,
        among items: [Item],
        externalReactionIDs: Set<ReactionID>,
        fileSizes: [Item.ID: Int] = [:],
        prefoldedSearchTextByID: [Item.ID: String] = [:],
        rawSearchTextByID: [Item.ID: String] = [:],
        searchIndex: SearchIndex? = nil,
        offset: Int = 0,
        limit: Int? = nil,
        ranking: QueryRanking = .newestFirst
    ) -> QueryResult {
        execute(
            query, among: items, externalReactionIDs: externalReactionIDs, fileSizes: fileSizes,
            prefoldedSearchTextByID: prefoldedSearchTextByID, rawSearchTextByID: rawSearchTextByID,
            searchIndex: searchIndex, snapshotID: nil, offset: offset, limit: limit, ranking: ranking
        )
    }

    private func execute(
        _ query: ItemQuery,
        among items: [Item],
        externalReactionIDs: Set<ReactionID>,
        fileSizes: [Item.ID: Int],
        prefoldedSearchTextByID: [Item.ID: String],
        rawSearchTextByID: [Item.ID: String],
        searchIndex: SearchIndex?,
        snapshotID: UUID?,
        offset: Int,
        limit: Int?,
        ranking: QueryRanking
    ) -> QueryResult {
        let foldedWords = query.words
            .map { SearchTextFolding.fold($0) }
            .filter { !$0.isEmpty }

        var ocrCandidateIDs: Set<ItemID> = []
        var linkCandidateIDs: Set<ItemID> = []
        // The enrichment API intersects its terms. A match can span independent fields
        // (including metadata), so take the union of distinct single-term results.
        for word in Set(foldedWords) {
            ocrCandidateIDs.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .ocr))
            linkCandidateIDs.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .linkMarkdown))
        }
        let enrichmentIDs = ocrCandidateIDs.union(linkCandidateIDs)

        let index = searchIndex.flatMap { $0.isBound(to: snapshotID, itemCount: items.count) ? $0 : nil }
        let bodies = index?.validateBodies(in: store) ?? SearchIndex.BodyValidation()
        let indexedOrdinals = index?.candidateIndices(
            forFoldedWords: foldedWords, extraMatchingIDs: enrichmentIDs, staleBodyOrdinals: bodies.staleOrdinals
        )
        let ordinals = indexedOrdinals ?? Array(items.indices)

        let filedExternalIDs: Set<ItemID>
        if query.reactionIdentifier == nil, query.reactionIdentifiers == nil,
           query.includeFiledExternalRecords != true,
           ordinals.contains(where: { externalReactionIDs.contains(items[$0].reactionIdentifier) })
        {
            let allowedIDs = Set(ExternalReaction.withoutFiledRecords(items) {
                externalReactionIDs.contains($0.reactionIdentifier)
            }.map(\.id))
            filedExternalIDs = Set(ordinals.compactMap { ordinal in
                let id = items[ordinal].id
                return allowedIDs.contains(id) ? nil : id
            })
        } else {
            filedExternalIDs = []
        }

        let normalizedSite = query.site.map(WebURL.normalizeSiteHost)
        let normalizedExcludedSites = Set(query.excludedSites.map(WebURL.normalizeSiteHost))
        let foldedApplication = query.sourceApplication.map { SearchTextFolding.fold($0) }

        func passesFilters(_ item: Item) -> Bool {
            if let identifier = query.reactionIdentifier {
                guard item.reactionIdentifier == identifier else { return false }
            } else if let identifiers = query.reactionIdentifiers {
                guard identifiers.contains(item.reactionIdentifier) else { return false }
            } else if filedExternalIDs.contains(item.id) {
                return false
            }
            guard !query.excludedReactions.contains(item.reactionIdentifier) else { return false }
            if query.productsOnly && !item.isProduct { return false }
            if let kind = query.kind, ItemKind(of: item) != kind { return false }
            if let normalizedSite, item.site != normalizedSite { return false }
            if let itemSite = item.site, normalizedExcludedSites.contains(itemSite) { return false }
            if let foldedApplication {
                guard let label = item.sourceApplicationLabel,
                      SearchTextFolding.fold(label) == foldedApplication
                else { return false }
            }
            if let earliestDate = query.earliestDate, item.captureDate < earliestDate { return false }
            if let dateLimit = query.dateLimit, item.captureDate >= dateLimit { return false }
            return true
        }

        func fullText(at ordinal: Int) -> String? {
            if let text = bodies.texts[ordinal] { return text }
            let item = items[ordinal]
            guard case .text(let preview) = item.payload,
                  (fileSizes[item.id] ?? Int.max) > preview.utf8.count
            else { return nil }
            return store?.fullText(of: item)
        }

        let start = max(0, offset)
        let pageSize = limit.map { max(0, $0) }
        let end = pageSize.map { start + min($0, Int.max - start) } ?? Int.max
        let ranked = ranking == .relevance && !foldedWords.isEmpty
        func ranksBefore(_ lhs: VerifiedMatch, _ rhs: VerifiedMatch) -> Bool {
            if lhs.score != rhs.score { return (lhs.score ?? 0) > (rhs.score ?? 0) }
            let left = items[lhs.ordinal]
            let right = items[rhs.ordinal]
            if left.captureDate != right.captureDate { return left.captureDate > right.captureDate }
            if left.id != right.id { return left.id > right.id }
            return lhs.ordinal < rhs.ordinal
        }

        var heap = RankedPage(capacity: end)
        var page: [VerifiedMatch] = []
        var totalCount = 0
        typealias EnrichmentText = (ocrText: String?, linkText: String?)
        func texts(for id: ItemID, in results: [ItemID: EnrichmentText]) -> EnrichmentText {
            let result = results[id]
            return (
                ocrCandidateIDs.contains(id) && result?.ocrText?.isEmpty == false ? result?.ocrText : nil,
                linkCandidateIDs.contains(id) && result?.linkText?.isEmpty == false ? result?.linkText : nil
            )
        }

        let batchSize = 64
        for batchStart in stride(from: 0, to: ordinals.count, by: batchSize) {
            var candidates: [(ordinal: Int, rawText: String, matchesMetadata: Bool)] = []
            var verificationIDs: [ItemID] = []
            for ordinal in ordinals[batchStart..<min(batchStart + batchSize, ordinals.count)] {
                let item = items[ordinal]
                guard passesFilters(item) else { continue }
                let raw = foldedWords.isEmpty ? "" : (rawSearchTextByID[item.id] ?? item.searchableText)
                let matchesMetadata: Bool
                if foldedWords.isEmpty {
                    matchesMetadata = true
                } else {
                    let folded = prefoldedSearchTextByID[item.id] ?? SearchTextFolding.fold(raw)
                    matchesMetadata = foldedWords.allSatisfy { folded.contains($0) }
                }
                candidates.append((ordinal, raw, matchesMetadata))
                if enrichmentIDs.contains(item.id), !matchesMetadata || (ranked && pageSize != 0) {
                    verificationIDs.append(item.id)
                }
            }
            let verificationTexts = verificationIDs.isEmpty ? [:] : enrichment.bulkTexts(for: verificationIDs)

            for candidate in candidates {
                let item = items[candidate.ordinal]
                let fetchedEnrichment = verificationTexts[item.id] != nil ? texts(for: item.id, in: verificationTexts) : nil
                let (ocrText, linkText) = fetchedEnrichment ?? (nil, nil)
                let body = candidate.matchesMetadata ? nil : fullText(at: candidate.ordinal)
                if !candidate.matchesMetadata {
                    guard body != nil || ocrText != nil || linkText != nil else { continue }
                    let combined = [candidate.rawText, body, ocrText, linkText].compactMap { $0 }.joined(separator: "\n")
                    let folded = SearchTextFolding.fold(combined)
                    guard foldedWords.allSatisfy({ folded.contains($0) }) else { continue }
                }

                let matchPosition = totalCount
                totalCount += 1
                guard pageSize != 0 else { continue }
                if ranked {
                    let score = Self.relevanceScore(
                        for: item, foldedWords: foldedWords, textOverride: body, ocrText: ocrText, linkText: linkText
                    )
                    let match = VerifiedMatch(
                        ordinal: candidate.ordinal, score: score, matchesMetadata: candidate.matchesMetadata,
                        enrichment: fetchedEnrichment
                    )
                    if pageSize == nil {
                        page.append(match)
                    } else {
                        heap.insert(match, ranksBefore: ranksBefore)
                    }
                } else if matchPosition >= start, matchPosition < end {
                    page.append(VerifiedMatch(
                        ordinal: candidate.ordinal, score: nil, matchesMetadata: candidate.matchesMetadata,
                        enrichment: fetchedEnrichment
                    ))
                }
            }
        }
        if ranked {
            if pageSize != nil { page = heap.matches }
            page.sort(by: ranksBefore)
            page = Array(page.dropFirst(start))
        }

        var matches: [QueryMatch] = []
        matches.reserveCapacity(page.count)
        for batchStart in stride(from: 0, to: page.count, by: batchSize) {
            let batch = page[batchStart..<min(batchStart + batchSize, page.count)]
            let pageIDs = batch.compactMap { match -> ItemID? in
                guard match.enrichment == nil else { return nil }
                let id = items[match.ordinal].id
                return enrichmentIDs.contains(id) ? id : nil
            }
            let pageTexts = pageIDs.isEmpty ? [:] : enrichment.bulkTexts(for: pageIDs)
            for match in batch {
                let item = items[match.ordinal]
                if foldedWords.isEmpty {
                    matches.append(QueryMatch(item: item))
                    continue
                }
                let body = match.matchesMetadata ? nil : fullText(at: match.ordinal)
                let (ocrText, linkText) = match.enrichment ?? texts(for: item.id, in: pageTexts)
                var (fields, snippets) = matchDetails(
                    for: item, words: query.words, foldedWords: foldedWords, textOverride: body
                )
                for (field, text) in [(MatchField.ocr, ocrText), (.linkText, linkText)] {
                    guard let text, !text.isEmpty else { continue }
                    let folded = SearchTextFolding.fold(text)
                    guard foldedWords.contains(where: { folded.contains($0) }) else { continue }
                    fields.insert(field)
                    snippets[field] = Self.centeredSnippet(in: text, matching: query.words)
                }
                matches.append(QueryMatch(item: item, matchedFields: fields, snippets: snippets, relevanceScore: match.score))
            }
        }
        return QueryResult(totalCount: totalCount, matches: matches)
    }

    private struct VerifiedMatch {
        let ordinal: Int
        let score: Double?
        let matchesMetadata: Bool
        let enrichment: (ocrText: String?, linkText: String?)?
    }

    /// Keeps the worst retained match at the root so admitting a better match costs O(log k).
    private struct RankedPage {
        let capacity: Int
        private(set) var matches: [VerifiedMatch] = []

        mutating func insert(_ match: VerifiedMatch, ranksBefore: (VerifiedMatch, VerifiedMatch) -> Bool) {
            if matches.count < capacity {
                matches.append(match)
                var child = matches.count - 1
                while child > 0 {
                    let parent = (child - 1) / 2
                    guard ranksBefore(matches[parent], matches[child]) else { break }
                    matches.swapAt(parent, child)
                    child = parent
                }
                return
            }
            guard let worst = matches.first, ranksBefore(match, worst) else { return }
            matches[0] = match
            var parent = 0
            while parent < matches.count / 2 {
                let left = parent * 2 + 1
                let right = left + 1
                let worseChild = right < matches.count && ranksBefore(matches[left], matches[right]) ? right : left
                guard ranksBefore(matches[parent], matches[worseChild]) else { break }
                matches.swapAt(parent, worseChild)
                parent = worseChild
            }
        }
    }

    private static func relevanceScore(
        for item: Item,
        foldedWords: [String],
        textOverride: String?,
        ocrText: String?,
        linkText: String?
    ) -> Double {
        let joinedPhrase: String? = foldedWords.count >= 2 ? foldedWords.joined(separator: " ") : nil

        var urls: [String] = []
        if let source = item.provenance.sourceURL?.absoluteString { urls.append(source) }
        if let page = item.provenance.pageURL?.absoluteString { urls.append(page) }
        if case .link(let url) = item.payload { urls.append(url.absoluteString) }
        let combinedURL = urls.isEmpty ? nil : urls.joined(separator: " ")

        let bodyText: String? = switch item.payload {
        case .text(let preview): textOverride ?? preview
        case .image, .file, .link: nil
        }

        var total = 0.0
        total += scoreField(item.provenance.title, weight: 12.0, phraseBonus: 16.0, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
        total += scoreField(item.id.rawValue, weight: 11.0, phraseBonus: 0.0, foldedWords: foldedWords, joinedPhrase: nil)
        total += scoreField(item.provenance.pageTitle, weight: 9.0, phraseBonus: 12.0, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
        total += scoreField(item.provenance.product?.searchableText, weight: 8.0, phraseBonus: 10.0, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
        total += scoreField(combinedURL, weight: 6.0, phraseBonus: 0.0, foldedWords: foldedWords, joinedPhrase: nil)
        total += scoreField(item.sourceApplicationLabel, weight: 4.0, phraseBonus: 0.0, foldedWords: foldedWords, joinedPhrase: nil)
        total += scoreField(bodyText, weight: 3.5, phraseBonus: 7.0, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
        total += scoreField(ocrText, weight: 3.0, phraseBonus: 6.0, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
        total += scoreField(linkText, weight: 2.5, phraseBonus: 5.0, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
        return total
    }

    private static func scoreField(
        _ rawText: String?,
        weight: Double,
        phraseBonus: Double,
        foldedWords: [String],
        joinedPhrase: String?
    ) -> Double {
        guard let rawText, !rawText.isEmpty else { return 0.0 }
        let folded = SearchTextFolding.fold(rawText)
        guard !folded.isEmpty else { return 0.0 }

        var fieldScore = 0.0
        var matchedWordCount = 0

        for word in foldedWords {
            let stats = wordMatchStats(for: word, in: folded)
            guard stats.count > 0 else { continue }
            matchedWordCount += 1

            let tfBonus = min(log2(1.0 + Double(stats.count)), 3.0) * 0.25 * weight
            let boundaryBonus = stats.hasWordBoundary ? (0.35 * weight) : 0.0
            fieldScore += weight + boundaryBonus + tfBonus
        }

        if phraseBonus > 0, let joinedPhrase, matchedWordCount == foldedWords.count {
            let normalized = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if normalized.contains(joinedPhrase) {
                fieldScore += phraseBonus
            }
        }

        return fieldScore
    }

    private static func wordMatchStats(for word: String, in foldedText: String) -> (count: Int, hasWordBoundary: Bool) {
        let maxCountedOccurrences = 16
        var count = 0
        var hasWordBoundary = false
        var searchStart = foldedText.startIndex

        while searchStart < foldedText.endIndex,
              let range = foldedText.range(of: word, range: searchStart..<foldedText.endIndex)
        {
            count += 1
            if !hasWordBoundary {
                let startsAtBoundary: Bool
                if range.lowerBound == foldedText.startIndex {
                    startsAtBoundary = true
                } else {
                    let prevIndex = foldedText.unicodeScalars.index(before: range.lowerBound)
                    startsAtBoundary = !isWordScalar(foldedText.unicodeScalars[prevIndex])
                }

                let endsAtBoundary: Bool
                if range.upperBound == foldedText.endIndex {
                    endsAtBoundary = true
                } else {
                    endsAtBoundary = !isWordScalar(foldedText.unicodeScalars[range.upperBound])
                }

                if startsAtBoundary && endsAtBoundary {
                    hasWordBoundary = true
                }
            }
            if count >= maxCountedOccurrences && hasWordBoundary {
                break
            }
            searchStart = range.upperBound
        }

        return (count, hasWordBoundary)
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private func matchDetails(
        for item: Item,
        words: [String],
        foldedWords: [String],
        textOverride: String?
    ) -> (fields: Set<MatchField>, snippets: [MatchField: String]) {
        var fields: Set<MatchField> = []
        var snippets: [MatchField: String] = [:]

        func matches(_ candidate: String?) -> Bool {
            guard let candidate, !candidate.isEmpty else { return false }
            let folded = SearchTextFolding.fold(candidate)
            return foldedWords.contains { folded.contains($0) }
        }

        if matches(item.id.rawValue) { fields.insert(.fileName) }
        if matches(item.provenance.title) { fields.insert(.title) }
        if matches(item.provenance.pageTitle) { fields.insert(.pageTitle) }
        if matches(item.sourceApplicationLabel) { fields.insert(.application) }
        if let product = item.provenance.product {
            let productText = product.searchableText
            if matches(productText) {
                fields.insert(.product)
                if let snippet = product.matchingSnippet(for: foldedWords) {
                    if let excerpt = Self.centeredSnippet(in: snippet, matching: words) {
                        snippets[.product] = excerpt
                    } else {
                        snippets[.product] = snippet
                    }
                }
            }
        }

        var urls: [String] = []
        if let source = item.provenance.sourceURL?.absoluteString { urls.append(source) }
        if let page = item.provenance.pageURL?.absoluteString { urls.append(page) }
        if case .link(let url) = item.payload { urls.append(url.absoluteString) }
        if urls.contains(where: { matches($0) }) { fields.insert(.url) }

        let bodyText: String? = switch item.payload {
        case .text(let preview): textOverride ?? preview
        case .image, .file, .link: nil
        }
        if let bodyText, matches(bodyText) {
            fields.insert(.textBody)
            if let excerpt = Self.centeredSnippet(in: bodyText, matching: words) {
                snippets[.textBody] = excerpt
            }
        } else if let title = item.provenance.title, fields.contains(.title),
                  let excerpt = Self.centeredSnippet(in: title, matching: words)
        {
            snippets[.title] = excerpt
        } else if let pageTitle = item.provenance.pageTitle, fields.contains(.pageTitle),
                  let excerpt = Self.centeredSnippet(in: pageTitle, matching: words)
        {
            snippets[.pageTitle] = excerpt
        }

        return (fields, snippets)
    }

    /// Extracts a concise excerpt centered around the earliest matching query term.
    public static func centeredSnippet(in text: String, matching rawWords: [String], radius: Int = 80) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let words = rawWords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        var earliest: Range<String.Index>?
        for word in words {
            if let range = trimmed.range(of: word, options: options, locale: .current) {
                if earliest == nil || range.lowerBound < earliest!.lowerBound {
                    earliest = range
                }
            }
        }
        guard let hit = earliest else { return nil }

        let start = trimmed.index(hit.lowerBound, offsetBy: -radius, limitedBy: trimmed.startIndex) ?? trimmed.startIndex
        let end = trimmed.index(hit.upperBound, offsetBy: radius, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
        let rawSlice = String(trimmed[start..<end])
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawSlice.isEmpty else { return nil }

        let prefix = start > trimmed.startIndex ? "…" : ""
        let suffix = end < trimmed.endIndex ? "…" : ""
        return "\(prefix)\(rawSlice)\(suffix)"
    }
}
