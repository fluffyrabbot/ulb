// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import ImageIO
import LikeButtonCore
import SwiftUI

/// Session-scoped request identifying the near-duplicate cluster shown in `NearDuplicateResolverSheet`.
struct DuplicateComparisonRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sessionID: UUID
    let anchorID: Item.ID
    let clusterIDs: [Item.ID]
}

/// File properties inspected without faulting cloud-evicted (`SF_DATALESS`) files or following symlinks.
struct DuplicateItemMetrics: Equatable, Sendable {
    let pixelWidth: Int?
    let pixelHeight: Int?
    let byteCount: Int?
    let fileExtension: String
    let isDataless: Bool

    var pixelArea: Int? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return nil }
        return pixelWidth * pixelHeight
    }

    var resolutionText: String? {
        guard let pixelWidth, let pixelHeight else { return nil }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    var sizeText: String? {
        byteCount.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    }

    /// Reads bounded image header bytes via `VerifiedPath.localPrefix` (`LocalFileWorker` with
    /// `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` and `O_NOFOLLOW`) so cloud-evicted files never download.
    nonisolated static func load(
        for item: Item,
        fileURL: URL,
        knownByteCount: Int?,
        knownDataless: Bool
    ) -> DuplicateItemMetrics {
        let ext = fileURL.pathExtension.uppercased()
        let dataless = knownDataless
            || FileAvailability.hasCloudPlaceholder(for: fileURL)
            || FileAvailability.isDataless(fileURL)
        guard !dataless else {
            return DuplicateItemMetrics(
                pixelWidth: nil,
                pixelHeight: nil,
                byteCount: knownByteCount,
                fileExtension: ext,
                isDataless: true
            )
        }

        let byteCount = knownByteCount ?? SnapshotEntryCache.FileFingerprint.of(fileURL).map { Int($0.fileSize) }
        var width: Int?
        var height: Int?
        if case .image = item.payload {
            do {
                let headerBytes = try VerifiedPath.localPrefix(fileURL, count: 256 * 1024)
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                if let source = CGImageSourceCreateWithData(headerBytes as CFData, options),
                   let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any] {
                    width = properties[kCGImagePropertyPixelWidth] as? Int
                    height = properties[kCGImagePropertyPixelHeight] as? Int
                }
            } catch LocalFileReadError.datalessCloudFile {
                return DuplicateItemMetrics(
                    pixelWidth: nil,
                    pixelHeight: nil,
                    byteCount: byteCount,
                    fileExtension: ext,
                    isDataless: true
                )
            } catch {
                // Non-regular or unreadable image leaves pixel dimensions nil.
            }
        }
        return DuplicateItemMetrics(
            pixelWidth: width,
            pixelHeight: height,
            byteCount: byteCount,
            fileExtension: ext,
            isDataless: false
        )
    }
}

/// Deterministic keeper recommendation and safe default cleanup scope for a near-duplicate cluster.
enum NearDuplicateRecommender {
    /// Picks the highest-resolution, largest, personally filed, oldest capture in the cluster.
    /// When either side's dimensions or size are unknown (such as cloud-evicted items), that
    /// comparison is skipped rather than penalizing the unknown copy.
    static func recommendedKeeperID(
        among items: [Item],
        metricsByID: [Item.ID: DuplicateItemMetrics],
        isRecord: (Item) -> Bool
    ) -> Item.ID? {
        items.max { lhs, rhs in
            let leftMetrics = metricsByID[lhs.id]
            let rightMetrics = metricsByID[rhs.id]
            if let leftArea = leftMetrics?.pixelArea, let rightArea = rightMetrics?.pixelArea, leftArea != rightArea {
                return leftArea < rightArea
            }
            if let leftBytes = leftMetrics?.byteCount, let rightBytes = rightMetrics?.byteCount, leftBytes != rightBytes {
                return leftBytes < rightBytes
            }
            let leftPersonal = !isRecord(lhs)
            let rightPersonal = !isRecord(rhs)
            if leftPersonal != rightPersonal { return !leftPersonal && rightPersonal }

            if lhs.captureDate != rhs.captureDate { return lhs.captureDate > rhs.captureDate }
            return lhs.id.rawValue > rhs.id.rawValue
        }?.id
    }

    /// Returns the items eligible for default Trash selection: strictly other copies in the
    /// keeper's own reaction folder that are not external site records (`Given Elsewhere`).
    static func defaultTrashIDs(
        keeping keeper: Item,
        among items: [Item],
        isRecord: (Item) -> Bool
    ) -> Set<Item.ID> {
        guard !isRecord(keeper) else { return [] }
        return Set(items.compactMap { item in
            guard item.id != keeper.id,
                  !isRecord(item),
                  item.reactionIdentifier == keeper.reactionIdentifier
            else { return nil }
            return item.id
        })
    }
}

/// Side-by-side comparison sheet for triaging near-duplicate items with safe scope defaults,
/// undoable cleanup, and cluster-scoped APFS block sharing.
struct NearDuplicateResolverSheet: View {
    let request: DuplicateComparisonRequest
    @Bindable var history: History
    @Environment(\.dismiss) private var dismiss

    @State private var selectedKeeperID: Item.ID?
    @State private var selectedToTrash: Set<Item.ID> = []
    @State private var metricsByID: [Item.ID: DuplicateItemMetrics] = [:]
    @State private var metricsLoaded = false
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var clusterItems: [Item] {
        guard history.sessionID == request.sessionID else { return [] }
        let itemsByID = history.index.itemsByID
        return request.clusterIDs.compactMap { itemsByID[$0] }
    }

    private var recommendedID: Item.ID? {
        guard metricsLoaded else { return nil }
        return NearDuplicateRecommender.recommendedKeeperID(
            among: clusterItems,
            metricsByID: metricsByID,
            isRecord: history.isRecord
        )
    }

    private var activeKeeper: Item? {
        if let selectedKeeperID, let item = clusterItems.first(where: { $0.id == selectedKeeperID }) {
            return item
        }
        if let recommendedID, let item = clusterItems.first(where: { $0.id == recommendedID }) {
            return item
        }
        return clusterItems.first
    }

    private var effectiveTrashIDs: [Item.ID] {
        guard let keeper = activeKeeper else { return [] }
        return clusterItems.map(\.id).filter { $0 != keeper.id && selectedToTrash.contains($0) }
    }

    /// True only when at least two local non-dataless cluster members share an identical content digest.
    private var hasMatchingContentDigests: Bool {
        let digests = clusterItems.compactMap { item -> ContentDigest? in
            guard metricsByID[item.id]?.isDataless != true, !history.isDataless(item) else { return nil }
            return history.index.contentDigestsByID[item.id]
        }
        return Set(digests).count < digests.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Compare Near Duplicates", bundle: .module))
                        .font(.headline)
                    Text(String(localized: "Choose the copy to keep. Copies in other reactions and site records stay kept unless you select them to trash. Moving items to Trash can be undone with Command-Z.", bundle: .module))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(String(localized: "Close", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }

            if clusterItems.count < 2 {
                ContentUnavailableView {
                    Label(String(localized: "No Duplicates Remaining", bundle: .module), systemImage: "checkmark.circle")
                } description: {
                    Text(String(localized: "Only one copy remains in this store.", bundle: .module))
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(clusterItems) { item in
                            duplicateCard(for: item)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(minHeight: 320)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack(spacing: 10) {
                if metricsLoaded && hasMatchingContentDigests {
                    Button(String(localized: "Share Disk Blocks", bundle: .module)) {
                        Task { await runShareStorage() }
                    }
                    .disabled(isWorking)
                    .help(String(localized: "Deduplicate byte-identical files in this cluster on APFS without removing any copy.", bundle: .module))
                }
                Spacer()
                if clusterItems.count >= 2, let keeper = activeKeeper {
                    let trashIDs = effectiveTrashIDs
                    Button(trashIDs.isEmpty
                        ? String(localized: "Select Copies to Trash", bundle: .module)
                        : (trashIDs.count == 1 ? String(localized: "Move 1 Copy to Trash", bundle: .module) : String(localized: "Move \(trashIDs.count) Copies to Trash", bundle: .module))) {
                        Task { await runKeepSelected(keeperID: keeper.id, trashIDs: trashIDs) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || !metricsLoaded || trashIDs.isEmpty)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 660, idealWidth: 760, maxWidth: 940)
        .task(id: request.id) {
            await loadMetrics()
        }
        .onChange(of: history.sessionID) {
            if history.sessionID != request.sessionID { dismiss() }
        }
    }

    private func duplicateCard(for item: Item) -> some View {
        let isKeeper = activeKeeper?.id == item.id
        let isRecommended = recommendedID == item.id
        let isMarkedForTrash = !isKeeper && selectedToTrash.contains(item.id)
        let isSiteRecord = history.isRecord(item)
        let isOtherReaction = activeKeeper.map { $0.reactionIdentifier != item.reactionIdentifier } ?? false
        let metrics = metricsByID[item.id]

        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ThumbnailView(
                    file: history.fileURL(of: item),
                    loader: history.thumbnails,
                    fills: false,
                    side: 200,
                    modified: history.modificationDate(of: item),
                    isDataless: history.isDataless(item),
                    bindingID: ItemLocator(itemID: item.id)?.bindingID
                )
                .frame(width: 210, height: 150)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 4) {
                    if isRecommended {
                        Text(String(localized: "Recommended", bundle: .module))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    if item.id == request.anchorID {
                        Text(String(localized: "Current", bundle: .module, comment: "Marks the copy the comparison was opened from"))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    }
                }
                .padding(6)
            }

            Text(History.title(of: item))
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .truncationMode(.middle)

            VStack(alignment: .leading, spacing: 3) {
                if let reaction = history.reaction(of: item) {
                    HStack(spacing: 4) {
                        ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 13)
                        Text(reaction.title)
                            .lineLimit(1)
                    }
                }
                let specs = [metrics?.resolutionText, metrics?.sizeText, metrics?.fileExtension.isEmpty == false ? metrics?.fileExtension : nil]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                if !specs.isEmpty {
                    Text(specs)
                        .monospacedDigit()
                }
                if metrics?.isDataless == true {
                    Label(String(localized: "Stored in cloud — dimensions unread", bundle: .module), systemImage: "icloud")
                }
                if !isKeeper {
                    if isSiteRecord {
                        Text(String(localized: "Site record · kept by default", bundle: .module))
                            .foregroundStyle(.secondary)
                    } else if isOtherReaction {
                        Text(String(localized: "Another reaction · kept by default", bundle: .module))
                            .foregroundStyle(.secondary)
                    }
                }
                Text([HistoryGrouping.site(of: item), History.savedText(of: item.captureDate)].compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Button(isKeeper ? String(localized: "Keeping", bundle: .module, comment: "State: this copy is kept") : String(localized: "Set as Keeper", bundle: .module)) {
                    chooseKeeper(item)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .tint(isKeeper ? .accentColor : nil)

                if !isKeeper {
                    Toggle(String(localized: "Trash", bundle: .module, comment: "Verb: move to the Trash"), isOn: Binding(
                        get: { isMarkedForTrash },
                        set: { shouldTrash in
                            if shouldTrash {
                                selectedToTrash.insert(item.id)
                            } else {
                                selectedToTrash.remove(item.id)
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                }

                Spacer(minLength: 4)

                Button {
                    HistoryActions.showInFinder([item], in: history)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Show in Finder", bundle: .module))
                .accessibilityLabel(String(localized: "Show \(History.title(of: item)) in Finder", bundle: .module))
            }
        }
        .padding(10)
        .frame(width: 240)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isKeeper
                    ? Color.accentColor.opacity(0.08)
                    : (isMarkedForTrash ? Color.red.opacity(0.06) : Color.secondary.opacity(0.05)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isKeeper ? Color.accentColor : (isMarkedForTrash ? Color.red.opacity(0.5) : Color.primary.opacity(0.1)),
                    lineWidth: isKeeper ? 2 : 1
                )
        )
        .accessibilityElement(children: .contain)
    }

    private func chooseKeeper(_ keeper: Item) {
        selectedKeeperID = keeper.id
        selectedToTrash = NearDuplicateRecommender.defaultTrashIDs(
            keeping: keeper,
            among: clusterItems,
            isRecord: history.isRecord
        )
    }

    private func loadMetrics() async {
        metricsLoaded = false
        let items = clusterItems
        let activeStore = history.store
        let inputs = items.map { item in
            (
                item: item,
                url: activeStore.fileURL(of: item),
                byteCount: history.byteCount(of: item),
                isDataless: history.isDataless(item)
            )
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            var map: [Item.ID: DuplicateItemMetrics] = [:]
            map.reserveCapacity(inputs.count)
            for entry in inputs {
                map[entry.item.id] = DuplicateItemMetrics.load(
                    for: entry.item,
                    fileURL: entry.url,
                    knownByteCount: entry.byteCount,
                    knownDataless: entry.isDataless
                )
            }
            return map
        }.value
        guard !Task.isCancelled else { return }
        metricsByID = loaded
        metricsLoaded = true
        if selectedKeeperID == nil,
           let recommended = NearDuplicateRecommender.recommendedKeeperID(
               among: clusterItems,
               metricsByID: loaded,
               isRecord: history.isRecord
           ),
           let keeper = clusterItems.first(where: { $0.id == recommended }) {
            chooseKeeper(keeper)
        } else if let keeper = activeKeeper {
            selectedToTrash = NearDuplicateRecommender.defaultTrashIDs(
                keeping: keeper,
                among: clusterItems,
                isRecord: history.isRecord
            )
        }
    }

    private func runKeepSelected(keeperID: Item.ID, trashIDs: [Item.ID]) async {
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        defer { isWorking = false }
        do {
            try await history.keepDuplicateAndTrashOthers(
                keeping: keeperID,
                trashing: trashIDs,
                sessionID: request.sessionID
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runShareStorage() async {
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        defer { isWorking = false }
        do {
            let report = try await history.shareDuplicateStorage(of: clusterItems, sessionID: request.sessionID)
            if !report.isSupported {
                statusMessage = String(localized: "This folder’s file system or iCloud Drive does not support copy-on-write block sharing.", bundle: .module)
            } else if report.sharedFileCount > 0 {
                let saved = ByteCountFormatter.string(fromByteCount: report.sharedByteCount, countStyle: .file)
                statusMessage = report.sharedFileCount == 1
                    ? String(localized: "Shared disk blocks across 1 duplicate file in this cluster (\(saved) reclaimed).", bundle: .module)
                    : String(localized: "Shared disk blocks across \(report.sharedFileCount) duplicate files in this cluster (\(saved) reclaimed).", bundle: .module)
            } else if report.alreadySharedFileCount > 0 {
                statusMessage = String(localized: "Byte-identical files in this cluster already share disk blocks.", bundle: .module)
            } else {
                statusMessage = String(localized: "These images carry different embedded capture metadata or compression bytes, so APFS cannot clone their disk blocks.", bundle: .module)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
