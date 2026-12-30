// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

/// Validation and setup errors raised when managing Discord webhook destinations.
enum DiscordWebhookControllerError: Error, LocalizedError, Equatable {
    case emptyName
    case invalidWebhookURL
    case destinationNotFound

    var errorDescription: String? {
        switch self {
        case .emptyName:
            String(localized: "Enter a name for the Discord destination.", bundle: .module)
        case .invalidWebhookURL:
            String(localized: "Enter a valid Discord webhook URL (https://discord.com/api/webhooks/<id>/<token>, with optional ?thread_id=<id>).", bundle: .module)
        case .destinationNotFound:
            String(localized: "The selected Discord destination no longer exists.", bundle: .module)
        }
    }
}

/// Per-item or per-part delivery state surfaced to the user after a webhook send.
enum DiscordSendItemStatus: Equatable, Sendable {
    case confirmed(messageID: String)
    case unsent(reason: String)
    case deliveryUnknown(reason: String)

    var badgeTitle: String {
        switch self {
        case .confirmed: String(localized: "Confirmed", bundle: .module)
        case .unsent: String(localized: "Unsent", bundle: .module)
        case .deliveryUnknown: String(localized: "Delivery Unknown", bundle: .module)
        }
    }

    var detailText: String {
        switch self {
        case .confirmed(let messageID):
            String(localized: "Message \(messageID)", bundle: .module)
        case .unsent(let reason):
            reason
        case .deliveryUnknown(let reason):
            String(localized: "\(reason) Check the Discord channel before resending.", bundle: .module)
        }
    }
}

/// Outcome of a single item or digest part in a webhook send batch.
struct DiscordSendEntryReport: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let status: DiscordSendItemStatus
}

/// Aggregated result of sending one or more items (or digest parts) to a Discord webhook.
struct DiscordSendBatchReport: Equatable, Sendable {
    let destinationID: UUID
    let destinationName: String
    let entries: [DiscordSendEntryReport]
    let revokedDestination: Bool

    var confirmedCount: Int {
        entries.count {
            if case .confirmed = $0.status { return true }
            return false
        }
    }

    var unsentCount: Int {
        entries.count {
            if case .unsent = $0.status { return true }
            return false
        }
    }

    var deliveryUnknownCount: Int {
        entries.count {
            if case .deliveryUnknown = $0.status { return true }
            return false
        }
    }

    var isAllConfirmed: Bool {
        !entries.isEmpty && confirmedCount == entries.count
    }

    var hasDeliveryUnknown: Bool {
        deliveryUnknownCount > 0
    }

    var hasUnsent: Bool {
        unsentCount > 0
    }
}

/// Retains group membership and delivery state without retaining prepared attachment bytes.
@MainActor
final class DiscordDeliveryOperation {
    enum Content {
        case items([Item], comment: String?)
        case digest(String, number: Int, total: Int)
    }

    struct Group {
        let content: Content
        var status: DiscordSendItemStatus

        var entries: [DiscordSendEntryReport] {
            switch content {
            case .items(let items, _):
                items.map { .init(id: $0.id.rawValue, label: History.title(of: $0), status: status) }
            case .digest(_, let number, let total):
                [.init(id: "part-\(number)", label: total == 1 ? String(localized: "Sitting Digest", bundle: .module) : String(localized: "Part \(number) of \(total)", bundle: .module), status: status)]
            }
        }
    }

    let destinationID: UUID
    let destinationName: String
    let store: ItemStore?
    var groups: [Group] = []
    var isSending = false
    var revoked = false

    init(destinationID: UUID, destinationName: String, store: ItemStore? = nil) {
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.store = store
    }

    var report: DiscordSendBatchReport {
        .init(destinationID: destinationID, destinationName: destinationName,
              entries: groups.flatMap(\.entries), revokedDestination: revoked)
    }
}

/// Non-blocking result delivered after an explicit badged `ReactionPanel` drop-chute send completes.
struct DiscordDropChuteOutcome: Sendable {
    let reaction: Reaction
    let destination: DiscordWebhookDestination
    let operation: DiscordDeliveryOperation
    let report: DiscordSendBatchReport
}

/// What the History or Review window is asking the user to confirm before sending to Discord.
struct DiscordSendRequest: Identifiable, Equatable {
    enum Content: Equatable {
        case items([Item])
        case digest(DiscordSittingDigest, heading: String?)
    }

    let id = UUID()
    let sessionID: UUID
    let store: ItemStore
    let content: Content

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    var itemCount: Int {
        switch content {
        case .items(let items): items.count
        case .digest(let digest, _): digest.itemCount
        }
    }

    var containsDirectMessageItem: Bool {
        switch content {
        case .items(let items):
            DiscordWebhookController.containsDirectMessageItem(in: items)
        case .digest(let digest, _):
            digest.containsDirectMessageItem
        }
    }
}
