// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Transport-agnostic request dispatcher for browser extensions.
///
/// Handles validation, CDN allowlists (via `BrowserCapturePlanner`), media download coordination,
/// `ItemStore` persistence, reaction-rate recording, announcements, and JSON reply encoding
/// without coupling to Chromium's 4-byte length-prefixed stdio framing.
package struct BrowserRequestDispatcher: Sendable {
    /// Typed capture result emitted by the dispatcher so callers and receipt logs can distinguish
    /// full saves from duplicates, superseded requests, partial failures, and queued fallbacks.
    package enum CaptureOutcome: String, Sendable, Equatable {
        case saved
        case duplicateSkipped
        case superseded
        case queuedMedia
        case partialFailure
        case linkFallback
    }

    /// The largest encoded reply accepted by a browser transport by default (1 MiB).
    package static let defaultMaximumReplySize = 1024 * 1024
    /// Per-page key-count cap keeping Scroll Rescue replies below the browser extension's 25,000-key ceiling.
    package static let maximumListedExternalKeys = 20_000
    /// The largest picture sent as it is stored. A browser accepts no reply over a
    /// megabyte, and a reply may carry a picture for each of nine reactions.
    package static let maximumStoredPictureSize = 64 * 1024
    /// The side, in pixels, of a picture sent to the browser: twice the size it is drawn at.
    package static let browserPictureSide = 64

    let resolveStore: @Sendable (HostSettings) throws -> (store: ItemStore, isStoreMissing: Bool)
    let settings: HostSettingsStore
    let symbolStyleOverride: (@Sendable () -> SymbolStyle)?
    let supportsClipboardOrigin: Bool
    let settingsDidChange: @Sendable () -> Void
    let pageCopyDidOccur: @Sendable (PageCopy) -> Void
    let downloader: MediaDownloader
    let rates: ReactionRateFile
    let ratesDidChange: @Sendable () -> Void
    let siteChecksDidChange: @Sendable () -> Void
    let application: SourceApplication?
    let itemsDidChange: @Sendable (URL, Reaction) -> Void
    let browserDidConnect: @Sendable (SourceApplication?) -> Void
    let picture: @Sendable (URL) -> Data?
    let pendingMediaQueue: @Sendable (URL) -> PendingMediaQueue?
    let pendingMediaDidChange: @Sendable () -> Void
    let receiptLog: @Sendable (URL) -> CaptureReceiptLog?
    let generationLedger: @Sendable (URL) -> ExternalReactionGenerationLedger?
    let backlogRescue: any BacklogRescuing
    private let subjectGate = ExternalReactionSubjectGate()

    init(
        resolveStore: @escaping @Sendable (HostSettings) throws -> (store: ItemStore, isStoreMissing: Bool),
        settings: HostSettingsStore,
        symbolStyle: (@Sendable () -> SymbolStyle)? = nil,
        supportsClipboardOrigin: Bool = false,
        settingsDidChange: @escaping @Sendable () -> Void = {},
        pageCopyDidOccur: @escaping @Sendable (PageCopy) -> Void = { _ in },
        downloader: MediaDownloader,
        rates: ReactionRateFile,
        ratesDidChange: @escaping @Sendable () -> Void = {},
        siteChecksDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (URL, Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = BrowserRequestDispatcher.storedPicture,
        pendingMediaQueue: @escaping @Sendable (URL) -> PendingMediaQueue? = { _ in nil },
        pendingMediaDidChange: @escaping @Sendable () -> Void = {},
        receiptLog: @escaping @Sendable (URL) -> CaptureReceiptLog? = { _ in nil },
        generationLedger: @escaping @Sendable (URL) -> ExternalReactionGenerationLedger? = { _ in nil },
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()
    ) {
        self.resolveStore = resolveStore
        self.settings = settings
        self.symbolStyleOverride = symbolStyle
        self.supportsClipboardOrigin = supportsClipboardOrigin
        self.settingsDidChange = settingsDidChange
        self.pageCopyDidOccur = pageCopyDidOccur
        self.downloader = downloader
        self.rates = rates
        self.ratesDidChange = ratesDidChange
        self.siteChecksDidChange = siteChecksDidChange
        self.application = application
        self.itemsDidChange = itemsDidChange
        self.browserDidConnect = browserDidConnect
        self.picture = picture
        self.pendingMediaQueue = pendingMediaQueue
        self.pendingMediaDidChange = pendingMediaDidChange
        self.receiptLog = receiptLog
        self.generationLedger = generationLedger
        self.backlogRescue = backlogRescue
    }

    init(
        store: ItemStore,
        isStoreMissing: Bool = false,
        settings: HostSettingsStore,
        symbolStyle: (@Sendable () -> SymbolStyle)? = nil,
        supportsClipboardOrigin: Bool = false,
        settingsDidChange: @escaping @Sendable () -> Void = {},
        pageCopyDidOccur: @escaping @Sendable (PageCopy) -> Void = { _ in },
        downloader: MediaDownloader,
        rates: ReactionRateFile,
        ratesDidChange: @escaping @Sendable () -> Void = {},
        siteChecksDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (Reaction) -> Void = { _ in },
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = BrowserRequestDispatcher.storedPicture,
        pendingMediaQueue: PendingMediaQueue? = nil,
        pendingMediaDidChange: @escaping @Sendable () -> Void = {},
        receiptLog: CaptureReceiptLog? = nil,
        generationLedger: ExternalReactionGenerationLedger? = nil,
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()
    ) {
        self.init(
            resolveStore: { _ in (store, isStoreMissing) },
            settings: settings,
            symbolStyle: symbolStyle,
            supportsClipboardOrigin: supportsClipboardOrigin,
            settingsDidChange: settingsDidChange,
            pageCopyDidOccur: pageCopyDidOccur,
            downloader: downloader,
            rates: rates,
            ratesDidChange: ratesDidChange,
            siteChecksDidChange: siteChecksDidChange,
            application: application,
            itemsDidChange: { _, reaction in itemsDidChange(reaction) },
            browserDidConnect: browserDidConnect,
            picture: picture,
            pendingMediaQueue: { _ in pendingMediaQueue },
            pendingMediaDidChange: pendingMediaDidChange,
            receiptLog: { _ in receiptLog },
            generationLedger: { _ in generationLedger },
            backlogRescue: backlogRescue
        )
    }

    static func storeResolver(
        settings: HostSettingsStore,
        storeDirectory: URL?,
        isStoreMissing: Bool,
        override: (@Sendable () -> (store: ItemStore, isStoreMissing: Bool))?
    ) -> @Sendable (HostSettings) throws -> (store: ItemStore, isStoreMissing: Bool) {
        if let override { return { _ in override() } }
        let cache = StoreCommand.StoreCache()
        return { loaded in
            let location = try storeDirectory.map(HostSettingsStore.explicitStoreLocation)
                ?? settings.storeLocation(settings: loaded)
            return (cache.store(at: location.directory), isStoreMissing || location.isMissing)
        }
    }

    /// A reaction's picture as it is stored, which the application writes as a PNG file
    /// 128 pixels square; nil for a file that is not PNG or is too large to send.
    package static func storedPicture(_ file: URL) -> Data? {
        // Asked of the file itself each time: an address keeps the sizes it has been told.
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        guard attributes?[.type] as? FileAttributeType == .typeRegular, let size = (attributes?[.size] as? NSNumber)?.intValue, size <= maximumStoredPictureSize,
              let data = try? file.dataIfPresent(), data.count <= maximumStoredPictureSize,
              ImageFormat.typeIdentifier(ofFileStartingWith: data) == "public.png"
        else { return nil }
        return data
    }

    /// Dispatches a decoded `BrowserRequest` and returns a `BrowserReply` with current `HostState`.
    package func dispatch(
        _ request: BrowserRequest,
        maximumReplySize: Int = BrowserRequestDispatcher.defaultMaximumReplySize
    ) async -> BrowserReply {
        browserDidConnect(application)
        let requestId = BrowserRequest.validRequestId(request.requestId)
        var currentSettings: HostSettings
        do {
            currentSettings = try settings.readResult().settings()
        } catch {
            HostLog.error("Reading host settings failed: \(String(describing: error))")
            let failure: BrowserRequestError
            switch request.payload {
            case .recordExternalReaction, .withdrawExternalReaction: failure = .notRecorded
            case .countSeen: failure = .notCounted
            case .noteSiteCheck: failure = .siteNotChecked
            case .noteCopy: failure = .originNotNoted
            case .setExternalReactionRecorded, .setRecording, .setCountingSeen, .setCaptureBarConfiguration,
                 .setNotingClipboardOrigin: failure = .settingNotKept
            default: failure = .storeFailed
            }
            return attachState(to: .failure(failure), requestId: requestId,
                               settings: HostSettingsStore.unavailableSettings, revision: nil)
        }
        let style = symbolStyleOverride?() ?? currentSettings.symbolStyle
        var reply: BrowserReply
        let currentRevision: String?

        let needsStore: Bool
        switch request.payload {
        case .listReactions, .save, .recordExternalReaction, .withdrawExternalReaction, .listExternalKeys:
            needsStore = true
        case .setExternalReactionRecorded, .setRecording, .countSeen, .setCountingSeen,
             .setCaptureBarConfiguration, .noteCopy, .setNotingClipboardOrigin, .noteSiteCheck:
            needsStore = false
        }

        if needsStore {
            let store: ItemStore
            let isStoreMissing: Bool
            do {
                (store, isStoreMissing) = try resolveStore(currentSettings)
            } catch {
                HostLog.error("Opening the store failed: \(String(describing: error))")
                return attachState(to: .failure(.storing(error)), requestId: requestId,
                                   settings: currentSettings, revision: nil)
            }
            if isStoreMissing {
                reply = .failure(.storeMissing)
                currentRevision = nil
            } else if store.isBeingMoved() {
                reply = .failure(.storeBeingMoved)
                currentRevision = nil
            } else {
                _ = try? store.prepareReactions()
                let storeReactions = store.reactions()
                let computedRevision = Self.revision(of: storeReactions, style: style, in: store)
                currentRevision = computedRevision
                let answered = await answer(
                    to: request,
                    in: store,
                    reactions: storeReactions,
                    style: style,
                    currentRevision: computedRevision,
                    settings: currentSettings,
                    requestId: requestId,
                    maximumReplySize: maximumReplySize
                )
                reply = answered.reply
                currentSettings = answered.settings
            }
        } else {
            currentRevision = nil
            let answered = await answer(
                to: request,
                in: nil,
                reactions: [],
                style: style,
                currentRevision: nil,
                settings: currentSettings,
                requestId: requestId,
                maximumReplySize: maximumReplySize
            )
            reply = answered.reply
            currentSettings = answered.settings
        }

        // The browser shows which sites are not found when it lists the reactions, as its
        // popup does on opening, and after a check, which may have changed which they are.
        let sitesNotFound: [SiteNotFound]?
        switch request.payload {
        case .listReactions, .noteSiteCheck:
            sitesNotFound = settings.siteChecksFile.sitesNotFound(among: currentSettings.recordingChoice.recordedSites)
        default:
            sitesNotFound = nil
        }
        return attachState(
            to: reply,
            requestId: requestId,
            settings: currentSettings,
            revision: currentRevision,
            sitesNotFound: sitesNotFound
        )
    }

    private struct RequestIdentifierEnvelope: Decodable {
        let requestId: String?
    }

    /// Decodes a raw JSON message and dispatches it, returning a `BrowserReply`.
    package func dispatch(
        message: Data,
        maximumReplySize: Int = BrowserRequestDispatcher.defaultMaximumReplySize
    ) async -> BrowserReply {
        let refusal: BrowserRequestError
        if message.isEmpty || message.count > NativeMessageFraming.maximumMessageSize {
            refusal = .unreadable
        } else {
            do {
                return await dispatch(
                    try StoreCodec.decoder.decode(BrowserRequest.self, from: message),
                    maximumReplySize: maximumReplySize
                )
            } catch {
                // A request of another version, or naming an action this version does not
                // define, is refused as that; anything else could not be read.
                refusal = error as? BrowserRequestError ?? .unreadable
            }
        }
        let fallbackRequestId: String?
        if !message.isEmpty, message.count <= NativeMessageFraming.maximumMessageSize,
           let envelope = try? StoreCodec.decoder.decode(RequestIdentifierEnvelope.self, from: message) {
            fallbackRequestId = BrowserRequest.validRequestId(envelope.requestId)
        } else {
            fallbackRequestId = nil
        }
        browserDidConnect(application)
        return attachState(to: .failure(refusal), requestId: fallbackRequestId,
                           settings: settings.read(), revision: nil)
    }

    /// Decodes a raw JSON request payload, dispatches it, and returns the encoded JSON reply.
    package func dispatch(data: Data, maximumReplySize: Int = BrowserRequestDispatcher.defaultMaximumReplySize) async -> Data {
        let reply = await dispatch(message: data, maximumReplySize: maximumReplySize)
        return Self.encode(reply, maximumSize: maximumReplySize)
    }

    /// The store's reactions as the browser draws them.
    package func browserReactions() -> [BrowserReaction] {
        guard let loaded = try? settings.readResult().settings(),
              let (store, isStoreMissing) = try? resolveStore(loaded),
              !isStoreMissing, !store.isBeingMoved() else { return [] }
        return browserReactions(from: store.reactions(), style: symbolStyleOverride?() ?? loaded.symbolStyle, in: store)
    }

    /// A short deterministic 64-bit FNV-1a digest of the button reactions and style as
    /// metadata (without reading/encoding artwork image bytes).
    package static func revision(of reactions: [Reaction], style: SymbolStyle, in store: ItemStore) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ bytes: some Sequence<UInt8>) {
            for byte in bytes {
                hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            }
        }
        func mixField(_ string: String) {
            mix(string.utf8)
            mix([0])
        }

        mixField(style.rawValue)
        for reaction in reactions.filter(\.isPinnedToButton).prefix(Reaction.maximumCount) {
            mixField(reaction.id.rawValue)
            mixField(reaction.title)
            mixField(reaction.emoji ?? "")
            mixField(reaction.icon.name)
            mixField(reaction.icon.tint.rawValue)
            mixField(reaction.hasImage ? "1" : "0")
            if reaction.hasImage {
                mixField(imageFingerprint(of: store.imageFile(of: reaction)))
            }
            mix([1])
        }
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    private static let replyEncoder = JSONEncoder()

    /// Encodes a `BrowserReply` as JSON, omitting reaction pictures or falling back to an error
    /// reply if the serialized payload exceeds `maximumSize`.
    package static func encode(_ reply: BrowserReply, maximumSize: Int = defaultMaximumReplySize) -> Data {
        let encoder = replyEncoder
        let encoded = (try? encoder.encode(reply)) ?? Data(#"{"ok":false,"error":"The reply could not be written."}"#.utf8)
        if encoded.count <= maximumSize { return encoded }
        if var trimmedReactions = reply.reactions {
            for index in trimmedReactions.indices { trimmedReactions[index].picture = nil }
            var trimmed = reply
            trimmed.reactions = trimmedReactions
            if let fallback = try? encoder.encode(trimmed), fallback.count <= maximumSize {
                HostLog.error("Native reply exceeded \(maximumSize) bytes (\(encoded.count)); omitted reaction pictures.")
                return fallback
            }
        }
        HostLog.error("Native reply exceeded \(maximumSize) bytes (\(encoded.count)).")
        let tooLarge = BrowserReply(ok: false, requestId: reply.requestId, error: "The reply was too large for the browser.")
        return (try? encoder.encode(tooLarge)) ?? Data(#"{"ok":false,"error":"The reply was too large for the browser."}"#.utf8)
    }

    // MARK: - Private Helpers

    private func attachState(
        to reply: BrowserReply,
        requestId: String? = nil,
        settings currentSettings: HostSettings,
        revision: String?,
        sitesNotFound: [SiteNotFound]? = nil
    ) -> BrowserReply {
        var result = reply
        result.requestId = requestId ?? reply.requestId
        let choice = currentSettings.recordingChoice
        result.state = HostState(
            revision: revision,
            recordedExternalReactions: choice.recorded.map(\.rawValue).sorted(),
            recordsExternalReactions: choice.isRecording,
            includedExternalReactions: choice.included.map(\.rawValue).sorted(),
            countsPostsSeen: choice.countsPostsSeen,
            captureBar: currentSettings.captureBar,
            notesClipboardOrigin: supportsClipboardOrigin && currentSettings.notesClipboardOrigin,
            discordSaveEmoji: HostSettings.normalizedDiscordSaveEmoji(currentSettings.discordSaveEmoji),
            discordIncludeDirectMessages: currentSettings.discordIncludeDirectMessages,
            actions: performedActions.map(\.rawValue),
            sitesNotFound: sitesNotFound?.map(HostState.SiteNotFound.init),
            sitePreservationTiers: sitesNotFound == nil ? nil : Dictionary(
                uniqueKeysWithValues: SitePreservationPolicy.all.map { ($0.site.rawValue, $0.tier.rawValue) }
            )
        )
        return result
    }

    /// The actions this host performs now, which every reply names.
    private var performedActions: [BrowserRequest.Action] {
        BrowserRequest.Action.allCases.filter { action in
            switch action {
            case .noteCopy, .setNotingClipboardOrigin:
                supportsClipboardOrigin
            case .listExternalKeys:
                backlogRescue.isAvailable
            case .listReactions, .save, .recordExternalReaction, .withdrawExternalReaction, .setExternalReactionRecorded,
                 .setRecording, .countSeen, .setCountingSeen, .setCaptureBarConfiguration, .noteSiteCheck:
                true
            }
        }
    }

    private func browserReactions(from reactions: [Reaction], style: SymbolStyle, in store: ItemStore) -> [BrowserReaction] {
        // The browser offers the pinned button reactions (up to 9); archive-only buckets and
        // external reactions do not occupy button/toolbar slots.
        reactions.filter(\.isPinnedToButton).prefix(Reaction.maximumCount).map { reaction in
            let picture: String?
            switch ReactionFace.of(reaction, style: style, store: store) {
            case .picture(let file):
                let root = store.rootDirectory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                let path = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                picture = (path.count > root.count && path.starts(with: root) ? self.picture(file) : nil).map { "data:image/png;base64,\($0.base64EncodedString())" }
            case .emoji:
                picture = nil
            case .icon(let icon):
                picture = (ReactionIconSet.svg(named: icon.name, fill: icon.tint.hexadecimal)
                    ?? ReactionIconSet.svg(named: "mood-smile", fill: icon.tint.hexadecimal))
                    .map { "data:image/svg+xml;base64,\(Data($0.utf8).base64EncodedString())" }
            }
            let menuTitle = style == .emoji ? reaction.emoji.map { "\($0) \(reaction.title)" } ?? reaction.title : reaction.title
            return BrowserReaction(id: reaction.id.rawValue, title: reaction.title, symbol: reaction.emoji ?? "•", menuTitle: menuTitle, picture: picture)
        }
    }

    /// Cheap file metadata fingerprint for custom reaction artwork so unchanged revisions
    /// avoid image decoding, resizing, and base64 encoding.
    private static func imageFingerprint(of url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        let fileID = PlatformFileIdentity.of(url)?.file ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let modifiedUs = (attributes?[.modificationDate] as? Date).map { Int64(($0.timeIntervalSince1970 * 1_000_000).rounded()) } ?? -1
        return "\(fileID):\(size):\(modifiedUs)"
    }

    private func mutateSettings(
        current: HostSettings,
        _ update: (inout HostSettings) -> Void
    ) -> (reply: BrowserReply, settings: HostSettings) {
        do {
            let updated = try settings.mutate { stored in
                update(&stored)
                return stored
            }
            settingsDidChange()
            return (BrowserReply(ok: true), updated)
        } catch {
            HostLog.error("Persisting host setting failed: \(String(describing: error))")
            return (.failure(.settingNotKept), current)
        }
    }

    private static func jsonEncodedByteCount(_ string: String, encoder: JSONEncoder) -> Int {
        var bytes = 2 // surrounding quotes
        for byte in string.utf8 {
            if byte == 0x2F || byte == 0x22 || byte == 0x5C {
                // Foundation's JSONEncoder escapes `/`, `"`, and `\` with a leading backslash.
                bytes += 2
            } else if byte >= 0x20 && byte < 0x7F {
                bytes += 1
            } else {
                // Fall back to exact Foundation encoding for control or non-ASCII bytes.
                return (try? encoder.encode(string).count) ?? (string.utf8.count * 6 + 2)
            }
        }
        return bytes
    }

    /// Packs sorted keys strictly after `cursor` into one page whose full JSON-encoded reply
    /// (including `requestId`, `state`, `nextCursor`, and `JSONEncoder` escaping) stays within `maximumSize`.
    package static func paginateExternalKeys(
        _ sortedKeys: [String],
        cursor: String?,
        requestId: String? = nil,
        maximumSize: Int = defaultMaximumReplySize,
        maximumKeys: Int = maximumListedExternalKeys,
        buildReply: (_ pageKeys: [String], _ nextCursor: String?) -> BrowserReply
    ) -> BrowserReply {
        let startIndex: Int
        if let cursor, !cursor.isEmpty {
            startIndex = sortedKeys.firstIndex(where: { $0 > cursor }) ?? sortedKeys.endIndex
        } else {
            startIndex = sortedKeys.startIndex
        }
        guard startIndex < sortedKeys.endIndex else {
            return buildReply([], nil)
        }
        let remaining = sortedKeys[startIndex...]
        let encoder = replyEncoder
        let emptyNoCursor = (try? encoder.encode(buildReply([], nil)).count) ?? (maximumSize + 1)

        var selected: [String] = []
        selected.reserveCapacity(min(remaining.count, min(maximumKeys, 16_384)))
        var runningKeyBytes = 0
        var index = remaining.startIndex
        while index < remaining.endIndex && selected.count < maximumKeys {
            let key = remaining[index]
            let elemBytes = jsonEncodedByteCount(key, encoder: encoder)
            let commaBytes = selected.isEmpty ? 0 : 1
            let hasMoreAfter = remaining.index(after: index) < remaining.endIndex
            let cursorOverhead = hasMoreAfter ? (14 + elemBytes) : 0 // `,"nextCursor":` + encoded key
            if emptyNoCursor + runningKeyBytes + commaBytes + elemBytes + cursorOverhead > maximumSize {
                if remaining.count <= maximumKeys {
                    var totalBytes = emptyNoCursor + runningKeyBytes
                    var checkIndex = index
                    var comma = selected.isEmpty ? 0 : 1
                    var fitsAll = true
                    while checkIndex < remaining.endIndex {
                        totalBytes += comma + jsonEncodedByteCount(remaining[checkIndex], encoder: encoder)
                        if totalBytes > maximumSize {
                            fitsAll = false
                            break
                        }
                        comma = 1
                        checkIndex = remaining.index(after: checkIndex)
                    }
                    if fitsAll {
                        let fullCandidate = buildReply(Array(remaining), nil)
                        if let encoded = try? encoder.encode(fullCandidate), encoded.count <= maximumSize {
                            return fullCandidate
                        }
                    }
                }
                break
            }
            selected.append(key)
            runningKeyBytes += commaBytes + elemBytes
            index = remaining.index(after: index)
        }

        var nextCursor: String? = (index < remaining.endIndex) ? selected.last : nil
        while !selected.isEmpty {
            let candidate = buildReply(selected, nextCursor)
            if let encoded = try? encoder.encode(candidate), encoded.count <= maximumSize {
                return candidate
            }
            selected.removeLast()
            nextCursor = selected.last
        }
        return BrowserReply(ok: false, requestId: requestId, error: "The reply was too large for the browser.")
    }

    private func answer(
        to request: BrowserRequest,
        in store: ItemStore?,
        reactions storeReactions: [Reaction],
        style: SymbolStyle,
        currentRevision: String?,
        settings currentSettings: HostSettings,
        requestId: String?,
        maximumReplySize: Int
    ) async -> (reply: BrowserReply, settings: HostSettings) {
        let validated: ValidatedBrowserRequest
        do {
            validated = try BrowserCapturePlanner.validate(request) { storeReactions }
        } catch let error as BrowserRequestError {
            return (.failure(error), currentSettings)
        } catch {
            return (.failure(.storeFailed), currentSettings)
        }

        switch validated {
        case .listReactions(let knownRevision):
            guard let store else { return (.failure(.storeFailed), currentSettings) }
            if let knownRevision, let currentRevision, knownRevision == currentRevision {
                return (BrowserReply(ok: true), currentSettings)
            }
            return (BrowserReply(ok: true, reactions: browserReactions(from: storeReactions, style: style, in: store)), currentSettings)

        case .save(let reaction, let plan):
            guard let store else { return (.failure(.storeFailed), currentSettings) }
            do {
                return (try await save(plan: plan, reaction: reaction, in: store), currentSettings)
            } catch {
                HostLog.error("Storing a browser capture failed: \(String(describing: error))")
                recordReceipt(
                    CaptureReceipt(
                        method: .browserExtension,
                        reactionID: reaction.id,
                        itemKind: "item",
                        itemCount: 0,
                        outcome: .failed,
                        errorCode: CaptureReceipt.ErrorCategory.classify(error)
                    ),
                    in: store
                )
                return (.failure(.storing(error)), currentSettings)
            }

        case .recordExternalReaction(let event):
            guard let store else { return (.failure(.storeFailed), currentSettings) }
            guard currentSettings.recordingChoice.records(event.externalReaction) else {
                return (.failure(.notRecorded), currentSettings)
            }
            if event.externalReaction == .saveOnDiscord,
               DiscordAddress.isDirectMessageURL(event.subject.address),
               !currentSettings.discordIncludeDirectMessages {
                return (.failure(.notRecorded), currentSettings)
            }
            do {
                return (try await record(event, in: store), currentSettings)
            } catch {
                HostLog.error("Recording an external reaction failed: \(String(describing: error))")
                let reactionID = store.reaction(holding: event.externalReaction)?.id
                    ?? ReactionID(event.externalReaction.title)
                recordReceipt(
                    CaptureReceipt(
                        method: .externalReaction,
                        externalReaction: event.externalReaction.rawValue,
                        reactionID: reactionID,
                        itemKind: "item",
                        itemCount: 0,
                        outcome: .failed,
                        errorCode: CaptureReceipt.ErrorCategory.classify(error)
                    ),
                    in: store
                )
                return (.failure(.storing(error)), currentSettings)
            }

        case .withdrawExternalReaction(let event):
            guard let store else { return (.failure(.storeFailed), currentSettings) }
            guard currentSettings.recordingChoice.records(event.externalReaction) else {
                return (.failure(.notRecorded), currentSettings)
            }
            do {
                return (try await withdraw(event, in: store), currentSettings)
            } catch {
                HostLog.error("Withdrawing an external reaction failed: \(String(describing: error))")
                return (.failure(.storing(error)), currentSettings)
            }

        case .listExternalKeys(let external, let cursor):
            guard let store else { return (.failure(.storeFailed), currentSettings) }
            guard backlogRescue.isAvailable else {
                return (.failure(.backlogRescueUnavailable), currentSettings)
            }
            let sortedKeys = store.recordedSubjectKeys(of: external)
            let pageReply = Self.paginateExternalKeys(
                sortedKeys,
                cursor: cursor,
                requestId: requestId,
                maximumSize: maximumReplySize
            ) { pageKeys, nextCursor in
                attachState(
                    to: BrowserReply(ok: true, requestId: requestId, keys: pageKeys, nextCursor: nextCursor),
                    requestId: requestId,
                    settings: currentSettings,
                    revision: currentRevision
                )
            }
            return (pageReply, currentSettings)

        case .setExternalReactionRecorded(let external, let recorded):
            return mutateSettings(current: currentSettings) { $0.recordingChoice.setIncluded(external, recorded) }

        case .setRecording(let recorded):
            return mutateSettings(current: currentSettings) { $0.recordsExternalReactions = recorded }

        case .countSeen(let counts):
            guard currentSettings.countsPostsSeen else { return (.failure(.notCounted), currentSettings) }
            do {
                try rates.add(counts)
                ratesDidChange()
                return (BrowserReply(ok: true), currentSettings)
            } catch {
                HostLog.error("Adding to reaction rate counts failed: \(String(describing: error))")
                return (.failure(.storeFailed), currentSettings)
            }

        case .setCountingSeen(let counting):
            return mutateSettings(current: currentSettings) { $0.countsPostsSeen = counting }

        case .noteSiteCheck(let site, let finding, let day):
            guard currentSettings.recordingChoice.recordedSites.contains(site) else {
                return (.failure(.siteNotChecked), currentSettings)
            }
            do {
                if try settings.siteChecksFile.note(finding, on: site, day: day) { siteChecksDidChange() }
                return (BrowserReply(ok: true), currentSettings)
            } catch {
                HostLog.error("Adding to the checks of sites failed: \(String(describing: error))")
                return (.failure(.storeFailed), currentSettings)
            }

        case .setCaptureBarConfiguration(let patch):
            return mutateSettings(current: currentSettings) { $0.captureBar.apply(patch) }

        case .noteCopy(var copy):
            guard supportsClipboardOrigin, currentSettings.notesClipboardOrigin else {
                return (.failure(.originNotNoted), currentSettings)
            }
            // Exclude Discord DM page attribution unless the user explicitly opted in to DMs.
            if !currentSettings.discordIncludeDirectMessages, DiscordAddress.isDirectMessageURL(copy.pageURL) {
                return (BrowserReply(ok: true), currentSettings)
            }
            copy.application = application
            pageCopyDidOccur(copy)
            return (BrowserReply(ok: true), currentSettings)

        case .setNotingClipboardOrigin(let noting):
            guard supportsClipboardOrigin else { return (.failure(.settingNotKept), currentSettings) }
            return mutateSettings(current: currentSettings) { $0.notesClipboardOrigin = noting }
        }
    }

    /// Records an external reaction that was given. One already on record is left as it
    /// is, and the reply then names nothing stored.
    ///
    /// Executes `SitePreservationPolicy` for the site: keeps media copies up to the site's
    /// cap, retains post/message text alongside media whenever `keepsWordsAlongsideMedia` is
    /// true, queues retryable failures (including partial failures), and marks permanently
    /// rejected media on the saved anchor item so partial loss is never silent.
    private func record(_ event: ExternalReactionEvent, in store: ItemStore) async throws -> BrowserReply {
        let policy = SitePreservationPolicy.policy(for: event.externalReaction)
        let storeKey = NativeMessagingHost.storePath(of: store.rootDirectory)
        let ledger = generationLedger(store.rootDirectory)
        let captureID = UUID()
        let myGeneration = await subjectGate.stamp(reaction: event.externalReaction, subjectKey: event.subject.key)
        let crossGeneration: UInt64?
        do {
            if let ledger {
                crossGeneration = try ledger.stamp(
                    storeKey: storeKey, reaction: event.externalReaction, subjectKey: event.subject.key
                )
            } else {
                crossGeneration = nil
            }
        } catch {
            await subjectGate.abandon(reaction: event.externalReaction, subjectKey: event.subject.key)
            throw error
        }
        var copies: [ExternalReaction.Copy] = []
        var downloadDirectories: [URL] = []
        let alreadyOnRecord = store.isOnRecord(event.subject, of: event.externalReaction)
        let downloads = alreadyOnRecord ? [] : event.media
        let batch = await downloader.attachments(downloads)
        defer {
            for directory in downloadDirectories { try? FileManager.default.removeItem(at: directory) }
            withExtendedLifetime(batch) {}
        }
        var retryableDownloads: [BrowserMediaDownload] = []
        var permanentFailures: [BrowserMediaDownload] = []
        var discordFailedAttachmentCount = 0
        for (download, result) in zip(downloads, batch.outcomes) {
            switch result {
            case .succeeded(.image(let data, let typeIdentifier)):
                copies.append(.image(data, typeIdentifier: typeIdentifier, address: download.durableSourceURL))
            case .succeeded(.video(let file)):
                downloadDirectories.append(file.deletingLastPathComponent())
                copies.append(.video(file: file, address: download.durableSourceURL))
            case .retryableFailure:
                if event.externalReaction == .saveOnDiscord || DiscordAddress.containsSignedAttachmentToken(download.url) {
                    discordFailedAttachmentCount += 1
                } else {
                    retryableDownloads.append(download)
                }
            case .permanentRejection:
                if event.externalReaction == .saveOnDiscord || DiscordAddress.containsSignedAttachmentToken(download.url) {
                    discordFailedAttachmentCount += 1
                } else {
                    permanentFailures.append(download)
                }
            case .cancelled:
                break
            }
        }
        let succeededMediaCount = copies.count
        if event.externalReaction == .saveOnDiscord {
            let failureNote = Self.discordFailureNote(for: discordFailedAttachmentCount)
            if let words = event.words, !words.isEmpty {
                let body = failureNote.map { "\(words)\n\n\($0)" } ?? words
                copies.insert(.words(body), at: 0)
            } else if let failureNote {
                copies.append(.words(failureNote))
            }
        } else if policy.keepsWordsAlongsideMedia, let words = event.words, !words.isEmpty {
            // Append post text alongside any downloaded media so media remains the primary item
            // while full post prose is preserved and stacked via SubjectKey.
            copies.append(.words(words))
        }

        let needsAnchorFingerprint = !retryableDownloads.isEmpty || !permanentFailures.isEmpty || discordFailedAttachmentCount > 0
        let latestGeneration = await subjectGate.acquire(reaction: event.externalReaction, subjectKey: event.subject.key)
        let items: [Item]
        let anchorItem: Item?
        let anchorFingerprint: ItemStore.PlaceholderFingerprint?
        let wasSuperseded: Bool
        do {
            guard latestGeneration == myGeneration else {
                await subjectGate.release(reaction: event.externalReaction, subjectKey: event.subject.key)
                let reactionID = store.reaction(holding: event.externalReaction)?.id
                    ?? ReactionID(event.externalReaction.title)
                recordReceipt(
                    CaptureReceipt(
                        method: .externalReaction,
                        externalReaction: event.externalReaction.rawValue,
                        reactionID: reactionID,
                        itemKind: "item",
                        itemCount: 0,
                        outcome: .superseded
                    ),
                    in: store
                )
                return BrowserReply(ok: true)
            }
            (items, anchorItem, anchorFingerprint, wasSuperseded) = try await Self.waitingForDownloads {
                () throws -> ([Item], Item?, ItemStore.PlaceholderFingerprint?, Bool) in
                let recorded = try store.recordAtomically(
                    event.externalReaction,
                    givenTo: event.subject,
                    title: event.title,
                    pageURL: event.pageURL,
                    pageTitle: event.pageTitle,
                    copies: copies,
                    application: application,
                    date: event.postedAt ?? Date(),
                    captureID: captureID,
                    reactionGeneration: crossGeneration ?? myGeneration,
                    shouldPublishUnderLock: {
                        if let ledger, let crossGeneration {
                            return try ledger.currentGeneration(
                                storeKey: storeKey, reaction: event.externalReaction, subjectKey: event.subject.key
                            ) == crossGeneration
                        }
                        return true
                    },
                    afterPublishUnderLock: { savedItems -> (Item?, ItemStore.PlaceholderFingerprint?) in
                        let anchor = Self.preferredAnchor(among: savedItems)
                        let fingerprint = (needsAnchorFingerprint ? anchor : nil).flatMap {
                            try? store.placeholderFingerprint(of: $0)
                        }
                        return (anchor, fingerprint)
                    }
                )
                return (recorded.items, recorded.outcome?.0, recorded.outcome?.1, recorded.wasSuperseded)
            }
            await subjectGate.release(reaction: event.externalReaction, subjectKey: event.subject.key)
        } catch {
            await subjectGate.release(reaction: event.externalReaction, subjectKey: event.subject.key)
            throw error
        }

        if wasSuperseded {
            let reactionID = store.reaction(holding: event.externalReaction)?.id
                ?? ReactionID(event.externalReaction.title)
            recordReceipt(
                CaptureReceipt(
                    method: .externalReaction,
                    externalReaction: event.externalReaction.rawValue,
                    reactionID: reactionID,
                    itemKind: "item",
                    itemCount: 0,
                    outcome: .superseded
                ),
                in: store
            )
            return BrowserReply(
                ok: true,
                captureSummary: CaptureOutcomeSummary(outcome: CaptureOutcome.superseded.rawValue, savedCount: 0)
            )
        }

        guard let first = items.first else {
            if let reaction = store.reaction(holding: event.externalReaction) {
                recordReceipt(
                    CaptureReceipt(
                        method: .externalReaction,
                        externalReaction: event.externalReaction.rawValue,
                        reactionID: reaction.id,
                        itemKind: "item",
                        itemCount: 0,
                        outcome: .duplicateSkipped,
                        skippedCount: 1
                    ),
                    in: store
                )
            }
            return BrowserReply(
                ok: true,
                captureSummary: CaptureOutcomeSummary(outcome: CaptureOutcome.duplicateSkipped.rawValue, savedCount: 0)
            )
        }
        var summary = CaptureOutcomeSummary(
            outcome: CaptureOutcome.saved.rawValue,
            savedCount: items.count
        )
        if let reaction = store.reaction(holding: event.externalReaction) {
            var enqueuedRetry = false
            if let anchorItem, let anchorFingerprint {
                Self.markPermanentMediaFailures(
                    permanentFailures,
                    discordOmittedCount: discordFailedAttachmentCount,
                    on: anchorItem.id,
                    reaction: reaction.id,
                    fingerprint: anchorFingerprint,
                    in: store
                )
                if !retryableDownloads.isEmpty {
                    let anchorIsLink: Bool
                    if case .link = anchorItem.payload { anchorIsLink = true } else { anchorIsLink = false }
                    // Replace only pure link fallbacks (or non-keepsWords fallbacks) when 0 media succeeded;
                    // keep .txt transcripts on keepsWords sites and keep already-saved sibling media.
                    let replacesPlaceholder = succeededMediaCount == 0
                        && (anchorIsLink || !policy.keepsWordsAlongsideMedia)
                    enqueuedRetry = enqueuePendingMedia(
                        captureID: captureID,
                        store: store,
                        reaction: reaction,
                        placeholder: anchorItem,
                        fingerprint: anchorFingerprint,
                        method: .externalReaction,
                        externalReaction: event.externalReaction,
                        subjectURL: event.subject.address,
                        subjectKey: event.subject.key,
                        title: event.title,
                        pageURL: event.pageURL,
                        pageTitle: event.pageTitle,
                        downloads: retryableDownloads,
                        replacesPlaceholder: replacesPlaceholder
                    )
                }
            }
            let queuedCount = enqueuedRetry ? retryableDownloads.count : 0
            let failedCount = permanentFailures.count + discordFailedAttachmentCount + (enqueuedRetry ? 0 : retryableDownloads.count)
            let omittedCount = queuedCount + failedCount
            let receiptOutcome: CaptureReceipt.Outcome
            if failedCount > 0 {
                receiptOutcome = .partialFailure
            } else if queuedCount > 0 {
                receiptOutcome = (succeededMediaCount == 0) ? .queuedMedia : .partialFailure
            } else if !downloads.isEmpty && succeededMediaCount == 0 {
                receiptOutcome = .linkFallback
            } else {
                receiptOutcome = .saved
            }
            summary = CaptureOutcomeSummary(
                outcome: Self.summaryOutcome(for: receiptOutcome),
                savedCount: items.count,
                queuedMediaCount: queuedCount,
                failedMediaCount: failedCount
            )
            recordReceipt(
                CaptureReceipt(
                    captureID: captureID,
                    method: .externalReaction,
                    externalReaction: event.externalReaction.rawValue,
                    reactionID: reaction.id,
                    itemUUIDs: items.compactMap { store.itemUUID(of: $0) },
                    itemKind: Self.stored(first.payload),
                    itemCount: items.count,
                    byteCount: Self.totalBytes(of: items, in: store),
                    outcome: receiptOutcome,
                    omittedMediaCount: omittedCount
                ),
                in: store
            )
            itemsDidChange(store.rootDirectory, reaction)
        }
        return BrowserReply(ok: true, saved: Self.stored(first.payload), captureSummary: summary)
    }

    private static func preferredAnchor(among items: [Item]) -> Item? {
        items.first(where: { item in
            switch item.payload {
            case .link, .text: true
            case .image, .file: false
            }
        }) ?? items.first
    }

    /// What a reply says was stored, of an item's payload.
    static func stored(_ payload: Item.Payload) -> String {
        switch payload {
        case .image: "image"
        case .file: "file"
        case .link: "link"
        case .text: "text"
        }
    }

    static func discordFailureNote(for failedAttachmentCount: Int) -> String? {
        guard failedAttachmentCount > 0 else { return nil }
        return failedAttachmentCount == 1
            ? "[Note: 1 Discord attachment could not be downloaded and may have expired.]"
            : "[Note: \(failedAttachmentCount) Discord attachments could not be downloaded and may have expired.]"
    }

    static func markPermanentMediaFailures(
        _ failures: [BrowserMediaDownload],
        discordOmittedCount: Int = 0,
        on itemID: ItemID,
        reaction: ReactionID,
        fingerprint: ItemStore.PlaceholderFingerprint,
        in store: ItemStore
    ) {
        guard !failures.isEmpty || discordOmittedCount > 0 else { return }
        let addresses = failures.map { DiscordAddress.sanitizingProvenanceURL($0.url) }
        let kinds = Dictionary(
            failures.map { (DiscordAddress.sanitizingProvenanceURL($0.url).absoluteString, $0.media.rawValue) },
            uniquingKeysWith: { first, _ in first }
        )
        _ = try? store.markMediaNotFetched(
            itemID,
            reaction: reaction,
            fingerprint: fingerprint,
            addresses: addresses,
            kinds: kinds,
            omittedCount: discordOmittedCount > 0 ? discordOmittedCount : nil
        )
    }

    /// The pauses before trying again a change that waits for a store file to download from
    /// the cloud, which the store asked for when it refused the change. A reaction's record is
    /// a few hundred bytes; together they stay well inside the time the extension waits.
    static let downloadWaits: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]

    /// Runs `change`, and runs it again after each of `downloadWaits` while a file it needs is
    /// still downloading. The store's lock is not held between tries.
    static func waitingForDownloads<Value>(
        _ change: () throws -> Value
    ) async throws -> Value {
        for wait in downloadWaits {
            do {
                return try change()
            } catch StoreError.notDownloaded {
                try await Task.sleep(for: wait)
            }
        }
        return try change()
    }

    /// Withdraws the record of an external reaction that was taken back, validating both
    /// in-process and cross-process generations inside the store lock so a delayed withdrawal
    /// can never undo a subsequent re-like.
    private func withdraw(_ event: ExternalReactionEvent, in store: ItemStore) async throws -> BrowserReply {
        let storeKey = NativeMessagingHost.storePath(of: store.rootDirectory)
        let ledger = generationLedger(store.rootDirectory)
        let myGeneration = await subjectGate.stamp(reaction: event.externalReaction, subjectKey: event.subject.key)
        let crossGeneration: UInt64?
        do {
            if let ledger {
                crossGeneration = try ledger.stamp(
                    storeKey: storeKey, reaction: event.externalReaction, subjectKey: event.subject.key
                )
            } else {
                crossGeneration = nil
            }
        } catch {
            await subjectGate.abandon(reaction: event.externalReaction, subjectKey: event.subject.key)
            throw error
        }
        let latestGeneration = await subjectGate.acquire(reaction: event.externalReaction, subjectKey: event.subject.key)
        let withdrawn: (removedCount: Int, removedUUIDs: [UUID], wasSuperseded: Bool)
        do {
            guard latestGeneration == myGeneration else {
                await subjectGate.release(reaction: event.externalReaction, subjectKey: event.subject.key)
                return BrowserReply(ok: true, removed: 0)
            }
            withdrawn = try await Self.waitingForDownloads {
                () throws -> (Int, [UUID], Bool) in
                if let ledger, let crossGeneration {
                    try VerifiedPath.ensureDirectory(store.rootDirectory, create: true)
                    return try store.withStoreLock {
                        guard try ledger.currentGeneration(
                            storeKey: storeKey, reaction: event.externalReaction, subjectKey: event.subject.key
                        ) == crossGeneration else {
                            return (0, [], true)
                        }
                        let result = try store.withdrawDetailed(event.externalReaction, from: event.subject)
                        return (result.removedCount, result.removedUUIDs, false)
                    }
                }
                let result = try store.withdrawDetailed(event.externalReaction, from: event.subject)
                return (result.removedCount, result.removedUUIDs, false)
            }
            await subjectGate.release(reaction: event.externalReaction, subjectKey: event.subject.key)
        } catch {
            await subjectGate.release(reaction: event.externalReaction, subjectKey: event.subject.key)
            throw error
        }
        if withdrawn.wasSuperseded {
            return BrowserReply(ok: true, removed: 0)
        }
        if !withdrawn.removedUUIDs.isEmpty {
            receiptLog(store.rootDirectory)?.scrub(
                itemUUIDs: Set(withdrawn.removedUUIDs),
                storeID: store.identity,
                sessionKey: storeKey
            )
        }
        if withdrawn.removedCount > 0, let reaction = store.reaction(holding: event.externalReaction) {
            itemsDidChange(store.rootDirectory, reaction)
        }
        return BrowserReply(ok: true, removed: withdrawn.removedCount)
    }

    private func save(plan: BrowserCapturePlan, reaction: Reaction, in store: ItemStore) async throws -> BrowserReply {
        var downloadDirectories: [URL] = []

        let downloads: [BrowserMediaDownload] = switch plan {
        case .capture: []
        case .download(let download): [download]
        case .post(let post): post.media
        }
        let batch = await downloader.attachments(downloads)
        defer {
            for directory in downloadDirectories { try? FileManager.default.removeItem(at: directory) }
            withExtendedLifetime(batch) {}
        }
        let captures: [Capture]
        var failedDownloads: [BrowserMediaDownload] = []
        var permanentPostFailures: [BrowserMediaDownload] = []
        var discordFailedPostAttachments = 0
        var replacesPlaceholder = true
        switch plan {
        case .capture(let planned):
            captures = [planned]
        case .download(let download):
            let outcome = batch.outcomes[0]
            switch outcome {
            case .succeeded(.image(let data, let typeIdentifier)):
                captures = [download.capture(data: data, typeIdentifier: typeIdentifier)]
            case .succeeded(.video(let file)):
                downloadDirectories.append(file.deletingLastPathComponent())
                captures = [download.capture(file: file)]
            case .retryableFailure, .permanentRejection, .cancelled:
                guard let fallback = download.fallback else {
                    recordReceipt(
                        CaptureReceipt(
                            method: .browserExtension,
                            reactionID: reaction.id,
                            itemKind: download.media.rawValue,
                            itemCount: 0,
                            outcome: .failed,
                            errorCode: .mediaUnavailable
                        ),
                        in: store
                    )
                    return .failure(.mediaUnavailable)
                }
                if outcome.shouldRetry && !DiscordAddress.containsSignedAttachmentToken(download.url) {
                    failedDownloads = [download]
                }
                captures = [fallback]
            }
        case .post(let post):
            var postCaptures: [Capture] = []
            var failedAttachmentCount = 0
            for (download, result) in zip(post.media, batch.outcomes) {
                switch result {
                case .succeeded(.image(let data, let typeIdentifier)):
                    postCaptures.append(download.capture(data: data, typeIdentifier: typeIdentifier))
                case .succeeded(.video(let file)):
                    downloadDirectories.append(file.deletingLastPathComponent())
                    postCaptures.append(download.capture(file: file))
                case .retryableFailure:
                    failedAttachmentCount += 1
                    if !DiscordAddress.containsSignedAttachmentToken(download.url) {
                        failedDownloads.append(download)
                    }
                case .permanentRejection:
                    failedAttachmentCount += 1
                    if !DiscordAddress.containsSignedAttachmentToken(download.url) {
                        permanentPostFailures.append(download)
                    }
                case .cancelled:
                    failedAttachmentCount += 1
                }
            }
            let isDiscordMessage = DiscordAddress.message(from: post.url) != nil
            let safePostURL = DiscordAddress.sanitizingProvenanceURL(post.url)
            let safePageURL = post.pageURL.map(DiscordAddress.sanitizingProvenanceURL)

            if isDiscordMessage {
                failedDownloads = []
                permanentPostFailures = []
                discordFailedPostAttachments = failedAttachmentCount
                // Always preserve the message transcript alongside downloaded attachments so
                // "Save message" never drops prose when an attachment succeeds, and surface any
                // failed attachments explicitly without persisting signed CDN URLs.
                let failureNote = Self.discordFailureNote(for: failedAttachmentCount)
                if let text = post.text {
                    let body = failureNote.map { "\(text)\n\n\($0)" } ?? text
                    postCaptures.insert(
                        Capture(
                            content: .text(body),
                            sourceURL: safePostURL,
                            title: post.title,
                            pageURL: safePostURL,
                            pageTitle: nil,
                            product: post.product
                        ),
                        at: 0
                    )
                } else if postCaptures.isEmpty {
                    let fallbackTitle: String? = if let failureNote, let title = post.title {
                        "\(title) \(failureNote)"
                    } else {
                        post.title ?? failureNote
                    }
                    postCaptures.append(Capture(
                        content: .link(safePostURL),
                        sourceURL: safePostURL,
                        title: fallbackTitle,
                        pageURL: safePageURL ?? safePostURL,
                        pageTitle: post.pageTitle,
                        product: post.product
                    ))
                } else if let failureNote {
                    postCaptures.append(Capture(
                        content: .text(failureNote),
                        sourceURL: safePostURL,
                        title: post.title,
                        pageURL: safePostURL,
                        pageTitle: nil,
                        product: post.product
                    ))
                }
            } else if postCaptures.isEmpty {
                if let text = post.text {
                    postCaptures.append(Capture(
                        content: .text(text),
                        sourceURL: safePostURL,
                        title: post.title,
                        pageURL: safePostURL,
                        pageTitle: nil,
                        product: post.product
                    ))
                    // Keep post prose intact when retrying missing attachments.
                    replacesPlaceholder = false
                } else if !DiscordAddress.containsSignedAttachmentToken(post.url) {
                    postCaptures.append(Capture(
                        content: .link(safePostURL),
                        sourceURL: safePostURL,
                        title: post.title,
                        pageURL: safePageURL,
                        pageTitle: post.pageTitle,
                        product: post.product
                    ))
                } else if let safePageURL, !DiscordAddress.containsSignedAttachmentToken(post.pageURL ?? safePageURL) {
                    postCaptures.append(Capture(
                        content: .link(safePageURL),
                        sourceURL: safePageURL,
                        title: post.title,
                        pageURL: safePageURL,
                        pageTitle: post.pageTitle,
                        product: post.product
                    ))
                } else {
                    recordReceipt(
                        CaptureReceipt(
                            method: .browserExtension,
                            reactionID: reaction.id,
                            itemKind: "post",
                            itemCount: 0,
                            outcome: .failed,
                            errorCode: .mediaUnavailable
                        ),
                        in: store
                    )
                    return .failure(.mediaUnavailable)
                }
            } else {
                // Preserve post prose alongside downloaded media so manual post captures never
                // drop text when attachments succeed, and keep succeeded media on partial retries.
                if let text = post.text, !text.isEmpty {
                    postCaptures.append(Capture(
                        content: .text(text),
                        sourceURL: safePostURL,
                        title: post.title,
                        pageURL: safePostURL,
                        pageTitle: nil,
                        product: post.product
                    ))
                }
                replacesPlaceholder = false
            }
            captures = postCaptures
        }

        let date = Date()
        let captureID = UUID()
        var savedItems: [Item] = []
        var anchorItem: Item?
        var placeholderFingerprint: ItemStore.PlaceholderFingerprint?
        let needsFingerprint = !failedDownloads.isEmpty || !permanentPostFailures.isEmpty || discordFailedPostAttachments > 0
        for capture in captures {
            let item = try store.save(capture, reaction: reaction, method: .browserExtension, application: application, date: date)
            savedItems.append(item)
        }
        if needsFingerprint {
            anchorItem = Self.preferredAnchor(among: savedItems)
            placeholderFingerprint = anchorItem.flatMap { try? store.placeholderFingerprint(of: $0) }
        }
        var enqueuedRetry = false
        if let placeholder = anchorItem, let placeholderFingerprint {
            Self.markPermanentMediaFailures(
                permanentPostFailures,
                discordOmittedCount: discordFailedPostAttachments,
                on: placeholder.id,
                reaction: reaction.id,
                fingerprint: placeholderFingerprint,
                in: store
            )
            if !failedDownloads.isEmpty {
                enqueuedRetry = enqueuePendingMedia(
                    captureID: captureID,
                    store: store,
                    reaction: reaction,
                    placeholder: placeholder,
                    fingerprint: placeholderFingerprint,
                    method: .browserExtension,
                    externalReaction: nil,
                    subjectURL: nil,
                    subjectKey: nil,
                    title: failedDownloads.first?.title,
                    pageURL: failedDownloads.first?.durablePageURL,
                    pageTitle: failedDownloads.first?.pageTitle,
                    product: failedDownloads.first?.product,
                    downloads: failedDownloads,
                    replacesPlaceholder: replacesPlaceholder
                )
            }
        }
        let queuedCount = enqueuedRetry ? failedDownloads.count : 0
        let failedCount = permanentPostFailures.count + discordFailedPostAttachments + (enqueuedRetry ? 0 : failedDownloads.count)
        let omittedCount = queuedCount + failedCount
        let usedDownloadFallback: Bool = {
            if case .download = plan, let outcome = batch.outcomes.first {
                if case .succeeded = outcome { return false }
                return true
            }
            return false
        }()
        let receiptOutcome: CaptureReceipt.Outcome
        if failedCount > 0 {
            receiptOutcome = .partialFailure
        } else if queuedCount > 0 {
            receiptOutcome = .queuedMedia
        } else if usedDownloadFallback {
            receiptOutcome = .linkFallback
        } else {
            receiptOutcome = .saved
        }
        let summary = CaptureOutcomeSummary(
            outcome: Self.summaryOutcome(for: receiptOutcome),
            savedCount: savedItems.count,
            queuedMediaCount: queuedCount,
            failedMediaCount: failedCount + (usedDownloadFallback && queuedCount == 0 && failedCount == 0 ? 1 : 0)
        )
        if let first = savedItems.first {
            recordReceipt(
                CaptureReceipt(
                    captureID: captureID,
                    method: .browserExtension,
                    reactionID: reaction.id,
                    itemUUIDs: savedItems.compactMap { store.itemUUID(of: $0) },
                    itemKind: Self.stored(first.payload),
                    itemCount: savedItems.count,
                    byteCount: Self.totalBytes(of: savedItems, in: store),
                    outcome: receiptOutcome,
                    omittedMediaCount: omittedCount
                ),
                in: store
            )
        }
        itemsDidChange(store.rootDirectory, reaction)
        return BrowserReply(
            ok: true,
            saved: savedItems.first.map { Self.stored($0.payload) },
            captureSummary: summary
        )
    }

    private static func summaryOutcome(for receiptOutcome: CaptureReceipt.Outcome) -> String {
        switch receiptOutcome {
        case .saved, .upgradedFromQueue, .importedSummary, .failed:
            return CaptureOutcome.saved.rawValue
        case .duplicateSkipped:
            return CaptureOutcome.duplicateSkipped.rawValue
        case .superseded:
            return CaptureOutcome.superseded.rawValue
        case .queuedMedia:
            return CaptureOutcome.queuedMedia.rawValue
        case .partialFailure:
            return CaptureOutcome.partialFailure.rawValue
        case .linkFallback:
            return CaptureOutcome.linkFallback.rawValue
        }
    }

    private func recordReceipt(_ receipt: CaptureReceipt, in store: ItemStore) {
        receiptLog(store.rootDirectory)?.append(
            receipt,
            storeID: store.identity,
            sessionKey: NativeMessagingHost.storePath(of: store.rootDirectory)
        )
    }

    static func totalBytes(of items: [Item], in store: ItemStore) -> Int64 {
        items.reduce(Int64(0)) { sum, item in
            let size = (try? FileManager.default.attributesOfItem(
                atPath: store.fileURL(of: item).nativePath
            )[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }

    @discardableResult
    private func enqueuePendingMedia(
        captureID: UUID = UUID(),
        store: ItemStore,
        reaction: Reaction,
        placeholder: Item,
        fingerprint: ItemStore.PlaceholderFingerprint,
        method: Provenance.Method,
        externalReaction: ExternalReaction?,
        subjectURL: URL?,
        subjectKey: String? = nil,
        title: String?,
        pageURL: URL?,
        pageTitle: String?,
        product: ProductSnapshot? = nil,
        downloads: [BrowserMediaDownload],
        replacesPlaceholder: Bool = true
    ) -> Bool {
        let persistableDownloads = downloads.filter { !DiscordAddress.containsSignedAttachmentToken($0.url) }
        guard !persistableDownloads.isEmpty, let queue = pendingMediaQueue(store.rootDirectory) else { return false }
        let now = Date()
        let job = PendingMediaJob(
            captureID: captureID,
            storePath: NativeMessagingHost.storePath(of: store.rootDirectory),
            reactionIdentifier: reaction.id,
            placeholderItemIdentifier: placeholder.id,
            placeholderFingerprint: fingerprint,
            captureDateMilliseconds: placeholder.captureDate.unixMilliseconds,
            method: method,
            externalReactionRawValue: externalReaction?.rawValue,
            subjectURL: subjectURL,
            title: title,
            pageURL: pageURL.map(DiscordAddress.sanitizingProvenanceURL),
            pageTitle: pageTitle,
            application: application,
            product: product,
            downloads: persistableDownloads.map(PendingMediaJob.Download.init),
            replacesPlaceholder: replacesPlaceholder,
            enqueuedAtMilliseconds: now.unixMilliseconds
        )
        do {
            try queue.enqueue(job, now: now)
            try? CaptureLifecycleStore(storeRootDirectory: store.rootDirectory).markPendingMedia(
                itemUUID: store.itemUUID(of: placeholder),
                primaryItemID: placeholder.id,
                reactionID: reaction.id,
                captureID: captureID,
                jobID: job.id,
                externalReaction: externalReaction?.rawValue,
                subjectKey: subjectKey,
                now: now
            )
            pendingMediaDidChange()
            return true
        } catch {
            HostLog.error("Enqueueing deferred media upgrade failed: \(String(describing: error))")
            return false
        }
    }
}

/// Serializes `record` and `withdraw` mutations per `(externalReaction, subjectKey)`
/// while tracking monotonic generations so a slow media download cannot commit stale
/// files after a newer `withdraw` has already invalidated it.
private actor ExternalReactionSubjectGate {
    private struct Key: Hashable {
        let reaction: ExternalReaction
        let subjectKey: String

        /// Two keys of one subject (a post by its DID and by its handle) share a gate.
        init(reaction: ExternalReaction, subjectKey: String) {
            self.reaction = reaction
            self.subjectKey = reaction.site.subjectIdentity(of: subjectKey)
        }
    }

    private struct Entry {
        var generation: UInt64 = 0
        var inFlight: Int = 0
        var isLocked = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private var nextGeneration: UInt64 = 0
    private var entries: [Key: Entry] = [:]

    func stamp(reaction: ExternalReaction, subjectKey: String) -> UInt64 {
        let key = Key(reaction: reaction, subjectKey: subjectKey)
        var entry = entries[key, default: Entry()]
        nextGeneration &+= 1
        entry.generation = nextGeneration
        entry.inFlight += 1
        entries[key] = entry
        return entry.generation
    }

    /// Balances a `stamp` that threw before reaching `acquire`, evicting idle entries.
    func abandon(reaction: ExternalReaction, subjectKey: String) {
        let key = Key(reaction: reaction, subjectKey: subjectKey)
        guard var entry = entries[key] else { return }
        entry.inFlight = max(0, entry.inFlight - 1)
        if entry.inFlight == 0 && !entry.isLocked && entry.waiters.isEmpty {
            entries.removeValue(forKey: key)
        } else {
            entries[key] = entry
        }
    }

    /// Acquires exclusive access for `(reaction, subjectKey)` in FIFO order and returns
    /// the latest generation observed once exclusive access is held.
    func acquire(reaction: ExternalReaction, subjectKey: String) async -> UInt64 {
        let key = Key(reaction: reaction, subjectKey: subjectKey)
        var entry = entries[key, default: Entry()]
        if !entry.isLocked {
            entry.isLocked = true
            let generation = entry.generation
            entries[key] = entry
            return generation
        }
        await withCheckedContinuation { continuation in
            entry.waiters.append(continuation)
            entries[key] = entry
        }
        return entries[key]?.generation ?? 0
    }

    func release(reaction: ExternalReaction, subjectKey: String) {
        let key = Key(reaction: reaction, subjectKey: subjectKey)
        guard var entry = entries[key] else { return }
        entry.inFlight = max(0, entry.inFlight - 1)
        if !entry.waiters.isEmpty {
            let next = entry.waiters.removeFirst()
            entries[key] = entry
            next.resume()
        } else if entry.inFlight == 0 {
            entries.removeValue(forKey: key)
        } else {
            entry.isLocked = false
            entries[key] = entry
        }
    }
}
