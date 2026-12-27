// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Adapts Safari's native JSON messages to the shared browser protocol.
public struct SafariWebExtensionBridge: Sendable {
    public static let shared = SafariWebExtensionBridge()

    private let dispatcher: BrowserRequestDispatcher

    public init(settingsFile: URL? = nil, backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()) {
        let settings = HostSettingsStore(file: settingsFile ?? Self.defaultSettingsFile())
        self.init(dispatcher: NativeMessagingHost.live(
            settings: settings,
            supportsClipboardOrigin: true,
            application: SourceApplication(identifier: "com.apple.Safari", name: "Safari"),
            backlogRescue: backlogRescue
        ).dispatcher)
    }

    /// Creates a bridge bound to an explicit store directory (used by iOS when accessing a
    /// security-scoped iCloud Drive or Files folder).
    public init(
        storeDirectory: URL,
        settingsFile: URL? = nil,
        pendingMediaQueueFile: URL? = nil,
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()
    ) {
        let settings = HostSettingsStore(file: settingsFile ?? Self.defaultSettingsFile())
        let resolvedQueueFile = pendingMediaQueueFile ?? Self.defaultSharedPendingMediaQueueFile()
        let queueProvider: (@Sendable (URL) -> PendingMediaQueue?)?
        if let resolvedQueueFile {
            queueProvider = { _ in PendingMediaQueue(file: resolvedQueueFile) }
        } else {
            queueProvider = nil
        }
        self.init(dispatcher: NativeMessagingHost.live(
            storeDirectory: storeDirectory,
            settings: settings,
            supportsClipboardOrigin: true,
            application: SourceApplication(identifier: "com.apple.Safari", name: "Safari"),
            pendingMediaQueue: queueProvider,
            backlogRescue: backlogRescue
        ).dispatcher)
    }

    package init(dispatcher: BrowserRequestDispatcher) {
        self.dispatcher = dispatcher
    }

    private static func defaultSharedPendingMediaQueueFile() -> URL? {
        #if os(iOS)
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.memorysynchub.universal-like-button"
        ) {
            return container.appending(path: "pending-media.json", directoryHint: .notDirectory)
        }
        #endif
        return nil
    }

    private static func defaultSettingsFile() -> URL {
        #if os(macOS) || os(iOS)
        let files = FileManager.default
        if let container = files.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.memorysynchub.universal-like-button"
        ) {
            let settings = container.appending(path: "settings.json")
            // A provisioned installation can opt in by placing shared settings here.
            if let properties = try? settings.resourceValues(forKeys: [.isRegularFileKey]),
               properties.isRegularFile == true,
               files.isReadableFile(atPath: settings.nativePath),
               files.isWritableFile(atPath: settings.nativePath),
               files.isWritableFile(atPath: container.nativePath) {
                return settings
            }
        }
        #endif
        return HostSettingsStore.defaultFile()
    }

    // Foundation objects stay on the caller's isolation. Only JSON bytes enter the dispatcher.
    public func handle(message: Any?, isolation: isolated (any Actor)? = #isolation) async -> [String: Any] {
        guard let object = message as? [String: Any],
              JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else {
            return ["ok": false, "error": BrowserRequestError.unreadable.message]
        }
        let reply = await handle(data: data)
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
            ?? ["ok": false, "error": "The application could not encode a reply."]
    }

    public struct PendingMediaDrainSummary: Sendable, Equatable {
        public let upgradedCount: Int
        public let droppedCount: Int
        public let deferredCount: Int
        public let remainingCount: Int
        public let givenUpCount: Int

        public init(
            upgradedCount: Int,
            droppedCount: Int,
            deferredCount: Int,
            remainingCount: Int,
            givenUpCount: Int
        ) {
            self.upgradedCount = upgradedCount
            self.droppedCount = droppedCount
            self.deferredCount = deferredCount
            self.remainingCount = remainingCount
            self.givenUpCount = givenUpCount
        }
    }

    /// Drains any pending media jobs queued by the Safari Web Extension inside `queueFile`
    /// for `storeDirectory`. Returns `nil` when the queue is empty.
    public static func drainPendingMedia(
        queueFile: URL,
        storeDirectory: URL
    ) async -> PendingMediaDrainSummary? {
        let queue = PendingMediaQueue(file: queueFile)
        guard !queue.jobs().isEmpty || !queue.givenUpJobs().isEmpty else { return nil }
        let coordinator = MediaArchiveCoordinator(
            queue: queue,
            downloader: .background,
            resolveStore: { directory in ItemStore(rootDirectory: directory) }
        )
        let report = await coordinator.drain(
            storePath: NativeMessagingHost.storePath(of: storeDirectory),
            now: Date()
        )
        return PendingMediaDrainSummary(
            upgradedCount: report.upgradedCount,
            droppedCount: report.droppedCount,
            deferredCount: report.deferredCount,
            remainingCount: report.remainingCount,
            givenUpCount: report.givenUpCount
        )
    }

    public func handle(data: Data) async -> Data {
        guard !data.isEmpty, data.count <= NativeMessageFraming.maximumMessageSize else {
            return BrowserRequestDispatcher.encode(.failure(.unreadable), maximumSize: NativeMessageFraming.maximumReplySize)
        }
        return await dispatcher.dispatch(data: data, maximumReplySize: NativeMessageFraming.maximumReplySize)
    }
}
