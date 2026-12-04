// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import Observation
import SafeFetch

@Observable
@MainActor
final class StoreViewModel {
    private(set) var folderName = StoreBookmark.defaultFolderName
    private(set) var isCustomFolder = false
    private(set) var isUbiquitous = false
    private(set) var reactions: [Reaction] = []
    private(set) var reactionCounts: [ReactionID: Int] = [:]
    private(set) var totalItemCount = 0
    private(set) var snapshot: StoreSnapshot?
    private(set) var isLoading = false
    private(set) var statusMessage: String?
    private(set) var errorMessage: String?

    var selectedReactionID: ReactionID?
    var searchText = ""

    private var refreshTask: Task<Void, Never>?

    var buttonReactions: [Reaction] {
        StoreBookmark.buttonReactions(from: reactions)
    }

    var filteredItems: [Item] {
        guard let snapshot else { return [] }
        let words = searchText
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let query = ItemQuery(
            words: words,
            reactionIdentifier: selectedReactionID
        )
        return QueryService().items(matching: query, in: snapshot)
    }

    nonisolated static func listedItemCount(in snapshot: StoreSnapshot) -> Int {
        let externalIDs = Set(snapshot.reactions.filter(\.isExternal).map(\.id))
        return ExternalReaction.withoutFiledRecords(snapshot.items) {
            externalIDs.contains($0.reactionIdentifier)
        }.count
    }

    func reaction(for identifier: ReactionID) -> Reaction? {
        reactions.first { $0.id == identifier }
    }

    func reload() {
        refreshTask?.cancel()
        isLoading = true
        errorMessage = nil

        refreshTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> Result<LoadedSnapshot, Error> in
                do {
                    return try .success(StoreBookmark.withStore { store, resolved in
                        let snapshot = store.snapshot(preparing: true)
                        var counts: [ReactionID: Int] = [:]
                        for item in snapshot.items {
                            counts[item.reactionIdentifier, default: 0] += 1
                        }
                        return LoadedSnapshot(
                            folderName: resolved.displayName,
                            isCustomFolder: resolved.isCustomFolder,
                            isUbiquitous: resolved.isUbiquitous,
                            reactions: snapshot.reactions,
                            counts: counts,
                            totalItemCount: StoreViewModel.listedItemCount(in: snapshot),
                            snapshot: snapshot
                        )
                    })
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled else { return }
            isLoading = false
            switch loaded {
            case .success(let value):
                folderName = value.folderName
                isCustomFolder = value.isCustomFolder
                isUbiquitous = value.isUbiquitous
                reactions = value.reactions
                reactionCounts = value.counts
                totalItemCount = value.totalItemCount
                snapshot = value.snapshot
                if let selected = selectedReactionID,
                   !value.reactions.contains(where: { $0.id == selected })
                {
                    selectedReactionID = nil
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    func selectFolder(_ url: URL) {
        do {
            try StoreBookmark.saveSelection(url)
            statusMessage = "Using \(url.lastPathComponent)"
            errorMessage = nil
            reload()
        } catch {
            errorMessage = "Could not open folder: \(error.localizedDescription)"
        }
    }

    func resetToLocalFolder() {
        StoreBookmark.clearSelection()
        statusMessage = "Switched to local folder"
        errorMessage = nil
        reload()
    }

    func saveQuickCapture(input: String, title: String?, to reaction: Reaction) async -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Enter a link or text to save."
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

        let normalized = await IOSShareExtractor.normalize(payload)
        guard let capture = normalized?.capture else {
            errorMessage = "Nothing could be saved from that input."
            return false
        }

        let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
            do {
                try StoreBookmark.withStore { store, _ in
                    _ = try store.save(
                        capture,
                        reaction: reaction,
                        method: .shareSheet,
                        application: SourceApplication(
                            identifier: Bundle.main.bundleIdentifier,
                            name: "Universal Like Button"
                        )
                    )
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            statusMessage = "Saved to \(reaction.title)"
            errorMessage = nil
            reload()
            return true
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
                statusMessage = "Moved item to Trash"
                reload()
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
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
