// SPDX-License-Identifier: MIT

import Foundation

/// How durably an external-reaction gesture archives what the person reacted to.
public enum PreservationTier: String, Codable, Sendable, Equatable {
    /// Archives images, video within size caps, and post or message text locally.
    case localMediaAndText = "local-media-and-text"
    /// Archives images and post text locally; video or external embeds fall back to links.
    case localImagesAndText = "local-images-and-text"
    /// Archives the primary image locally, falling back to a link when unavailable.
    case localImage = "local-image"
    /// Saves a link file (`.webloc` or `.url`) with title and metadata; remote video or repositories are not downloaded.
    case linkOnly = "link-only"

    /// Concise human-readable badge title shared by Settings, CLI `inspect`, and activity views.
    public var title: String {
        switch self {
        case .localMediaAndText: "Local Media + Text"
        case .localImagesAndText: "Local Images + Text"
        case .localImage: "Local Image"
        case .linkOnly: "Link Only"
        }
    }
}

/// Unified, single-source preservation contract executed by the host dispatcher and surfaced in
/// Settings, CLI inspection, and the browser extension popup.
public struct SitePreservationPolicy: Sendable, Equatable {
    public static let defaultMaximumImageBytes = 50 * 1024 * 1024
    public static let defaultMaximumVideoBytes = 250 * 1024 * 1024

    public let site: ExternalReaction.Site
    public let tier: PreservationTier
    /// Whether post/message text is saved alongside downloaded media (and as fallback when no media succeeds).
    public let keepsWordsAlongsideMedia: Bool
    /// Maximum media attachments archived per post or message.
    public let maximumMediaCount: Int
    /// Maximum byte size for each archived image, or 0 when the site downloads no images.
    public let maximumImageBytes: Int
    /// Maximum byte size for each archived video, or 0 when the site downloads no videos.
    public let maximumVideoBytes: Int
    public let mediaRules: [ExternalSiteDescriptor.MediaRule]
    public let summary: String

    private static let bySite: [ExternalReaction.Site: SitePreservationPolicy] = Dictionary(
        uniqueKeysWithValues: ExternalReaction.Site.allCases.map { site in
            let descriptor = ExternalSiteDescriptor.descriptor(for: site)
            let hasImages = descriptor.mediaRules.contains { $0.media == .image }
            let hasVideos = descriptor.mediaRules.contains { $0.media == .video }
            let tier: PreservationTier
            if hasImages && hasVideos && descriptor.keepsWords {
                tier = .localMediaAndText
            } else if hasImages && descriptor.keepsWords {
                tier = .localImagesAndText
            } else if hasImages {
                tier = .localImage
            } else {
                tier = .linkOnly
            }
            let summary: String = switch site {
            case .x:
                "Full-size images, best MP4 within 250 MB, and post text."
            case .bluesky:
                "Full-size images and post text (videos fall back to post link)."
            case .reddit:
                "Post images (i.redd.it) and post text (Reddit video and external links save as links)."
            case .pinterest:
                "Pin image (or link fallback)."
            case .youTube:
                "Link with video title and address only (video file is not downloaded)."
            case .gitHub:
                "Link with repository title and description only (repository is not cloned)."
            case .discord:
                "Message transcript, local copies of attachments, or canonical message link."
            }
            let maximumMediaCount: Int = switch site {
            case .pinterest: 1
            case .youTube, .gitHub: 0
            case .x, .bluesky, .reddit, .discord: ExternalReaction.maximumCopyCount
            }
            return (site, SitePreservationPolicy(
                site: site,
                tier: tier,
                keepsWordsAlongsideMedia: descriptor.keepsWords,
                maximumMediaCount: maximumMediaCount,
                maximumImageBytes: hasImages ? defaultMaximumImageBytes : 0,
                maximumVideoBytes: hasVideos ? defaultMaximumVideoBytes : 0,
                mediaRules: descriptor.mediaRules,
                summary: summary
            ))
        }
    )

    public static let all: [SitePreservationPolicy] = ExternalReaction.Site.allCases.map { bySite[$0]! }

    public static func policy(for site: ExternalReaction.Site) -> SitePreservationPolicy {
        bySite[site]!
    }

    public static func policy(for external: ExternalReaction) -> SitePreservationPolicy {
        bySite[external.site]!
    }
}
