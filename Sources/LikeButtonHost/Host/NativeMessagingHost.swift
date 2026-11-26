import Foundation
import LikeButtonCore
#if canImport(Dispatch)
import Dispatch
#endif
#if os(Windows)
import CWindowsHost
#endif

/// Answers the browser extension's requests over standard input and output.
///
/// The browser starts an executable with the extension's origin as an argument: the
/// application's own on a Mac, the host command elsewhere. In that mode nothing but
/// framed replies may be written to standard output, and no window server connection
/// is made.
package struct NativeMessagingHost: Sendable {
    /// Posted to other processes when the host stores an item.
    package static let itemsDidChangeNotification = Notification.Name("com.memorysynchub.universal-like-button.items-did-change")
    /// Posted to other processes when the host changes a setting the application keeps.
    package static let settingsDidChangeNotification = Notification.Name("com.memorysynchub.universal-like-button.settings-did-change")
    /// Posted to other processes when a browser has reached the host.
    package static let browserDidConnectNotification = Notification.Name(
        "com.memorysynchub.universal-like-button.browser-did-connect"
    )
    /// Posted to other processes when the host adds to the counts of reaction rates.
    package static let reactionRatesDidChangeNotification = Notification.Name(
        "com.memorysynchub.universal-like-button.reaction-rates-did-change"
    )

    /// Posted to other processes when a browser reports a copy made on a page, with
    /// the copy (see `PageCopy.userInfo`).
    package static let pageCopyNotification = Notification.Name("com.memorysynchub.universal-like-button.page-copy")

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

    let resolveStore: @Sendable (HostSettings) -> (store: ItemStore, isStoreMissing: Bool)
    let settings: HostSettingsStore
    let symbolStyleOverride: (@Sendable () -> SymbolStyle)?
    let supportsClipboardOrigin: Bool
    let settingsDidChange: @Sendable () -> Void
    let pageCopyDidOccur: @Sendable (PageCopy) -> Void
    let downloader: MediaDownloader
    let rates: ReactionRateFile
    let ratesDidChange: @Sendable () -> Void
    let application: SourceApplication?
    let itemsDidChange: @Sendable (URL, Reaction) -> Void
    let browserDidConnect: @Sendable (SourceApplication?) -> Void
    let picture: @Sendable (URL) -> Data?

    init(
        resolveStore: @escaping @Sendable () -> (store: ItemStore, isStoreMissing: Bool),
        settings: HostSettingsStore,
        symbolStyle: (@Sendable () -> SymbolStyle)? = nil,
        supportsClipboardOrigin: Bool = false,
        settingsDidChange: @escaping @Sendable () -> Void = {},
        pageCopyDidOccur: @escaping @Sendable (PageCopy) -> Void = { _ in },
        downloader: MediaDownloader,
        rates: ReactionRateFile,
        ratesDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (URL, Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.resolveStore = { _ in resolveStore() }
        self.settings = settings
        self.symbolStyleOverride = symbolStyle
        self.supportsClipboardOrigin = supportsClipboardOrigin
        self.settingsDidChange = settingsDidChange
        self.pageCopyDidOccur = pageCopyDidOccur
        self.downloader = downloader
        self.rates = rates
        self.ratesDidChange = ratesDidChange
        self.application = application
        self.itemsDidChange = itemsDidChange
        self.browserDidConnect = browserDidConnect
        self.picture = picture
    }

    init(
        resolveStoreWithSettings: @escaping @Sendable (HostSettings) -> (store: ItemStore, isStoreMissing: Bool),
        settings: HostSettingsStore,
        supportsClipboardOrigin: Bool = false,
        settingsDidChange: @escaping @Sendable () -> Void = {},
        pageCopyDidOccur: @escaping @Sendable (PageCopy) -> Void = { _ in },
        downloader: MediaDownloader,
        rates: ReactionRateFile,
        ratesDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (URL, Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.resolveStore = resolveStoreWithSettings
        self.settings = settings
        self.symbolStyleOverride = nil
        self.supportsClipboardOrigin = supportsClipboardOrigin
        self.settingsDidChange = settingsDidChange
        self.pageCopyDidOccur = pageCopyDidOccur
        self.downloader = downloader
        self.rates = rates
        self.ratesDidChange = ratesDidChange
        self.application = application
        self.itemsDidChange = itemsDidChange
        self.browserDidConnect = browserDidConnect
        self.picture = picture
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
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.init(
            resolveStore: { (store, isStoreMissing) },
            settings: settings,
            symbolStyle: symbolStyle,
            supportsClipboardOrigin: supportsClipboardOrigin,
            settingsDidChange: settingsDidChange,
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

    package static func live(
        storeDirectory: URL? = nil,
        isStoreMissing: Bool = false,
        resolveStore: (@Sendable () -> (store: ItemStore, isStoreMissing: Bool))? = nil,
        settings: HostSettingsStore = .resolved(),
        supportsClipboardOrigin: Bool = false,
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) -> NativeMessagingHost {
        let storeResolver: @Sendable (HostSettings) -> (store: ItemStore, isStoreMissing: Bool)
        if let resolveStore {
            storeResolver = { _ in resolveStore() }
        } else if let storeDirectory {
            storeResolver = { _ in (ItemStore(rootDirectory: storeDirectory), isStoreMissing) }
        } else {
            storeResolver = { loaded in (ItemStore(rootDirectory: settings.resolvedStoreDirectory(settings: loaded)), isStoreMissing) }
        }
        return NativeMessagingHost(
            resolveStoreWithSettings: storeResolver,
            settings: settings,
            supportsClipboardOrigin: supportsClipboardOrigin,
            settingsDidChange: settingsDidChangeAnnouncement(for: settings.file),
            pageCopyDidOccur: pageCopyAnnouncement(for: settings.file),
            downloader: .live,
            rates: .located(in: BrowserIntegration.supportDirectory()),
            ratesDidChange: ratesAnnouncement(for: settings.file),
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

    static func ratesAnnouncement(for settingsFile: URL) -> @Sendable () -> Void {
        #if os(macOS)
        let path = HostSettingsStore.comparablePath(of: settingsFile)
        return {
            DistributedNotificationCenter.default().postNotificationName(
                reactionRatesDidChangeNotification,
                object: nil,
                userInfo: [settingsFileNotificationKey: path],
                deliverImmediately: true
            )
        }
        #else
        return {}
        #endif
    }

    static func pageCopyAnnouncement(for settingsFile: URL) -> @Sendable (PageCopy) -> Void {
        #if os(macOS)
        let path = HostSettingsStore.comparablePath(of: settingsFile)
        return { copy in
            var info = copy.userInfo
            info[settingsFileNotificationKey] = path
            DistributedNotificationCenter.default().postNotificationName(
                pageCopyNotification, object: nil, userInfo: info, deliverImmediately: true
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

    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    private final class ReplySlot: @unchecked Sendable {
        private let lock = NSLock()
        private var reply: BrowserReply?

        func store(_ reply: BrowserReply) {
            lock.withLock { self.reply = reply }
        }

        func take() -> BrowserReply? {
            lock.withLock {
                defer { self.reply = nil }
                return self.reply
            }
        }
    }

    /// Answers every message on `input` until it ends. Returns the process exit status.
    ///
    /// Blocking stdio reads and writes run on a dedicated POSIX `Thread` so Swift Concurrency's
    /// cooperative thread pool stays free while waiting for browser input or pipe writes.
    package func run(input: FileHandle, output: FileHandle) async -> Int32 {
        let inputBox = UncheckedSendableBox(value: input)
        let outputBox = UncheckedSendableBox(value: output)
        let host = self
        return await withCheckedContinuation { continuation in
            let thread = Thread {
                let semaphore = DispatchSemaphore(value: 0)
                let status: Int32
                do {
                    while let message = try NativeMessageFraming.readMessage(from: inputBox.value) {
                        let slot = ReplySlot()
                        Task.detached {
                            slot.store(await host.reply(to: message))
                            semaphore.signal()
                        }
                        semaphore.wait()
                        guard let reply = slot.take() else {
                            throw CocoaError(.coderValueNotFound)
                        }
                        try outputBox.value.write(contentsOf: NativeMessageFraming.frame(Self.encode(reply)))
                    }
                    status = 0
                } catch {
                    HostLog.error("Native messaging failed: \(String(describing: error))")
                    status = 1
                }
                continuation.resume(returning: status)
            }
            thread.name = "\(StoreLocation.reverseDomainName).native-messaging"
            thread.start()
        }
    }

    func reply(to message: Data) async -> BrowserReply {
        browserDidConnect(application)
        var currentSettings = settings.read()
        let style = symbolStyleOverride?() ?? currentSettings.symbolStyle
        let (store, isStoreMissing) = resolveStore(currentSettings)
        var reply: BrowserReply
        let currentRevision: String?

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
                        settings: currentSettings
                    )
                    reply = answered.reply
                    currentSettings = answered.settings
                }
            } else {
                currentRevision = nil
                let answered = await answer(
                    to: request,
                    in: store,
                    reactions: [],
                    style: style,
                    currentRevision: nil,
                    settings: currentSettings
                )
                reply = answered.reply
                currentSettings = answered.settings
            }
        } else {
            if isStoreMissing {
                reply = .failure(.storeMissing)
            } else if store.isBeingMoved() {
                reply = .failure(.storeBeingMoved)
            } else {
                reply = .failure(.unreadable)
            }
            currentRevision = nil
        }

        let choice = currentSettings.recordingChoice
        reply.state = HostState(
            revision: currentRevision,
            recordedExternalReactions: choice.recorded.map(\.rawValue).sorted(),
            recordsExternalReactions: choice.isRecording,
            includedExternalReactions: choice.included.map(\.rawValue).sorted(),
            countsPostsSeen: choice.countsPostsSeen,
            reactionBarOrientation: currentSettings.reactionBarOrientation,
            notesClipboardOrigin: supportsClipboardOrigin ? currentSettings.notesClipboardOrigin : nil
        )
        return reply
    }

    /// The store's reactions as the browser draws them.
    func browserReactions() -> [BrowserReaction] {
        let loaded = settings.read()
        let (store, isStoreMissing) = resolveStore(loaded)
        guard !isStoreMissing, !store.isBeingMoved() else { return [] }
        return browserReactions(from: store.reactions(), style: symbolStyleOverride?() ?? loaded.symbolStyle, in: store)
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

    private func answer(
        to request: BrowserRequest,
        in store: ItemStore,
        reactions storeReactions: [Reaction],
        style: SymbolStyle,
        currentRevision: String?,
        settings currentSettings: HostSettings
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
            if let knownRevision, let currentRevision, knownRevision == currentRevision {
                return (BrowserReply(ok: true), currentSettings)
            }
            return (BrowserReply(ok: true, reactions: browserReactions(from: storeReactions, style: style, in: store)), currentSettings)

        case .save(let reaction, let plan):
            do {
                return (try await save(plan: plan, reaction: reaction, in: store), currentSettings)
            } catch {
                HostLog.error("Storing a browser capture failed: \(String(describing: error))")
                return (.failure(.storeFailed), currentSettings)
            }

        case .recordExternalReaction(let event):
            guard currentSettings.recordingChoice.records(event.externalReaction) else {
                return (.failure(.notRecorded), currentSettings)
            }
            do {
                return (try await record(event, in: store), currentSettings)
            } catch {
                HostLog.error("Recording an external reaction failed: \(String(describing: error))")
                return (.failure(.storeFailed), currentSettings)
            }

        case .withdrawExternalReaction(let event):
            guard currentSettings.recordingChoice.records(event.externalReaction) else {
                return (.failure(.notRecorded), currentSettings)
            }
            do {
                return (try withdraw(event, in: store), currentSettings)
            } catch {
                HostLog.error("Withdrawing an external reaction failed: \(String(describing: error))")
                return (.failure(.storeFailed), currentSettings)
            }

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

        case .setReactionBarOrientation(let orientation):
            return mutateSettings(current: currentSettings) { $0.reactionBarOrientation = orientation }

        case .noteCopy(var copy):
            guard supportsClipboardOrigin, currentSettings.notesClipboardOrigin else {
                return (.failure(.originNotNoted), currentSettings)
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
