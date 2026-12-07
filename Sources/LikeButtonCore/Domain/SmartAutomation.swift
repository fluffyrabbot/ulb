// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Deterministic Filing Rules

/// Action performed by a deterministic filing rule when an item matches its condition.
public enum FilingRuleAction: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case move
    case copy
    case tagOnly = "tag_only"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .move: "Move to Reaction"
        case .copy: "Cross-Copy to Reaction"
        case .tagOnly: "Apply Finder Tags Only"
        }
    }
}

/// Deterministic conjunction of criteria evaluated locally against an item, its enrichment text,
/// product metadata, and derived entities. Every non-nil / enabled predicate must match.
public struct FilingRuleCondition: Codable, Sendable, Equatable, Hashable {
    public var sourceReactionID: ReactionID?
    public var siteContains: String?
    public var urlContains: String?
    public var textContains: String?
    public var kind: ItemKind?
    public var productsOnly: Bool
    public var minimumProductPrice: Double?
    public var maximumProductPrice: Double?
    public var entityKind: EntityKind?
    public var entityValue: String?

    public init(
        sourceReactionID: ReactionID? = nil,
        siteContains: String? = nil,
        urlContains: String? = nil,
        textContains: String? = nil,
        kind: ItemKind? = nil,
        productsOnly: Bool = false,
        minimumProductPrice: Double? = nil,
        maximumProductPrice: Double? = nil,
        entityKind: EntityKind? = nil,
        entityValue: String? = nil
    ) {
        self.sourceReactionID = sourceReactionID
        self.siteContains = Self.cleaned(siteContains)
        self.urlContains = Self.cleaned(urlContains)
        self.textContains = Self.cleaned(textContains)
        self.kind = kind
        self.productsOnly = productsOnly
        self.minimumProductPrice = minimumProductPrice
        self.maximumProductPrice = maximumProductPrice
        self.entityKind = entityKind
        self.entityValue = Self.cleaned(entityValue)
    }

    /// True when at least one concrete matching criterion is specified (prevents accidental match-all rules).
    public var hasCriteria: Bool {
        sourceReactionID != nil
            || siteContains != nil
            || urlContains != nil
            || textContains != nil
            || kind != nil
            || productsOnly
            || minimumProductPrice != nil
            || maximumProductPrice != nil
            || entityKind != nil
            || entityValue != nil
    }

    private static func cleaned(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// User-authored local deterministic filing rule stored durably in Application Support
/// (never inside Finder store folders).
public struct FilingRule: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var condition: FilingRuleCondition
    public var action: FilingRuleAction
    public var targetReactionID: ReactionID?
    public var finderTags: [String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        condition: FilingRuleCondition,
        action: FilingRuleAction,
        targetReactionID: ReactionID? = nil,
        finderTags: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isEnabled = isEnabled
        self.condition = condition
        self.action = action
        self.targetReactionID = action == .tagOnly ? nil : targetReactionID
        self.finderTags = Self.normalizedTags(finderTags)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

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

/// One planned deterministic action produced during a mandatory dry-run preview.
public struct FilingRulePlannedAction: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(itemID.rawValue)|\(action.rawValue)|\(targetReactionID?.rawValue ?? "")|\(ruleID.uuidString)" }
    public var ruleID: UUID
    public var ruleName: String
    public var itemID: ItemID
    public var itemTitle: String
    public var sourceReactionID: ReactionID
    public var targetReactionID: ReactionID?
    public var action: FilingRuleAction
    public var finderTags: [String]

    public init(
        ruleID: UUID,
        ruleName: String,
        itemID: ItemID,
        itemTitle: String,
        sourceReactionID: ReactionID,
        targetReactionID: ReactionID? = nil,
        action: FilingRuleAction,
        finderTags: [String] = []
    ) {
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.itemID = itemID
        self.itemTitle = itemTitle
        self.sourceReactionID = sourceReactionID
        self.targetReactionID = targetReactionID
        self.action = action
        self.finderTags = finderTags
    }
}

/// Explicit dry-run preview that must be inspected before applying deterministic filing rules.
public struct FilingRulePreview: Codable, Sendable, Equatable {
    public var previewID: UUID
    public var generatedAt: Date
    public var storePath: String
    public var isUbiquitousStore: Bool
    /// Explicit disclosure of APFS zero-byte cloning on local volumes vs. full copies on iCloud Drive.
    public var storageCopyNotice: String
    public var actions: [FilingRulePlannedAction]
    public var skippedAlreadyFiledCount: Int
    public var skippedDatalessCount: Int
    public var skippedMissingTargetReactionCount: Int

    public static let empty = FilingRulePreview(
        storePath: "",
        isUbiquitousStore: false,
        storageCopyNotice: "",
        actions: []
    )

    public init(
        previewID: UUID = UUID(),
        generatedAt: Date = Date(),
        storePath: String,
        isUbiquitousStore: Bool,
        storageCopyNotice: String,
        actions: [FilingRulePlannedAction],
        skippedAlreadyFiledCount: Int = 0,
        skippedDatalessCount: Int = 0,
        skippedMissingTargetReactionCount: Int = 0
    ) {
        self.previewID = previewID
        self.generatedAt = generatedAt
        self.storePath = storePath
        self.isUbiquitousStore = isUbiquitousStore
        self.storageCopyNotice = storageCopyNotice
        self.actions = actions
        self.skippedAlreadyFiledCount = skippedAlreadyFiledCount
        self.skippedDatalessCount = skippedDatalessCount
        self.skippedMissingTargetReactionCount = skippedMissingTargetReactionCount
    }

    public var moveCount: Int { actions.filter { $0.action == .move }.count }
    public var copyCount: Int { actions.filter { $0.action == .copy }.count }
    public var tagOnlyCount: Int { actions.filter { $0.action == .tagOnly }.count }
}

/// One reversible step recorded inside a durable filing-rule undo journal batch.
public struct FilingRuleJournalAction: Codable, Sendable, Equatable {
    public var ruleID: UUID
    public var ruleName: String
    public var action: FilingRuleAction
    public var originalItemID: ItemID
    public var originalReactionID: ReactionID
    public var resultingItemID: ItemID
    public var resultingReactionID: ReactionID
    /// Exact Finder tags present on `originalItemID` before tagging, when Finder tags were modified.
    public var previousFinderTags: [String]?
    public var appliedFinderTags: [String]

    public init(
        ruleID: UUID,
        ruleName: String,
        action: FilingRuleAction,
        originalItemID: ItemID,
        originalReactionID: ReactionID,
        resultingItemID: ItemID,
        resultingReactionID: ReactionID,
        previousFinderTags: [String]? = nil,
        appliedFinderTags: [String] = []
    ) {
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.action = action
        self.originalItemID = originalItemID
        self.originalReactionID = originalReactionID
        self.resultingItemID = resultingItemID
        self.resultingReactionID = resultingReactionID
        self.previousFinderTags = previousFinderTags
        self.appliedFinderTags = appliedFinderTags
    }
}

/// Durable undoable batch recorded in Application Support whenever filing rules are applied.
public struct FilingRuleJournalEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var appliedAt: Date
    public var undoneAt: Date?
    public var storePath: String
    public var ruleNames: [String]
    public var actions: [FilingRuleJournalAction]

    public init(
        id: UUID = UUID(),
        appliedAt: Date = Date(),
        undoneAt: Date? = nil,
        storePath: String,
        ruleNames: [String],
        actions: [FilingRuleJournalAction]
    ) {
        self.id = id
        self.appliedAt = appliedAt
        self.undoneAt = undoneAt
        self.storePath = storePath
        self.ruleNames = ruleNames
        self.actions = actions
    }

    public var isUndone: Bool { undoneAt != nil }
}

/// Result summary returned after executing a previewed filing-rule batch.
public struct FilingRuleExecutionReport: Codable, Sendable, Equatable {
    public var journalEntryID: UUID?
    public var movedCount: Int
    public var copiedCount: Int
    public var taggedCount: Int
    public var skippedCount: Int
    public var failedCount: Int

    public init(
        journalEntryID: UUID? = nil,
        movedCount: Int = 0,
        copiedCount: Int = 0,
        taggedCount: Int = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0
    ) {
        self.journalEntryID = journalEntryID
        self.movedCount = movedCount
        self.copiedCount = copiedCount
        self.taggedCount = taggedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
    }

    public var totalAppliedCount: Int { movedCount + copiedCount + taggedCount }
}

/// Result summary returned after rolling back a recorded filing-rule journal batch.
public struct FilingRuleUndoReport: Codable, Sendable, Equatable {
    public var journalEntryID: UUID
    public var movedBackCount: Int
    public var removedCopiesCount: Int
    public var restoredTagsCount: Int
    public var skippedCount: Int
    public var failedCount: Int

    public init(
        journalEntryID: UUID,
        movedBackCount: Int = 0,
        removedCopiesCount: Int = 0,
        restoredTagsCount: Int = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0
    ) {
        self.journalEntryID = journalEntryID
        self.movedBackCount = movedBackCount
        self.removedCopiesCount = removedCopiesCount
        self.restoredTagsCount = restoredTagsCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
    }

    public var totalRevertedCount: Int { movedBackCount + removedCopiesCount + restoredTagsCount }
}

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
