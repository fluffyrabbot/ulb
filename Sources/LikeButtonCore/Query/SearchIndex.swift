// SPDX-License-Identifier: MIT

import Foundation

/// Pure-Swift trigram inverted index over folded item search text.
///
/// Packs every 3-scalar window of NFC-normalized folded text losslessly into a `UInt64`
/// (21 bits per Unicode scalar) so multi-word substring queries intersect compact sorted
/// posting lists instead of scanning every item linearly.
///
/// The index is strictly a superset filter: callers verify exact substring containment on
/// the returned candidate indices, guaranteeing identical results to linear `QueryService`
/// scans across all locales, Unicode scripts, oversized `.txt` files, and enrichment stages.
public struct SearchIndex: Sendable {
    public let rawTextByID: [ItemID: String]
    public let foldedTextByID: [ItemID: String]

    private let trigramPostings: [UInt64: [Int]]
    private let oversizedTextIndices: [Int]
    private let itemIndexByID: [ItemID: Int]
    private let itemCount: Int

    private let snapshotID: UUID?
    private let bodySource: SnapshotEntryCache?
    private let residentBodies: [Int: ResidentBody]

    private struct ResidentBody: Sendable {
        let file: URL
        let fingerprint: SnapshotEntryCache.FileFingerprint
        let text: String
    }

    private static let maximumBodyBytes = 64 * 1024
    private static let maximumResidentBytes = 32 * 1024 * 1024
    private static let maximumBodyPostings = 1_000_000

    public init(
        items: [Item],
        fileSizes: [ItemID: Int] = [:],
        rawTextByID precomputedRaw: [ItemID: String] = [:],
        foldedTextByID precomputedFolded: [ItemID: String] = [:]
    ) {
        self.init(
            items: items, fileSizes: fileSizes, rawTextByID: precomputedRaw,
            foldedTextByID: precomputedFolded, snapshotID: nil, bodyStore: nil
        )
    }

    init(
        items: [Item],
        fileSizes: [ItemID: Int],
        rawTextByID precomputedRaw: [ItemID: String],
        foldedTextByID precomputedFolded: [ItemID: String],
        snapshotID: UUID?,
        bodyStore: ItemStore?
    ) {
        var rawByID = precomputedRaw
        var foldedByID = precomputedFolded
        if rawByID.count < items.count { rawByID.reserveCapacity(items.count) }
        if foldedByID.count < items.count { foldedByID.reserveCapacity(items.count) }

        var postings: [UInt64: [Int]] = [:]
        var oversized: [Int] = []
        var resident: [Int: ResidentBody] = [:]
        var residentByteBudget = Self.maximumResidentBytes
        var bodyPostingBudget = Self.maximumBodyPostings
        var indexByID: [ItemID: Int] = [:]
        indexByID.reserveCapacity(items.count)

        // Items arrive in ordinal order, so only the last posting can be a duplicate.
        func append(_ ordinal: Int, to list: inout [Int]) {
            if list.last != ordinal { list.append(ordinal) }
        }

        for (index, item) in items.enumerated() {
            indexByID[item.id] = index
            let raw: String
            if let existingRaw = rawByID[item.id] {
                raw = existingRaw
            } else {
                raw = item.searchableText
                rawByID[item.id] = raw
            }

            let folded: String
            if let existingFolded = foldedByID[item.id] {
                folded = existingFolded
            } else {
                folded = SearchTextFolding.fold(raw)
                foldedByID[item.id] = folded
            }

            Self.forEachTrigram(inFoldedText: folded) { key in
                append(index, to: &postings[key, default: []])
            }

            guard case .text(let preview) = item.payload,
                  (fileSizes[item.id] ?? Int.max) > preview.utf8.count
            else { continue }

            let limit = min(Self.maximumBodyBytes, residentByteBudget)
            guard bodyPostingBudget > 0,
                  let size = fileSizes[item.id], size <= limit, let bodyStore,
                  let body = Self.readResidentBody(for: item, in: bodyStore, limit: limit)
            else {
                oversized.append(index)
                continue
            }

            var bodyTrigrams: Set<UInt64> = []
            Self.forEachTrigram(inFoldedText: SearchTextFolding.fold(body.text)) { key in
                if postings[key]?.last != index { bodyTrigrams.insert(key) }
            }
            guard bodyTrigrams.count <= bodyPostingBudget else {
                oversized.append(index)
                continue
            }
            for key in bodyTrigrams { postings[key, default: []].append(index) }
            resident[index] = body
            residentByteBudget -= body.text.utf8.count
            bodyPostingBudget -= bodyTrigrams.count
        }

        self.rawTextByID = rawByID
        self.foldedTextByID = foldedByID
        self.trigramPostings = postings
        self.oversizedTextIndices = oversized
        self.itemIndexByID = indexByID
        self.itemCount = items.count
        self.snapshotID = snapshotID
        self.bodySource = bodyStore?.snapshotCache
        self.residentBodies = resident
    }

    func isBound(to identity: UUID?, itemCount: Int) -> Bool {
        guard let identity else { return false }
        return snapshotID == identity && self.itemCount == itemCount && itemIndexByID.count == itemCount
    }

    private static func readResidentBody(for item: Item, in store: ItemStore, limit: Int) -> ResidentBody? {
        guard let file = try? store.itemRepository.validatedFileURL(of: item),
              let fingerprint = store.searchBodyFingerprint(at: file),
              fingerprint.fileSize > 0, fingerprint.fileSize <= limit,
              let data = try? VerifiedPath.localData(file, limit: limit),
              data.count == fingerprint.fileSize,
              let text = String(data: data, encoding: .utf8),
              store.searchBodyFingerprint(at: file) == fingerprint
        else { return nil }
        return ResidentBody(file: file, fingerprint: fingerprint, text: text)
    }

    struct BodyValidation {
        var texts: [Int: String] = [:]
        var staleOrdinals: [Int] = []
    }

    /// Body postings can exclude an item only while its cached bytes still describe the file.
    func validateBodies(in store: ItemStore?) -> BodyValidation {
        var validation = BodyValidation()
        guard let store else { return validation }
        guard store.snapshotCache === bodySource else {
            validation.staleOrdinals = residentBodies.keys.sorted()
            return validation
        }
        for (ordinal, body) in residentBodies {
            if store.searchBodyFingerprint(at: body.file) == body.fingerprint {
                validation.texts[ordinal] = body.text
            } else {
                validation.staleOrdinals.append(ordinal)
            }
        }
        validation.staleOrdinals.sort()
        return validation
    }

    /// Returns a sorted list of candidate item indices guaranteed to include every item that
    /// could satisfy `foldedWords` (across metadata, oversized `.txt` bodies, and any IDs in
    /// `extraMatchingIDs`), or `nil` when no query term produces safe trigrams.
    package func candidateIndices(
        forFoldedWords foldedWords: [String],
        extraMatchingIDs: Set<ItemID>,
        staleBodyOrdinals: [Int] = []
    ) -> [Int]? {
        guard itemCount > 0, !foldedWords.isEmpty else { return nil }

        var requiredLists: [[Int]] = []
        var seenQueryTrigrams: Set<UInt64> = []
        var sawUsableTrigram = false

        for word in foldedWords {
            guard Self.isSafeForTrigramFiltering(word) else { continue }
            var wordHasTrigram = false
            Self.forEachTrigram(inFoldedText: word) { key in
                wordHasTrigram = true
                if seenQueryTrigrams.insert(key).inserted {
                    if let list = trigramPostings[key] {
                        requiredLists.append(list)
                    } else {
                        requiredLists.append([])
                    }
                }
            }
            if wordHasTrigram { sawUsableTrigram = true }
        }

        guard sawUsableTrigram else { return nil }

        // Intersect rarest posting lists first.
        requiredLists.sort { $0.count < $1.count }
        var metadataMatches: [Int]
        if let first = requiredLists.first, !first.isEmpty {
            metadataMatches = first
            for list in requiredLists.dropFirst() {
                metadataMatches = Self.intersectSorted(metadataMatches, list)
                if metadataMatches.isEmpty { break }
            }
        } else {
            metadataMatches = []
        }

        if oversizedTextIndices.isEmpty && extraMatchingIDs.isEmpty && staleBodyOrdinals.isEmpty {
            return metadataMatches
        }

        var merged = metadataMatches
        if !oversizedTextIndices.isEmpty {
            merged = Self.unionSorted(merged, oversizedTextIndices)
        }
        if !staleBodyOrdinals.isEmpty {
            merged = Self.unionSorted(merged, staleBodyOrdinals)
        }
        if !extraMatchingIDs.isEmpty {
            var extraIndices: [Int] = []
            extraIndices.reserveCapacity(extraMatchingIDs.count)
            for id in extraMatchingIDs {
                if let index = itemIndexByID[id] {
                    extraIndices.append(index)
                }
            }
            if !extraIndices.isEmpty {
                extraIndices.sort()
                merged = Self.unionSorted(merged, extraIndices)
            }
        }
        return merged
    }

    private static func isSafeForTrigramFiltering(_ foldedWord: String) -> Bool {
        var scalarCount = 0
        for scalar in foldedWord.unicodeScalars {
            if scalar == "\r" || scalar == "\n" { return false }
            if scalar.properties.canonicalCombiningClass != .notReordered { return false }
            scalarCount += 1
        }
        return scalarCount >= 3
    }

    private static func forEachTrigram(inFoldedText text: String, _ body: (UInt64) -> Void) {
        let isASCII = text.utf8.allSatisfy { $0 < 0x80 }
        if isASCII {
            var bytes = text.utf8.makeIterator()
            guard let first = bytes.next(), let second = bytes.next() else { return }
            var b0 = UInt64(first)
            var b1 = UInt64(second)
            while let byte = bytes.next() {
                let b2 = UInt64(byte)
                if b0 != 13 && b1 != 13 && b2 != 13 && b0 != 10 && b1 != 10 && b2 != 10 {
                    body((b0 << 42) | (b1 << 21) | b2)
                }
                b0 = b1
                b1 = b2
            }
            return
        }

        let normalized = text.precomposedStringWithCanonicalMapping
        var iterator = normalized.unicodeScalars.makeIterator()
        guard var s0 = iterator.next(), var s1 = iterator.next() else { return }
        while let s2 = iterator.next() {
            if s0 != "\r" && s1 != "\r" && s2 != "\r" && s0 != "\n" && s1 != "\n" && s2 != "\n" {
                let key = (UInt64(s0.value) << 42) | (UInt64(s1.value) << 21) | UInt64(s2.value)
                body(key)
            }
            s0 = s1
            s1 = s2
        }
    }

    private static func intersectSorted(_ left: [Int], _ right: [Int]) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(min(left.count, right.count))
        var i = 0
        var j = 0
        while i < left.count && j < right.count {
            let a = left[i]
            let b = right[j]
            if a == b {
                result.append(a)
                i += 1
                j += 1
            } else if a < b {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }

    private static func unionSorted(_ left: [Int], _ right: [Int]) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(left.count + right.count)
        var i = 0
        var j = 0
        while i < left.count && j < right.count {
            let a = left[i]
            let b = right[j]
            if a == b {
                result.append(a)
                i += 1
                j += 1
            } else if a < b {
                result.append(a)
                i += 1
            } else {
                result.append(b)
                j += 1
            }
        }
        while i < left.count {
            result.append(left[i])
            i += 1
        }
        while j < right.count {
            result.append(right[j])
            j += 1
        }
        return result
    }
}
