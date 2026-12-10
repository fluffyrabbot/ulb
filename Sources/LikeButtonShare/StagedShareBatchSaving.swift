// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import SafeFetch

/// What became of a batch once saved: the items saved, and how many of its payloads and
/// left-out attachments were not, with the first reason.
public struct ShareSaveOutcome: Sendable {
    public let savedItems: [Item]
    public let failedCount: Int
    public let firstError: (any Error)?

    public init(savedItems: [Item], failedCount: Int, firstError: (any Error)? = nil) {
        self.savedItems = savedItems
        self.failedCount = failedCount
        self.firstError = firstError
    }
}

/// Why a payload of a share was not saved, when the store gave no reason of its own.
public enum ShareSaveFailure: Error, LocalizedError, Sendable, Equatable {
    /// The payload held no link, text, image or file that makes an item.
    case nothingToSave

    public var errorDescription: String? {
        "Nothing in the shared content could be saved."
    }
}

extension StagedShareBatch {
    /// Whether saving needs the network first: a retail shortlink to follow, or a Discord
    /// attachment to fetch before its link expires.
    public var requiresAsyncResolution: Bool {
        payloads.contains {
            SharePayloadNormalizer.hasRetailShortlink(in: $0) || SharePayloadNormalizer.hasDiscordAttachmentLink(in: $0)
        }
    }

    /// Saves each payload as it is, for a batch that needs no network, and removes what was
    /// staged. A payload that does need it fails rather than keeping a link that expires.
    public func saveSynchronously(
        to reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) -> ShareSaveOutcome {
        defer { cleanup() }
        var tally = Tally(self)
        for payload in payloads {
            tally.record(Result {
                guard var normalized = SharePayloadNormalizer.normalize(payload) else { return nil }
                if DiscordMediaPreparation.needsAsyncRescue(normalized.capture) {
                    throw DiscordMediaPreparationError.downloadFailed
                }
                normalized.capture = DiscordMediaPreparation.sanitizingProvenance(of: normalized.capture)
                return try store.save(normalized.capture, reaction: reaction, method: .shareSheet, application: application, date: date)
            })
        }
        return tally.outcome
    }

    /// Saves each payload after following retail shortlinks and fetching Discord attachments,
    /// and removes what was staged.
    public func save(
        to reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = { await SafeRedirectResolver().resolveRetailShortlink($0) },
        date: Date = Date()
    ) async -> ShareSaveOutcome {
        await save(
            to: reaction,
            in: store,
            application: application,
            resolveShortlink: resolveShortlink,
            downloader: .live,
            date: date
        )
    }

    package func save(
        to reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = { await SafeRedirectResolver().resolveRetailShortlink($0) },
        downloader: MediaDownloader,
        date: Date = Date()
    ) async -> ShareSaveOutcome {
        defer { cleanup() }
        var tally = Tally(self)
        for payload in payloads {
            do {
                guard var normalized = await SharePayloadNormalizer.normalize(payload, resolveShortlink: resolveShortlink) else {
                    tally.record(.success(nil))
                    continue
                }
                let prepared = try await DiscordMediaPreparation.prepare(normalized.capture, downloader: downloader)
                defer { prepared.cleanup() }
                normalized.capture = prepared.capture
                tally.record(.success(try store.save(
                    normalized.capture,
                    reaction: reaction,
                    method: .shareSheet,
                    application: application,
                    date: date
                )))
            } catch {
                tally.record(.failure(error))
            }
        }
        return tally.outcome
    }
}

/// The items saved from a batch and its failures, counting what was left out on reading.
private struct Tally {
    private var savedItems: [Item] = []
    private var failedCount: Int
    private var firstError: (any Error)?

    init(_ batch: StagedShareBatch) {
        failedCount = batch.rejectedCount
        firstError = batch.firstRejection
    }

    /// A payload that normalizes to nothing to save is a failure too.
    mutating func record(_ result: Result<Item?, any Error>) {
        switch result {
        case .success(let item?):
            savedItems.append(item)
        case .success(nil):
            record(.failure(ShareSaveFailure.nothingToSave))
        case .failure(let error):
            failedCount += 1
            if firstError == nil { firstError = error }
        }
    }

    var outcome: ShareSaveOutcome {
        ShareSaveOutcome(savedItems: savedItems, failedCount: failedCount, firstError: firstError)
    }
}
