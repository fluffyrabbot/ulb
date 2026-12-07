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
    public init(storeDirectory: URL, settingsFile: URL? = nil, backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()) {
        let settings = HostSettingsStore(file: settingsFile ?? Self.defaultSettingsFile())
        self.init(dispatcher: NativeMessagingHost.live(
            storeDirectory: storeDirectory,
            settings: settings,
            supportsClipboardOrigin: true,
            application: SourceApplication(identifier: "com.apple.Safari", name: "Safari"),
            backlogRescue: backlogRescue
        ).dispatcher)
    }

    package init(dispatcher: BrowserRequestDispatcher) {
        self.dispatcher = dispatcher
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

    public func handle(data: Data) async -> Data {
        guard !data.isEmpty, data.count <= NativeMessageFraming.maximumMessageSize else {
            return BrowserRequestDispatcher.encode(.failure(.unreadable), maximumSize: NativeMessageFraming.maximumReplySize)
        }
        return await dispatcher.dispatch(data: data, maximumReplySize: NativeMessageFraming.maximumReplySize)
    }
}
