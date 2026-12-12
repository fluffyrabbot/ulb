// SPDX-License-Identifier: MIT

import Foundation

/// What a click on a reaction of the floating button does.
public enum ButtonClickBehavior: String, Codable, CaseIterable, Hashable, Sendable {
    case openHistory = "open-history"
    case saveClipboard = "save-clipboard"
}

/// How the history lays its items out.
public enum HistoryLayout: String, Codable, CaseIterable, Hashable, Sendable {
    case grid, list
}

/// What the history gathers its items by.
public enum HistoryGrouping: String, Codable, CaseIterable, Hashable, Sendable {
    case session, day, week, month, site, application
}

/// How densely the history grid draws its thumbnails.
public enum HistoryDensityPreference: String, Codable, CaseIterable, Hashable, Sendable {
    case compact, standard
}

/// Which follow-up guidance Getting Started emphasizes after a starting setup is chosen.
public enum OnboardingEmphasis: String, Codable, CaseIterable, Hashable, Sendable {
    case browserAndImport
    case visualCapture
    case clipboardAndReview
    case modelContextServer
    case reactionsAndCard
    case shoppingWishlists
    case manualFolders
}

/// A one-click starting configuration matching an archival workflow and recall style.
///
/// Applying a profile updates existing preferences and settings once without locking
/// the user into a sticky mode; every setting can be changed individually afterwards.
public struct ArchiveProfile: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    public let behaviorSummary: String
    public let reactionSet: ReactionSet
    public let symbolStyle: SymbolStyle
    public let showsFloatingButton: Bool
    public let buttonOrientation: Orientation
    public let clickBehavior: ButtonClickBehavior
    public let recordingChoice: RecordingChoice
    public let captureBar: CaptureBarConfiguration
    public let notesClipboardOrigin: Bool
    public let historyLayout: HistoryLayout
    public let historyGrouping: HistoryGrouping
    public let historyDensity: HistoryDensityPreference
    public let onboardingEmphasis: OnboardingEmphasis

    public init(
        id: String,
        title: String,
        summary: String,
        behaviorSummary: String,
        reactionSet: ReactionSet,
        symbolStyle: SymbolStyle,
        showsFloatingButton: Bool,
        buttonOrientation: Orientation,
        clickBehavior: ButtonClickBehavior,
        recordingChoice: RecordingChoice,
        captureBar: CaptureBarConfiguration = .default,
        notesClipboardOrigin: Bool,
        historyLayout: HistoryLayout,
        historyGrouping: HistoryGrouping,
        historyDensity: HistoryDensityPreference,
        onboardingEmphasis: OnboardingEmphasis
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.behaviorSummary = behaviorSummary
        self.reactionSet = reactionSet
        self.symbolStyle = symbolStyle
        self.showsFloatingButton = showsFloatingButton
        self.buttonOrientation = buttonOrientation
        self.clickBehavior = clickBehavior
        self.recordingChoice = recordingChoice
        self.captureBar = captureBar
        self.notesClipboardOrigin = notesClipboardOrigin
        self.historyLayout = historyLayout
        self.historyGrouping = historyGrouping
        self.historyDensity = historyDensity
        self.onboardingEmphasis = onboardingEmphasis
    }

    /// Ordered unique sites recorded under this profile, or empty when site recording is off.
    public var recordedSites: [ExternalReaction.Site] {
        guard recordingChoice.isRecording else { return [] }
        var seen: Set<ExternalReaction.Site> = []
        var sites: [ExternalReaction.Site] = []
        for external in recordingChoice.recorded where seen.insert(external.site).inserted {
            sites.append(external.site)
        }
        return sites
    }

    /// All curated one-click starting profiles, in display order.
    public static let all: [ArchiveProfile] = [
        ArchiveProfile(
            id: "passive-archive",
            title: "Passive Feed Archive",
            summary: "Record likes, bookmarks, upvotes, stars, pins and saves across all seven sites in the background, with the desktop button hidden.",
            behaviorSummary: "Button hidden · Grid by session · Records reactions on all 7 sites",
            reactionSet: ReactionSet(entries: [.like, .love]),
            symbolStyle: .icons,
            showsFloatingButton: false,
            buttonOrientation: .horizontal,
            clickBehavior: .openHistory,
            recordingChoice: .everything,
            notesClipboardOrigin: false,
            historyLayout: .grid,
            historyGrouping: .session,
            historyDensity: .standard,
            onboardingEmphasis: .browserAndImport
        ),
        ArchiveProfile(
            id: "visual-library",
            title: "Visual Reference Library",
            summary: "Collect images and visual references from the desktop or browser into a compact square grid.",
            behaviorSummary: "Vertical button · Grid by site · Records saves on Pinterest, X and Bluesky",
            reactionSet: ReactionSet(entries: [.inspiration, .reference, .art, .favorite, .treasure]),
            symbolStyle: .icons,
            showsFloatingButton: true,
            buttonOrientation: .vertical,
            clickBehavior: .openHistory,
            recordingChoice: .recording(only: [.saveOnPinterest, .bookmarkOnX, .saveOnBluesky]),
            captureBar: CaptureBarConfiguration(siteScope: .allSites, availability: .contentOnly, orientation: .vertical),
            notesClipboardOrigin: false,
            historyLayout: .grid,
            historyGrouping: .site,
            historyDensity: .compact,
            onboardingEmphasis: .visualCapture
        ),
        ArchiveProfile(
            id: "research-queue",
            title: "Research & Reading Queue",
            summary: "Save passages, links and bookmarks with source page provenance for keyboard triage in Review mode.",
            behaviorSummary: "Click saves clipboard · List · Records bookmarks, saves and stars",
            reactionSet: ReactionSet(entries: [.readLater, .watchLater, .reference, .inspiration, .toDo, .toBuy]),
            symbolStyle: .icons,
            showsFloatingButton: true,
            buttonOrientation: .horizontal,
            clickBehavior: .saveClipboard,
            recordingChoice: .recording(only: [.bookmarkOnX, .saveOnBluesky, .saveOnReddit, .starOnGitHub]),
            notesClipboardOrigin: true,
            historyLayout: .list,
            historyGrouping: .day,
            historyDensity: .standard,
            onboardingEmphasis: .clipboardAndReview
        ),
        ArchiveProfile(
            id: "developer-memory",
            title: "Developer & AI Memory",
            summary: "Feed starred repositories, saved posts and copied snippets into Finder folders readable by local assistants over MCP.",
            behaviorSummary: "Button hidden · List · Records reactions on GitHub, X, Reddit and YouTube",
            reactionSet: ReactionSet(entries: [.code, .reference, .readLater, .receipts]),
            symbolStyle: .icons,
            showsFloatingButton: false,
            buttonOrientation: .horizontal,
            clickBehavior: .openHistory,
            recordingChoice: .recording(only: [.starOnGitHub, .bookmarkOnX, .saveOnReddit, .likeOnYouTube]),
            notesClipboardOrigin: true,
            historyLayout: .list,
            historyGrouping: .day,
            historyDensity: .standard,
            onboardingEmphasis: .modelContextServer
        ),
        ArchiveProfile(
            id: "expressive-scrapbook",
            title: "Expressive Scrapbook",
            summary: "Keep a visible emoji reaction bar for anything on your Mac and record social reactions across sites.",
            behaviorSummary: "Emoji button · Grid by day · Records reactions on 5 sites",
            reactionSet: ReactionSet.standard,
            symbolStyle: .emoji,
            showsFloatingButton: true,
            buttonOrientation: .horizontal,
            clickBehavior: .openHistory,
            recordingChoice: .recording(only: [
                .likeOnX, .bookmarkOnX, .likeOnYouTube, .upvoteOnReddit, .saveOnReddit,
                .likeOnBluesky, .saveOnBluesky, .saveOnPinterest,
            ]),
            notesClipboardOrigin: false,
            historyLayout: .grid,
            historyGrouping: .day,
            historyDensity: .standard,
            onboardingEmphasis: .reactionsAndCard
        ),
        ArchiveProfile(
            id: "manual-vault",
            title: "Strict Manual Vault",
            summary: "Do not record reactions given on sites or note clipboard origins; save only what you explicitly drop, copy or file.",
            behaviorSummary: "Button visible · Grid by month · Site recording off",
            reactionSet: ReactionSet(entries: [.reference, .readLater, .inspiration, .art, .books, .code]),
            symbolStyle: .icons,
            showsFloatingButton: true,
            buttonOrientation: .horizontal,
            clickBehavior: .openHistory,
            recordingChoice: RecordingChoice(isRecording: false, excludedIdentifiers: [], countsPostsSeen: false),
            notesClipboardOrigin: false,
            historyLayout: .grid,
            historyGrouping: .month,
            historyDensity: .standard,
            onboardingEmphasis: .manualFolders
        ),
        ArchiveProfile(
            id: "shopping-wishlists",
            title: "Shopping & Wishlists",
            summary: "Save products, prices and gift ideas from any web store into visual folders grouped by site, with checkout pages excluded.",
            behaviorSummary: "Button visible · Grid by site · Records Pinterest saves",
            reactionSet: ReactionSet(entries: [.toBuy, .giftIdeas, .inspiration, .home, .receipts]),
            symbolStyle: .icons,
            showsFloatingButton: true,
            buttonOrientation: .horizontal,
            clickBehavior: .openHistory,
            recordingChoice: .recording(only: [.saveOnPinterest]),
            captureBar: CaptureBarConfiguration(siteScope: .allSites, availability: .contentOnly, orientation: .horizontal),
            notesClipboardOrigin: true,
            historyLayout: .grid,
            historyGrouping: .site,
            historyDensity: .standard,
            onboardingEmphasis: .shoppingWishlists
        ),
    ]

    // MARK: - URL & Fragment Codec

    /// Prefix after `#` in a web page URL that identifies a starting profile.
    public static let addressFragmentPrefix = "profile="
    /// Host in a `universal-like-button://profile/<id>` application link.
    static let applicationAddressHost = "profile"

    /// Application link that offers this profile in Getting Started.
    public var applicationAddress: String {
        "\(ReactionSet.applicationScheme)://\(Self.applicationAddressHost)/\(id)"
    }

    /// Page URL pointing to this profile via `#profile=<id>`.
    public func address(onPageAt page: URL) -> URL {
        guard var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page }
        components.fragment = Self.addressFragmentPrefix + id
        return components.url ?? page
    }

    /// Finds a curated profile by identifier, trimming surrounding whitespace case-insensitively.
    public static func profile(identifiedBy id: String) -> ArchiveProfile? {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return all.first { $0.id == normalized }
    }

    /// Parses a `universal-like-button://profile/<id>` deep link strictly without extra path segments.
    public static func profile(fromApplicationAddress url: URL) -> ArchiveProfile? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == ReactionSet.applicationScheme,
              components.host?.lowercased() == Self.applicationAddressHost,
              components.path.hasPrefix("/")
        else { return nil }
        let identifier = String(components.path.dropFirst())
        guard !identifier.contains("/") else { return nil }
        return profile(identifiedBy: identifier)
    }

    /// Parses a `#profile=<id>` fragment from a web page URL.
    public static func profile(fromAddress url: URL) -> ArchiveProfile? {
        guard let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment,
              fragment.hasPrefix(Self.addressFragmentPrefix)
        else { return nil }
        let identifier = String(fragment.dropFirst(Self.addressFragmentPrefix.count))
        return profile(identifiedBy: identifier)
    }

    /// Parses a bare profile identifier, `#profile=<id>` page URL, or application deep link.
    public static func profile(fromText text: String) -> ArchiveProfile? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048 else { return nil }
        if let direct = profile(identifiedBy: trimmed) {
            return direct
        }
        if let url = URL(string: trimmed) {
            return profile(fromApplicationAddress: url) ?? profile(fromAddress: url)
        }
        return nil
    }

    /// Returns the first offered profile among URLs opened with the application.
    public static func profileOffered(by urls: [URL]) -> ArchiveProfile? {
        urls.lazy.compactMap(profile(fromApplicationAddress:)).first
    }
}
