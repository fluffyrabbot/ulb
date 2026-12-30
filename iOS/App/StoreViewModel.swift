// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonShare
import Observation

@Observable
@MainActor
final class StoreViewModel {
    private(set) var folderName = StoreBookmark.defaultFolderName
    private(set) var isCustomFolder = false
    private(set) var isUbiquitous = false
    private(set) var unavailableBookmarkName: String?
    private(set) var unavailableBookmarkReason: String?
    private(set) var reactions: [Reaction] = []
    private(set) var reactionCounts: [ReactionID: Int] = [:]
    private(set) var totalItemCount = 0
    private(set) var snapshot: StoreSnapshot?
    private(set) var filteredItems: [Item] = []
    private(set) var isLoading = false
    private(set) var statusMessage: String?
    private(set) var errorMessage: String?

    var selectedReactionID: ReactionID? {
        didSet { if selectedReactionID != oldValue { recomputeFilteredItems() } }
    }
    var searchText = "" {
        didSet { if searchText != oldValue { recomputeFilteredItems() } }
    }

    @ObservationIgnored private var reactionsByID: [ReactionID: Reaction] = [:]
    private var refreshTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?

    var buttonReactions: [Reaction] {
        StoreBookmark.buttonReactions(from: reactions)
    }

    private func recomputeFilteredItems() {
        guard let snapshot else {
            filteredItems = []
            return
        }
        let words = searchText
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let query = ItemQuery(
            words: words,
            reactionIdentifier: selectedReactionID
        )
        filteredItems = QueryService().items(matching: query, in: snapshot)
    }

    nonisolated static func listedItemCount(in snapshot: StoreSnapshot) -> Int {
        let externalIDs = Set(snapshot.reactions.filter(\.isExternal).map(\.id))
        return ExternalReaction.withoutFiledRecords(snapshot.items) {
            externalIDs.contains($0.reactionIdentifier)
        }.count
    }

    func reaction(for identifier: ReactionID) -> Reaction? {
        reactionsByID[identifier]
    }

    func reload() {
        refreshTask?.cancel()
        isLoading = true
        errorMessage = nil

        refreshTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> LoadOutcome in
                switch StoreBookmark.resolveStoreStatus() {
                case .unavailableBookmark(let savedName, let reason):
                    return .unavailableBookmark(savedName: savedName, reason: reason)
                case .available(let resolved):
                    defer { resolved.endAccess() }
                    let store = ItemStore(rootDirectory: resolved.directory)
                    let snapshot = store.snapshot(preparing: true)
                    var counts: [ReactionID: Int] = [:]
                    for item in snapshot.items {
                        counts[item.reactionIdentifier, default: 0] += 1
                    }
                    return .loaded(LoadedSnapshot(
                        folderName: resolved.displayName,
                        isCustomFolder: resolved.isCustomFolder,
                        isUbiquitous: resolved.isUbiquitous,
                        reactions: snapshot.reactions,
                        counts: counts,
                        totalItemCount: StoreViewModel.listedItemCount(in: snapshot),
                        snapshot: snapshot
                    ))
                }
            }.value

            guard !Task.isCancelled else { return }
            isLoading = false
            switch loaded {
            case .loaded(let value):
                unavailableBookmarkName = nil
                unavailableBookmarkReason = nil
                folderName = value.folderName
                isCustomFolder = value.isCustomFolder
                isUbiquitous = value.isUbiquitous
                reactions = value.reactions
                reactionsByID = Dictionary(value.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                reactionCounts = value.counts
                totalItemCount = value.totalItemCount
                snapshot = value.snapshot
                if let selected = selectedReactionID,
                   reactionsByID[selected] == nil
                {
                    selectedReactionID = nil
                }
                recomputeFilteredItems()
            case .unavailableBookmark(let savedName, let reason):
                unavailableBookmarkName = savedName
                unavailableBookmarkReason = reason
                folderName = savedName ?? StoreBookmark.defaultFolderName
                isCustomFolder = true
                reactions = []
                reactionsByID = [:]
                reactionCounts = [:]
                totalItemCount = 0
                snapshot = nil
                filteredItems = []
                errorMessage = nil
            }
        }
    }

    /// Drains deferred media downloads queued by the Safari Web Extension inside the shared
    /// App Group container while holding a balanced store security-scoped lease.
    func drainPendingMedia() {
        guard drainTask == nil else { return }
        drainTask = Task {
            defer { drainTask = nil }
            let report: PendingMediaDrainBridge.Summary? = await Task.detached(priority: .utility) {
                guard let queueFile = StoreBookmark.pendingMediaQueueFile() else { return nil }
                guard case .available(let resolved) = StoreBookmark.resolveStoreStatus() else { return nil }
                defer { resolved.endAccess() }
                return await PendingMediaDrainBridge.drain(
                    queueFile: queueFile,
                    storeDirectory: resolved.directory
                )
            }.value
            guard !Task.isCancelled, let report else { return }
            if report.upgradedCount > 0 || report.givenUpCount > 0 {
                if report.upgradedCount > 0 {
                    statusMessage = report.upgradedCount == 1
                        ? String(localized: "Finished downloading 1 queued media item")
                        : String(localized: "Finished downloading \(report.upgradedCount) queued media items")
                }
                reload()
            }
        }
    }

    func selectFolder(_ url: URL) {
        do {
            try StoreBookmark.saveSelection(url)
            unavailableBookmarkName = nil
            unavailableBookmarkReason = nil
            statusMessage = String(localized: "Using \(url.lastPathComponent)")
            errorMessage = nil
            reload()
            drainPendingMedia()
        } catch {
            errorMessage = String(localized: "Could not open folder: \(error.localizedDescription)")
        }
    }

    func resetToLocalFolder() {
        StoreBookmark.clearSelection()
        unavailableBookmarkName = nil
        unavailableBookmarkReason = nil
        statusMessage = String(localized: "Switched to on-device folder")
        errorMessage = nil
        reload()
        drainPendingMedia()
    }

    func saveQuickCapture(input: String, title: String?, to reaction: Reaction) async -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "Enter a link or text to save.")
            return false
        }

        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload: SharePayload
        if let candidateURL = URL(string: trimmed), WebURL(candidateURL) != nil {
            payload = SharePayload(
                urls: [candidateURL],
                title: cleanTitle?.isEmpty == false ? cleanTitle : nil
            )
        } else {
            payload = SharePayload(
                text: trimmed,
                title: cleanTitle?.isEmpty == false ? cleanTitle : nil
            )
        }

        let application = SourceApplication(identifier: Bundle.main.bundleIdentifier, name: "Universal Like Button")
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ShareSaveOutcome, Error> in
            do {
                return try .success(await StoreBookmark.withStoreAsync { store, _ in
                    await StagedShareBatch(payloads: [payload]).save(to: reaction, in: store, application: application)
                })
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let outcome) where !outcome.savedItems.isEmpty:
            if outcome.failedCount > 0 {
                statusMessage = outcome.savedItems.count == 1
                    ? String(localized: "Saved 1 item to \(reaction.title); \(outcome.failedCount) failed.")
                    : String(localized: "Saved \(outcome.savedItems.count) items to \(reaction.title); \(outcome.failedCount) failed.")
            } else {
                statusMessage = String(localized: "Saved to \(reaction.title)")
            }
            errorMessage = nil
            reload()
            return true
        case .success(let outcome):
            errorMessage = outcome.firstError?.localizedDescription ?? String(localized: "Nothing could be saved from that input.")
            return false
        case .failure(let error):
            errorMessage = error.localizedDescription
            return false
        }
    }

    func delete(_ item: Item) {
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try StoreBookmark.withStore { store, _ in
                        _ = try store.remove(item)
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value

            switch result {
            case .success:
                statusMessage = String(localized: "Moved item to Trash")
                reload()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private enum LoadOutcome: Sendable {
        case loaded(LoadedSnapshot)
        case unavailableBookmark(savedName: String?, reason: String)
    }

    private struct LoadedSnapshot: Sendable {
        let folderName: String
        let isCustomFolder: Bool
        let isUbiquitous: Bool
        let reactions: [Reaction]
        let counts: [ReactionID: Int]
        let totalItemCount: Int
        let snapshot: StoreSnapshot
    }
}
