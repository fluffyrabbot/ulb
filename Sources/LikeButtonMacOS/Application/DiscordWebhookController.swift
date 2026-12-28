// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation
import os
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
                [.init(id: "part-\(number)", label: total == 1 ? "Sitting Digest" : "Part \(number) of \(total)", status: status)]
            }
        }
    }

    let destinationID: UUID
    let destinationName: String
    let store: ItemStore?
    fileprivate var groups: [Group] = []
    fileprivate var isSending = false
    fileprivate var revoked = false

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

/// Coordinates host-local Discord webhook destination metadata (`settings.json`), macOS login
/// keychain secret custody (`DiscordWebhookKeychain`), store-scoped reaction drop-chute bindings,
/// previewed manual sends from History/Review, and explicit badged drop-chute dispatches.
@MainActor
@Observable
final class DiscordWebhookController {
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "discord-webhooks")
    static let maximumBatchItems = 10

    typealias SendPayload = @Sendable (DiscordWebhookPayload, DiscordWebhookURL) async -> DiscordWebhookDeliveryResult

    @ObservationIgnored let settings: HostSettingsStore
    @ObservationIgnored let secretStore: any DiscordWebhookSecretStoring
    @ObservationIgnored let sendPayload: SendPayload
    @ObservationIgnored private var cachedSettings = HostSettings()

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
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? BuildVersion.fallback
            let client = DiscordWebhookClient(appVersion: version)
            self.sendPayload = { payload, url in
                await client.send(payload, to: url)
            }
        }
        reload()
    }

    func reload() {
        let current = settings.read()
        cachedSettings = current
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

    func boundDestination(for reaction: Reaction, in store: ItemStore) -> DiscordWebhookDestination? {
        _ = bindingRevision
        return cachedSettings.webhookDestination(for: reaction, in: store)
    }

    func boundDestinations(for reactions: [Reaction], in store: ItemStore) -> [ReactionID: DiscordWebhookDestination] {
        _ = bindingRevision
        return Dictionary(uniqueKeysWithValues: reactions.compactMap { reaction in
            cachedSettings.webhookDestination(for: reaction, in: store).map { (reaction.id, $0) }
        })
    }

    /// Binds `reaction` of `store` to a destination, or clears its binding. A binding is
    /// kept for the store's identity, so a store the application has not yet opened is
    /// given one first.
    @discardableResult
    func setBinding(_ destinationID: UUID?, for reaction: Reaction, in store: ItemStore) -> Bool {
        guard !reaction.isExternal else { return false }
        if destinationID != nil, store.identity == nil {
            do {
                try store.establishIdentity()
            } catch {
                Self.logger.error("The store could not be given an identity: \(String(describing: error), privacy: .public)")
            }
        }
        var updated = false
        settings.mutateLoggingFailure { hostSettings in
            updated = hostSettings.setWebhookBinding(destinationID, for: reaction, in: store)
        }
        if updated {
            cachedSettings = settings.read()
            bindingRevision &+= 1
            onBindingsChanged()
        }
        return updated
    }

    func clearBinding(for reactionID: ReactionID, in store: ItemStore) {
        settings.mutateLoggingFailure { hostSettings in
            hostSettings.clearWebhookBinding(for: reactionID, in: store)
        }
        cachedSettings = settings.read()
        bindingRevision &+= 1
        onBindingsChanged()
    }

    func clearBindings(for reactionIDs: [ReactionID], in store: ItemStore) {
        guard !reactionIDs.isEmpty else { return }
        settings.mutateLoggingFailure { hostSettings in
            for reactionID in reactionIDs {
                hostSettings.clearWebhookBinding(for: reactionID, in: store)
            }
        }
        cachedSettings = settings.read()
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

    func deliverDigest(_ digest: DiscordSittingDigest, to destinationID: UUID) async -> DiscordDeliveryOperation {
        let operation = makeOperation(to: destinationID)
        operation.groups = digest.parts.enumerated().map { index, part in
            .init(content: .digest(part, number: index + 1, total: digest.parts.count), status: .unsent(reason: "Waiting to send."))
        }
        await retry(operation)
        return operation
    }

    func deliverItems(
        _ items: [Item], in store: ItemStore, to destinationID: UUID, comment: String? = nil
    ) async -> DiscordDeliveryOperation {
        let operation = makeOperation(to: destinationID, store: store)
        var note = Self.trimmedOptional(comment)
        let endpoint: DiscordWebhookURL
        var pending: [(item: Item, payload: DiscordWebhookPayload)] = []

        func recordUnsent(_ item: Item, reason: String) {
            operation.groups.append(.init(content: .items([item], comment: note), status: .unsent(reason: reason)))
            note = nil
        }

        let boundedItems = items.prefix(Self.maximumBatchItems)
        do {
            endpoint = try webhookURL(for: destinationID)
        } catch {
            for item in boundedItems { recordUnsent(item, reason: error.localizedDescription) }
            return operation
        }

        func sendGroup(_ prepared: [(item: Item, payload: DiscordWebhookPayload)]) async {
            guard !prepared.isEmpty else { return }
            let content = DiscordDeliveryOperation.Content.items(prepared.map(\.item), comment: note)
            let payload = Self.combine(prepared.map(\.payload), comment: note)
            note = nil
            let status = await send(payload, to: endpoint, for: operation)
            operation.groups.append(.init(content: content, status: status))
        }

        func flush() async {
            let group = pending
            pending.removeAll()
            await sendGroup(group)
        }

        for item in boundedItems {
            let captionLength = OutboundShareSanitizer.attachmentCaptionLength(for: item)
            if captionLength == nil { await flush() }
            if operation.revoked {
                recordUnsent(item, reason: "The webhook was revoked.")
                continue
            }
            do {
                let payload: DiscordWebhookPayload
                if let captionLength, !pending.isEmpty,
                   let limit = Self.availableAttachmentBytes(after: pending.map(\.payload), captionLength: captionLength) {
                    do {
                        payload = try await Self.prepare(item, in: store, maximumAttachmentBytes: limit)
                    } catch LocalFileReadError.fileTooLarge where limit < DiscordWebhookClient.maximumFileBytes {
                        await flush()
                        if operation.revoked {
                            recordUnsent(item, reason: "The webhook was revoked.")
                            continue
                        }
                        payload = try await Self.prepare(item, in: store)
                    }
                } else {
                    await flush()
                    if operation.revoked {
                        recordUnsent(item, reason: "The webhook was revoked.")
                        continue
                    }
                    payload = try await Self.prepare(item, in: store)
                }
                if payload.attachments.isEmpty {
                    await flush()
                    if operation.revoked {
                        recordUnsent(item, reason: "The webhook was revoked.")
                    } else {
                        await sendGroup([(item, payload)])
                    }
                } else {
                    pending.append((item, payload))
                    if pending.count == DiscordWebhookWireEncoder.maximumAttachmentsPerMessage { await flush() }
                }
            } catch {
                await flush()
                operation.groups.append(.init(content: .items([item], comment: nil), status: .unsent(reason: error.localizedDescription)))
            }
        }
        await flush()
        if let note, let first = operation.groups.first, case .items(let items, _) = first.content {
            operation.groups[0] = .init(content: .items(items, comment: note), status: first.status)
        }
        return operation
    }

    func retry(_ operation: DiscordDeliveryOperation) async {
        guard !operation.isSending else { return }
        operation.isSending = true
        defer { operation.isSending = false }
        let endpoint = Result { try webhookURL(for: operation.destinationID) }
        operation.revoked = false
        for index in operation.groups.indices {
            guard case .unsent = operation.groups[index].status else { continue }
            do {
                let url = try endpoint.get()
                let payload: DiscordWebhookPayload
                switch operation.groups[index].content {
                case .digest(let text, _, _):
                    payload = DiscordWebhookPayload(content: text)
                case .items(let items, let comment):
                    guard let store = operation.store else { preconditionFailure("Item delivery requires a store.") }
                    var prepared: [DiscordWebhookPayload] = []
                    for item in items {
                        if prepared.isEmpty {
                            prepared.append(try await Self.prepare(item, in: store))
                        } else {
                            guard let caption = OutboundShareSanitizer.attachmentCaptionLength(for: item),
                                  let limit = Self.availableAttachmentBytes(after: prepared, captionLength: caption)
                            else { throw DeliveryPreparationError.groupTooLarge }
                            let next = try await Self.prepare(item, in: store, maximumAttachmentBytes: limit)
                            guard !next.attachments.isEmpty else { throw DeliveryPreparationError.groupTooLarge }
                            prepared.append(next)
                        }
                    }
                    guard prepared.count == 1 || prepared.allSatisfy({ !$0.attachments.isEmpty })
                    else { throw DeliveryPreparationError.groupTooLarge }
                    payload = Self.combine(prepared, comment: comment)
                }
                operation.groups[index].status = await send(payload, to: url, for: operation)
                if operation.revoked { break }
            } catch {
                operation.groups[index].status = .unsent(reason: error.localizedDescription)
            }
        }
    }

    private enum DeliveryPreparationError: LocalizedError {
        case groupTooLarge

        var errorDescription: String? { "The files in this message no longer fit in one Discord upload." }
    }

    private nonisolated static func prepare(
        _ item: Item, in store: ItemStore, maximumAttachmentBytes: Int = DiscordWebhookClient.maximumFileBytes
    ) async throws -> DiscordWebhookPayload {
        try await Task.detached(priority: .userInitiated) {
            let prepared = try OutboundShareSanitizer.prepareSingleItem(item, in: store, maximumAttachmentBytes: maximumAttachmentBytes)
            precondition(prepared.payloads.count == 1, "A single item must prepare one Discord message.")
            return prepared.payloads[0]
        }.value
    }

    private static func availableAttachmentBytes(after payloads: [DiscordWebhookPayload], captionLength: Int) -> Int? {
        let captions = payloads.compactMap(\.content)
        let contentLength = captions.joined(separator: "\n").count + captionLength + (captions.isEmpty ? 0 : 1)
        guard contentLength <= DiscordWebhookWireEncoder.maximumContentLength else { return nil }
        let attachments = payloads.flatMap(\.attachments)
        let usedBytes = attachments.reduce(0) { $0 + $1.data.count + 4_096 }
        let remaining = DiscordWebhookClient.maximumRequestBytes - usedBytes - contentLength - 4_096
        return remaining > 0 ? min(remaining, DiscordWebhookClient.maximumFileBytes) : nil
    }

    private static func combine(_ payloads: [DiscordWebhookPayload], comment: String?) -> DiscordWebhookPayload {
        let text = ([comment].compactMap { $0 } + payloads.compactMap(\.content)).joined(separator: "\n")
        return DiscordWebhookPayload(
            content: text.isEmpty ? nil : String(text.prefix(DiscordWebhookWireEncoder.maximumContentLength)),
            attachments: payloads.flatMap(\.attachments)
        )
    }

    private func makeOperation(to destinationID: UUID, store: ItemStore? = nil) -> DiscordDeliveryOperation {
        .init(destinationID: destinationID,
              destinationName: destinations.first(where: { $0.id == destinationID })?.name ?? "Discord",
              store: store)
    }

    private func webhookURL(for destinationID: UUID) throws -> DiscordWebhookURL {
        guard destinations.contains(where: { $0.id == destinationID }) else {
            throw DiscordWebhookControllerError.destinationNotFound
        }
        return try secretStore.load(for: destinationID)
    }

    private func send(_ payload: DiscordWebhookPayload, to url: DiscordWebhookURL, for operation: DiscordDeliveryOperation) async -> DiscordSendItemStatus {
        let delivery = await sendPayload(payload, url)
        if case .webhookRevoked = delivery { operation.revoked = true }
        return mapDeliveryResult(delivery, for: operation.destinationID)
    }

    @discardableResult
    func dispatchDropChute(
        items: [Item], in store: ItemStore, reaction: Reaction, destination: DiscordWebhookDestination
    ) async -> DiscordDropChuteOutcome {
        let operation = await deliverItems(items, in: store, to: destination.id)
        return reportDropChute(operation, reaction: reaction, destination: destination)
    }

    func retryDropChute(_ previous: DiscordDropChuteOutcome) async {
        await retry(previous.operation)
        _ = reportDropChute(previous.operation, reaction: previous.reaction, destination: previous.destination)
    }

    private func reportDropChute(
        _ operation: DiscordDeliveryOperation, reaction: Reaction, destination: DiscordWebhookDestination
    ) -> DiscordDropChuteOutcome {
        let outcome = DiscordDropChuteOutcome(reaction: reaction, destination: destination, operation: operation, report: operation.report)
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
