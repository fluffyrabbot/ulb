// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// A request the browser extension sends to the native messaging host, one JSON object per message.
///
/// A request is untrusted input: it names content by web address or carries text, and
/// can never name a file on this machine.
package struct BrowserRequest: Codable, Sendable, Equatable {
    package static let currentVersion = 2

    package enum Action: String, Codable, Sendable, CaseIterable {
        /// Asks for the reactions to offer.
        case listReactions = "list-reactions"
        /// Asks to store content under a reaction.
        case save
        /// Reports that the person gave an external reaction, to be recorded.
        case recordExternalReaction = "record-external-reaction"
        /// Reports that the person took an external reaction back, so its record is withdrawn.
        case withdrawExternalReaction = "withdraw-external-reaction"
        /// Lists already-archived subject keys for an external reaction during Pro Scroll Rescue.
        case listExternalKeys = "list-external-keys"
        /// Asks to turn an external reaction's own switch on or off, as the switch in
        /// the browser does. The setting is the application's; the reply says how it stands.
        case setExternalReactionRecorded = "set-external-reaction-recorded"
        /// Asks to turn the record of every external reaction on or off at once: the
        /// one switch over all the others, which leaves each reaction's own as it was.
        case setRecording = "set-recording"
        /// Reports what the browser counted on a site: posts seen there for the first
        /// time that day, and the change in the count of each external reaction given
        /// there. Only while the person has turned the count on. The counts of several
        /// days and sites are sent together, one entry each.
        case countSeen = "count-seen"
        /// Asks to turn the count of posts seen on or off, as the switch in the browser
        /// does. The setting is the application's; the reply says how it stands.
        case setCountingSeen = "set-counting-seen"
        /// Asks to update the unified pointer capture bar configuration in the application.
        case setCaptureBarConfiguration = "set-capture-bar-configuration"
        /// Reports that the person copied something on a page: where and when, and
        /// never what. Only while the application notes where the clipboard came from,
        /// which is the application's setting; the reply says how it stands.
        case noteCopy = "note-copy"
        /// Asks to turn the noting of where the clipboard came from on or off, as the
        /// switch in the browser does. The setting is the application's; the reply says
        /// how it stands.
        case setNotingClipboardOrigin = "set-noting-clipboard-origin"
        /// Reports what a check of a site's page found: how far it got toward a reaction
        /// control the record can use (see `SiteCheckFinding`). Only while a reaction
        /// given on that site is recorded. It names the site and the finding, never the page.
        case noteSiteCheck = "note-site-check"
    }

    /// What the person reacted to.
    package enum Kind: String, Codable, Sendable, CaseIterable {
        case image, video, link, text, page, post
    }

    /// A picture or video named by its address.
    package struct Media: Codable, Sendable, Equatable {
        package var kind: Kind
        package var url: String

        package init(kind: Kind, url: String) {
            self.kind = kind
            self.url = url
        }
    }

    /// One day/site entry inside a batched `count-seen` request.
    package struct CountEntry: Codable, Sendable, Equatable {
        package var day: String
        package var site: String
        package var seen: Int
        package var given: [String: Int]?

        package init(day: String, site: String, seen: Int, given: [String: Int]? = nil) {
            self.day = day
            self.site = site
            self.seen = seen
            self.given = given
        }
    }

    /// Tagged per-action request payload, encoding only the fields valid for that action.
    package enum Payload: Sendable, Equatable {
        case listReactions(knownRevision: String?)
        case save(
            reaction: String?,
            kind: Kind?,
            url: String?,
            title: String? = nil,
            text: String?,
            pageURL: String?,
            pageTitle: String?,
            media: [Media]? = nil,
            product: ProductSnapshot? = nil
        )
        case recordExternalReaction(
            externalReaction: String?, url: String?, title: String?, pageURL: String?, pageTitle: String?,
            media: [Media]?, text: String?, postedAt: Double? = nil, silent: Bool? = nil
        )
        case withdrawExternalReaction(
            externalReaction: String?, url: String?, title: String?, pageURL: String?, pageTitle: String?
        )
        case listExternalKeys(externalReaction: String?)
        case setExternalReactionRecorded(externalReaction: String?, recorded: Bool?)
        case setRecording(recorded: Bool?)
        case countSeen(counts: [CountEntry]?)
        case setCountingSeen(counting: Bool?)
        case setCaptureBarConfiguration(captureBar: CaptureBarConfiguration.Patch?)
        case noteCopy(pageURL: String?, pageTitle: String?, time: Double?)
        case setNotingClipboardOrigin(noting: Bool?)
        case noteSiteCheck(site: String?, found: String?)

        package var action: Action {
            switch self {
            case .listReactions: .listReactions
            case .save: .save
            case .recordExternalReaction: .recordExternalReaction
            case .withdrawExternalReaction: .withdrawExternalReaction
            case .listExternalKeys: .listExternalKeys
            case .setExternalReactionRecorded: .setExternalReactionRecorded
            case .setRecording: .setRecording
            case .countSeen: .countSeen
            case .setCountingSeen: .setCountingSeen
            case .setCaptureBarConfiguration: .setCaptureBarConfiguration
            case .noteCopy: .noteCopy
            case .setNotingClipboardOrigin: .setNotingClipboardOrigin
            case .noteSiteCheck: .noteSiteCheck
            }
        }
    }

    package var version: Int
    package var requestId: String?
    package var payload: Payload
    package var action: Action { payload.action }

    /// Validates an optional client-assigned correlation identifier for multiplexed native messaging.
    package static func validRequestId(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= 64 else { return nil }
        let valid = raw.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 90) // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar == "-" || scalar == "_" || scalar == "."
        }
        return valid ? raw : nil
    }

    package init(version: Int = BrowserRequest.currentVersion, requestId: String? = nil, payload: Payload) {
        self.version = version
        self.requestId = requestId
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case requestId
        case action
        /// The last reaction revision already known by the browser for `list-reactions`.
        case knownRevision
        /// The identifier of the chosen reaction; required for `save`.
        case reaction
        case kind
        /// The address of the image, video, link, post, or external reaction subject.
        case url
        /// Selected text, semantic block text, or post body words.
        case text
        case pageURL
        case pageTitle
        /// The identifier of the external reaction given or taken back, or whose record is
        /// turned on or off (see `ExternalReaction`).
        case externalReaction
        /// Whether the external reaction, or with `set-recording` any at all, is to be
        /// recorded; required for `set-external-reaction-recorded` and `set-recording`.
        case recorded
        /// Explicit title for a saved candidate or external reaction subject.
        case title
        /// Pictures and videos attached to a saved post or external reaction.
        case media
        /// Point-in-time structured product metadata attached to a saved item.
        case product
        /// Multiple daily/per-site counts sent together in one `count-seen` batch request.
        case counts
        /// Whether posts seen are to be counted; required for `set-counting-seen`.
        case counting
        /// Partial update to the pointer capture bar configuration; required for `set-capture-bar-configuration`.
        case captureBar
        /// When a copy was made, in milliseconds since 1970 on the person's own clock;
        /// required for `note-copy`.
        case time
        /// Whether the origin of the clipboard is to be noted; required for
        /// `set-noting-clipboard-origin`.
        case noting
        /// Optional original post timestamp (milliseconds since 1970) carried by Scroll Rescue.
        case postedAt
        /// Optional flag marking bulk Scroll Rescue records so browser/UI feedback stays quiet.
        case silent
        /// The site whose page was checked (see `ExternalReaction.Site`); required for `note-site-check`.
        case site
        /// What the check found (see `SiteCheckFinding`); required for `note-site-check`.
        case found
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        let requestId = Self.validRequestId(try container.decodeIfPresent(String.self, forKey: .requestId))
        let action = try container.decode(Action.self, forKey: .action)
        let payload: Payload
        switch action {
        case .listReactions:
            payload = .listReactions(knownRevision: try container.decodeIfPresent(String.self, forKey: .knownRevision))
        case .save:
            payload = .save(
                reaction: try container.decodeIfPresent(String.self, forKey: .reaction),
                kind: try container.decodeIfPresent(Kind.self, forKey: .kind),
                url: try container.decodeIfPresent(String.self, forKey: .url),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                text: try container.decodeIfPresent(String.self, forKey: .text),
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle),
                media: try container.decodeIfPresent([Media].self, forKey: .media),
                product: try container.decodeIfPresent(ProductSnapshot.self, forKey: .product)
            )
        case .recordExternalReaction:
            payload = .recordExternalReaction(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction),
                url: try container.decodeIfPresent(String.self, forKey: .url),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle),
                media: try container.decodeIfPresent([Media].self, forKey: .media),
                text: try container.decodeIfPresent(String.self, forKey: .text),
                postedAt: try container.decodeIfPresent(Double.self, forKey: .postedAt),
                silent: try container.decodeIfPresent(Bool.self, forKey: .silent)
            )
        case .withdrawExternalReaction:
            payload = .withdrawExternalReaction(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction),
                url: try container.decodeIfPresent(String.self, forKey: .url),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle)
            )
        case .listExternalKeys:
            payload = .listExternalKeys(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction)
            )
        case .setExternalReactionRecorded:
            payload = .setExternalReactionRecorded(
                externalReaction: try container.decodeIfPresent(String.self, forKey: .externalReaction),
                recorded: try container.decodeIfPresent(Bool.self, forKey: .recorded)
            )
        case .setRecording:
            payload = .setRecording(recorded: try container.decodeIfPresent(Bool.self, forKey: .recorded))
        case .countSeen:
            payload = .countSeen(counts: try container.decodeIfPresent([CountEntry].self, forKey: .counts))
        case .setCountingSeen:
            payload = .setCountingSeen(counting: try container.decodeIfPresent(Bool.self, forKey: .counting))
        case .setCaptureBarConfiguration:
            payload = .setCaptureBarConfiguration(
                captureBar: try container.decodeIfPresent(CaptureBarConfiguration.Patch.self, forKey: .captureBar)
            )
        case .noteCopy:
            payload = .noteCopy(
                pageURL: try container.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try container.decodeIfPresent(String.self, forKey: .pageTitle),
                time: try container.decodeIfPresent(Double.self, forKey: .time)
            )
        case .setNotingClipboardOrigin:
            payload = .setNotingClipboardOrigin(noting: try container.decodeIfPresent(Bool.self, forKey: .noting))
        case .noteSiteCheck:
            payload = .noteSiteCheck(
                site: try container.decodeIfPresent(String.self, forKey: .site),
                found: try container.decodeIfPresent(String.self, forKey: .found)
            )
        }
        self.init(version: version, requestId: requestId, payload: payload)
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encodeIfPresent(requestId, forKey: .requestId)
        try container.encode(payload.action, forKey: .action)
        switch payload {
        case .listReactions(let knownRevision):
            try container.encodeIfPresent(knownRevision, forKey: .knownRevision)
        case .save(let reaction, let kind, let url, let title, let text, let pageURL, let pageTitle, let media, let product):
            try container.encodeIfPresent(reaction, forKey: .reaction)
            try container.encodeIfPresent(kind, forKey: .kind)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(text, forKey: .text)
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try container.encodeIfPresent(media, forKey: .media)
            try container.encodeIfPresent(product, forKey: .product)
        case .recordExternalReaction(let externalReaction, let url, let title, let pageURL, let pageTitle, let media, let text, let postedAt, let silent):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try container.encodeIfPresent(media, forKey: .media)
            try container.encodeIfPresent(text, forKey: .text)
            try container.encodeIfPresent(postedAt, forKey: .postedAt)
            try container.encodeIfPresent(silent, forKey: .silent)
        case .withdrawExternalReaction(let externalReaction, let url, let title, let pageURL, let pageTitle):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try container.encodeIfPresent(url, forKey: .url)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
        case .listExternalKeys(let externalReaction):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
        case .setExternalReactionRecorded(let externalReaction, let recorded):
            try container.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try container.encodeIfPresent(recorded, forKey: .recorded)
        case .setRecording(let recorded):
            try container.encodeIfPresent(recorded, forKey: .recorded)
        case .countSeen(let counts):
            try container.encodeIfPresent(counts, forKey: .counts)
        case .setCountingSeen(let counting):
            try container.encodeIfPresent(counting, forKey: .counting)
        case .setCaptureBarConfiguration(let captureBar):
            try container.encodeIfPresent(captureBar, forKey: .captureBar)
        case .noteCopy(let pageURL, let pageTitle, let time):
            try container.encodeIfPresent(pageURL, forKey: .pageURL)
            try container.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try container.encodeIfPresent(time, forKey: .time)
        case .setNotingClipboardOrigin(let noting):
            try container.encodeIfPresent(noting, forKey: .noting)
        case .noteSiteCheck(let site, let found):
            try container.encodeIfPresent(site, forKey: .site)
            try container.encodeIfPresent(found, forKey: .found)
        }
    }
}
