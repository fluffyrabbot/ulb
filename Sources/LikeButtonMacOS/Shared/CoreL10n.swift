// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

// The portable core names its values in English, for the command line and the records it
// writes. The windows show the names given here instead, from this module's own catalog.
// A name the core makes up as it goes (an error, a diagnostic) is shown as the core says it.

/// Counted things, a whole phrase for each, so that a language can inflect it.
enum LocalizedCount {
    static func items(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 item", bundle: .module)
            : String(localized: "\(count) items", bundle: .module)
    }

    /// What a receipt saved: its kind is written in the log in English.
    static func saved(_ count: Int, kind: String) -> String {
        switch kind {
        case "image":
            count == 1
                ? String(localized: "1 image", bundle: .module)
                : String(localized: "\(count) images", bundle: .module)
        case "file":
            count == 1
                ? String(localized: "1 file", bundle: .module)
                : String(localized: "\(count) files", bundle: .module)
        case "link":
            count == 1
                ? String(localized: "1 link", bundle: .module)
                : String(localized: "\(count) links", bundle: .module)
        case "text":
            count == 1
                ? String(localized: "1 text", bundle: .module, comment: "One saved piece of text")
                : String(localized: "\(count) texts", bundle: .module, comment: "Saved pieces of text")
        case "post":
            count == 1
                ? String(localized: "1 post", bundle: .module)
                : String(localized: "\(count) posts", bundle: .module)
        default: items(count)
        }
    }
}

extension ArchiveProfile {
    var localizedTitle: String {
        switch id {
        case "passive-archive": String(localized: "Passive Feed Archive", bundle: .module, comment: "Name of a starting setup")
        case "visual-library": String(localized: "Visual Reference Library", bundle: .module, comment: "Name of a starting setup")
        case "research-queue": String(localized: "Research & Reading Queue", bundle: .module, comment: "Name of a starting setup")
        case "developer-memory": String(localized: "Developer & AI Memory", bundle: .module, comment: "Name of a starting setup")
        case "expressive-scrapbook": String(localized: "Expressive Scrapbook", bundle: .module, comment: "Name of a starting setup")
        case "manual-vault": String(localized: "Strict Manual Vault", bundle: .module, comment: "Name of a starting setup")
        case "shopping-wishlists": String(localized: "Shopping & Wishlists", bundle: .module, comment: "Name of a starting setup")
        default: title
        }
    }

    var localizedSummary: String {
        switch id {
        case "passive-archive": String(localized: "Record likes, bookmarks, upvotes, stars, pins and saves across all seven sites in the background, with the desktop button hidden.", bundle: .module, comment: "What a starting setup is for")
        case "visual-library": String(localized: "Collect images and visual references from the desktop or browser into a compact square grid.", bundle: .module, comment: "What a starting setup is for")
        case "research-queue": String(localized: "Save passages, links and bookmarks with source page provenance for keyboard triage in Review mode.", bundle: .module, comment: "What a starting setup is for")
        case "developer-memory": String(localized: "Feed starred repositories, saved posts and copied snippets into Finder folders readable by local assistants over MCP.", bundle: .module, comment: "What a starting setup is for")
        case "expressive-scrapbook": String(localized: "Keep a visible emoji reaction bar for anything on your Mac and record social reactions across sites.", bundle: .module, comment: "What a starting setup is for")
        case "manual-vault": String(localized: "Do not record reactions given on sites or note clipboard origins; save only what you explicitly drop, copy or file.", bundle: .module, comment: "What a starting setup is for")
        case "shopping-wishlists": String(localized: "Save products, prices and gift ideas from any web store into visual folders grouped by site, with checkout pages excluded.", bundle: .module, comment: "What a starting setup is for")
        default: summary
        }
    }

    var localizedBehaviorSummary: String {
        switch id {
        case "passive-archive": String(localized: "Button hidden · Grid by session · Records reactions on all 7 sites", bundle: .module, comment: "What a starting setup changes")
        case "visual-library": String(localized: "Vertical button · Grid by site · Records saves on Pinterest, X and Bluesky", bundle: .module, comment: "What a starting setup changes")
        case "research-queue": String(localized: "Click saves clipboard · List · Records bookmarks, saves and stars", bundle: .module, comment: "What a starting setup changes")
        case "developer-memory": String(localized: "Button hidden · List · Records reactions on GitHub, X, Reddit and YouTube", bundle: .module, comment: "What a starting setup changes")
        case "expressive-scrapbook": String(localized: "Emoji button · Grid by day · Records reactions on 5 sites", bundle: .module, comment: "What a starting setup changes")
        case "manual-vault": String(localized: "Button visible · Grid by month · Site recording off", bundle: .module, comment: "What a starting setup changes")
        case "shopping-wishlists": String(localized: "Button visible · Grid by site · Records Pinterest saves", bundle: .module, comment: "What a starting setup changes")
        default: behaviorSummary
        }
    }
}

extension ReactionTemplate {
    var localizedTitle: String {
        switch id {
        case "standard": String(localized: "Standard", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "like-and-love": String(localized: "Like and Love", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "grades": String(localized: "Five Grades", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "for-and-against": String(localized: "For and Against", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "feelings": String(localized: "Feelings", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "purposes": String(localized: "Kept for Later", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "verdicts": String(localized: "Verdicts", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "topics": String(localized: "Topics", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "animals": String(localized: "Animals", bundle: .module, comment: "Name of a ready-made set of reactions")
        case "astrology": String(localized: "Astrology", bundle: .module, comment: "Name of a ready-made set of reactions")
        default: title
        }
    }
}

extension ReactionMeaning {
    var localizedTitle: String {
        switch self {
        case .approval: String(localized: "Approval", bundle: .module)
        case .disapproval: String(localized: "Disapproval", bundle: .module)
        case .feeling: String(localized: "Feelings", bundle: .module)
        case .purpose: String(localized: "Purposes", bundle: .module)
        case .verdict: String(localized: "Verdicts", bundle: .module)
        case .topic: String(localized: "Topics", bundle: .module)
        case .animal: String(localized: "Animals", bundle: .module)
        case .astrology: String(localized: "Astrology", bundle: .module)
        }
    }
}

extension ReactionTint {
    var localizedTitle: String {
        switch self {
        case .red: String(localized: "Red", bundle: .module, comment: "Color name")
        case .orange: String(localized: "Orange", bundle: .module, comment: "Color name")
        case .yellow: String(localized: "Yellow", bundle: .module, comment: "Color name")
        case .green: String(localized: "Green", bundle: .module, comment: "Color name")
        case .mint: String(localized: "Mint", bundle: .module, comment: "Color name")
        case .teal: String(localized: "Teal", bundle: .module, comment: "Color name")
        case .cyan: String(localized: "Cyan", bundle: .module, comment: "Color name")
        case .blue: String(localized: "Blue", bundle: .module, comment: "Color name")
        case .indigo: String(localized: "Indigo", bundle: .module, comment: "Color name")
        case .purple: String(localized: "Purple", bundle: .module, comment: "Color name")
        case .pink: String(localized: "Pink", bundle: .module, comment: "Color name")
        case .brown: String(localized: "Brown", bundle: .module, comment: "Color name")
        case .gray: String(localized: "Gray", bundle: .module, comment: "Color name")
        }
    }
}

extension SymbolStyle {
    var localizedTitle: String {
        switch self {
        case .emoji: String(localized: "Emoji", bundle: .module)
        case .icons: String(localized: "Icons", bundle: .module)
        }
    }
}

extension BucketWriteLayout {
    var localizedDisplayName: String {
        switch self {
        case .flat: String(localized: "Flat (Default)", bundle: .module, comment: "Folder layout for new saves")
        case .yearMonth: String(localized: "Year-Month (YYYY-MM/)", bundle: .module, comment: "Folder layout for new saves")
        case .bySite: String(localized: "By Site (Site/)", bundle: .module, comment: "Folder layout for new saves")
        }
    }

    var localizedShortLabel: String {
        switch self {
        case .flat: String(localized: "Flat", bundle: .module, comment: "Folder layout for new saves, short")
        case .yearMonth: String(localized: "YYYY-MM/", bundle: .module, comment: "Folder layout for new saves, short")
        case .bySite: String(localized: "Site/", bundle: .module, comment: "Folder layout for new saves, short")
        }
    }
}

extension BucketNamingPreset {
    var localizedDisplayName: String {
        switch self {
        case .standard: String(localized: "Standard (Date + Title)", bundle: .module, comment: "How newly saved files are named")
        case .dateAndSiteID: String(localized: "Date + Site + ID", bundle: .module, comment: "How newly saved files are named")
        case .preserveOriginalFileName: String(localized: "Preserve Original Filename", bundle: .module, comment: "How newly saved files are named")
        }
    }

    var localizedShortLabel: String {
        switch self {
        case .standard: String(localized: "Standard", bundle: .module, comment: "How newly saved files are named")
        case .dateAndSiteID: String(localized: "Date + Site + ID", bundle: .module, comment: "How newly saved files are named")
        case .preserveOriginalFileName: String(localized: "Original Filename", bundle: .module, comment: "How newly saved files are named")
        }
    }
}

extension ExternalReaction.Gesture {
    var localizedRecordTitle: String {
        switch self {
        case .like: String(localized: "Likes", bundle: .module, comment: "Reactions given with a site’s own controls")
        case .bookmark: String(localized: "Bookmarks", bundle: .module, comment: "Reactions given with a site’s own controls")
        case .upvote: String(localized: "Upvotes", bundle: .module, comment: "Reactions given with a site’s own controls")
        case .save: String(localized: "Saves", bundle: .module, comment: "Reactions given with a site’s own controls")
        case .star: String(localized: "Stars", bundle: .module, comment: "Reactions given with a site’s own controls")
        }
    }
}

extension ExternalReaction {
    var localizedRecordTitle: String {
        String(localized: "\(gesture.localizedRecordTitle) on \(site.name)", bundle: .module, comment: "Reactions given on a site, for example “Likes on X”")
    }
}

extension PreservationTier {
    var localizedTitle: String {
        switch self {
        case .localMediaAndText: String(localized: "Local Media + Text", bundle: .module, comment: "What is kept of an item recorded on a site")
        case .localImagesAndText: String(localized: "Local Images + Text", bundle: .module, comment: "What is kept of an item recorded on a site")
        case .localImage: String(localized: "Local Image", bundle: .module, comment: "What is kept of an item recorded on a site")
        case .linkOnly: String(localized: "Link Only", bundle: .module, comment: "What is kept of an item recorded on a site")
        }
    }
}

extension SitePreservationPolicy {
    var localizedSummary: String {
        switch site {
        case .x: String(localized: "Full-size images, best MP4 within 250 MB, and post text.", bundle: .module)
        case .bluesky: String(localized: "Full-size images and post text (videos fall back to post link).", bundle: .module)
        case .reddit: String(localized: "Post images (i.redd.it) and post text (Reddit video and external links save as links).", bundle: .module)
        case .pinterest: String(localized: "Pin image (or link fallback).", bundle: .module)
        case .youTube: String(localized: "Link with video title and address only (video file is not downloaded).", bundle: .module)
        case .gitHub: String(localized: "Link with repository title and description only (repository is not cloned).", bundle: .module)
        case .discord: String(localized: "Message transcript, local copies of attachments, or canonical message link.", bundle: .module)
        }
    }
}

extension EntityKind {
    var localizedTitle: String {
        switch self {
        case .url: String(localized: "URL", bundle: .module, comment: "Kind of thing found in an item’s text")
        case .githubRepo: String(localized: "GitHub Repo", bundle: .module, comment: "Kind of thing found in an item’s text")
        case .handle: String(localized: "Handle", bundle: .module, comment: "Kind of thing found in an item’s text")
        case .arxivID: String(localized: "arXiv", bundle: .module, comment: "Kind of thing found in an item’s text")
        case .isbn: String(localized: "ISBN", bundle: .module, comment: "Kind of thing found in an item’s text")
        case .doi: String(localized: "DOI", bundle: .module, comment: "Kind of thing found in an item’s text")
        case .programmingLanguage: String(localized: "Language", bundle: .module, comment: "Kind of thing found in an item’s text")
        }
    }
}

extension TranscriptCueSource {
    var localizedTitle: String {
        switch self {
        case .speech: String(localized: "Speech", bundle: .module, comment: "Where a line of a transcript comes from")
        case .keyframeOCR: String(localized: "On-screen text", bundle: .module, comment: "Where a line of a transcript comes from")
        case .youtubeCaption: String(localized: "Caption", bundle: .module, comment: "Where a line of a transcript comes from")
        case .youtubeChapter: String(localized: "Chapter", bundle: .module, comment: "Where a line of a transcript comes from")
        }
    }
}

extension AspectRatioCategory {
    var localizedTitle: String {
        switch self {
        case .portrait: String(localized: "Portrait", bundle: .module, comment: "Shape of an image")
        case .square: String(localized: "Square", bundle: .module, comment: "Shape of an image")
        case .landscape: String(localized: "Landscape", bundle: .module, comment: "Shape of an image")
        }
    }
}

extension StorageCustodyClass {
    var localizedTitle: String {
        switch self {
        case .canonicalDurable: String(localized: "Canonical & Durable", bundle: .module)
        case .durableConfiguration: String(localized: "Durable Local Configuration", bundle: .module)
        case .rebuildableDisposable: String(localized: "Rebuildable & Disposable", bundle: .module)
        }
    }
}

extension CaptureReceipt.ErrorCategory {
    var localizedSummary: String {
        switch self {
        case .storeMissing: String(localized: "Archive folder is unavailable.", bundle: .module)
        case .storeBeingMoved: String(localized: "Archive folder is being moved.", bundle: .module)
        case .permissionDenied: String(localized: "Folder permission denied.", bundle: .module)
        case .mediaUnavailable: String(localized: "Media could not be downloaded.", bundle: .module)
        case .notRecorded: String(localized: "Site recording is turned off.", bundle: .module)
        case .storageFull: String(localized: "Not enough disk space.", bundle: .module)
        case .ioError: String(localized: "Could not write to the archive folder.", bundle: .module)
        case .unknown: String(localized: "Capture could not be completed.", bundle: .module)
        }
    }
}

extension MarkdownExportMediaMode {
    var localizedTitle: String {
        switch self {
        case .none: String(localized: "Don't export media", bundle: .module)
        case .copy: String(localized: "Copy media files", bundle: .module)
        case .cloneOrCopy: String(localized: "Clone media (APFS, copy fallback)", bundle: .module)
        }
    }
}

extension ArchiveImportFormat {
    var localizedTitle: String {
        switch self {
        case .bookmarksHTML: String(localized: "Browser Bookmarks (HTML)", bundle: .module, comment: "File format of an archive to import")
        case .xLikesJS: String(localized: "X Likes Archive (like.js)", bundle: .module, comment: "File format of an archive to import")
        case .githubStarsJSON: String(localized: "GitHub Stars (JSON)", bundle: .module, comment: "File format of an archive to import")
        case .blueskyLikesJSON: String(localized: "Bluesky Likes (JSON)", bundle: .module, comment: "File format of an archive to import")
        case .discordArchiveJSON: String(localized: "Discord Channel Export (JSON/CSV)", bundle: .module, comment: "File format of an archive to import")
        }
    }
}

extension BacklogBackfillSource {
    var localizedTitle: String {
        switch self {
        case .githubStars: String(localized: "GitHub Stars", bundle: .module)
        case .blueskyLikes: String(localized: "Bluesky Likes", bundle: .module)
        }
    }

    var localizedIdentifierLabel: String {
        switch self {
        case .githubStars: String(localized: "GitHub username", bundle: .module)
        case .blueskyLikes: String(localized: "Bluesky handle or DID", bundle: .module)
        }
    }

    var localizedTokenLabel: String {
        switch self {
        case .githubStars: String(localized: "Personal access token (optional)", bundle: .module)
        case .blueskyLikes: String(localized: "Bearer access token (optional)", bundle: .module)
        }
    }
}

extension BacklogBackfillSource {
    /// An example address is the same in every language; words in one are not.
    var localizedIdentifierPlaceholder: String {
        switch self {
        case .githubStars: String(localized: "octocat (optional when token is saved)", bundle: .module, comment: "Example GitHub username, then a note; keep “octocat”")
        case .blueskyLikes: identifierPlaceholder
        }
    }
}

extension DoctorSeverity {
    var localizedTitle: String {
        switch self {
        case .ok: String(localized: "OK", bundle: .module, comment: "Result of an archive health check")
        case .warning: String(localized: "Warning", bundle: .module, comment: "Result of an archive health check")
        case .error: String(localized: "Error", bundle: .module, comment: "Result of an archive health check")
        }
    }
}

extension ColorSwatch.FilterPreset {
    var localizedName: String {
        switch name {
        case "Red": String(localized: "Red", bundle: .module, comment: "Color name")
        case "Orange": String(localized: "Orange", bundle: .module, comment: "Color name")
        case "Yellow": String(localized: "Yellow", bundle: .module, comment: "Color name")
        case "Green": String(localized: "Green", bundle: .module, comment: "Color name")
        case "Teal": String(localized: "Teal", bundle: .module, comment: "Color name")
        case "Blue": String(localized: "Blue", bundle: .module, comment: "Color name")
        case "Purple": String(localized: "Purple", bundle: .module, comment: "Color name")
        case "Pink": String(localized: "Pink", bundle: .module, comment: "Color name")
        case "Light": String(localized: "Light", bundle: .module, comment: "Color name")
        case "Dark": String(localized: "Dark", bundle: .module, comment: "Color name")
        default: name
        }
    }
}

extension SavedSmartSearch {
    var localizedTemplateName: String {
        switch name {
        case "Saved This Week": String(localized: "Saved This Week", bundle: .module, comment: "Name of a ready-made smart search")
        case "Images with Text": String(localized: "Images with Text", bundle: .module, comment: "Name of a ready-made smart search")
        case "Readable Links": String(localized: "Readable Links", bundle: .module, comment: "Name of a ready-made smart search")
        case "Offline Snapshots": String(localized: "Offline Snapshots", bundle: .module, comment: "Name of a ready-made smart search")
        case "Products Under $100": String(localized: "Products Under $100", bundle: .module, comment: "Name of a ready-made smart search")
        case "Starred GitHub Repos": String(localized: "Starred GitHub Repos", bundle: .module, comment: "Name of a ready-made smart search")
        default: name
        }
    }
}
