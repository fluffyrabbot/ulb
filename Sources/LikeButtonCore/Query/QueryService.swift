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
        let searchIndex: SearchIndex? = hasWords ? snapshot.searchIndex : nil
        let effectivePrefolded = prefoldedSearchTextByID.isEmpty
            ? (searchIndex?.foldedTextByID ?? snapshot.foldedSearchTextByID)
            : prefoldedSearchTextByID
        let effectiveRaw = rawSearchTextByID.isEmpty
            ? (searchIndex?.rawTextByID ?? snapshot.rawSearchTextByID)
            : rawSearchTextByID
        return execute(
            query,
            among: snapshot.items,
            externalReactionIDs: externalIDs,
            fileSizes: snapshot.fileSizes,
            prefoldedSearchTextByID: effectivePrefolded,
            rawSearchTextByID: effectiveRaw,
            searchIndex: searchIndex,
            offset: offset,
            limit: limit,
            ranking: ranking
        )
    }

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
        let foldedWords = query.words
            .map { SearchTextFolding.fold($0) }
            .filter { !$0.isEmpty }

        let ocrCandidateIDs: Set<Item.ID> = foldedWords.reduce(into: []) { ids, word in
            ids.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .ocr))
        }
        let linkCandidateIDs: Set<Item.ID> = foldedWords.reduce(into: []) { ids, word in
            ids.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .linkMarkdown))
        }

        let indexedSubset: [Item]?
        if let searchIndex, !foldedWords.isEmpty {
            let extraIDs = ocrCandidateIDs.union(linkCandidateIDs)
            if let indices = searchIndex.candidateIndices(forFoldedWords: foldedWords, extraMatchingIDs: extraIDs) {
                indexedSubset = indices.map { items[$0] }
            } else {
                indexedSubset = nil
            }
        } else {
            indexedSubset = nil
        }

        let candidates: [Item]
        if let reactionIdentifier = query.reactionIdentifier {
            let source = indexedSubset ?? items
            candidates = source.filter { $0.reactionIdentifier == reactionIdentifier }
        } else if let reactionIdentifiers = query.reactionIdentifiers {
            let source = indexedSubset ?? items
            candidates = source.filter { reactionIdentifiers.contains($0.reactionIdentifier) }
        } else if query.includeFiledExternalRecords == true {
            candidates = indexedSubset ?? items
        } else if let indexedSubset {
            // Preserve exact filed-external-record exclusion semantics even when narrowed by the trigram index.
            let allowedIDs = Set(indexedSubset.map(\.id))
            if allowedIDs.isEmpty {
                candidates = []
            } else if indexedSubset.contains(where: { externalReactionIDs.contains($0.reactionIdentifier) }) {
                candidates = ExternalReaction.withoutFiledRecords(items) { externalReactionIDs.contains($0.reactionIdentifier) }
                    .filter { allowedIDs.contains($0.id) }
            } else {
                candidates = indexedSubset
            }
        } else {
            candidates = ExternalReaction.withoutFiledRecords(items) { externalReactionIDs.contains($0.reactionIdentifier) }
        }

        let normalizedSite = query.site.map(WebURL.normalizeSiteHost)
        let normalizedExcludedSites = Set(query.excludedSites.map(WebURL.normalizeSiteHost))
        let foldedApplication = query.sourceApplication.map { SearchTextFolding.fold($0) }

        var allMatches: [QueryMatch] = []
        allMatches.reserveCapacity(candidates.count)

        for item in candidates {
            guard !query.excludedReactions.contains(item.reactionIdentifier) else { continue }
            if query.productsOnly && !item.isProduct { continue }
            if let kind = query.kind, ItemKind(of: item) != kind { continue }
            if let normalizedSite, item.site != normalizedSite { continue }
            if !normalizedExcludedSites.isEmpty, let itemSite = item.site, normalizedExcludedSites.contains(itemSite) {
                continue
            }
            if let foldedApplication {
                guard let label = item.sourceApplicationLabel,
                      SearchTextFolding.fold(label) == foldedApplication
                else { continue }
            }
            if let earliestDate = query.earliestDate, item.captureDate < earliestDate { continue }
            if let dateLimit = query.dateLimit, item.captureDate >= dateLimit { continue }

            guard !foldedWords.isEmpty else {
                allMatches.append(QueryMatch(item: item))
                continue
            }

            let rawSearchable = rawSearchTextByID[item.id] ?? item.searchableText
            let prefolded = prefoldedSearchTextByID[item.id] ?? SearchTextFolding.fold(rawSearchable)
            let matchesMetadata = foldedWords.allSatisfy { prefolded.contains($0) }

            let ocrText = ocrCandidateIDs.contains(item.id) ? enrichment.ocrText(for: item.id) : nil
            let linkText = linkCandidateIDs.contains(item.id) ? enrichment.linkText(for: item.id) : nil

            var fullText: String?
            if !matchesMetadata {
                if case .text(let preview) = item.payload,
                   let store,
                   (fileSizes[item.id] ?? Int.max) > preview.utf8.count
                {
                    fullText = store.fullText(of: item)
                }

                let hasOCR = ocrText.map { !$0.isEmpty } ?? false
                let hasLink = linkText.map { !$0.isEmpty } ?? false
                guard fullText != nil || hasOCR || hasLink else { continue }

                var combinedParts = [rawSearchable]
                if let fullText { combinedParts.append(fullText) }
                if let ocrText, !ocrText.isEmpty { combinedParts.append(ocrText) }
                if let linkText, !linkText.isEmpty { combinedParts.append(linkText) }
                let combinedFolded = SearchTextFolding.fold(combinedParts.joined(separator: "\n"))
                guard foldedWords.allSatisfy({ combinedFolded.contains($0) }) else { continue }
            }

            var (fields, snippets) = matchDetails(
                for: item,
                words: query.words,
                foldedWords: foldedWords,
                textOverride: fullText
            )
            if let fullText, !fullText.isEmpty {
                let foldedFullText = SearchTextFolding.fold(fullText)
                if foldedWords.contains(where: { foldedFullText.contains($0) }) {
                    fields.insert(.textBody)
                    if snippets[.textBody] == nil,
                       let excerpt = Self.centeredSnippet(in: fullText, matching: query.words) {
                        snippets[.textBody] = excerpt
                    }
                }
            }
            if let ocrText, !ocrText.isEmpty {
                let foldedOCR = SearchTextFolding.fold(ocrText)
                if foldedWords.contains(where: { foldedOCR.contains($0) }) {
                    fields.insert(.ocr)
                    if let excerpt = Self.centeredSnippet(in: ocrText, matching: query.words) {
                        snippets[.ocr] = excerpt
                    }
                }
            }
            if let linkText, !linkText.isEmpty {
                let foldedLink = SearchTextFolding.fold(linkText)
                if foldedWords.contains(where: { foldedLink.contains($0) }) {
                    fields.insert(.linkText)
                    if let excerpt = Self.centeredSnippet(in: linkText, matching: query.words) {
                        snippets[.linkText] = excerpt
                    }
                }
            }

            let score: Double? = if ranking == .relevance {
                Self.relevanceScore(
                    for: item,
                    foldedWords: foldedWords,
                    textOverride: fullText,
                    ocrText: ocrText,
                    linkText: linkText
                )
            } else {
                nil
            }

            allMatches.append(
                QueryMatch(
                    item: item,
                    matchedFields: fields,
                    snippets: snippets,
                    relevanceScore: score
                )
            )
        }

        if ranking == .relevance && !foldedWords.isEmpty {
            allMatches.sort { lhs, rhs in
                let lhsScore = lhs.relevanceScore ?? 0
                let rhsScore = rhs.relevanceScore ?? 0
                if lhsScore != rhsScore {
                    return lhsScore > rhsScore
                }
                if lhs.item.captureDate != rhs.item.captureDate {
                    return lhs.item.captureDate > rhs.item.captureDate
                }
                return lhs.item.id > rhs.item.id
            }
        }

        let start = min(max(0, offset), allMatches.count)
        let end = limit.map { min(allMatches.count, start + max(0, $0)) } ?? allMatches.count
        return QueryResult(
            totalCount: allMatches.count,
            matches: Array(allMatches[start..<end])
        )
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
