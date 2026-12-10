// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Opt-In macOS Finder Tags Mirroring

/// Opt-in configuration for mirroring ULB reaction titles and rule tags onto macOS Finder tags
/// (`com.apple.metadata:_kMDItemUserTags`) for Spotlight, Alfred, and Finder Smart Folders.
public struct FinderTagMirrorSettings: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var mirrorReactionTitles: Bool
    /// Optional prefix (e.g. `"ULB/"`) applied to mirrored reaction tags so user-authored Finder
    /// tags remain clearly distinguished.
    public var tagPrefix: String

    public static let disabled = FinderTagMirrorSettings()

    public init(
        isEnabled: Bool = false,
        mirrorReactionTitles: Bool = true,
        tagPrefix: String = "ULB/"
    ) {
        self.isEnabled = isEnabled
        self.mirrorReactionTitles = mirrorReactionTitles
        self.tagPrefix = tagPrefix
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    /// Tags as Finder keeps them: each on one line, without space around it, none empty,
    /// and none twice whatever its case; the first spelling of a tag is the one kept.
    public static func normalizedTags(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

/// Summary returned after previewing or syncing macOS Finder tags across a store snapshot.
public struct FinderTagSyncReport: Codable, Sendable, Equatable {
    public var dryRun: Bool
    public var scannedCount: Int
    public var updatedCount: Int
    public var unchangedCount: Int
    public var skippedDatalessCount: Int
    public var failedCount: Int
    public var sampleChanges: [SampleChange]

    public struct SampleChange: Codable, Sendable, Equatable, Identifiable {
        public var id: String { itemID.rawValue }
        public var itemID: ItemID
        public var previousTags: [String]
        public var resultingTags: [String]

        public init(itemID: ItemID, previousTags: [String], resultingTags: [String]) {
            self.itemID = itemID
            self.previousTags = previousTags
            self.resultingTags = resultingTags
        }
    }

    public init(
        dryRun: Bool = true,
        scannedCount: Int = 0,
        updatedCount: Int = 0,
        unchangedCount: Int = 0,
        skippedDatalessCount: Int = 0,
        failedCount: Int = 0,
        sampleChanges: [SampleChange] = []
    ) {
        self.dryRun = dryRun
        self.scannedCount = scannedCount
        self.updatedCount = updatedCount
        self.unchangedCount = unchangedCount
        self.skippedDatalessCount = skippedDatalessCount
        self.failedCount = failedCount
        self.sampleChanges = sampleChanges
    }
}

// MARK: - Local Sitting & Taste Digests + Rediscover Deck

/// Time window for synthesizing a local sitting and taste Markdown digest.
public enum DigestPeriod: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case weekly
    case monthly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .weekly: "Weekly (Last 7 Days)"
        case .monthly: "Monthly (Last 30 Days)"
        }
    }

    public var dayCount: Int {
        switch self {
        case .weekly: 7
        case .monthly: 30
        }
    }
}

public struct DigestBucket: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var count: Int
    public var share: Double

    public init(id: String, label: String, count: Int, share: Double) {
        self.id = id
        self.label = label
        self.count = count
        self.share = share
    }
}

public struct SiteTasteRate: Codable, Sendable, Equatable, Identifiable {
    public var id: String { siteName }
    public var siteName: String
    public var postsSeen: Int
    public var reactionsGiven: Int
    /// Ratio `reactionsGiven / postsSeen` when `postsSeen > 0`.
    public var selectivityRate: Double

    public init(siteName: String, postsSeen: Int, reactionsGiven: Int, selectivityRate: Double) {
        self.siteName = siteName
        self.postsSeen = postsSeen
        self.reactionsGiven = reactionsGiven
        self.selectivityRate = selectivityRate
    }
}

public struct DigestSittingSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var startDate: Date
    public var endDate: Date
    public var itemCount: Int
    public var topReactions: [String]
    public var topSites: [String]
    public var sampleTitles: [String]

    public init(
        id: String,
        startDate: Date,
        endDate: Date,
        itemCount: Int,
        topReactions: [String],
        topSites: [String],
        sampleTitles: [String]
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.itemCount = itemCount
        self.topReactions = topReactions
        self.topSites = topSites
        self.sampleTitles = sampleTitles
    }
}

public struct DigestHighlight: Codable, Sendable, Equatable, Identifiable {
    public var id: String { itemID.rawValue }
    public var itemID: ItemID
    public var title: String
    public var reactionTitle: String
    public var captureDate: Date
    public var site: String?
    public var safeURL: URL?
    public var reason: String

    public init(
        itemID: ItemID,
        title: String,
        reactionTitle: String,
        captureDate: Date,
        site: String?,
        safeURL: URL?,
        reason: String
    ) {
        self.itemID = itemID
        self.title = title
        self.reactionTitle = reactionTitle
        self.captureDate = captureDate
        self.site = site
        self.safeURL = safeURL
        self.reason = reason
    }
}

/// Complete local sitting and taste synthesis for a weekly or monthly window.
public struct ArchiveDigestReport: Codable, Sendable, Equatable {
    public var period: DigestPeriod
    public var startDate: Date
    public var endDate: Date
    public var totalItems: Int
    public var sessionCount: Int
    public var longestSessionItemCount: Int
    public var topReactions: [DigestBucket]
    public var topSites: [DigestBucket]
    public var topKinds: [DigestBucket]
    public var tasteRates: [SiteTasteRate]
    public var notableSittings: [DigestSittingSummary]
    public var highlights: [DigestHighlight]
    public var markdown: String

    public static let empty = ArchiveDigestReport(
        period: .weekly,
        startDate: Date(timeIntervalSince1970: 0),
        endDate: Date(timeIntervalSince1970: 0),
        totalItems: 0,
        sessionCount: 0,
        longestSessionItemCount: 0,
        topReactions: [],
        topSites: [],
        topKinds: [],
        tasteRates: [],
        notableSittings: [],
        highlights: [],
        markdown: ""
    )

    public init(
        period: DigestPeriod,
        startDate: Date,
        endDate: Date,
        totalItems: Int,
        sessionCount: Int,
        longestSessionItemCount: Int,
        topReactions: [DigestBucket],
        topSites: [DigestBucket],
        topKinds: [DigestBucket],
        tasteRates: [SiteTasteRate],
        notableSittings: [DigestSittingSummary],
        highlights: [DigestHighlight],
        markdown: String
    ) {
        self.period = period
        self.startDate = startDate
        self.endDate = endDate
        self.totalItems = totalItems
        self.sessionCount = sessionCount
        self.longestSessionItemCount = longestSessionItemCount
        self.topReactions = topReactions
        self.topSites = topSites
        self.topKinds = topKinds
        self.tasteRates = tasteRates
        self.notableSittings = notableSittings
        self.highlights = highlights
        self.markdown = markdown
    }
}

/// One forgotten high-signal item surfaced for the `Review -> Rediscover` queue.
public struct RediscoverEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { itemID.rawValue }
    public var itemID: ItemID
    public var ageDays: Int
    public var score: Double
    public var reason: String

    public init(itemID: ItemID, ageDays: Int, score: Double, reason: String) {
        self.itemID = itemID
        self.ageDays = ageDays
        self.score = score
        self.reason = reason
    }
}
