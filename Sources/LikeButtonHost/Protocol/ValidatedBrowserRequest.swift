// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// An image or video the application should fetch, and what to store when it cannot.
package struct BrowserMediaDownload: Sendable, Equatable {
    package let media: BrowserMedia
    package let url: URL
    package let title: String?
    /// The page the image or video was on.
    package let pageURL: URL?
    package let pageTitle: String?
    /// The external reaction whose CDN allowlist governs redirects, if this fetch is for one.
    package let externalReaction: ExternalReaction?
    /// Point-in-time structured product metadata attached to this capture, if any.
    package let product: ProductSnapshot?

    package init(
        media: BrowserMedia,
        url: URL,
        title: String? = nil,
        pageURL: URL?,
        pageTitle: String?,
        externalReaction: ExternalReaction? = nil,
        product: ProductSnapshot? = nil
    ) {
        self.media = media
        self.url = url
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.externalReaction = externalReaction
        self.product = product
    }

    /// The referrer to send when fetching, so the server answers as it did for
    /// the browser. It follows a browser's default policy: the whole page address to the
    /// page's own origin, only the origin to any other, and nothing from https to http.
    package var referrer: String? {
        ReferrerPolicy.referrer(for: url, from: pageURL)
    }

    /// Durable provenance source URL with ephemeral Discord CDN signature tokens stripped.
    package var durableSourceURL: URL {
        DiscordAddress.sanitizingProvenanceURL(url)
    }

    /// Durable provenance page URL with ephemeral Discord CDN signature tokens stripped.
    package var durablePageURL: URL? {
        pageURL.map(DiscordAddress.sanitizingProvenanceURL)
    }

    /// The capture for a fetched video. `file` is one the application itself wrote:
    /// a request never names a file.
    package func capture(file: URL) -> Capture {
        Capture(
            content: .file(file),
            sourceURL: durableSourceURL,
            title: title,
            pageURL: durablePageURL,
            pageTitle: pageTitle,
            product: product
        )
    }

    /// The capture for a fetched image's bytes.
    package func capture(data: Data, typeIdentifier: String) -> Capture {
        Capture(
            content: .image(data, typeIdentifier: typeIdentifier),
            sourceURL: durableSourceURL,
            title: title,
            pageURL: durablePageURL,
            pageTitle: pageTitle,
            product: product
        )
    }

    /// The capture stored when the image or video cannot be fetched.
    ///
    /// For signed Discord attachment URLs (`ex`/`is`/`hm`), falls back to a non-signed
    /// `pageURL` (such as a canonical Discord message permalink) rather than persisting the
    /// ephemeral bearer token in a shortcut file; returns `nil` if no durable URL exists.
    package var fallback: Capture? {
        if DiscordAddress.containsSignedAttachmentToken(url) {
            guard let pageURL, !DiscordAddress.containsSignedAttachmentToken(pageURL) else {
                return nil
            }
            let safePageURL = DiscordAddress.sanitizingProvenanceURL(pageURL)
            return Capture(
                content: .link(safePageURL),
                title: title,
                pageURL: safePageURL,
                pageTitle: pageTitle,
                product: product
            )
        }
        return Capture(content: .link(url), title: title, pageURL: durablePageURL, pageTitle: pageTitle, product: product)
    }
}

/// A structured site post saved directly into a user's button reaction: optional media copies
/// fetched in parallel, falling back to post words, then to a canonical link.
package struct BrowserPostCapture: Sendable, Equatable {
    package let url: URL
    package let title: String?
    package let pageURL: URL?
    package let pageTitle: String?
    package let media: [BrowserMediaDownload]
    package let text: String?
    package let product: ProductSnapshot?

    package init(
        url: URL,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        media: [BrowserMediaDownload] = [],
        text: String? = nil,
        product: ProductSnapshot? = nil
    ) {
        self.url = url
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.media = media
        self.text = text
        self.product = product
    }
}

/// An external reaction given or taken back, as a request reports it, once validated.
package struct ExternalReactionEvent: Sendable, Equatable {
    package let externalReaction: ExternalReaction
    package let subject: ExternalReaction.Subject
    /// What the subject is called.
    package let title: String?
    /// The page the reaction was given on, when that is not the subject's own page.
    package let pageURL: URL?
    package let pageTitle: String?
    /// The pictures and videos of the subject to keep copies of, each on the host the
    /// site serves it from, to be fetched as if from the subject's own page.
    package let media: [BrowserMediaDownload]
    /// The words of the subject, kept where no picture or video of it could be had.
    package let words: String?
    /// Optional original post date preserved during Scroll Rescue, or `nil` to use capture time.
    package let postedAt: Date?
    /// True when sent by Scroll Rescue so bulk saves stay quiet.
    package let silent: Bool

    package init(
        externalReaction: ExternalReaction, subject: ExternalReaction.Subject, title: String? = nil,
        pageURL: URL? = nil, pageTitle: String? = nil, media: [BrowserMediaDownload] = [], words: String? = nil,
        postedAt: Date? = nil, silent: Bool = false
    ) {
        self.externalReaction = externalReaction
        self.subject = subject
        self.title = title
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.media = media
        self.words = words
        self.postedAt = postedAt
        self.silent = silent
    }
}

/// What to do with a `save` request.
package enum BrowserCapturePlan: Sendable, Equatable {
    case capture(Capture)
    case download(BrowserMediaDownload)
    case post(BrowserPostCapture)
}

/// A validated browser request ready for execution by the native messaging host.
package enum ValidatedBrowserRequest: Sendable, Equatable {
    case listReactions(knownRevision: String?)
    case save(reaction: Reaction, plan: BrowserCapturePlan)
    case recordExternalReaction(ExternalReactionEvent)
    case withdrawExternalReaction(ExternalReactionEvent)
    case listExternalKeys(ExternalReaction, cursor: String?)
    case setExternalReactionRecorded(ExternalReaction, Bool)
    case setRecording(Bool)
    case countSeen([SeenCount])
    case setCountingSeen(Bool)
    case setCaptureBarConfiguration(CaptureBarConfiguration.Patch)
    /// A copy made on a page. The browser it was made in is the host's to say.
    case noteCopy(PageCopy)
    case setNotingClipboardOrigin(Bool)
    /// What a check of a site's page found, on the host's own day.
    case noteSiteCheck(ExternalReaction.Site, SiteCheckFinding, day: CalendarDay)
}

extension PageCopy {
    /// Distributed-notification representation of a browser page copy event.
    package var userInfo: [String: String] {
        var userInfo = ["page": pageURL.absoluteString, "time": String(date.timeIntervalSince1970 * 1000)]
        if let pageTitle { userInfo["title"] = pageTitle }
        if let identifier = application?.identifier { userInfo["applicationIdentifier"] = identifier }
        if let name = application?.name { userInfo["applicationName"] = name }
        return userInfo
    }

    /// Reconstructs and validates a `PageCopy` from an untrusted notification payload.
    package init?(userInfo: [AnyHashable: Any]?) {
        guard let copy = try? BrowserCapturePlanner.pageCopy(
            pageURL: userInfo?["page"] as? String,
            pageTitle: userInfo?["title"] as? String,
            time: (userInfo?["time"] as? String).flatMap(Double.init)
        ) else { return nil }
        self = copy
        let identifier = userInfo?["applicationIdentifier"] as? String
        let name = userInfo?["applicationName"] as? String
        if identifier != nil || name != nil { application = SourceApplication(identifier: identifier, name: name) }
    }
}
