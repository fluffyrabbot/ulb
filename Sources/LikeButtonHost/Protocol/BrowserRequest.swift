// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// A request the browser extension sends to the native messaging host, one JSON object per message.
///
/// A request is untrusted input: it names content by web address or carries text, and
/// can never name a file on this machine.
///
/// This type is the one definition of the requests the application reads: the version,
/// the fields of the envelope, each action with its fields, and the kinds of things
/// saved. The extension's `requestDefinition.js` is generated from it
/// (`swift run like-button-script-generator`), and every reply names the actions the
/// application performs now (`HostState.actions`).
///
/// The version changes only when a request or a reply changes meaning for a peer that
/// relies on it. A new action, or a new optional field of an action, is added within
/// the version: the application names the action in its replies, and a field it does
/// not define is ignored, as an application older than the extension ignores it.
package struct BrowserRequest: Codable, Sendable, Equatable {
    package static let currentVersion = 2

    /// The fields every request carries, whatever its action.
    package static var envelopeFields: [String] { fieldNames(EnvelopeField.self) }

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

        /// The fields a request for this action may carry besides the envelope's.
        package var fields: [String] {
            switch self {
            case .listReactions: BrowserRequest.fieldNames(ListReactionsField.self)
            case .save: BrowserRequest.fieldNames(SaveField.self)
            case .recordExternalReaction: BrowserRequest.fieldNames(RecordExternalReactionField.self)
            case .withdrawExternalReaction: BrowserRequest.fieldNames(WithdrawExternalReactionField.self)
            case .listExternalKeys: BrowserRequest.fieldNames(ListExternalKeysField.self)
            case .setExternalReactionRecorded: BrowserRequest.fieldNames(SetExternalReactionRecordedField.self)
            case .setRecording: BrowserRequest.fieldNames(SetRecordingField.self)
            case .countSeen: BrowserRequest.fieldNames(CountSeenField.self)
            case .setCountingSeen: BrowserRequest.fieldNames(SetCountingSeenField.self)
            case .setCaptureBarConfiguration: BrowserRequest.fieldNames(SetCaptureBarConfigurationField.self)
            case .noteCopy: BrowserRequest.fieldNames(NoteCopyField.self)
            case .setNotingClipboardOrigin: BrowserRequest.fieldNames(SetNotingClipboardOriginField.self)
            case .noteSiteCheck: BrowserRequest.fieldNames(NoteSiteCheckField.self)
            }
        }

        /// Whether performing the request again leaves things as performing it once did,
        /// so a request whose answer was lost may be sent again.
        package var isIdempotent: Bool {
            switch self {
            case .save, .countSeen, .noteCopy:
                false
            case .listReactions, .recordExternalReaction, .withdrawExternalReaction, .listExternalKeys,
                 .setExternalReactionRecorded, .setRecording, .setCountingSeen, .setCaptureBarConfiguration,
                 .setNotingClipboardOrigin, .noteSiteCheck:
                true
            }
        }

        /// Whether performing the request may fetch pictures or videos, each download
        /// bounded by `MediaDownloader.totalTimeout`, so its answer may take longer.
        package var fetchesMedia: Bool {
            switch self {
            case .save, .recordExternalReaction:
                true
            case .listReactions, .withdrawExternalReaction, .listExternalKeys, .setExternalReactionRecorded,
                 .setRecording, .countSeen, .setCountingSeen, .setCaptureBarConfiguration, .noteCopy,
                 .setNotingClipboardOrigin, .noteSiteCheck:
                false
            }
        }

        /// Whether a name an unknown action is refused under is one this protocol could
        /// define, and so is worth naming back to the person.
        static func isWellFormedName(_ name: String) -> Bool {
            name.utf8.count <= 64 && name.wholeMatch(of: /[a-z]+(-[a-z]+)*/) != nil
        }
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
        case listExternalKeys(externalReaction: String?, cursor: String? = nil)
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

    package init(requestId: String? = nil, payload: Payload) {
        self.requestId = requestId
        self.payload = payload
    }

    // MARK: - Fields

    // Each action reads its request through its own keys, so the fields it is said to
    // carry (`Action.fields`) are the ones it reads.

    private static func fieldNames<Field: CodingKey & CaseIterable>(_: Field.Type) -> [String] {
        Field.allCases.map(\.stringValue)
    }

    private enum EnvelopeField: String, CodingKey, CaseIterable {
        case version
        /// A correlation identifier the browser assigns, echoed in the reply.
        case requestId
        case action
    }

    private enum ListReactionsField: String, CodingKey, CaseIterable {
        /// The last reaction revision already known by the browser.
        case knownRevision
    }

    private enum SaveField: String, CodingKey, CaseIterable {
        /// The identifier of the chosen reaction.
        case reaction
        case kind
        /// The address of the image, video, link, or post.
        case url
        /// Explicit title for the saved candidate.
        case title
        /// Selected text, semantic block text, or post body words.
        case text
        case pageURL
        case pageTitle
        /// Pictures and videos attached to a saved post.
        case media
        /// Point-in-time structured product metadata attached to the saved item.
        case product
    }

    private enum RecordExternalReactionField: String, CodingKey, CaseIterable {
        /// The identifier of the external reaction given (see `ExternalReaction`).
        case externalReaction
        /// The address of what the reaction was given to.
        case url
        case title
        case pageURL
        case pageTitle
        /// Pictures and videos of what the reaction was given to.
        case media
        /// The words of what the reaction was given to.
        case text
        /// The original post's time (milliseconds since 1970), carried by Scroll Rescue.
        case postedAt
        /// Marks bulk Scroll Rescue records so browser and application feedback stays quiet.
        case silent
    }

    private enum WithdrawExternalReactionField: String, CodingKey, CaseIterable {
        case externalReaction
        case url
        case title
        case pageURL
        case pageTitle
    }

    private enum ListExternalKeysField: String, CodingKey, CaseIterable {
        case externalReaction
        /// Exclusive keyset cursor returned as `nextCursor` by the previous page.
        case cursor
    }

    private enum SetExternalReactionRecordedField: String, CodingKey, CaseIterable {
        case externalReaction
        /// Whether the external reaction is to be recorded.
        case recorded
    }

    private enum SetRecordingField: String, CodingKey, CaseIterable {
        /// Whether any external reaction is to be recorded.
        case recorded
    }

    private enum CountSeenField: String, CodingKey, CaseIterable {
        /// The counts of several days and sites, one entry each.
        case counts
    }

    private enum SetCountingSeenField: String, CodingKey, CaseIterable {
        /// Whether posts seen are to be counted.
        case counting
    }

    private enum SetCaptureBarConfigurationField: String, CodingKey, CaseIterable {
        /// Partial update to the pointer capture bar configuration.
        case captureBar
    }

    private enum NoteCopyField: String, CodingKey, CaseIterable {
        case pageURL
        case pageTitle
        /// When the copy was made, in milliseconds since 1970 on the person's own clock.
        case time
    }

    private enum SetNotingClipboardOriginField: String, CodingKey, CaseIterable {
        /// Whether the origin of the clipboard is to be noted.
        case noting
    }

    private enum NoteSiteCheckField: String, CodingKey, CaseIterable {
        /// The site whose page was checked (see `ExternalReaction.Site`).
        case site
        /// What the check found (see `SiteCheckFinding`).
        case found
    }

    // MARK: - Coding

    /// Reads a request, refusing one of another version before reading its action, so
    /// the refusal names the side to update; an action this version does not define is
    /// refused by its name.
    package init(from decoder: Decoder) throws {
        let envelope = try decoder.container(keyedBy: EnvelopeField.self)
        let version = try envelope.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw BrowserRequestError.unsupportedVersion(version) }
        let name = try envelope.decode(String.self, forKey: .action)
        guard let action = Action(rawValue: name) else {
            throw Action.isWellFormedName(name) ? BrowserRequestError.unsupportedAction(name) : BrowserRequestError.unreadable
        }
        let requestId = Self.validRequestId(try envelope.decodeIfPresent(String.self, forKey: .requestId))
        let payload: Payload
        switch action {
        case .listReactions:
            let fields = try decoder.container(keyedBy: ListReactionsField.self)
            payload = .listReactions(knownRevision: try fields.decodeIfPresent(String.self, forKey: .knownRevision))
        case .save:
            let fields = try decoder.container(keyedBy: SaveField.self)
            payload = .save(
                reaction: try fields.decodeIfPresent(String.self, forKey: .reaction),
                kind: try fields.decodeIfPresent(Kind.self, forKey: .kind),
                url: try fields.decodeIfPresent(String.self, forKey: .url),
                title: try fields.decodeIfPresent(String.self, forKey: .title),
                text: try fields.decodeIfPresent(String.self, forKey: .text),
                pageURL: try fields.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try fields.decodeIfPresent(String.self, forKey: .pageTitle),
                media: try fields.decodeIfPresent([Media].self, forKey: .media),
                product: try fields.decodeIfPresent(ProductSnapshot.self, forKey: .product)
            )
        case .recordExternalReaction:
            let fields = try decoder.container(keyedBy: RecordExternalReactionField.self)
            payload = .recordExternalReaction(
                externalReaction: try fields.decodeIfPresent(String.self, forKey: .externalReaction),
                url: try fields.decodeIfPresent(String.self, forKey: .url),
                title: try fields.decodeIfPresent(String.self, forKey: .title),
                pageURL: try fields.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try fields.decodeIfPresent(String.self, forKey: .pageTitle),
                media: try fields.decodeIfPresent([Media].self, forKey: .media),
                text: try fields.decodeIfPresent(String.self, forKey: .text),
                postedAt: try fields.decodeIfPresent(Double.self, forKey: .postedAt),
                silent: try fields.decodeIfPresent(Bool.self, forKey: .silent)
            )
        case .withdrawExternalReaction:
            let fields = try decoder.container(keyedBy: WithdrawExternalReactionField.self)
            payload = .withdrawExternalReaction(
                externalReaction: try fields.decodeIfPresent(String.self, forKey: .externalReaction),
                url: try fields.decodeIfPresent(String.self, forKey: .url),
                title: try fields.decodeIfPresent(String.self, forKey: .title),
                pageURL: try fields.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try fields.decodeIfPresent(String.self, forKey: .pageTitle)
            )
        case .listExternalKeys:
            let fields = try decoder.container(keyedBy: ListExternalKeysField.self)
            payload = .listExternalKeys(
                externalReaction: try fields.decodeIfPresent(String.self, forKey: .externalReaction),
                cursor: try fields.decodeIfPresent(String.self, forKey: .cursor)
            )
        case .setExternalReactionRecorded:
            let fields = try decoder.container(keyedBy: SetExternalReactionRecordedField.self)
            payload = .setExternalReactionRecorded(
                externalReaction: try fields.decodeIfPresent(String.self, forKey: .externalReaction),
                recorded: try fields.decodeIfPresent(Bool.self, forKey: .recorded)
            )
        case .setRecording:
            let fields = try decoder.container(keyedBy: SetRecordingField.self)
            payload = .setRecording(recorded: try fields.decodeIfPresent(Bool.self, forKey: .recorded))
        case .countSeen:
            let fields = try decoder.container(keyedBy: CountSeenField.self)
            payload = .countSeen(counts: try fields.decodeIfPresent([CountEntry].self, forKey: .counts))
        case .setCountingSeen:
            let fields = try decoder.container(keyedBy: SetCountingSeenField.self)
            payload = .setCountingSeen(counting: try fields.decodeIfPresent(Bool.self, forKey: .counting))
        case .setCaptureBarConfiguration:
            let fields = try decoder.container(keyedBy: SetCaptureBarConfigurationField.self)
            payload = .setCaptureBarConfiguration(
                captureBar: try fields.decodeIfPresent(CaptureBarConfiguration.Patch.self, forKey: .captureBar)
            )
        case .noteCopy:
            let fields = try decoder.container(keyedBy: NoteCopyField.self)
            payload = .noteCopy(
                pageURL: try fields.decodeIfPresent(String.self, forKey: .pageURL),
                pageTitle: try fields.decodeIfPresent(String.self, forKey: .pageTitle),
                time: try fields.decodeIfPresent(Double.self, forKey: .time)
            )
        case .setNotingClipboardOrigin:
            let fields = try decoder.container(keyedBy: SetNotingClipboardOriginField.self)
            payload = .setNotingClipboardOrigin(noting: try fields.decodeIfPresent(Bool.self, forKey: .noting))
        case .noteSiteCheck:
            let fields = try decoder.container(keyedBy: NoteSiteCheckField.self)
            payload = .noteSiteCheck(
                site: try fields.decodeIfPresent(String.self, forKey: .site),
                found: try fields.decodeIfPresent(String.self, forKey: .found)
            )
        }
        self.init(requestId: requestId, payload: payload)
    }

    package func encode(to encoder: Encoder) throws {
        var envelope = encoder.container(keyedBy: EnvelopeField.self)
        try envelope.encode(Self.currentVersion, forKey: .version)
        try envelope.encodeIfPresent(requestId, forKey: .requestId)
        try envelope.encode(payload.action, forKey: .action)
        switch payload {
        case .listReactions(let knownRevision):
            var fields = encoder.container(keyedBy: ListReactionsField.self)
            try fields.encodeIfPresent(knownRevision, forKey: .knownRevision)
        case .save(let reaction, let kind, let url, let title, let text, let pageURL, let pageTitle, let media, let product):
            var fields = encoder.container(keyedBy: SaveField.self)
            try fields.encodeIfPresent(reaction, forKey: .reaction)
            try fields.encodeIfPresent(kind, forKey: .kind)
            try fields.encodeIfPresent(url, forKey: .url)
            try fields.encodeIfPresent(title, forKey: .title)
            try fields.encodeIfPresent(text, forKey: .text)
            try fields.encodeIfPresent(pageURL, forKey: .pageURL)
            try fields.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try fields.encodeIfPresent(media, forKey: .media)
            try fields.encodeIfPresent(product, forKey: .product)
        case .recordExternalReaction(let externalReaction, let url, let title, let pageURL, let pageTitle, let media, let text, let postedAt, let silent):
            var fields = encoder.container(keyedBy: RecordExternalReactionField.self)
            try fields.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try fields.encodeIfPresent(url, forKey: .url)
            try fields.encodeIfPresent(title, forKey: .title)
            try fields.encodeIfPresent(pageURL, forKey: .pageURL)
            try fields.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try fields.encodeIfPresent(media, forKey: .media)
            try fields.encodeIfPresent(text, forKey: .text)
            try fields.encodeIfPresent(postedAt, forKey: .postedAt)
            try fields.encodeIfPresent(silent, forKey: .silent)
        case .withdrawExternalReaction(let externalReaction, let url, let title, let pageURL, let pageTitle):
            var fields = encoder.container(keyedBy: WithdrawExternalReactionField.self)
            try fields.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try fields.encodeIfPresent(url, forKey: .url)
            try fields.encodeIfPresent(title, forKey: .title)
            try fields.encodeIfPresent(pageURL, forKey: .pageURL)
            try fields.encodeIfPresent(pageTitle, forKey: .pageTitle)
        case .listExternalKeys(let externalReaction, let cursor):
            var fields = encoder.container(keyedBy: ListExternalKeysField.self)
            try fields.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try fields.encodeIfPresent(cursor, forKey: .cursor)
        case .setExternalReactionRecorded(let externalReaction, let recorded):
            var fields = encoder.container(keyedBy: SetExternalReactionRecordedField.self)
            try fields.encodeIfPresent(externalReaction, forKey: .externalReaction)
            try fields.encodeIfPresent(recorded, forKey: .recorded)
        case .setRecording(let recorded):
            var fields = encoder.container(keyedBy: SetRecordingField.self)
            try fields.encodeIfPresent(recorded, forKey: .recorded)
        case .countSeen(let counts):
            var fields = encoder.container(keyedBy: CountSeenField.self)
            try fields.encodeIfPresent(counts, forKey: .counts)
        case .setCountingSeen(let counting):
            var fields = encoder.container(keyedBy: SetCountingSeenField.self)
            try fields.encodeIfPresent(counting, forKey: .counting)
        case .setCaptureBarConfiguration(let captureBar):
            var fields = encoder.container(keyedBy: SetCaptureBarConfigurationField.self)
            try fields.encodeIfPresent(captureBar, forKey: .captureBar)
        case .noteCopy(let pageURL, let pageTitle, let time):
            var fields = encoder.container(keyedBy: NoteCopyField.self)
            try fields.encodeIfPresent(pageURL, forKey: .pageURL)
            try fields.encodeIfPresent(pageTitle, forKey: .pageTitle)
            try fields.encodeIfPresent(time, forKey: .time)
        case .setNotingClipboardOrigin(let noting):
            var fields = encoder.container(keyedBy: SetNotingClipboardOriginField.self)
            try fields.encodeIfPresent(noting, forKey: .noting)
        case .noteSiteCheck(let site, let found):
            var fields = encoder.container(keyedBy: NoteSiteCheckField.self)
            try fields.encodeIfPresent(site, forKey: .site)
            try fields.encodeIfPresent(found, forKey: .found)
        }
    }
}
