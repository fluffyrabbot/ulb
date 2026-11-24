import Foundation
import LikeButtonCore
#if os(Windows)
import CWindowsSystem
#endif

/// Answers the browser extension's requests over standard input and output.
///
/// The browser starts an executable with the extension's origin as an argument: the
/// application's own on a Mac, the host command elsewhere. In that mode nothing but
/// framed replies may be written to standard output, and no window server connection
/// is made.
package struct NativeMessagingHost: Sendable {
    /// Posted to other processes when the host stores an item.
    package static let itemsDidChangeNotification = Notification.Name("io.github.fluffyrabbot.universal-like-button.items-did-change")
    /// Posted to other processes when the host changes a setting the application keeps.
    package static let settingsDidChangeNotification = Notification.Name("io.github.fluffyrabbot.universal-like-button.settings-did-change")
    /// Posted to other processes when a browser has reached the host.
    package static let browserDidConnectNotification = Notification.Name(
        "io.github.fluffyrabbot.universal-like-button.browser-did-connect"
    )
    /// Posted to other processes when the host adds to the counts of reaction rates.
    package static let reactionRatesDidChangeNotification = Notification.Name(
        "io.github.fluffyrabbot.universal-like-button.reaction-rates-did-change"
    )

    /// Posted to other processes when a browser reports a copy made on a page, with
    /// the copy (see `PageCopy.userInfo`).
    package static let pageCopyNotification = Notification.Name("io.github.fluffyrabbot.universal-like-button.page-copy")

    /// What the notification carries: the reaction used and the store written to, so an
    /// application showing a different store ignores it.
    package struct Announcement: Equatable, Sendable {
        package var reactionIdentifier: ReactionID
        package var storePath: String

        package var userInfo: [String: String] {
            ["reaction": reactionIdentifier.rawValue, "store": storePath]
        }

        package init(reactionIdentifier: ReactionID, storePath: String) {
            self.reactionIdentifier = reactionIdentifier
            self.storePath = storePath
        }

        package init?(userInfo: [AnyHashable: Any]?) {
            guard let reaction = userInfo?["reaction"] as? String, let store = userInfo?["store"] as? String else {
                return nil
            }
            self.init(reactionIdentifier: ReactionID(reaction), storePath: store)
        }
    }

    /// A store directory in the form announcements compare.
    package static func storePath(of directory: URL) -> String {
        directory.standardizedFileURL.path(percentEncoded: false)
    }

    let resolveStore: @Sendable () -> (store: ItemStore, isStoreMissing: Bool)
    /// Whether reactions are drawn as emoji or icons, read for each request.
    let symbolStyle: @Sendable () -> SymbolStyle
    /// Which external reactions are recorded, as the application keeps it.
    let recording: RecordingSetting
    /// Whether the reaction bar is laid out in a row or a column, as the application keeps it.
    let reactionBar: ReactionBarSetting
    /// Whether the application notes where the clipboard came from, as it keeps it;
    /// nil for a host with no application beside it, where nothing notes that.
    let clipboardOrigin: ClipboardOriginSetting?
    /// Tells a running application of a copy made on a page.
    let pageCopyDidOccur: @Sendable (PageCopy) -> Void
    let downloader: MediaDownloader
    /// Where the counts of posts seen and reactions given are kept.
    let rates: ReactionRateFile
    /// Tells a running application that the counts changed.
    let ratesDidChange: @Sendable () -> Void
    /// The browser that started the host.
    let application: SourceApplication?
    let itemsDidChange: @Sendable (URL, Reaction) -> Void
    /// Says that a browser reached the host, with the browser, for every request.
    let browserDidConnect: @Sendable (SourceApplication?) -> Void
    /// A reaction's picture, from its file, as PNG data to send to the browser; nil
    /// when there is none to send.
    let picture: @Sendable (URL) -> Data?

    init(
        resolveStore: @escaping @Sendable () -> (store: ItemStore, isStoreMissing: Bool),
        symbolStyle: @escaping @Sendable () -> SymbolStyle,
        recording: RecordingSetting,
        reactionBar: ReactionBarSetting = .row,
        clipboardOrigin: ClipboardOriginSetting? = nil,
        pageCopyDidOccur: @escaping @Sendable (PageCopy) -> Void = { _ in },
        downloader: MediaDownloader,
        rates: ReactionRateFile,
        ratesDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (URL, Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.resolveStore = resolveStore
        self.browserDidConnect = browserDidConnect
        self.rates = rates
        self.ratesDidChange = ratesDidChange
        self.symbolStyle = symbolStyle
        self.recording = recording
        self.reactionBar = reactionBar
        self.clipboardOrigin = clipboardOrigin
        self.pageCopyDidOccur = pageCopyDidOccur
        self.downloader = downloader
        self.application = application
        self.itemsDidChange = itemsDidChange
        self.picture = picture
    }

    init(
        store: ItemStore,
        isStoreMissing: Bool = false,
        symbolStyle: @escaping @Sendable () -> SymbolStyle,
        recording: RecordingSetting,
        reactionBar: ReactionBarSetting = .row,
        clipboardOrigin: ClipboardOriginSetting? = nil,
        pageCopyDidOccur: @escaping @Sendable (PageCopy) -> Void = { _ in },
        downloader: MediaDownloader,
        rates: ReactionRateFile,
        ratesDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.init(
            resolveStore: { (store, isStoreMissing) },
            symbolStyle: symbolStyle,
            recording: recording,
            reactionBar: reactionBar,
            clipboardOrigin: clipboardOrigin,
            pageCopyDidOccur: pageCopyDidOccur,
            downloader: downloader,
            rates: rates,
            ratesDidChange: ratesDidChange,
            application: application,
            itemsDidChange: { _, reaction in itemsDidChange(reaction) },
            browserDidConnect: browserDidConnect,
            picture: picture
        )
    }

    /// Whether the process was started by a browser as a native messaging host.
    package static func isHostInvocation(arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix("chrome-extension://") }
    }

    /// Notification `userInfo` key naming the `settings.json` path that changed.
    package static let settingsFileNotificationKey = "settingsFile"

    /// The host as a browser runs it: the real store, real downloads, unified settings,
    /// and word of what it stores to the running application.
    ///
    /// - Parameters:
    ///   - storeDirectory: fixed store directory when `resolveStore` is nil; defaults to resolving via `settings`.
    ///   - isStoreMissing: whether that folder is one the person chose that is not there.
    ///   - resolveStore: optional dynamic store resolver run per request so a pooled host reflects store moves.
    ///   - settings: the `HostSettingsStore` shared with the application on platforms that have one.
    ///   - supportsClipboardOrigin: whether this platform tracks clipboard origin across apps (macOS).
    package static func live(
        storeDirectory: URL? = nil,
        isStoreMissing: Bool = false,
        resolveStore: (@Sendable () -> (store: ItemStore, isStoreMissing: Bool))? = nil,
        settings: HostSettingsStore = .resolved(),
        supportsClipboardOrigin: Bool = false,
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) -> NativeMessagingHost {
        let onSettingsChange = settingsDidChangeAnnouncement(for: settings.file)
        let storeResolver: @Sendable () -> (store: ItemStore, isStoreMissing: Bool)
        if let resolveStore {
            storeResolver = resolveStore
        } else if let storeDirectory {
            storeResolver = { (ItemStore(rootDirectory: storeDirectory), isStoreMissing) }
        } else {
            storeResolver = { (ItemStore(rootDirectory: settings.resolvedStoreDirectory()), isStoreMissing) }
        }
        return NativeMessagingHost(
            resolveStore: storeResolver,
            symbolStyle: { settings.read().symbolStyle },
            recording: settings.recordingSetting(onChange: onSettingsChange),
            reactionBar: settings.reactionBarSetting(onChange: onSettingsChange),
            clipboardOrigin: supportsClipboardOrigin ? settings.clipboardOriginSetting(onChange: onSettingsChange) : nil,
            pageCopyDidOccur: pageCopyAnnouncement(),
            downloader: .live,
            rates: .located(in: BrowserIntegration.supportDirectory()),
            ratesDidChange: ratesAnnouncement(),
            application: parentApplication(),
            itemsDidChange: { directory, reaction in announceItemChange(reaction, in: directory) },
            browserDidConnect: settings.browserContactRecorder(onChange: browserDidConnectAnnouncement(for: settings.file)),
            picture: picture
        )
    }

    static func settingsDidChangeAnnouncement(for settingsFile: URL) -> @Sendable () -> Void {
        #if os(macOS)
        let path = HostSettingsStore.comparablePath(of: settingsFile)
        return {
            DistributedNotificationCenter.default().postNotificationName(
                settingsDidChangeNotification,
                object: nil,
                userInfo: [settingsFileNotificationKey: path],
                deliverImmediately: true
            )
        }
        #else
        return {}
        #endif
    }

    static func browserDidConnectAnnouncement(for settingsFile: URL) -> @Sendable () -> Void {
        #if os(macOS)
        let path = HostSettingsStore.comparablePath(of: settingsFile)
        return {
            DistributedNotificationCenter.default().postNotificationName(
                browserDidConnectNotification,
                object: nil,
                userInfo: [settingsFileNotificationKey: path],
                deliverImmediately: true
            )
        }
        #else
        return {}
        #endif
    }

    /// What tells a running application that the host stored an item. Only the Mac has
    /// an application to tell; elsewhere the store's folder is all there is to watch.
    static func announceItemChange(_ reaction: Reaction, in storeDirectory: URL) {
        #if os(macOS)
        let storePath = storePath(of: storeDirectory)
        DistributedNotificationCenter.default().postNotificationName(
            itemsDidChangeNotification,
            object: nil,
            userInfo: Announcement(reactionIdentifier: reaction.id, storePath: storePath).userInfo,
            deliverImmediately: true
        )
        #endif
    }

    /// What tells a running application that the counts of reaction rates changed. As
    /// with items, only the Mac has an application to tell.
    static func ratesAnnouncement() -> @Sendable () -> Void {
        #if os(macOS)
        return {
            DistributedNotificationCenter.default().postNotificationName(
                reactionRatesDidChangeNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
        #else
        return {}
        #endif
    }

    /// What tells a running application of a copy made on a page. Only the Mac has an
    /// application that notes where the clipboard came from.
    static func pageCopyAnnouncement() -> @Sendable (PageCopy) -> Void {
        #if os(macOS)
        return { copy in
            DistributedNotificationCenter.default().postNotificationName(
                pageCopyNotification, object: nil, userInfo: copy.userInfo, deliverImmediately: true
            )
        }
        #else
        return { _ in }
        #endif
    }

    /// The largest picture sent as it is stored. A browser accepts no reply over a
    /// megabyte, and a reply may carry a picture for each of nine reactions.
    static let maximumStoredPictureSize = 64 * 1024

    /// A reaction's picture as it is stored, which the application writes as a PNG file
    /// 128 pixels square; nil for a file that is not PNG or is too large to send.
    package static func storedPicture(_ file: URL) -> Data? {
        // Asked of the file itself each time: an address keeps the sizes it has been told.
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        guard let size = (attributes?[.size] as? NSNumber)?.intValue, size <= maximumStoredPictureSize,
              let data = try? Data(contentsOf: file),
              ImageFormat.typeIdentifier(ofFileStartingWith: data) == "public.png"
        else { return nil }
        return data
    }

    /// The browser that started this process, found from the parent's executable path.
    static func parentApplication() -> SourceApplication? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(getppid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let executable = URL(fileURLWithPath: path)
        guard let bundleURL = applicationBundle(containing: executable), let bundle = Bundle(url: bundleURL) else {
            return nil
        }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? bundleURL.deletingPathExtension().lastPathComponent
        return SourceApplication(identifier: bundle.bundleIdentifier, name: name)
        #elseif os(Linux)
        // Linux names a process's executable by a link; an application there has no
        // identifier, so the executable's name is all that is recorded.
        guard let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(getppid())/exe") else { return nil }
        return application(ofExecutableAt: path)
        #elseif os(Windows)
        // As on Linux, the executable's name is all there is to record.
        var path = [UInt16](repeating: 0, count: 1024)
        let length = Int(windows_parent_executable(&path, UInt32(path.count)))
        guard length > 0, length < path.count else { return nil }
        return application(ofExecutableAt: String(decoding: path[..<length], as: UTF16.self))
        #else
        return nil
        #endif
    }

    /// The application an executable on Linux or Windows belongs to, named by the executable.
    static func application(ofExecutableAt path: String) -> SourceApplication? {
        // The link of a browser replaced while it runs ends with a note that it was deleted.
        let name = URL(fileURLWithPath: path.replacingOccurrences(of: " (deleted)", with: "")).lastPathComponent
        return name.isEmpty || name == "/" ? nil : SourceApplication(identifier: nil, name: name)
    }

    /// The outermost application bundle on an executable's path. A browser's helper
    /// processes live in bundles nested inside the browser's own.
    static func applicationBundle(containing executable: URL) -> URL? {
        var bundle: URL?
        var url = executable.standardizedFileURL
        while url.pathComponents.count > 1 {
            if url.pathExtension == "app" { bundle = url }
            url = url.deletingLastPathComponent()
        }
        return bundle
    }

    /// Answers every message on `input` until it ends. Returns the process exit status.
    package func run(input: FileHandle, output: FileHandle) async -> Int32 {
        do {
            while let message = try NativeMessageFraming.readMessage(from: input) {
                let reply = await reply(to: message)
                try output.write(contentsOf: NativeMessageFraming.frame(Self.encode(reply)))
            }
            return 0
        } catch {
            HostLog.error("Native messaging failed: \(String(describing: error))")
            return 1
        }
    }

    /// The answer to a message, with the revision of the reactions and the external
    /// reactions recorded, both as they are after it.
    func reply(to message: Data) async -> BrowserReply {
        browserDidConnect(application)
        let (store, isStoreMissing) = resolveStore()
        let style = symbolStyle()
        var reply: BrowserReply
        let storeReactions: [Reaction]
        let currentRevision: String

        if let request = try? JSONDecoder().decode(BrowserRequest.self, from: message) {
            let needsStore: Bool
            switch request.payload {
            case .listReactions, .save, .recordExternalReaction, .withdrawExternalReaction:
                needsStore = true
            case .setExternalReactionRecorded, .setRecording, .countSeen, .setCountingSeen,
                 .setReactionBarOrientation, .noteCopy, .setNotingClipboardOrigin:
                needsStore = false
            }

            if needsStore {
                if isStoreMissing {
                    reply = .failure(.storeMissing)
                    storeReactions = []
                    currentRevision = Self.revision(of: storeReactions, style: style, in: store)
                } else if store.isBeingMoved() {
                    // Nothing is put into a store on its way to another folder, and what is
                    // left of it meanwhile is not the reactions to offer.
                    reply = .failure(.storeBeingMoved)
                    storeReactions = []
                    currentRevision = Self.revision(of: storeReactions, style: style, in: store)
                } else {
                    // A browser may ask before the application ever ran, and of several hosts at
                    // once: the store is made ready as the application would, by one of them.
                    _ = try? store.prepareReactions()
                    storeReactions = store.reactions()
                    currentRevision = Self.revision(of: storeReactions, style: style, in: store)
                    reply = await answer(to: request, in: store, reactions: storeReactions, style: style, currentRevision: currentRevision)
                }
            } else {
                reply = await answer(to: request, in: store, reactions: [], style: style, currentRevision: nil)
                storeReactions = (isStoreMissing || store.isBeingMoved()) ? [] : store.reactions()
                currentRevision = Self.revision(of: storeReactions, style: style, in: store)
            }
        } else {
            if isStoreMissing {
                reply = .failure(.storeMissing)
            } else if store.isBeingMoved() {
                reply = .failure(.storeBeingMoved)
            } else {
                reply = .failure(.unreadable)
            }
            storeReactions = (isStoreMissing || store.isBeingMoved()) ? [] : store.reactions()
            currentRevision = Self.revision(of: storeReactions, style: style, in: store)
        }

        let choice = recording.choice()
        reply.state = HostState(
            revision: currentRevision,
            recordedExternalReactions: choice.recorded.map(\.rawValue).sorted(),
            recordsExternalReactions: choice.isRecording,
            includedExternalReactions: choice.included.map(\.rawValue).sorted(),
            countsPostsSeen: choice.countsPostsSeen,
            reactionBarOrientation: reactionBar.orientation(),
            notesClipboardOrigin: clipboardOrigin?.isNoting()
        )
        return reply
    }

    /// The store's reactions as the browser draws them.
    func browserReactions() -> [BrowserReaction] {
        let (store, isStoreMissing) = resolveStore()
        guard !isStoreMissing, !store.isBeingMoved() else { return [] }
        return browserReactions(from: store.reactions(), style: symbolStyle(), in: store)
    }

    private func browserReactions(from reactions: [Reaction], style: SymbolStyle, in store: ItemStore) -> [BrowserReaction] {
        // The browser offers the reactions of the button; an external one is given on its site.
        reactions.filter { !$0.isExternal }.map { reaction in
            let picture: String?
            switch ReactionFace.of(reaction, style: style, store: store) {
            case .picture(let file):
                picture = self.picture(file).map { "data:image/png;base64,\($0.base64EncodedString())" }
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

    /// The side, in pixels, of a picture sent to the browser: twice the size it is drawn at.
    package static let browserPictureSide = 64

    /// Cheap file metadata fingerprint for custom reaction artwork so unchanged revisions
    /// avoid image decoding, resizing, and base64 encoding.
    private static func imageFingerprint(of url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        let fileID = PlatformFileIdentity.of(url)?.file ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let modifiedUs = (attributes?[.modificationDate] as? Date).map { Int64(($0.timeIntervalSince1970 * 1_000_000).rounded()) } ?? -1
        return "\(fileID):\(size):\(modifiedUs)"
    }

    /// A short deterministic 64-bit FNV-1a digest of the button reactions and style as
    /// metadata (without reading/encoding artwork image bytes).
    static func revision(of reactions: [Reaction], style: SymbolStyle, in store: ItemStore) -> String {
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
        for reaction in reactions where !reaction.isExternal {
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

    private func answer(
        to request: BrowserRequest,
        in store: ItemStore,
        reactions storeReactions: [Reaction],
        style: SymbolStyle,
        currentRevision: String?
    ) async -> BrowserReply {
        let validated: ValidatedBrowserRequest
        do {
            validated = try BrowserCapturePlanner.validate(request) { storeReactions }
        } catch let error as BrowserRequestError {
            return .failure(error)
        } catch {
            return .failure(.storeFailed)
        }

        switch validated {
        case .listReactions(let knownRevision):
            if let knownRevision, let currentRevision, knownRevision == currentRevision {
                return BrowserReply(ok: true)
            }
            return BrowserReply(ok: true, reactions: browserReactions(from: storeReactions, style: style, in: store))

        case .save(let reaction, let plan):
            do {
                return try await save(plan: plan, reaction: reaction, in: store)
            } catch {
                HostLog.error("Storing a browser capture failed: \(String(describing: error))")
                return .failure(.storeFailed)
            }

        case .recordExternalReaction(let event):
            // The browser reports only what it last heard is recorded; the setting
            // may have been turned off since, and it is the application's to say.
            guard recording.choice().records(event.externalReaction) else { return .failure(.notRecorded) }
            do {
                return try await record(event, in: store)
            } catch {
                HostLog.error("Recording an external reaction failed: \(String(describing: error))")
                return .failure(.storeFailed)
            }

        case .withdrawExternalReaction(let event):
            guard recording.choice().records(event.externalReaction) else { return .failure(.notRecorded) }
            do {
                return try withdraw(event, in: store)
            } catch {
                HostLog.error("Recording an external reaction failed: \(String(describing: error))")
                return .failure(.storeFailed)
            }

        case .setExternalReactionRecorded(let external, let recorded):
            do {
                try recording.setIncluded(external, recorded)
                // How the setting now stands is filled in by `reply(to:)`.
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Keeping the setting of a record failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }

        case .setRecording(let recorded):
            do {
                try recording.setRecording(recorded)
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Keeping the setting of the record failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }

        case .countSeen(let counts):
            // As with the record, the browser counts only while it last heard the count is
            // on; the setting may have been turned off since, and it is the application's.
            guard recording.choice().countsPostsSeen else { return .failure(.notCounted) }
            do {
                try rates.add(counts)
                ratesDidChange()
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Adding to the counts of reaction rates failed: \(String(describing: error))")
                return .failure(.storeFailed)
            }

        case .setCountingSeen(let counting):
            do {
                try recording.setCountingPostsSeen(counting)
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Keeping the setting of the count failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }

        case .setReactionBarOrientation(let orientation):
            do {
                try reactionBar.setOrientation(orientation)
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Keeping the orientation of the reaction bar failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }

        case .noteCopy(var copy):
            // As with the record, the browser reports only while it last heard the note
            // is on; the setting may have been turned off since, and it is the application's.
            guard clipboardOrigin?.isNoting() == true else { return .failure(.originNotNoted) }
            copy.application = application
            pageCopyDidOccur(copy)
            return BrowserReply(ok: true)

        case .setNotingClipboardOrigin(let noting):
            guard let clipboardOrigin else { return .failure(.settingNotKept) }
            do {
                try clipboardOrigin.setNoting(noting)
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Keeping the setting of the clipboard's origin failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }
        }
    }

    /// Records an external reaction that was given. One already on record is left as it
    /// is, and the reply then names nothing stored.
    ///
    /// The record keeps copies of what the reaction was given to: the pictures and videos
    /// the page showed of it, fetched together from the site's own hosts for them; where
    /// none can be had, the words of a post; and where there are none, a link.
    private func record(_ event: ExternalReactionEvent, in store: ItemStore) async throws -> BrowserReply {
        var copies: [ExternalReaction.Copy] = []
        var downloadDirectories: [URL] = []
        defer { for directory in downloadDirectories { try? FileManager.default.removeItem(at: directory) } }
        if !event.media.isEmpty, !store.isOnRecord(event.subject, of: event.externalReaction) {
            let downloader = downloader
            let fetched = await withTaskGroup(of: (Int, DownloadedMedia?).self) { group in
                for (index, download) in event.media.enumerated() {
                    group.addTask { (index, await downloader.fetch(download)) }
                }
                var results = [DownloadedMedia?](repeating: nil, count: event.media.count)
                for await (index, result) in group { results[index] = result }
                return results
            }
            for (download, result) in zip(event.media, fetched) {
                switch result {
                case .image(let data, let typeIdentifier):
                    copies.append(.image(data, typeIdentifier: typeIdentifier, address: download.url))
                case .video(let file):
                    // The store copies the file; the downloader's directory goes when this returns.
                    downloadDirectories.append(file.deletingLastPathComponent())
                    copies.append(.video(file: file, address: download.url))
                case nil:
                    break
                }
            }
        }
        if copies.isEmpty, let words = event.words { copies = [.words(words)] }
        let items = try store.record(
            event.externalReaction, givenTo: event.subject, title: event.title,
            pageURL: event.pageURL, pageTitle: event.pageTitle, copies: copies, application: application
        )
        guard let first = items.first else { return BrowserReply(ok: true) }
        if let reaction = store.reaction(holding: event.externalReaction) { itemsDidChange(store.rootDirectory, reaction) }
        return BrowserReply(ok: true, saved: Self.stored(first.payload))
    }

    /// What a reply says was stored, of an item's payload.
    private static func stored(_ payload: Item.Payload) -> String {
        switch payload {
        case .image: "image"
        case .file: "file"
        case .link: "link"
        case .text: "text"
        }
    }

    /// Withdraws the record of an external reaction that was taken back.
    private func withdraw(_ event: ExternalReactionEvent, in store: ItemStore) throws -> BrowserReply {
        let removed = try store.withdraw(event.externalReaction, from: event.subject)
        if removed > 0, let reaction = store.reaction(holding: event.externalReaction) { itemsDidChange(store.rootDirectory, reaction) }
        return BrowserReply(ok: true, removed: removed)
    }

    private func save(plan: BrowserCapturePlan, reaction: Reaction, in store: ItemStore) async throws -> BrowserReply {
        let capture: Capture
        var downloadDirectory: URL?
        defer { if let downloadDirectory { try? FileManager.default.removeItem(at: downloadDirectory) } }
        switch plan {
        case .capture(let planned):
            capture = planned
        case .download(let download):
            switch await downloader.fetch(download) {
            case .image(let data, let typeIdentifier):
                capture = download.capture(data: data, typeIdentifier: typeIdentifier)
            case .video(let file):
                // The store copies the file; the downloader's directory goes when this returns.
                downloadDirectory = file.deletingLastPathComponent()
                capture = download.capture(file: file)
            case nil:
                capture = download.fallback
            }
        }
        let item = try store.save(capture, reaction: reaction, method: .browserExtension, application: application)
        itemsDidChange(store.rootDirectory, reaction)
        return BrowserReply(ok: true, saved: Self.stored(item.payload))
    }

    static func encode(_ reply: BrowserReply) -> Data {
        let encoder = JSONEncoder()
        let encoded = (try? encoder.encode(reply)) ?? Data(#"{"ok":false,"error":"The reply could not be written."}"#.utf8)
        if encoded.count <= NativeMessageFraming.maximumReplySize { return encoded }
        if var trimmedReactions = reply.reactions {
            for index in trimmedReactions.indices { trimmedReactions[index].picture = nil }
            var trimmed = reply
            trimmed.reactions = trimmedReactions
            if let fallback = try? encoder.encode(trimmed), fallback.count <= NativeMessageFraming.maximumReplySize {
                HostLog.error("Native reply exceeded \(NativeMessageFraming.maximumReplySize) bytes (\(encoded.count)); omitted reaction pictures.")
                return fallback
            }
        }
        HostLog.error("Native reply exceeded \(NativeMessageFraming.maximumReplySize) bytes (\(encoded.count)).")
        let tooLarge = BrowserReply(ok: false, error: "The reply was too large for the browser.")
        return (try? encoder.encode(tooLarge)) ?? Data(#"{"ok":false,"error":"The reply was too large for the browser."}"#.utf8)
    }
}
