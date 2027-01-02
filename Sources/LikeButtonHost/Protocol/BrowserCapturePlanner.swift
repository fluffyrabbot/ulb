// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Validates untrusted `BrowserRequest` messages and plans captures or settings updates.
package enum BrowserCapturePlanner {
    package static let maximumTextLength = 100_000
    package static let maximumTitleLength = 1_000
    package static let maximumAddressLength = 8_192
    package static let maximumExternalKeyCursorLength = 512
    package static let maximumInlineImageSize = 20 * 1024 * 1024
    package static let maximumSeenCountBatch = 100
    /// The most posts one count may say were seen, and the most any reaction's count may change by.
    package static let maximumSeenCount = 10_000
    /// How many days before today a count may still be of: a browser that was asleep
    /// sends what it counted when it wakes.
    package static let countableDaysBefore = 7

    /// Validates a decoded browser request against `reactions`, returning a typed payload for dispatch.
    package static func validate(
        _ request: BrowserRequest,
        today: CalendarDay = CalendarDay(Date()),
        reactions: () -> [Reaction]
    ) throws -> ValidatedBrowserRequest {
        switch request.payload {
        case .listReactions(let knownRevision):
            guard (knownRevision?.utf8.count ?? 0) <= maximumAddressLength else { throw BrowserRequestError.unreadable }
            return .listReactions(knownRevision: knownRevision)

        case .save(let identifier, let kind, let url, let rawTitle, let text, let pageURL, let pageTitle, let media, let product):
            // Nothing is saved by hand under an external reaction: it is no one's to choose.
            let chosen = try reaction(named: identifier, among: reactions().filter { !$0.isExternal })
            return .save(
                reaction: chosen,
                plan: try plan(
                    kind: kind,
                    url: url,
                    title: rawTitle,
                    text: text,
                    pageURL: pageURL,
                    pageTitle: pageTitle,
                    media: media,
                    product: product
                )
            )

        case .recordExternalReaction(let identifier, let url, let title, let pageURL, let pageTitle, let media, let text, let postedAt, let silent):
            return .recordExternalReaction(try externalReactionEvent(
                externalReaction: identifier, url: url, title: title,
                pageURL: pageURL, pageTitle: pageTitle, media: media, text: text,
                postedAt: postedAt, silent: silent ?? false
            ))

        case .withdrawExternalReaction(let identifier, let url, let title, let pageURL, let pageTitle):
            return .withdrawExternalReaction(try externalReactionEvent(
                externalReaction: identifier, url: url, title: title,
                pageURL: pageURL, pageTitle: pageTitle, media: nil, text: nil
            ))

        case .listExternalKeys(let identifier, let cursor):
            if let cursor, cursor.utf8.count > maximumExternalKeyCursorLength {
                throw BrowserRequestError.unreadable
            }
            return .listExternalKeys(try externalReaction(named: identifier), cursor: cursor)

        case .setExternalReactionRecorded(let identifier, let recorded):
            let external = try externalReaction(named: identifier)
            guard let recorded else { throw BrowserRequestError.missingRecorded }
            return .setExternalReactionRecorded(external, recorded)

        case .setRecording(let recorded):
            guard let recorded else { throw BrowserRequestError.missingRecorded }
            return .setRecording(recorded)

        case .countSeen(let counts):
            return .countSeen(try seenCounts(counts, today: today))

        case .setCountingSeen(let counting):
            guard let counting else { throw BrowserRequestError.missingCounting }
            return .setCountingSeen(counting)

        case .setCaptureBarConfiguration(let patch):
            guard let patch, !patch.isEmpty else {
                throw BrowserRequestError.missingCaptureBarConfiguration
            }
            if let hostRule = patch.hostRule, CaptureBarConfiguration.normalizeHost(hostRule.host) == nil {
                throw BrowserRequestError.invalidHostRule
            }
            return .setCaptureBarConfiguration(patch)

        case .noteCopy(let pageURL, let pageTitle, let time):
            return .noteCopy(try pageCopy(pageURL: pageURL, pageTitle: pageTitle, time: time))

        case .setNotingClipboardOrigin(let noting):
            guard let noting else { throw BrowserRequestError.missingNoting }
            return .setNotingClipboardOrigin(noting)

        case .noteSiteCheck(let site, let found):
            guard let site = site.flatMap(ExternalReaction.Site.init(rawValue:)),
                  let finding = found.flatMap(SiteCheckFinding.init(rawValue:))
            else { throw BrowserRequestError.invalidSiteCheck }
            return .noteSiteCheck(site, finding, day: today)
        }
    }

    /// Validates a `note-copy` payload or notification fields.
    package static func pageCopy(pageURL: String?, pageTitle: String?, time: Double?) throws -> PageCopy {
        guard let parsedPageURL = pageURL.flatMap(webAddress) else { throw BrowserRequestError.unsupportedAddress }
        guard let time, time.isFinite, time > 0 else { throw BrowserRequestError.missingTime }
        return PageCopy(
            pageURL: parsedPageURL,
            pageTitle: pageTitle.flatMap(title),
            date: Date(timeIntervalSince1970: time / 1000)
        )
    }

    private static func reaction(named identifier: String?, among reactions: [Reaction]) throws -> Reaction {
        guard let identifier, !identifier.isEmpty else {
            throw BrowserRequestError.missingReaction
        }
        guard identifier.utf8.count <= maximumTitleLength else { throw BrowserRequestError.unreadable }
        guard let reaction = reactions.first(where: { $0.id == ReactionID(identifier) }) else {
            throw BrowserRequestError.unknownReaction(String(identifier.prefix(64)))
        }
        return reaction
    }

    private static func plan(
        kind: BrowserRequest.Kind?,
        url: String?,
        title rawTitle: String?,
        text: String?,
        pageURL rawPageURL: String?,
        pageTitle rawPageTitle: String?,
        media sentMedia: [BrowserRequest.Media]?,
        product rawProduct: ProductSnapshot? = nil
    ) throws -> BrowserCapturePlan {
        guard let kind else { throw BrowserRequestError.missingKind }
        let pageURL = rawPageURL.flatMap(webAddress)
        let pageTitle = rawPageTitle.flatMap(title)
        let explicitTitle = rawTitle.flatMap(title)
        let product = rawProduct?.sanitized()

        switch kind {
        case .page:
            let destination = url.flatMap(webAddress) ?? pageURL
            guard let destination else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(destination), sourceURL: destination, title: explicitTitle ?? pageTitle, product: product))

        case .link:
            guard let string = url else { throw BrowserRequestError.missingContent }
            guard let parsedURL = webAddress(string) else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(parsedURL), title: explicitTitle, pageURL: pageURL, pageTitle: pageTitle, product: product))

        case .text:
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw BrowserRequestError.missingContent }
            return .capture(
                Capture(
                    content: .text(String(trimmed.prefix(maximumTextLength))),
                    title: explicitTitle,
                    pageURL: pageURL,
                    pageTitle: pageTitle,
                    product: product
                )
            )

        case .image:
            guard let string = url else { throw BrowserRequestError.missingContent }
            if let parsedURL = webAddress(string) {
                return .download(BrowserMediaDownload(
                    media: .image, url: parsedURL, title: explicitTitle, pageURL: pageURL, pageTitle: pageTitle, product: product
                ))
            }
            if let inline = inlineImage(string) {
                return .capture(
                    Capture(
                        content: .image(inline.data, typeIdentifier: inline.typeIdentifier),
                        title: explicitTitle,
                        pageURL: pageURL,
                        pageTitle: pageTitle,
                        product: product
                    )
                )
            }
            // An image the application cannot reach, such as a `blob:` address: keep the page instead.
            guard let pageURL else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: explicitTitle ?? pageTitle, product: product))

        case .video:
            guard let string = url else { throw BrowserRequestError.missingContent }
            if let parsedURL = webAddress(string) {
                return .download(BrowserMediaDownload(
                    media: .video, url: parsedURL, title: explicitTitle, pageURL: pageURL, pageTitle: pageTitle, product: product
                ))
            }
            // A streamed video has a `blob:` address, which names nothing outside the
            // browser: keep the page it plays on instead.
            guard let pageURL else { throw BrowserRequestError.unsupportedAddress }
            return .capture(Capture(content: .link(pageURL), sourceURL: pageURL, title: explicitTitle ?? pageTitle, product: product))

        case .post:
            guard let string = url else { throw BrowserRequestError.missingContent }
            guard let postURL = webAddress(string) else { throw BrowserRequestError.unsupportedAddress }
            var downloads: [BrowserMediaDownload] = []
            for each in sentMedia ?? [] where downloads.count < ExternalReaction.maximumCopyCount {
                let mediaKind: BrowserMedia
                switch each.kind {
                case .image: mediaKind = .image
                case .video: mediaKind = .video
                case .link, .text, .page, .post: continue
                }
                guard let mediaURL = webAddress(each.url),
                      !downloads.contains(where: { $0.url == mediaURL })
                else { continue }
                downloads.append(BrowserMediaDownload(
                    media: mediaKind, url: mediaURL, title: explicitTitle, pageURL: postURL, pageTitle: nil, product: product
                ))
            }
            let trimmedText = text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : String($0.prefix(maximumTextLength)) }
            let referringPageURL = pageURL == postURL ? nil : pageURL
            return .post(BrowserPostCapture(
                url: postURL,
                title: explicitTitle,
                pageURL: referringPageURL,
                pageTitle: referringPageURL == nil ? nil : pageTitle,
                media: downloads,
                text: trimmedText,
                product: product
            ))
        }
    }

    /// Validates a batched `count-seen` request.
    private static func seenCounts(_ entries: [BrowserRequest.CountEntry]?, today: CalendarDay) throws -> [SeenCount] {
        guard let entries, !entries.isEmpty, entries.count <= maximumSeenCountBatch else {
            throw BrowserRequestError.invalidCount
        }
        return try entries.map { entry in
            try seenCount(day: entry.day, site: entry.site, seen: entry.seen, given: entry.given, today: today)
        }
    }

    private static func seenCount(
        day dayText: String?,
        site siteName: String?,
        seen: Int,
        given rawGiven: [String: Int]?,
        today: CalendarDay
    ) throws -> SeenCount {
        guard let dayText, let day = CalendarDay(dayText),
              day >= today.adding(days: -countableDaysBefore), day <= today.adding(days: 1)
        else { throw BrowserRequestError.invalidCount }
        guard let siteName, let site = ExternalReaction.Site(rawValue: siteName) else {
            throw BrowserRequestError.invalidCount
        }
        guard (0...maximumSeenCount).contains(seen) else { throw BrowserRequestError.invalidCount }
        var given: [ExternalReaction: Int] = [:]
        for (identifier, change) in rawGiven ?? [:] {
            guard let external = ExternalReaction(rawValue: identifier), external.site == site,
                  (-maximumSeenCount...maximumSeenCount).contains(change)
            else { throw BrowserRequestError.invalidCount }
            given[external] = change
        }
        return SeenCount(day: day, site: site, seen: seen, given: given)
    }

    /// The external reaction a request names.
    private static func externalReaction(named identifier: String?) throws -> ExternalReaction {
        guard let identifier, !identifier.isEmpty else {
            throw BrowserRequestError.missingExternalReaction
        }
        guard identifier.utf8.count <= maximumTitleLength else { throw BrowserRequestError.unreadable }
        guard let external = ExternalReaction(rawValue: identifier) else {
            throw BrowserRequestError.unknownExternalReaction(String(identifier.prefix(64)))
        }
        return external
    }

    /// Validates a request that reports an external reaction. The address must name
    /// something that reaction is given to, on the site's own hosts; the page is left
    /// out when it is the subject's own, since it then says nothing more.
    ///
    /// Of the pictures and videos sent with it, those the site serves from its own hosts
    /// for them are kept, the first few and each once; one from anywhere else is left
    /// out. The words are kept only for a reaction whose record keeps a post's words.
    private static func externalReactionEvent(
        externalReaction identifier: String?,
        url: String?,
        title rawTitle: String?,
        pageURL rawPageURL: String?,
        pageTitle rawPageTitle: String?,
        media sentMedia: [BrowserRequest.Media]?,
        text: String?,
        postedAt rawPostedAt: Double? = nil,
        silent: Bool = false
    ) throws -> ExternalReactionEvent {
        let external = try externalReaction(named: identifier)
        guard let url else { throw BrowserRequestError.missingContent }
        guard let address = webAddress(url) else { throw BrowserRequestError.unsupportedAddress }
        guard let subject = external.subject(at: address) else { throw BrowserRequestError.notSubject }
        let pageURL = rawPageURL.flatMap(webAddress).flatMap { page in
            external.subject(at: page)?.key == subject.key ? nil : page
        }
        var media: [BrowserMediaDownload] = []
        for each in sentMedia ?? [] where media.count < ExternalReaction.maximumCopyCount {
            let kind: BrowserMedia
            switch each.kind {
            case .image: kind = .image
            case .video: kind = .video
            case .link, .text, .page, .post: continue
            }
            guard let mediaURL = webAddress(each.url).flatMap({ external.copy(of: kind, at: $0) }),
                  !media.contains(where: { $0.url == mediaURL })
            else { continue }
            media.append(BrowserMediaDownload(
                media: kind, url: mediaURL, pageURL: subject.address, pageTitle: nil, externalReaction: external
            ))
        }
        let words = external.keepsWords
            ? text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(maximumTextLength)) }
            : nil
        let postedAt: Date? = {
            guard let rawPostedAt, rawPostedAt.isFinite else { return nil }
            let seconds = rawPostedAt / 1000
            let minSeconds: TimeInterval = 946_684_800 // 2000-01-01T00:00:00Z
            let maxSeconds = Date().timeIntervalSince1970 + 86_400
            guard seconds >= minSeconds && seconds <= maxSeconds else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }()
        return ExternalReactionEvent(
            externalReaction: external,
            subject: subject,
            title: rawTitle.flatMap(title),
            pageURL: pageURL,
            pageTitle: pageURL == nil ? nil : rawPageTitle.flatMap(title),
            media: media,
            words: words,
            postedAt: postedAt,
            silent: silent
        )
    }

    /// The string as an `http` or `https` address with a host, or `nil`.
    static func webAddress(_ string: String) -> URL? {
        guard let url = WebURL(string: string, maximumByteLength: maximumAddressLength)?.url,
              url.user() == nil, url.password() == nil else { return nil }
        return url
    }

    static func title(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maximumTitleLength))
    }

    /// The image carried inside a `data:image/…;base64,…` address.
    static func inlineImage(_ string: String) -> (data: Data, typeIdentifier: String)? {
        let prefix = "data:"
        guard string.utf8.count <= maximumInlineImageSize * 4 / 3 + 256,
              string.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame,
              let comma = string.prefix(256).firstIndex(of: ",")
        else { return nil }
        let header = string[string.index(string.startIndex, offsetBy: prefix.count)..<comma].lowercased()
        let parts = header.split(separator: ";").map(String.init)
        guard let mimeType = parts.first, mimeType.hasPrefix("image/"), parts.contains("base64"),
              let expectedType = ImageFormat.typeIdentifier(ofMediaType: mimeType),
              let data = Data(base64Encoded: Data(string[string.index(after: comma)...].utf8)),
              !data.isEmpty, data.count <= maximumInlineImageSize,
              let verifiedType = MediaDownloader.imageType(of: data, mimeType: mimeType),
              verifiedType == expectedType
        else { return nil }
        return (data, verifiedType)
    }
}
