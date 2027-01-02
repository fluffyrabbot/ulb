// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Host state carried on every `BrowserReply`, keeping browser switches and caches in sync.
package struct HostState: Codable, Sendable, Equatable {
    /// Metadata digest of the current button reactions and symbol style. Present on
    /// store-reading replies (`list-reactions`, `save`, `record-external-reaction`,
    /// `withdraw-external-reaction`) and omitted on non-store replies.
    package var revision: String?
    /// The identifiers of the external reactions the application records, in order:
    /// those whose own switch is on, while the one over all is.
    package var recordedExternalReactions: [String]
    /// Whether the application records external reactions at all.
    package var recordsExternalReactions: Bool
    /// The identifiers of the external reactions whose own switch is on, in order.
    package var includedExternalReactions: [String]
    /// Whether the application counts posts seen on sites.
    package var countsPostsSeen: Bool
    /// Unified pointer capture bar configuration shared between desktop and browser.
    package var captureBar: CaptureBarConfiguration
    /// Whether the application notes where the clipboard came from: never where it
    /// does not perform `note-copy`.
    package var notesClipboardOrigin: Bool
    /// Trigger emoji watched on Discord Web when `discord-save` is enabled (NFC-normalized).
    package var discordSaveEmoji: String
    /// Whether Discord Direct Messages (`discord.com/channels/@me/...`) are included in
    /// automatic trigger-emoji watching and clipboard-origin attribution (default `false`).
    package var discordIncludeDirectMessages: Bool
    /// The actions the application performs now (see `BrowserRequest.Action`), so the
    /// extension offers only what it can do: noting the clipboard's origin only where
    /// the platform allows it, and listing Scroll Rescue's keys only where Pro is on.
    package var actions: [String]
    /// The sites, among those with a reaction recorded, whose checks have not found a
    /// control the record can use (see `SiteCheckRecord`). Present on replies to
    /// `list-reactions` and `note-site-check`, and omitted on others.
    package var sitesNotFound: [SiteNotFound]?
    /// Per-site preservation durability tier raw values (derived from `SitePreservationPolicy`,
    /// never containing host filesystem paths). Present on `list-reactions` replies.
    package var sitePreservationTiers: [String: String]?

    /// A site whose checks have not found a control the record can use.
    package struct SiteNotFound: Codable, Sendable, Equatable {
        /// The site's identifier (see `ExternalReaction.Site`).
        package var site: String
        /// The first day that counted against the site, as `yyyy-mm-dd`.
        package var since: String
        /// Whether posts were found on the site's pages, only no control in them.
        package var postsFound: Bool

        package init(_ notFound: LikeButtonCore.SiteNotFound) {
            site = notFound.site.rawValue
            since = notFound.evidence.since.description
            postsFound = notFound.evidence.postsFound
        }
    }

    package init(
        revision: String? = nil,
        recordedExternalReactions: [String] = [],
        recordsExternalReactions: Bool = true,
        includedExternalReactions: [String] = [],
        countsPostsSeen: Bool = false,
        captureBar: CaptureBarConfiguration = .default,
        notesClipboardOrigin: Bool = false,
        discordSaveEmoji: String = HostSettings.defaultDiscordSaveEmoji,
        discordIncludeDirectMessages: Bool = false,
        actions: [String] = BrowserRequest.Action.allCases.map(\.rawValue),
        sitesNotFound: [SiteNotFound]? = nil,
        sitePreservationTiers: [String: String]? = nil
    ) {
        self.revision = revision
        self.recordedExternalReactions = recordedExternalReactions
        self.recordsExternalReactions = recordsExternalReactions
        self.includedExternalReactions = includedExternalReactions
        self.countsPostsSeen = countsPostsSeen
        self.captureBar = captureBar
        self.notesClipboardOrigin = notesClipboardOrigin
        self.discordSaveEmoji = discordSaveEmoji
        self.discordIncludeDirectMessages = discordIncludeDirectMessages
        self.actions = actions
        self.sitesNotFound = sitesNotFound
        self.sitePreservationTiers = sitePreservationTiers
    }
}

/// A reaction as a browser shows it.
package struct BrowserReaction: Codable, Sendable, Equatable {
    package var id: String
    package var title: String
    /// The reaction's emoji, or a dot when it has none. Earlier extensions drew this.
    package var symbol: String
    /// What a menu that shows text alone says for the reaction: its emoji and title when
    /// reactions are drawn as emoji, else its title.
    package var menuTitle: String
    /// What to draw in place of `symbol`, as a `data:` address: the reaction's icon as
    /// SVG, or its picture as PNG. Nil when its emoji is what is drawn.
    package var picture: String?

    package init(id: String, title: String, symbol: String, menuTitle: String, picture: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.menuTitle = menuTitle
        self.picture = picture
    }
}

/// Additive structured summary of what a capture or external-reaction request actually saved,
/// queued for background retry, or failed to download, so browser extensions never mask partial
/// media loss behind a generic "Saved" confirmation.
package struct CaptureOutcomeSummary: Codable, Sendable, Equatable {
    /// One of `"saved"`, `"partialFailure"`, `"queuedMedia"`, `"linkFallback"`, `"duplicateSkipped"`, `"superseded"`.
    package var outcome: String
    package var savedCount: Int
    package var queuedMediaCount: Int
    package var failedMediaCount: Int

    package init(
        outcome: String,
        savedCount: Int,
        queuedMediaCount: Int = 0,
        failedMediaCount: Int = 0
    ) {
        self.outcome = outcome
        self.savedCount = savedCount
        self.queuedMediaCount = queuedMediaCount
        self.failedMediaCount = failedMediaCount
    }
}

/// The application's answer to a browser request.
package struct BrowserReply: Codable, Sendable, Equatable {
    package var ok: Bool
    /// Echoed correlation identifier when the browser request carried a valid `requestId`.
    package var requestId: String?
    /// The reactions to offer, in answer to `list-reactions` when the revision changed.
    package var reactions: [BrowserReaction]?
    /// What was stored, in answer to `save`: `image`, `file` (a video), `link` or `text`.
    /// In answer to `record-external-reaction` it is what the record kept, in the same
    /// words, or absent when the record already held what the reaction was given to.
    package var saved: String?
    /// Structured summary of saved, queued, and failed attachments for honest UI feedback.
    package var captureSummary: CaptureOutcomeSummary?
    /// How many items were moved to the Trash, in answer to `withdraw-external-reaction`.
    package var removed: Int?
    /// Already-archived canonical subject keys, in answer to `list-external-keys`.
    package var keys: [String]?
    /// Exclusive continuation cursor when additional pages remain for `list-external-keys`.
    package var nextCursor: String?
    package var error: String?
    /// True when the refusal is transient (e.g. host busy, store moving, or volume offline)
    /// so queued browser replays retain the request instead of discarding it permanently.
    package var retryable: Bool?
    /// Current host revision and setting flags.
    package var state: HostState?

    package init(
        ok: Bool,
        requestId: String? = nil,
        reactions: [BrowserReaction]? = nil,
        saved: String? = nil,
        captureSummary: CaptureOutcomeSummary? = nil,
        removed: Int? = nil,
        keys: [String]? = nil,
        nextCursor: String? = nil,
        error: String? = nil,
        retryable: Bool? = nil,
        state: HostState? = nil
    ) {
        self.ok = ok
        self.requestId = requestId
        self.reactions = reactions
        self.saved = saved
        self.captureSummary = captureSummary
        self.removed = removed
        self.keys = keys
        self.nextCursor = nextCursor
        self.error = error
        self.retryable = retryable
        self.state = state
    }

    package static func failure(_ error: BrowserRequestError) -> BrowserReply {
        BrowserReply(ok: false, error: error.message, retryable: error.isRetryable ? true : nil)
    }
}
