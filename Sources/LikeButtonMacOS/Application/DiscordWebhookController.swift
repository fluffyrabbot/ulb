// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation
import SafeFetch

/// Validation and setup errors raised when managing Discord webhook destinations.
enum DiscordWebhookControllerError: Error, LocalizedError, Equatable {
    case emptyName
    case invalidWebhookURL
    case destinationNotFound

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "Enter a name for the Discord destination."
        case .invalidWebhookURL:
            "Enter a valid Discord webhook URL (https://discord.com/api/webhooks/<id>/<token>, with optional ?thread_id=<id>)."
        case .destinationNotFound:
            "The selected Discord destination no longer exists."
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
        case .confirmed: "Confirmed"
        case .unsent: "Unsent"
        case .deliveryUnknown: "Delivery Unknown"
        }
    }

    var detailText: String {
        switch self {
        case .confirmed(let messageID):
            "Message \(messageID)"
        case .unsent(let reason):
            reason
        case .deliveryUnknown(let reason):
            "\(reason) Check the Discord channel before resending."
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
        entries.filter {
            if case .confirmed = $0.status { return true }
            return false
        }.count
    }

    var unsentCount: Int {
        entries.filter {
            if case .unsent = $0.status { return true }
            return false
        }.count
    }

    var deliveryUnknownCount: Int {
        entries.filter {
            if case .deliveryUnknown = $0.status { return true }
            return false
        }.count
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

/// Non-blocking result delivered after an explicit badged `ReactionPanel` drop-chute send completes.
struct DiscordDropChuteOutcome: Equatable, Sendable {
    let reaction: Reaction
    let destination: DiscordWebhookDestination
    let items: [Item]
    let storeDirectory: URL
    let report: DiscordSendBatchReport
}

/// What the History or Review window is asking the user to confirm before sending to Discord.
struct DiscordSendRequest: Identifiable, Equatable {
    enum Content: Equatable {
        case items([Item])
        case digest(DiscordSittingDigest, heading: String?)
    }

    let id = UUID()
    let content: Content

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

/// Coordinates host-local Discord webhook destination metadata (`settings.json`), macOS login
/// keychain secret custody (`DiscordWebhookKeychain`), store-scoped reaction drop-chute bindings,
/// previewed manual sends from History/Review, and explicit badged drop-chute dispatches.
@MainActor
@Observable
final class DiscordWebhookController {
    static let maximumBatchItems = 10

    typealias SendPayload = @Sendable (DiscordWebhookPayload, DiscordWebhookURL) async -> DiscordWebhookDeliveryResult

    @ObservationIgnored let settings: HostSettingsStore
    @ObservationIgnored let secretStore: any DiscordWebhookSecretStoring
    @ObservationIgnored let sendPayload: SendPayload

    private(set) var destinations: [DiscordWebhookDestination] = []
    private(set) var revokedDestinationIDs: Set<UUID> = []
    /// Incremented whenever store-scoped bindings change so SwiftUI views refresh badges immediately.
    private(set) var bindingRevision = 0
    /// Most recent drop-chute outcome awaiting optional user review/retry (e.g. Unsent or Delivery Unknown).
    private(set) var latestDropChuteOutcome: DiscordDropChuteOutcome?

    @ObservationIgnored var onBindingsChanged: () -> Void = {}
    @ObservationIgnored var onDropChuteCompleted: (DiscordDropChuteOutcome) -> Void = { _ in }

    init(
        settings: HostSettingsStore,
        secretStore: any DiscordWebhookSecretStoring = DiscordWebhookKeychain(),
        sendPayload: SendPayload? = nil
    ) {
        self.settings = settings
        self.secretStore = secretStore
        if let sendPayload {
            self.sendPayload = sendPayload
        } else {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
            let client = DiscordWebhookClient(appVersion: version)
            self.sendPayload = { payload, url in
                await client.send(payload, to: url)
            }
        }
        reload()
    }

    func reload() {
        let current = settings.read()
        destinations = current.discordWebhooks
        let validIDs = Set(destinations.map(\.id))
        revokedDestinationIDs = revokedDestinationIDs.intersection(validIDs)
        bindingRevision &+= 1
    }

    // MARK: - Destination Management

    @discardableResult
    func addDestination(
        name: String,
        rawWebhookURL: String,
        channelLabel: String? = nil,
        guildLabel: String? = nil
    ) throws -> DiscordWebhookDestination {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw DiscordWebhookControllerError.emptyName
        }
        guard let parsedURL = DiscordWebhookURL(parsing: rawWebhookURL) else {
            throw DiscordWebhookControllerError.invalidWebhookURL
        }
        let destination = DiscordWebhookDestination(
            name: trimmedName,
            channelLabel: Self.trimmedOptional(channelLabel),
            guildLabel: Self.trimmedOptional(guildLabel),
            hasThreadTarget: parsedURL.hasThreadTarget
        )
        try secretStore.save(parsedURL, for: destination.id)
        do {
            try settings.mutate { hostSettings in
                hostSettings.discordWebhooks.append(destination)
            }
        } catch {
            try? secretStore.delete(for: destination.id)
            throw error
        }
        reload()
        onBindingsChanged()
        return destination
    }

    func updateDestinationURL(_ rawWebhookURL: String, for destinationID: UUID) throws {
        guard destinations.contains(where: { $0.id == destinationID }) else {
            throw DiscordWebhookControllerError.destinationNotFound
        }
        guard let parsedURL = DiscordWebhookURL(parsing: rawWebhookURL) else {
            throw DiscordWebhookControllerError.invalidWebhookURL
        }
        try secretStore.save(parsedURL, for: destinationID)
        try settings.mutate { hostSettings in
            if let index = hostSettings.discordWebhooks.firstIndex(where: { $0.id == destinationID }) {
                hostSettings.discordWebhooks[index].hasThreadTarget = parsedURL.hasThreadTarget
            }
        }
        revokedDestinationIDs.remove(destinationID)
        reload()
        onBindingsChanged()
    }

    func deleteDestination(_ destinationID: UUID) throws {
        try secretStore.delete(for: destinationID)
        try settings.mutate { hostSettings in
            hostSettings.removeWebhookDestination(id: destinationID)
        }
        revokedDestinationIDs.remove(destinationID)
        reload()
        onBindingsChanged()
    }

    func sendTestMessage(to destinationID: UUID) async -> DiscordSendItemStatus {
        guard destinations.contains(where: { $0.id == destinationID }) else {
            return .unsent(reason: DiscordWebhookControllerError.destinationNotFound.localizedDescription)
        }
        let webhookURL: DiscordWebhookURL
        do {
            webhookURL = try secretStore.load(for: destinationID)
        } catch {
            return .unsent(reason: error.localizedDescription)
        }
        let payload = DiscordWebhookPayload(content: "Universal Like Button webhook connected.")
        let result = await sendPayload(payload, webhookURL)
        return mapDeliveryResult(result, for: destinationID)
    }

    // MARK: - Store-Scoped Reaction Bindings

    func boundDestination(for reaction: Reaction, in storeDirectory: URL) -> DiscordWebhookDestination? {
        _ = bindingRevision
        return settings.read().webhookDestination(for: reaction, in: storeDirectory)
    }

    @discardableResult
    func setBinding(_ destinationID: UUID?, for reaction: Reaction, in storeDirectory: URL) -> Bool {
        guard !reaction.isExternal else { return false }
        var updated = false
        settings.mutateLoggingFailure { hostSettings in
            updated = hostSettings.setWebhookBinding(destinationID, for: reaction, in: storeDirectory)
        }
        if updated {
            bindingRevision &+= 1
            onBindingsChanged()
        }
        return updated
    }

    func clearBinding(for reactionID: ReactionID, in storeDirectory: URL) {
        settings.mutateLoggingFailure { hostSettings in
            hostSettings.clearWebhookBinding(for: reactionID, in: storeDirectory)
        }
        bindingRevision &+= 1
        onBindingsChanged()
    }

    func clearBindings(for reactionIDs: [ReactionID], in storeDirectory: URL) {
        guard !reactionIDs.isEmpty else { return }
        settings.mutateLoggingFailure { hostSettings in
            for reactionID in reactionIDs {
                hostSettings.clearWebhookBinding(for: reactionID, in: storeDirectory)
            }
        }
        bindingRevision &+= 1
        onBindingsChanged()
    }

    // MARK: - Preview & Outbound Delivery

    nonisolated static func containsDirectMessageItem(in items: [Item]) -> Bool {
        items.contains { item in
            if case .link(let url) = item.payload, DiscordAddress.message(from: url)?.isDirectMessage == true {
                return true
            }
            return [item.provenance.pageURL, item.provenance.sourceURL]
                .compactMap { $0 }
                .contains { DiscordAddress.message(from: $0)?.isDirectMessage == true }
        }
    }

    /// Sends up to `maximumBatchItems` items to `destinationID`, grouping compatible attachments
    /// (up to 4 files and 24 MiB per Discord message) and returning per-item Confirmed / Unsent /
    /// Delivery Unknown outcomes.
    func sendItems(
        _ items: [Item],
        in store: ItemStore,
        to destinationID: UUID,
        comment: String? = nil
    ) async -> DiscordSendBatchReport {
        let boundedItems = Array(items.prefix(Self.maximumBatchItems))
        let destinationName = destinations.first(where: { $0.id == destinationID })?.name ?? "Discord"
        guard destinations.contains(where: { $0.id == destinationID }) else {
            return DiscordSendBatchReport(
                destinationID: destinationID,
                destinationName: destinationName,
                entries: boundedItems.map { item in
                    DiscordSendEntryReport(
                        id: item.id.rawValue,
                        label: History.title(of: item),
                        status: .unsent(reason: DiscordWebhookControllerError.destinationNotFound.localizedDescription)
                    )
                },
                revokedDestination: false
            )
        }

        let webhookURL: DiscordWebhookURL
        do {
            webhookURL = try secretStore.load(for: destinationID)
        } catch {
            return DiscordSendBatchReport(
                destinationID: destinationID,
                destinationName: destinationName,
                entries: boundedItems.map { item in
                    DiscordSendEntryReport(
                        id: item.id.rawValue,
                        label: History.title(of: item),
                        status: .unsent(reason: error.localizedDescription)
                    )
                },
                revokedDestination: false
            )
        }

        var reportsByID: [String: DiscordSendEntryReport] = [:]
        var preparedMessages: [(items: [Item], payload: DiscordWebhookPayload)] = []
        var pendingAttachmentItems: [Item] = []
        var pendingAttachments: [DiscordWebhookPayload.Attachment] = []
        var pendingCaptions: [String] = []
        var pendingBytes = 0

        func flushPendingAttachments() {
            guard !pendingAttachments.isEmpty else { return }
            let joined = pendingCaptions.isEmpty
                ? nil
                : String(pendingCaptions.joined(separator: "\n").prefix(DiscordWebhookWireEncoder.maximumContentLength))
            preparedMessages.append((
                items: pendingAttachmentItems,
                payload: DiscordWebhookPayload(content: joined, attachments: pendingAttachments)
            ))
            pendingAttachmentItems = []
            pendingAttachments = []
            pendingCaptions = []
            pendingBytes = 0
        }

        // Prepare sanitized payloads off-main on a detached task to keep dataless FD checks and
        // file reads responsive without blocking UI interaction.
        let storeSnapshot = store
        let preparationResults: [(Item, Result<PreparedOutboundShare, any Error>)] = await Task.detached(priority: .userInitiated) {
            boundedItems.map { item in
                do {
                    return (item, .success(try OutboundShareSanitizer.prepareSingleItem(item, in: storeSnapshot)))
                } catch {
                    return (item, .failure(error))
                }
            }
        }.value

        for (item, result) in preparationResults {
            switch result {
            case .failure(let error):
                reportsByID[item.id.rawValue] = DiscordSendEntryReport(
                    id: item.id.rawValue,
                    label: History.title(of: item),
                    status: .unsent(reason: error.localizedDescription)
                )
            case .success(let prepared):
                guard let single = prepared.payloads.first, prepared.payloads.count == 1 else {
                    flushPendingAttachments()
                    for payload in prepared.payloads {
                        preparedMessages.append((items: [item], payload: payload))
                    }
                    continue
                }
                if single.attachments.count == 1, let attachment = single.attachments.first {
                    let caption = single.content?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let projectedCaptionLength = pendingCaptions.reduce(0) { $0 + $1.count + 1 } + (caption?.count ?? 0)
                    let estimatedOverhead = 4_096 * (pendingAttachments.count + 1)
                    let projectedBytes = pendingBytes + attachment.data.count + projectedCaptionLength + estimatedOverhead
                    let fitsCurrentGroup = pendingAttachments.count < DiscordWebhookWireEncoder.maximumAttachmentsPerMessage
                        && projectedBytes <= DiscordWebhookClient.maximumRequestBytes
                        && projectedCaptionLength <= DiscordWebhookWireEncoder.maximumContentLength
                    if !fitsCurrentGroup {
                        flushPendingAttachments()
                    }
                    pendingAttachmentItems.append(item)
                    pendingAttachments.append(attachment)
                    if let caption, !caption.isEmpty {
                        pendingCaptions.append(caption)
                    }
                    pendingBytes += attachment.data.count
                } else {
                    flushPendingAttachments()
                    preparedMessages.append((items: [item], payload: single))
                }
            }
        }
        flushPendingAttachments()

        // Apply optional user comment to the first outgoing message when present.
        if let trimmedComment = Self.trimmedOptional(comment), !preparedMessages.isEmpty {
            let first = preparedMessages[0]
            let combinedContent: String
            if let existing = first.payload.content, !existing.isEmpty {
                combinedContent = String("\(trimmedComment)\n\(existing)".prefix(DiscordWebhookWireEncoder.maximumContentLength))
            } else {
                combinedContent = String(trimmedComment.prefix(DiscordWebhookWireEncoder.maximumContentLength))
            }
            preparedMessages[0] = (
                items: first.items,
                payload: DiscordWebhookPayload(content: combinedContent, attachments: first.payload.attachments)
            )
        }

        var revoked = false
        for message in preparedMessages {
            let delivery = await sendPayload(message.payload, webhookURL)
            if case .webhookRevoked = delivery {
                revoked = true
            }
            let status = mapDeliveryResult(delivery, for: destinationID)
            for item in message.items {
                reportsByID[item.id.rawValue] = DiscordSendEntryReport(
                    id: item.id.rawValue,
                    label: History.title(of: item),
                    status: status
                )
            }
        }

        let orderedEntries = boundedItems.compactMap { reportsByID[$0.id.rawValue] }
        return DiscordSendBatchReport(
            destinationID: destinationID,
            destinationName: destinationName,
            entries: orderedEntries,
            revokedDestination: revoked
        )
    }

    /// Sends a pre-formatted `DiscordSittingDigest` chunk-by-chunk with `wait=true`.
    func sendDigest(
        _ digest: DiscordSittingDigest,
        to destinationID: UUID
    ) async -> DiscordSendBatchReport {
        let destinationName = destinations.first(where: { $0.id == destinationID })?.name ?? "Discord"
        let prepared = OutboundShareSanitizer.prepareSittingDigest(digest)
        let partCount = prepared.payloads.count

        guard destinations.contains(where: { $0.id == destinationID }) else {
            return DiscordSendBatchReport(
                destinationID: destinationID,
                destinationName: destinationName,
                entries: prepared.payloads.enumerated().map { index, _ in
                    DiscordSendEntryReport(
                        id: "part-\(index + 1)",
                        label: partCount == 1 ? "Sitting Digest" : "Part \(index + 1) of \(partCount)",
                        status: .unsent(reason: DiscordWebhookControllerError.destinationNotFound.localizedDescription)
                    )
                },
                revokedDestination: false
            )
        }

        let webhookURL: DiscordWebhookURL
        do {
            webhookURL = try secretStore.load(for: destinationID)
        } catch {
            return DiscordSendBatchReport(
                destinationID: destinationID,
                destinationName: destinationName,
                entries: prepared.payloads.enumerated().map { index, _ in
                    DiscordSendEntryReport(
                        id: "part-\(index + 1)",
                        label: partCount == 1 ? "Sitting Digest" : "Part \(index + 1) of \(partCount)",
                        status: .unsent(reason: error.localizedDescription)
                    )
                },
                revokedDestination: false
            )
        }

        var entries: [DiscordSendEntryReport] = []
        var revoked = false
        for (index, payload) in prepared.payloads.enumerated() {
            let delivery = await sendPayload(payload, webhookURL)
            if case .webhookRevoked = delivery {
                revoked = true
            }
            let status = mapDeliveryResult(delivery, for: destinationID)
            entries.append(DiscordSendEntryReport(
                id: "part-\(index + 1)",
                label: partCount == 1 ? "Sitting Digest" : "Part \(index + 1) of \(partCount)",
                status: status
            ))
            if case .webhookRevoked = delivery {
                // Stop remaining chunks if the webhook token itself was revoked.
                for remaining in (index + 1)..<prepared.payloads.count {
                    entries.append(DiscordSendEntryReport(
                        id: "part-\(remaining + 1)",
                        label: "Part \(remaining + 1) of \(partCount)",
                        status: status
                    ))
                }
                break
            }
        }

        return DiscordSendBatchReport(
            destinationID: destinationID,
            destinationName: destinationName,
            entries: entries,
            revokedDestination: revoked
        )
    }

    /// Dispatches items saved via an explicit badged `ReactionPanel` drop to the snapshotted
    /// destination. Never modifies or removes the saved local files regardless of network outcome.
    @discardableResult
    func dispatchDropChute(
        items: [Item],
        in store: ItemStore,
        reaction: Reaction,
        destination: DiscordWebhookDestination
    ) async -> DiscordDropChuteOutcome {
        let report = await sendItems(items, in: store, to: destination.id)
        let outcome = DiscordDropChuteOutcome(
            reaction: reaction,
            destination: destination,
            items: items,
            storeDirectory: store.rootDirectory,
            report: report
        )
        latestDropChuteOutcome = outcome
        onDropChuteCompleted(outcome)
        return outcome
    }

    // MARK: - Helpers

    private func mapDeliveryResult(
        _ result: DiscordWebhookDeliveryResult,
        for destinationID: UUID
    ) -> DiscordSendItemStatus {
        switch result {
        case .confirmed(let messageID, _):
            revokedDestinationIDs.remove(destinationID)
            return .confirmed(messageID: messageID)
        case .rateLimited(let retryAfterSeconds, let isGlobal):
            let wait = String(format: "%.1f", max(0.1, retryAfterSeconds))
            let scope = isGlobal ? "Discord global rate limit" : "Discord rate limit"
            return .unsent(reason: "\(scope): wait \(wait)s before retrying.")
        case .webhookRevoked(_, let message):
            revokedDestinationIDs.insert(destinationID)
            return .unsent(reason: "Webhook revoked (\(message)). Re-save a valid webhook URL in Settings.")
        case .targetChannelUnavailable(_, let message):
            return .unsent(reason: "Target channel or thread unavailable (\(message)).")
        case .payloadTooLarge(let message):
            return .unsent(reason: message)
        case .unsent(let reason):
            return .unsent(reason: reason)
        case .deliveryUnknown(let reason):
            return .deliveryUnknown(reason: reason)
        }
    }

    private static func trimmedOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
