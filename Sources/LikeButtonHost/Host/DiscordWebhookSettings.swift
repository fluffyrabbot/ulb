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

/// A `(store, ReactionID)` key, so that a webhook binding in one store never authorizes
/// outbound sends for a reaction of the same identifier (`heart`, `bookmark`) in another
/// store, a copy, or a store made where the first was.
package struct StoreScopedReactionKey: Equatable, Hashable, Sendable {
    package let storeIdentifier: String
    package let reactionID: ReactionID

    package var storageKey: String {
        "\(storeIdentifier)::\(reactionID.rawValue)"
    }

    /// The key of `reactionID` in the store of identity `store`, wherever it is.
    package static func make(store: StoreID, reactionID: ReactionID) -> StoreScopedReactionKey {
        StoreScopedReactionKey(storeIdentifier: "store:\(store)", reactionID: reactionID)
    }

    /// The key a binding was saved under before stores had identities (up to version
    /// 0.5): the folder's path and, where there is one, its device and inode. Still read,
    /// so those bindings are kept until they are next changed, and then dropped.
    package static func legacy(storeDirectory: URL, reactionID: ReactionID) -> StoreScopedReactionKey {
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
