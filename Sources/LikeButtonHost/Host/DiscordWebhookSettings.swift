// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Non-secret metadata for a user-configured Discord Channel / Thread Webhook destination.
///
/// The actual webhook secret URL (`https://discord.com/api/v10/webhooks/<id>/<token>`) is
/// stored exclusively in the OS credential store (macOS login keychain) and is never placed
/// in `settings.json`, Finder store folders, `.reaction.json`, `export`, or `serve-mcp`.
package struct DiscordWebhookDestination: Codable, Equatable, Hashable, Sendable, Identifiable {
    package let id: UUID
    package var name: String
    package var channelLabel: String?
    package var guildLabel: String?
    package var hasThreadTarget: Bool
    package let createdAt: Date

    package init(
        id: UUID = UUID(),
        name: String,
        channelLabel: String? = nil,
        guildLabel: String? = nil,
        hasThreadTarget: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.channelLabel = channelLabel
        self.guildLabel = guildLabel
        self.hasThreadTarget = hasThreadTarget
        self.createdAt = createdAt
    }
}

/// Locally verified `(storeIdentifier, ReactionID)` key preventing a webhook binding in one
/// store from authorizing outbound sends for an identically named reaction (`heart`, `bookmark`)
/// in a different or replaced store.
package struct StoreScopedReactionKey: Equatable, Hashable, Sendable {
    package let storeIdentifier: String
    package let reactionID: ReactionID

    package var storageKey: String {
        "\(storeIdentifier)::\(reactionID.rawValue)"
    }

    package static func make(storeDirectory: URL, reactionID: ReactionID) -> StoreScopedReactionKey {
        let resolved = storeDirectory.resolvingSymlinksInPath()
        let comparable = StoreLocation.comparablePath(of: resolved)
        let identity = directoryIdentity(of: resolved)
        let storeIdentifier = identity.map { "\(comparable)#\($0)" } ?? comparable
        return StoreScopedReactionKey(storeIdentifier: storeIdentifier, reactionID: reactionID)
    }

    private static func directoryIdentity(of url: URL) -> String? {
        #if canImport(Darwin) || canImport(Glibc)
        return url.withUnsafeFileSystemRepresentation { path -> String? in
            guard let path else { return nil }
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            return "\(info.st_dev):\(info.st_ino)"
        }
        #else
        return nil
        #endif
    }
}
