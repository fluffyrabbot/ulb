// SPDX-License-Identifier: MIT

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
    /// Posted to other processes when the host adds to the checks of sites' pages.
    package static let siteChecksDidChangeNotification = Notification.Name(
        "com.memorysynchub.universal-like-button.site-checks-did-change"
    )

    /// Posted to other processes when a browser reports a copy made on a page, with
    /// the copy (see `PageCopy.userInfo`).
    package static let pageCopyNotification = Notification.Name("com.memorysynchub.universal-like-button.page-copy")
    /// Posted to other processes when the host enqueues a deferred background media upgrade.
    package static let pendingMediaDidChangeNotification = Notification.Name(
        "com.memorysynchub.universal-like-button.pending-media-did-change"
    )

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

    /// The underlying transport-agnostic request dispatcher.
    package let dispatcher: BrowserRequestDispatcher

    package init(dispatcher: BrowserRequestDispatcher) {
        self.dispatcher = dispatcher
    }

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
        siteChecksDidChange: @escaping @Sendable () -> Void = {},
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (URL, Reaction) -> Void,
        browserDidConnect: @escaping @Sendable (SourceApplication?) -> Void = { _ in },
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.dispatcher = BrowserRequestDispatcher(
            resolveStore: { _ in resolveStore() },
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
            itemsDidChange: itemsDidChange,
            browserDidConnect: browserDidConnect,
            picture: picture
        )
    }

    init(
        resolveStoreWithSettings: @escaping @Sendable (HostSettings) throws -> (store: ItemStore, isStoreMissing: Bool),
        settings: HostSettingsStore,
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
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture,
        pendingMediaQueue: @escaping @Sendable (URL) -> PendingMediaQueue? = { _ in nil },
        pendingMediaDidChange: @escaping @Sendable () -> Void = {},
        receiptLog: @escaping @Sendable (URL) -> CaptureReceiptLog? = { _ in nil },
        generationLedger: @escaping @Sendable (URL) -> ExternalReactionGenerationLedger? = { _ in nil },
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()
    ) {
        self.dispatcher = BrowserRequestDispatcher(
            resolveStore: resolveStoreWithSettings,
            settings: settings,
            symbolStyle: nil,
            supportsClipboardOrigin: supportsClipboardOrigin,
            settingsDidChange: settingsDidChange,
            pageCopyDidOccur: pageCopyDidOccur,
            downloader: downloader,
            rates: rates,
            ratesDidChange: ratesDidChange,
            siteChecksDidChange: siteChecksDidChange,
            application: application,
            itemsDidChange: itemsDidChange,
            browserDidConnect: browserDidConnect,
            picture: picture,
            pendingMediaQueue: pendingMediaQueue,
            pendingMediaDidChange: pendingMediaDidChange,
            receiptLog: receiptLog,
            generationLedger: generationLedger,
            backlogRescue: backlogRescue
        )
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
            siteChecksDidChange: siteChecksDidChange,
            application: application,
            itemsDidChange: { _, reaction in itemsDidChange(reaction) },
            browserDidConnect: browserDidConnect,
            picture: picture
        )
    }

    /// Whether the process was started by a browser as a native messaging host.
    package static func isHostInvocation(arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.wholeMatch(of: /chrome-extension:\/\/[a-p]{32}\/?/) != nil }
    }

    /// Notification `userInfo` key naming the `settings.json` path that changed.
    package static let settingsFileNotificationKey = "settingsFile"

    package static func live(
        storeDirectory: URL? = nil,
        isStoreMissing: Bool = false,
        resolveStore: (@Sendable () -> (store: ItemStore, isStoreMissing: Bool))? = nil,
        settings: HostSettingsStore = .resolved(),
        supportsClipboardOrigin: Bool = false,
        application: SourceApplication? = parentApplication(),
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture,
        pendingMediaQueue: (@Sendable (URL) -> PendingMediaQueue?)? = nil,
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()
    ) -> NativeMessagingHost {
        let storeResolver = BrowserRequestDispatcher.storeResolver(
            settings: settings, storeDirectory: storeDirectory, isStoreMissing: isStoreMissing, override: resolveStore
        )
        return NativeMessagingHost(
            resolveStoreWithSettings: storeResolver,
            settings: settings,
            supportsClipboardOrigin: supportsClipboardOrigin,
            settingsDidChange: settingsDidChangeAnnouncement(for: settings.file),
            pageCopyDidOccur: pageCopyAnnouncement(for: settings.file),
            downloader: .live,
            rates: .located(in: BrowserIntegration.supportDirectory()),
            ratesDidChange: ratesAnnouncement(for: settings.file),
            siteChecksDidChange: siteChecksAnnouncement(for: settings.file),
            application: application,
            itemsDidChange: { directory, reaction in announceItemChange(reaction, in: directory) },
            browserDidConnect: settings.browserContactRecorder(onChange: browserDidConnectAnnouncement(for: settings.file)),
            picture: picture,
            pendingMediaQueue: pendingMediaQueue ?? { PendingMediaQueue.defaultQueue(for: $0) },
            pendingMediaDidChange: pendingMediaAnnouncement(for: settings.file),
            receiptLog: { CaptureReceiptLog.defaultLog(for: $0) },
            generationLedger: { ExternalReactionGenerationLedger.defaultLedger(for: $0) },
            backlogRescue: backlogRescue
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

    static func siteChecksAnnouncement(for settingsFile: URL) -> @Sendable () -> Void {
        #if os(macOS)
        let path = HostSettingsStore.comparablePath(of: settingsFile)
        return {
            DistributedNotificationCenter.default().postNotificationName(
                siteChecksDidChangeNotification,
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

    static func pendingMediaAnnouncement(for settingsFile: URL) -> @Sendable () -> Void {
        #if os(macOS)
        let path = HostSettingsStore.comparablePath(of: settingsFile)
        return {
            DistributedNotificationCenter.default().postNotificationName(
                pendingMediaDidChangeNotification,
                object: nil,
                userInfo: [settingsFileNotificationKey: path],
                deliverImmediately: true
            )
        }
        #else
        return {}
        #endif
    }

    /// The largest picture sent as it is stored. A browser accepts no reply over a
    /// megabyte, and a reply may carry a picture for each of nine reactions.
    static let maximumStoredPictureSize = BrowserRequestDispatcher.maximumStoredPictureSize

    /// The side, in pixels, of a picture sent to the browser: twice the size it is drawn at.
    package static let browserPictureSide = BrowserRequestDispatcher.browserPictureSide

    /// A reaction's picture as it is stored, which the application writes as a PNG file
    /// 128 pixels square; nil for a file that is not PNG or is too large to send.
    package static func storedPicture(_ file: URL) -> Data? {
        BrowserRequestDispatcher.storedPicture(file)
    }

    /// The browser that started this process, found from the parent's executable path.
    package static func parentApplication() -> SourceApplication? {
        #if os(macOS)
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

    private struct MultiplexEnvelope: Decodable {
        let requestId: String?
        let action: String?

        private enum CodingKeys: String, CodingKey { case requestId, action }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            requestId = try? container.decode(String.self, forKey: .requestId)
            action = try? container.decode(String.self, forKey: .action)
        }
    }

    private final class FramedOutputWriter: @unchecked Sendable {
        private struct Reply: Sendable {
            let data: Data
            let didWrite: @Sendable () -> Void
        }

        private let condition = NSCondition()
        private let output: FileHandle
        private var pending: [Reply] = []
        private var failed = false
        private var closed = false

        init(output: FileHandle) {
            self.output = output
        }

        var hasFailed: Bool {
            condition.withLock { failed }
        }

        func submit(_ data: Data, didWrite: @escaping @Sendable () -> Void) {
            condition.withLock {
                pending.append(Reply(data: data, didWrite: didWrite))
                condition.signal()
            }
        }

        func close() {
            condition.withLock {
                closed = true
                condition.signal()
            }
        }

        func run() {
            while let reply = nextReply() {
                if !hasFailed {
                    do {
                        let frame = try NativeMessageFraming.frame(reply.data)
                        try output.write(contentsOf: frame)
                    } catch {
                        condition.withLock { failed = true }
                        HostLog.error("Native messaging write failed: \(String(describing: error))")
                    }
                }
                reply.didWrite()
            }
        }

        private func nextReply() -> Reply? {
            condition.lock()
            defer { condition.unlock() }
            while pending.isEmpty, !closed { condition.wait() }
            return pending.isEmpty ? nil : pending.removeFirst()
        }
    }

    private final class RequestLane: @unchecked Sendable {
        private let lock = NSLock()
        private let capacity: Int
        private let dispatch: @Sendable (Data, @escaping @Sendable () -> Void) -> Void
        private var active = 0
        private var queued: [Data] = []
        private var queuedBytes = 0

        init(capacity: Int, dispatch: @escaping @Sendable (Data, @escaping @Sendable () -> Void) -> Void) {
            self.capacity = capacity
            self.dispatch = dispatch
        }

        func submit(_ request: Data) -> Bool {
            lock.withLock {
                if active < capacity {
                    active += 1
                    start(request)
                } else {
                    guard queued.count < capacity,
                          request.count <= NativeMessageFraming.maximumMessageSize - queuedBytes else { return false }
                    queued.append(request)
                    queuedBytes += request.count
                }
                return true
            }
        }

        private func start(_ request: Data) {
            dispatch(request) { self.finished() }
        }

        private func finished() {
            lock.withLock {
                if queued.isEmpty {
                    active -= 1
                } else {
                    let next = queued.removeFirst()
                    queuedBytes -= next.count
                    start(next)
                }
            }
        }
    }

    static let maximumConcurrentRequests = 8
    static let maximumConcurrentMediaRequests = 4

    /// Runs framed input and output on dedicated threads. Correlated requests use separate fast
    /// and media lanes, and a legacy request waits for earlier replies to reach the pipe.
    package func run(input: FileHandle, output: FileHandle) async -> Int32 {
        let inputBox = UncheckedSendableBox(value: input)
        let writer = FramedOutputWriter(output: output)
        let dispatcher = dispatcher
        return await withCheckedContinuation { continuation in
            let writerStopped = DispatchSemaphore(value: 0)
            let writerThread = Thread {
                writer.run()
                writerStopped.signal()
            }
            writerThread.name = "\(StoreLocation.reverseDomainName).native-messaging-writer"
            writerThread.start()

            let readerThread = Thread {
                let inFlight = DispatchGroup()
                let dispatch: @Sendable (Data, @escaping @Sendable () -> Void) -> Void = { message, finished in
                    Task.detached {
                        let reply = await dispatcher.dispatch(
                            data: message, maximumReplySize: NativeMessageFraming.maximumReplySize
                        )
                        writer.submit(reply, didWrite: finished)
                    }
                }
                let dispatchCorrelated: @Sendable (Data, @escaping @Sendable () -> Void) -> Void = { message, finished in
                    dispatch(message) {
                        finished()
                        inFlight.leave()
                    }
                }
                let fast = RequestLane(
                    capacity: Self.maximumConcurrentRequests - Self.maximumConcurrentMediaRequests,
                    dispatch: dispatchCorrelated
                )
                let media = RequestLane(capacity: Self.maximumConcurrentMediaRequests, dispatch: dispatchCorrelated)
                // Control memory use if the peer sends requests while refusing to read replies.
                let rejectionSlots = DispatchSemaphore(value: 64)
                var status: Int32 = 0
                do {
                    while !writer.hasFailed, let message = try NativeMessageFraming.readMessage(from: inputBox.value) {
                        let envelope = try? JSONDecoder().decode(MultiplexEnvelope.self, from: message)
                        guard let requestId = BrowserRequest.validRequestId(envelope?.requestId) else {
                            inFlight.wait()
                            guard !writer.hasFailed else { break }
                            let written = DispatchSemaphore(value: 0)
                            dispatch(message) { written.signal() }
                            written.wait()
                            continue
                        }

                        let fetchesMedia = envelope?.action.flatMap(BrowserRequest.Action.init(rawValue:))?.fetchesMedia == true
                        let lane = fetchesMedia ? media : fast
                        inFlight.enter()
                        guard !lane.submit(message) else { continue }

                        rejectionSlots.wait()
                        let rejection = BrowserReply(
                            ok: false,
                            requestId: requestId,
                            error: "The browser host is busy.",
                            retryable: true
                        )
                        writer.submit(Self.encode(rejection)) {
                            rejectionSlots.signal()
                            inFlight.leave()
                        }
                    }
                } catch {
                    HostLog.error("Native messaging failed: \(String(describing: error))")
                    status = 1
                }
                inFlight.wait()
                writer.close()
                writerStopped.wait()
                continuation.resume(returning: writer.hasFailed ? 1 : status)
            }
            readerThread.name = "\(StoreLocation.reverseDomainName).native-messaging-reader"
            readerThread.start()
        }
    }

    func reply(to message: Data) async -> BrowserReply {
        await dispatcher.dispatch(message: message)
    }

    /// The store's reactions as the browser draws them.
    func browserReactions() -> [BrowserReaction] {
        dispatcher.browserReactions()
    }

    static func revision(of reactions: [Reaction], style: SymbolStyle, in store: ItemStore) -> String {
        BrowserRequestDispatcher.revision(of: reactions, style: style, in: store)
    }

    static func encode(_ reply: BrowserReply) -> Data {
        BrowserRequestDispatcher.encode(reply, maximumSize: NativeMessageFraming.maximumReplySize)
    }
}
