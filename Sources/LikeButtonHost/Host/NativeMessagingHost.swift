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
            application: application,
            itemsDidChange: itemsDidChange,
            browserDidConnect: browserDidConnect,
            picture: picture
        )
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
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture,
        pendingMediaQueue: @escaping @Sendable (URL) -> PendingMediaQueue? = { _ in nil },
        pendingMediaDidChange: @escaping @Sendable () -> Void = {}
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
            application: application,
            itemsDidChange: itemsDidChange,
            browserDidConnect: browserDidConnect,
            picture: picture,
            pendingMediaQueue: pendingMediaQueue,
            pendingMediaDidChange: pendingMediaDidChange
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
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) -> NativeMessagingHost {
        let storeResolver: @Sendable (HostSettings) -> (store: ItemStore, isStoreMissing: Bool)
        if let resolveStore {
            storeResolver = { _ in resolveStore() }
        } else if let storeDirectory {
            let store = ItemStore(
                rootDirectory: storeDirectory,
                catalogCacheFile: StoreCatalogCache.defaultFile(for: storeDirectory)
            )
            storeResolver = { _ in (store, isStoreMissing) }
        } else {
            let cache = StoreCommand.StoreCache { directory in
                ItemStore(
                    rootDirectory: directory,
                    catalogCacheFile: StoreCatalogCache.defaultFile(for: directory)
                )
            }
            storeResolver = { loaded in
                let directory = settings.resolvedStoreDirectory(settings: loaded)
                return (cache.store(at: directory), isStoreMissing)
            }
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
            picture: picture,
            pendingMediaQueue: { PendingMediaQueue.defaultQueue(for: $0) },
            pendingMediaDidChange: pendingMediaAnnouncement(for: settings.file)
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

    private final class ReplyDataSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var reply: Data?

        func store(_ reply: Data) {
            lock.withLock { self.reply = reply }
        }

        func take() -> Data? {
            lock.withLock {
                defer { self.reply = nil }
                return self.reply
            }
        }
    }

    private struct MultiplexEnvelope: Decodable {
        let requestId: String?
        let action: String?
    }

    private final class FramedOutputWriter: @unchecked Sendable {
        private let lock = NSLock()
        private let output: FileHandle
        private var failed = false

        init(output: FileHandle) {
            self.output = output
        }

        var hasFailed: Bool {
            lock.withLock { failed }
        }

        func write(_ replyData: Data) {
            lock.withLock {
                guard !failed else { return }
                do {
                    let framed = try NativeMessageFraming.frame(replyData)
                    try output.write(contentsOf: framed)
                } catch {
                    failed = true
                    HostLog.error("Native messaging write failed: \(String(describing: error))")
                }
            }
        }
    }

    /// Maximum concurrent multiplexed requests and media-fetching requests handled on one stdio port.
    /// Reserving half of the total budget for non-media actions ensures slow downloads never starve
    /// fast control requests (`list-reactions`, settings updates, clipboard origin notes).
    static let maximumConcurrentRequests = 8
    static let maximumConcurrentMediaRequests = 4

    /// Answers every message on `input` until it ends. Returns the process exit status.
    ///
    /// Blocking stdio reads and writes run on a dedicated POSIX `Thread` so Swift Concurrency's
    /// cooperative thread pool stays free while waiting for browser input or pipe writes.
    /// Requests carrying a valid `requestId` dispatch concurrently across bounded fast/media lanes;
    /// requests without `requestId` execute sequentially in strict FIFO order.
    package func run(input: FileHandle, output: FileHandle) async -> Int32 {
        let inputBox = UncheckedSendableBox(value: input)
        let writer = FramedOutputWriter(output: output)
        let dispatcher = dispatcher
        return await withCheckedContinuation { continuation in
            let thread = Thread {
                let totalSlots = DispatchSemaphore(value: Self.maximumConcurrentRequests)
                let mediaSlots = DispatchSemaphore(value: Self.maximumConcurrentMediaRequests)
                let inFlight = DispatchGroup()
                let sequentialSemaphore = DispatchSemaphore(value: 0)
                var status: Int32 = 0

                do {
                    while !writer.hasFailed, let message = try NativeMessageFraming.readMessage(from: inputBox.value) {
                        let envelope = try? JSONDecoder().decode(MultiplexEnvelope.self, from: message)
                        let requestId = BrowserRequest.validRequestId(envelope?.requestId)

                        if requestId == nil {
                            // Drain prior multiplexed work before answering an uncorrelated FIFO message.
                            inFlight.wait()
                            guard !writer.hasFailed else { break }
                            let slot = ReplyDataSlot()
                            Task.detached {
                                let encoded = await dispatcher.dispatch(
                                    data: message,
                                    maximumReplySize: NativeMessageFraming.maximumReplySize
                                )
                                slot.store(encoded)
                                sequentialSemaphore.signal()
                            }
                            sequentialSemaphore.wait()
                            guard let replyData = slot.take() else {
                                throw CocoaError(.coderValueNotFound)
                            }
                            writer.write(replyData)
                            continue
                        }

                        let isMediaAction = envelope?.action == BrowserRequest.Action.save.rawValue
                            || envelope?.action == BrowserRequest.Action.recordExternalReaction.rawValue
                        if isMediaAction {
                            mediaSlots.wait()
                        }
                        totalSlots.wait()
                        inFlight.enter()
                        Task.detached {
                            let encoded = await dispatcher.dispatch(
                                data: message,
                                maximumReplySize: NativeMessageFraming.maximumReplySize
                            )
                            writer.write(encoded)
                            totalSlots.signal()
                            if isMediaAction {
                                mediaSlots.signal()
                            }
                            inFlight.leave()
                        }
                    }
                    inFlight.wait()
                    if writer.hasFailed {
                        status = 1
                    }
                } catch {
                    inFlight.wait()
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
