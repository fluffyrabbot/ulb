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

    public init(
        items: [Item],
        fileSizes: [ItemID: Int] = [:],
        rawTextByID precomputedRaw: [ItemID: String] = [:],
        foldedTextByID precomputedFolded: [ItemID: String] = [:]
    ) {
        var rawByID = precomputedRaw
        var foldedByID = precomputedFolded
        if rawByID.count < items.count { rawByID.reserveCapacity(items.count) }
        if foldedByID.count < items.count { foldedByID.reserveCapacity(items.count) }

        var postings: [UInt64: [Int]] = [:]
        var oversized: [Int] = []
        var indexByID: [ItemID: Int] = [:]
        indexByID.reserveCapacity(items.count)

        var seenTrigrams: Set<UInt64> = []
        seenTrigrams.reserveCapacity(128)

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

            if case .text(let preview) = item.payload,
               (fileSizes[item.id] ?? Int.max) > preview.utf8.count
            {
                oversized.append(index)
            }

            seenTrigrams.removeAll(keepingCapacity: true)
            Self.forEachTrigram(inFoldedText: folded) { key in
                if seenTrigrams.insert(key).inserted {
                    postings[key, default: []].append(index)
                }
            }
        }

        self.rawTextByID = rawByID
        self.foldedTextByID = foldedByID
        self.trigramPostings = postings
        self.oversizedTextIndices = oversized
        self.itemIndexByID = indexByID
        self.itemCount = items.count
    }

    /// Returns a sorted list of candidate item indices guaranteed to include every item that
    /// could satisfy `foldedWords` (across metadata, oversized `.txt` bodies, and any IDs in
    /// `extraMatchingIDs`), or `nil` when no query term produces safe trigrams.
    package func candidateIndices(
        forFoldedWords foldedWords: [String],
        extraMatchingIDs: Set<ItemID>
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

        if oversizedTextIndices.isEmpty && extraMatchingIDs.isEmpty {
            return metadataMatches
        }

        var merged = metadataMatches
        if !oversizedTextIndices.isEmpty {
            merged = Self.unionSorted(merged, oversizedTextIndices)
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
            let bytes = Array(text.utf8)
            guard bytes.count >= 3 else { return }
            var b0 = UInt64(bytes[0])
            var b1 = UInt64(bytes[1])
            for index in 2..<bytes.count {
                let b2 = UInt64(bytes[index])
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
