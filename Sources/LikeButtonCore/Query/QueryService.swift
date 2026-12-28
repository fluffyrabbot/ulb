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
    case transcript
    case semantic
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
    public let semantic: any SemanticScoring
    public let entities: any EntityProviding

    public init(
        store: ItemStore? = nil,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        entities: any EntityProviding = NoOpEntityProvider()
    ) {
        self.store = store
        self.enrichment = enrichment
        self.semantic = semantic
        self.entities = entities
    }

    public func items(matching query: ItemQuery, in snapshot: StoreSnapshot) -> [Item] {
        execute(
            query, among: snapshot.items, externalReactionIDs: snapshot.externalReactionIDs,
            fileSizes: snapshot.fileSizes, snapshot: snapshot, includeMatchDetails: false
        ).matches.map(\.item)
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
        execute(
            query, among: snapshot.items, externalReactionIDs: snapshot.externalReactionIDs,
            fileSizes: snapshot.fileSizes, prefoldedSearchTextByID: prefoldedSearchTextByID,
            rawSearchTextByID: rawSearchTextByID, snapshot: snapshot, offset: offset, limit: limit, ranking: ranking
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
            searchIndex: searchIndex, snapshot: nil, offset: offset, limit: limit, ranking: ranking
        )
    }

    private func execute(
        _ query: ItemQuery,
        among items: [Item],
        externalReactionIDs: Set<ReactionID>,
        fileSizes: [Item.ID: Int],
        prefoldedSearchTextByID suppliedFolded: [Item.ID: String] = [:],
        rawSearchTextByID suppliedRaw: [Item.ID: String] = [:],
        searchIndex: SearchIndex? = nil,
        snapshot: StoreSnapshot?,
        includeMatchDetails: Bool = true,
        offset: Int = 0,
        limit: Int? = nil,
        ranking: QueryRanking = .newestFirst
    ) -> QueryResult {
        let foldedWords = query.words
            .map { SearchTextFolding.fold($0) }
            .filter { !$0.isEmpty }
        let start = max(0, offset)
        let pageSize = limit.map { max(0, $0) }
        let end = pageSize.map { start + min($0, Int.max - start) } ?? Int.max
        let ranked = ranking == .relevance && !foldedWords.isEmpty
        let similarities = ranked && semantic.isAvailable
            ? semanticSimilarities(for: query.words)
            : nil
        let hybrid = similarities != nil
        let semanticOrdinals = similarities.flatMap { scores in
            scores.isEmpty ? nil : items.indices.filter { scores[items[$0].id] != nil }
        }

        var ocrCandidateIDs: Set<ItemID> = []
        var linkCandidateIDs: Set<ItemID> = []
        var transcriptCandidateIDs: Set<ItemID> = []
        // The enrichment API intersects its terms. A match can span independent fields
        // (including metadata), so take the union of distinct single-term results.
        for word in Set(foldedWords) {
            ocrCandidateIDs.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .ocr))
            linkCandidateIDs.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .linkMarkdown))
            transcriptCandidateIDs.formUnion(enrichment.matchingItemIDs(forWords: [word], stage: .transcript))
        }
        let enrichmentIDs = ocrCandidateIDs.union(linkCandidateIDs).union(transcriptCandidateIDs)

        let usesSnapshotText = suppliedFolded.isEmpty && suppliedRaw.isEmpty
        let hasWords = query.words.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let snapshotIndex = hasWords && usesSnapshotText ? snapshot?.searchIndex : nil
        let prefoldedSearchTextByID = suppliedFolded.isEmpty
            ? (snapshotIndex?.foldedTextByID ?? snapshot?.foldedSearchTextByID ?? [:]) : suppliedFolded
        let rawSearchTextByID = suppliedRaw.isEmpty
            ? (snapshotIndex?.rawTextByID ?? snapshot?.rawSearchTextByID ?? [:]) : suppliedRaw
        let index = (snapshotIndex ?? searchIndex).flatMap {
            $0.isBound(to: snapshot?.identity, itemCount: items.count) ? $0 : nil
        }
        let bodies = index?.validateBodies(in: store) ?? SearchIndex.BodyValidation()
        let indexedOrdinals = index?.candidateIndices(
            forFoldedWords: foldedWords, extraMatchingIDs: enrichmentIDs, staleBodyOrdinals: bodies.staleOrdinals
        )
        let filedExternalIDs: Set<ItemID>
        if query.reactionIdentifier == nil, query.reactionIdentifiers == nil,
           query.includeFiledExternalRecords != true, !externalReactionIDs.isEmpty
        {
            filedExternalIDs = snapshot?.filedRecordIDs
                ?? ExternalReaction.filedRecordIDs(in: items, externalReactionIDs: externalReactionIDs)
        } else {
            filedExternalIDs = []
        }

        let predicate = QueryFilterPredicate(
            query: query,
            filedExternalIDs: filedExternalIDs,
            enrichment: enrichment,
            semantic: semantic,
            entities: entities
        )

        if foldedWords.isEmpty {
            var matches: [QueryMatch] = []
            var totalCount = 0
            for item in items where predicate.matches(item) {
                if totalCount >= start, totalCount < end { matches.append(QueryMatch(item: item)) }
                totalCount += 1
            }
            return QueryResult(totalCount: totalCount, matches: matches)
        }

        func fullText(at ordinal: Int) -> String? {
            if let text = bodies.texts[ordinal] { return text }
            let item = items[ordinal]
            guard case .text(let preview) = item.payload,
                  (fileSizes[item.id] ?? Int.max) > preview.utf8.count
            else { return nil }
            return store?.fullText(of: item)
        }

        func ranksBefore(_ lhs: VerifiedMatch, _ rhs: VerifiedMatch) -> Bool {
            if lhs.score != rhs.score { return (lhs.score ?? 0) > (rhs.score ?? 0) }
            let left = items[lhs.ordinal]
            let right = items[rhs.ordinal]
            if left.captureDate != right.captureDate { return left.captureDate > right.captureDate }
            if left.id != right.id { return left.id > right.id }
            return lhs.ordinal < rhs.ordinal
        }

        // Fusion needs ranks across the full lexical result before pagination.
        let lexicalPageSize = hybrid ? nil : pageSize
        var heap = RankedPage(capacity: end)
        var page: [VerifiedMatch] = []
        var totalCount = 0
        func texts(for id: ItemID, in results: [ItemID: EnrichmentTexts]) -> EnrichmentTexts {
            let result = results[id]
            return EnrichmentTexts(
                ocrText: ocrCandidateIDs.contains(id) && result?.ocrText?.isEmpty == false ? result?.ocrText : nil,
                linkText: linkCandidateIDs.contains(id) && result?.linkText?.isEmpty == false ? result?.linkText : nil,
                transcriptText: transcriptCandidateIDs.contains(id) && result?.transcriptText?.isEmpty == false ? result?.transcriptText : nil
            )
        }

        let batchSize = 64
        let candidateCount = indexedOrdinals?.count ?? items.count
        let joinedPhrase = ranked && foldedWords.count >= 2 ? foldedWords.joined(separator: " ") : nil
        for batchStart in stride(from: 0, to: candidateCount, by: batchSize) {
            var candidates: [(ordinal: Int, foldedMetadata: String, matchesMetadata: Bool)] = []
            var verificationIDs: [ItemID] = []
            for position in batchStart..<min(batchStart + batchSize, candidateCount) {
                let ordinal = indexedOrdinals?[position] ?? position
                let item = items[ordinal]
                guard predicate.matches(item) else { continue }
                let folded = prefoldedSearchTextByID[item.id]
                    ?? SearchTextFolding.fold(rawSearchTextByID[item.id] ?? item.searchableText)
                let matchesMetadata = foldedWords.allSatisfy { folded.contains($0) }
                candidates.append((ordinal, folded, matchesMetadata))
                if enrichmentIDs.contains(item.id), !matchesMetadata || (ranked && lexicalPageSize != 0) {
                    verificationIDs.append(item.id)
                }
            }
            let verificationTexts = verificationIDs.isEmpty ? [:] : enrichment.bulkTexts(for: verificationIDs)

            for candidate in candidates {
                let item = items[candidate.ordinal]
                let fetchedEnrichment = verificationTexts[item.id] != nil ? texts(for: item.id, in: verificationTexts) : nil
                let ocrText = fetchedEnrichment?.ocrText
                let linkText = fetchedEnrichment?.linkText
                let transcriptText = fetchedEnrichment?.transcriptText
                let body = candidate.matchesMetadata ? nil : fullText(at: candidate.ordinal)
                if !candidate.matchesMetadata {
                    let extras = [body, ocrText, linkText, transcriptText].compactMap { $0 }
                    guard !extras.isEmpty else { continue }
                    let foldedExtras = SearchTextFolding.fold(extras.joined(separator: "\n"))
                    guard foldedWords.allSatisfy({ candidate.foldedMetadata.contains($0) || foldedExtras.contains($0) }) else {
                        continue
                    }
                }

                let matchPosition = totalCount
                totalCount += 1
                guard lexicalPageSize != 0 else { continue }
                if ranked {
                    let score = Self.relevanceScore(
                        for: item,
                        foldedWords: foldedWords,
                        joinedPhrase: joinedPhrase,
                        textOverride: body,
                        ocrText: ocrText,
                        linkText: linkText,
                        transcriptText: transcriptText
                    )
                    let match = VerifiedMatch(
                        ordinal: candidate.ordinal, score: score, matchesMetadata: candidate.matchesMetadata,
                        enrichment: fetchedEnrichment
                    )
                    if lexicalPageSize == nil {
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
            if lexicalPageSize != nil { page = heap.matches }
            page.sort(by: ranksBefore)
            if let similarities {
                let eligibleOrdinals = (semanticOrdinals ?? []).filter { predicate.matches(items[$0]) }
                page = Self.fusedMatches(page, semanticOrdinals: eligibleOrdinals, similarities: similarities, items: items)
                totalCount = page.count
                page = Array(page.prefix(end).dropFirst(start))
            } else {
                page = Array(page.dropFirst(start))
            }
        }

        if !includeMatchDetails {
            return QueryResult(totalCount: totalCount, matches: page.map { QueryMatch(item: items[$0.ordinal]) })
        }
        var matches: [QueryMatch] = []
        matches.reserveCapacity(page.count)
        for batchStart in stride(from: 0, to: page.count, by: batchSize) {
            let batch = page[batchStart..<min(batchStart + batchSize, page.count)]
            let pageIDs = batch.compactMap { match -> ItemID? in
                guard match.isLexical, match.enrichment == nil else { return nil }
                let id = items[match.ordinal].id
                return enrichmentIDs.contains(id) ? id : nil
            }
            let pageTexts = pageIDs.isEmpty ? [:] : enrichment.bulkTexts(for: pageIDs)
            for match in batch {
                let item = items[match.ordinal]
                if !match.isLexical {
                    matches.append(QueryMatch(item: item, matchedFields: [.semantic], relevanceScore: match.score))
                    continue
                }
                let body = match.matchesMetadata ? nil : fullText(at: match.ordinal)
                let resolvedEnrichment = match.enrichment ?? texts(for: item.id, in: pageTexts)
                var (fields, snippets) = matchDetails(
                    for: item, words: query.words, foldedWords: foldedWords, textOverride: body
                )
                if match.isSemantic { fields.insert(.semantic) }
                for (field, text) in [
                    (MatchField.ocr, resolvedEnrichment.ocrText),
                    (.linkText, resolvedEnrichment.linkText),
                    (.transcript, resolvedEnrichment.transcriptText),
                ] {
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

    /// Fixed pagination-independent semantic retrieval ceiling so `totalCount` and hybrid
    /// RRF rankings remain invariant across page offsets and page limits.
    public static let semanticCandidateLimit = 500

    private func semanticSimilarities(for words: [String]) -> [ItemID: Double]? {
        let query = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty else { return nil }
        var similarities: [ItemID: Double] = [:]
        for score in semantic.semanticScores(for: query, limit: Self.semanticCandidateLimit)
            where score.similarity.isFinite && score.similarity > 0 {
            similarities[score.itemID] = max(similarities[score.itemID, default: 0], score.similarity)
        }
        return similarities
    }

    private static func fusedMatches(
        _ lexicalMatches: [VerifiedMatch],
        semanticOrdinals: [Int],
        similarities: [ItemID: Double],
        items: [Item]
    ) -> [VerifiedMatch] {
        let semanticOrder = semanticOrdinals.sorted { left, right in
            let leftID = items[left].id
            let rightID = items[right].id
            let leftScore = similarities[leftID, default: 0]
            let rightScore = similarities[rightID, default: 0]
            return leftScore != rightScore ? leftScore > rightScore : leftID.rawValue < rightID.rawValue
        }
        var semanticRanks: [Int: Int] = [:]
        for (index, ordinal) in semanticOrder.enumerated() {
            semanticRanks[ordinal] = index + 1
        }

        var fused = lexicalMatches.enumerated().map { index, lexical in
            let semanticRank = semanticRanks.removeValue(forKey: lexical.ordinal)
            return VerifiedMatch(
                ordinal: lexical.ordinal,
                score: 1.0 / (60.0 + Double(index + 1)) + (semanticRank.map { 1.0 / (60.0 + Double($0)) } ?? 0),
                matchesMetadata: lexical.matchesMetadata,
                enrichment: lexical.enrichment,
                isSemantic: semanticRank != nil
            )
        }
        for (ordinal, rank) in semanticRanks {
            fused.append(VerifiedMatch(
                ordinal: ordinal, score: 1.0 / (60.0 + Double(rank)), matchesMetadata: false,
                enrichment: nil, isLexical: false, isSemantic: true
            ))
        }
        return fused.sorted { left, right in
            if left.score != right.score { return (left.score ?? 0) > (right.score ?? 0) }
            let leftItem = items[left.ordinal]
            let rightItem = items[right.ordinal]
            if leftItem.captureDate != rightItem.captureDate { return leftItem.captureDate > rightItem.captureDate }
            return leftItem.id.rawValue < rightItem.id.rawValue
        }
    }

    private struct VerifiedMatch {
        let ordinal: Int
        let score: Double?
        let matchesMetadata: Bool
        let enrichment: EnrichmentTexts?
        var isLexical = true
        var isSemantic = false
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
        joinedPhrase: String?,
        textOverride: String?,
        ocrText: String?,
        linkText: String?,
        transcriptText: String?
    ) -> Double {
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
        total += scoreField(transcriptText, weight: 2.8, phraseBonus: 5.5, foldedWords: foldedWords, joinedPhrase: joinedPhrase)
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
        let rawSlice = trimmed[start..<end]
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !rawSlice.isEmpty else { return nil }

        let prefix = start > trimmed.startIndex ? "…" : ""
        let suffix = end < trimmed.endIndex ? "…" : ""
        return "\(prefix)\(rawSlice)\(suffix)"
    }
}

private struct QueryFilterPredicate {
    let query: ItemQuery
    let filedExternalIDs: Set<ItemID>
    let normalizedSite: String?
    let normalizedExcludedSites: Set<String>
    let foldedApplication: String?
    let requiredStageIDs: Set<ItemID>?
    let requiredVisualIDs: Set<ItemID>?
    let requiredEntityIDs: Set<ItemID>?

    init(
        query: ItemQuery,
        filedExternalIDs: Set<ItemID>,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        entities: any EntityProviding
    ) {
        self.query = query
        self.filedExternalIDs = filedExternalIDs
        self.normalizedSite = query.site.map(WebURL.normalizeSiteHost)
        self.normalizedExcludedSites = Set(query.excludedSites.map(WebURL.normalizeSiteHost))
        self.foldedApplication = query.sourceApplication.map { SearchTextFolding.fold($0) }
        self.requiredStageIDs = query.requiredEnrichmentStage.map { enrichment.indexedItemIDs(for: $0) }
        self.requiredVisualIDs = query.visualFilter.flatMap { filter in
            filter.isEmpty ? nil : semantic.matchingVisualItemIDs(for: filter)
        }
        self.requiredEntityIDs = query.entityFilter.flatMap { filter in
            filter.isEmpty ? nil : entities.matchingItemIDs(for: filter)
        }
    }

    func matches(_ item: Item) -> Bool {
        if let identifier = query.reactionIdentifier {
            guard item.reactionIdentifier == identifier else { return false }
        } else if let identifiers = query.reactionIdentifiers {
            guard identifiers.contains(item.reactionIdentifier) else { return false }
        } else if filedExternalIDs.contains(item.id) {
            return false
        }
        guard !query.excludedReactions.contains(item.reactionIdentifier) else { return false }
        if (query.productsOnly || query.maximumPriceAmount != nil) && !item.isProduct { return false }
        if let maximumPriceAmount = query.maximumPriceAmount {
            guard let priceAmount = item.provenance.product?.priceAmount,
                  priceAmount <= maximumPriceAmount
            else { return false }
        }
        if let requiredStageIDs, !requiredStageIDs.contains(item.id) { return false }
        if let requiredVisualIDs, !requiredVisualIDs.contains(item.id) { return false }
        if let requiredEntityIDs, !requiredEntityIDs.contains(item.id) { return false }
        if query.offlineSnapshotsOnly, item.provenance.method != .offlineSnapshot { return false }
        if query.incompleteMediaOnly, !item.hasIncompleteMedia { return false }
        if let kind = query.kind, ItemKind(of: item) != kind { return false }
        if normalizedSite != nil || !normalizedExcludedSites.isEmpty {
            let site = item.site
            if let normalizedSite, site != normalizedSite { return false }
            if let site, normalizedExcludedSites.contains(site) { return false }
        }
        if let foldedApplication {
            guard let label = item.sourceApplicationLabel,
                  SearchTextFolding.fold(label) == foldedApplication
            else { return false }
        }
        if let earliestDate = query.earliestDate, item.captureDate < earliestDate { return false }
        if let dateLimit = query.dateLimit, item.captureDate >= dateLimit { return false }
        return true
    }
}
