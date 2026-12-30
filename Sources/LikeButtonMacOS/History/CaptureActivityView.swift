// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Live-resolved target of a privacy-safe `CaptureReceipt`, computed by matching
/// `CaptureReceipt.itemUUIDs` against the current store snapshot.
enum CaptureReceiptResolution: Equatable {
    case matched(Item)
    case ambiguous(count: Int, first: Item)
    case movedOrRemoved
    case none
}

/// Shows active `PendingMediaQueue` retries and recent `CaptureReceiptLog` activity
/// for the active archive folder inside the History Activity popover.
struct CaptureActivityView: View {
    @Bindable var history: History
    var onRetryNow: (String?) -> Void
    var onOpenIncompleteSaves: () -> Void
    var onRevealInHistory: (Item.ID) -> Void

    @State private var pendingJobs: [PendingMediaJob] = []
    @State private var receipts: [CaptureReceipt] = []
    @State private var itemsByUUID: [UUID: [Item]] = [:]
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Capture Activity", bundle: .module))
                        .font(.headline)
                    Text(String(localized: "This Mac only — historical activity. Archive folders remain the sole source of truth.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if history.section != .incomplete && history.count(in: .incomplete) > 0 {
                    Button(String(localized: "Incomplete (\(history.count(in: .incomplete)))", bundle: .module)) {
                        onOpenIncompleteSaves()
                    }
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Open Incomplete Saves (\(history.count(in: .incomplete)))", bundle: .module))
                }
                Button {
                    refresh()
                } label: {
                    Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isLoading)
                .accessibilityLabel(String(localized: "Refresh capture activity", bundle: .module))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            List {
                if !pendingJobs.isEmpty {
                    Section {
                        ForEach(pendingJobs, id: \.id) { job in
                            pendingJobRow(job)
                        }
                    } header: {
                        HStack {
                            Text(String(localized: "Pending Media Retries (\(pendingJobs.count))", bundle: .module))
                            Spacer()
                            Button(String(localized: "Retry Now", bundle: .module)) {
                                onRetryNow(nil)
                                refresh()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }

                Section {
                    if receipts.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "No recent capture activity recorded on this Mac.", bundle: .module))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text(String(localized: "Saves from the browser extension, floating button, clipboard, Services, and imports appear here.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ForEach(receipts) { receipt in
                            receiptRow(receipt)
                        }
                    }
                } header: {
                    HStack {
                        Text(String(localized: "Recent Activity", bundle: .module))
                        Spacer()
                        if !receipts.isEmpty {
                            Button(String(localized: "Clear Activity", bundle: .module)) {
                                clearReceipts()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .task(id: history.contents.generation) {
            refresh()
        }
        .onChange(of: history.pendingMediaItemIDs) { _, _ in
            refresh()
        }
    }

    private func pendingJobRow(_ job: PendingMediaJob) -> some View {
        let reactionTitle = history.catalog.reaction(job.reactionIdentifier)?.title ?? job.reactionIdentifier.rawValue
        let nextTry = Date.fromUnixMilliseconds(job.nextAttemptMilliseconds)
        let countLabel = job.downloads.count == 1 ? String(localized: "1 attachment", bundle: .module) : String(localized: "\(job.downloads.count) attachments", bundle: .module)
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(reactionTitle) · \(countLabel)")
                    .font(.callout.weight(.medium))
                Text(String(localized: "Attempt \(min(job.attempts + 1, PendingMediaQueue.maximumAttempts)) of \(PendingMediaQueue.maximumAttempts) · Next try \(nextTry.formatted(.relative(presentation: .named)))", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(String(localized: "Retry", bundle: .module)) {
                onRetryNow(job.id)
                refresh()
            }
            .controlSize(.small)
            .accessibilityLabel(String(localized: "Retry \(countLabel) for \(reactionTitle) now", bundle: .module))
            Button(String(localized: "Dismiss", bundle: .module)) {
                dismissPendingJob(job)
            }
            .controlSize(.small)
            .accessibilityLabel(String(localized: "Dismiss pending retry for \(reactionTitle)", bundle: .module))
        }
        .padding(.vertical, 2)
    }

    private func receiptRow(_ receipt: CaptureReceipt) -> some View {
        let resolution = Self.resolve(receipt, itemsByUUID: itemsByUUID)
        let reactionTitle = history.catalog.reaction(receipt.reactionID)?.title ?? receipt.reactionID.rawValue
        let primaryTitle = Self.primaryLine(for: receipt, resolution: resolution, reactionTitle: reactionTitle)
        return HStack(alignment: .center, spacing: 10) {
            outcomeBadge(receipt.outcome)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(primaryTitle)
                    .font(.callout)
                    .lineLimit(1)
                Text(Self.secondaryLine(for: receipt, reactionTitle: reactionTitle))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            switch resolution {
            case .matched(let item):
                HStack(spacing: 6) {
                    Button(String(localized: "Show", bundle: .module, comment: "Verb")) {
                        onRevealInHistory(item.id)
                    }
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Show \(primaryTitle) in History", bundle: .module))
                    Button(String(localized: "Reveal", bundle: .module)) {
                        history.desktop.revealInFinder([history.fileURL(of: item)])
                    }
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Reveal \(primaryTitle) in Finder", bundle: .module))
                }
            case .ambiguous(_, let first):
                Button(String(localized: "Show", bundle: .module)) {
                    onRevealInHistory(first.id)
                }
                .controlSize(.small)
                .accessibilityLabel(String(localized: "Show \(primaryTitle) in History", bundle: .module))
            case .movedOrRemoved, .none:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
    }

    private func outcomeBadge(_ outcome: CaptureReceipt.Outcome) -> some View {
        let (label, color): (String, Color) = switch outcome {
        case .saved: (String(localized: "Saved", bundle: .module, comment: "State or date: when something was saved"), .green)
        case .upgradedFromQueue: (String(localized: "Upgraded", bundle: .module), .teal)
        case .queuedMedia: (String(localized: "Retrying", bundle: .module), .orange)
        case .partialFailure: (String(localized: "Partial", bundle: .module, comment: "Status: only part of a save arrived"), .orange)
        case .linkFallback: (String(localized: "Link Fallback", bundle: .module), .blue)
        case .duplicateSkipped: (String(localized: "Duplicate", bundle: .module), .secondary)
        case .superseded: (String(localized: "Superseded", bundle: .module), .secondary)
        case .importedSummary: (String(localized: "Imported", bundle: .module), .indigo)
        case .failed: (String(localized: "Failed", bundle: .module), .red)
        }
        return Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .frame(minWidth: 74)
    }

    private func refresh() {
        let store = history.store
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        let queueProvider = history.pendingMediaQueueProvider
        let logProvider = history.receiptLogProvider
        let currentItems = history.items
        isLoading = true
        Task.detached(priority: .userInitiated) {
            let jobs = queueProvider(store.rootDirectory)?.jobs().filter { $0.storePath == storePath } ?? []
            let loadedReceipts = logProvider(store.rootDirectory)?.receipts(
                storeID: store.identity,
                sessionKey: storePath
            ) ?? []
            var uuidMap: [UUID: [Item]] = [:]
            if loadedReceipts.contains(where: { !$0.itemUUIDs.isEmpty }) {
                for item in currentItems {
                    if let uuid = store.itemUUID(of: item) {
                        uuidMap[uuid, default: []].append(item)
                    }
                }
            }
            await MainActor.run {
                self.pendingJobs = jobs
                self.receipts = loadedReceipts
                self.itemsByUUID = uuidMap
                self.isLoading = false
            }
        }
    }

    private func dismissPendingJob(_ job: PendingMediaJob) {
        let storeDirectory = history.store.rootDirectory
        let queueProvider = history.pendingMediaQueueProvider
        Task.detached(priority: .userInitiated) {
            if let queue = queueProvider(storeDirectory) {
                try? queue.giveUp(jobID: job.id)
            }
            await MainActor.run {
                self.onRetryNow(nil)
                self.history.reloadPendingMediaIDsAsync()
                self.refresh()
            }
        }
    }

    private func clearReceipts() {
        let store = history.store
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        history.receiptLogProvider(store.rootDirectory)?.clear(storeID: store.identity, sessionKey: storePath)
        receipts = []
    }

    static func resolve(
        _ receipt: CaptureReceipt,
        itemsByUUID: [UUID: [Item]]
    ) -> CaptureReceiptResolution {
        guard !receipt.itemUUIDs.isEmpty else { return .none }
        var matched: [Item] = []
        var seenIDs: Set<Item.ID> = []
        for uuid in receipt.itemUUIDs {
            for item in itemsByUUID[uuid] ?? [] where seenIDs.insert(item.id).inserted {
                matched.append(item)
            }
        }
        if matched.isEmpty { return .movedOrRemoved }
        if matched.count == 1, let only = matched.first { return .matched(only) }
        return .ambiguous(count: matched.count, first: matched[0])
    }

    static func primaryLine(
        for receipt: CaptureReceipt,
        resolution: CaptureReceiptResolution,
        reactionTitle: String
    ) -> String {
        switch resolution {
        case .matched(let item):
            return History.title(of: item)
        case .ambiguous(let count, _):
            return String(localized: "Multiple matching copies (\(count))", bundle: .module)
        case .movedOrRemoved:
            return String(localized: "Moved or removed", bundle: .module)
        case .none:
            switch receipt.outcome {
            case .importedSummary:
                let imported = LocalizedCount.items(receipt.itemCount)
                return receipt.skippedCount > 0
                    ? String(localized: "Imported \(imported) (\(receipt.skippedCount) already saved)", bundle: .module)
                    : String(localized: "Imported \(imported)", bundle: .module)
            case .duplicateSkipped:
                return String(localized: "Already saved under \(reactionTitle)", bundle: .module)
            case .superseded:
                return String(localized: "Superseded before saving", bundle: .module)
            case .failed:
                return receipt.errorCode?.localizedSummary ?? String(localized: "Capture failed", bundle: .module)
            default:
                return "\(reactionTitle) · \(LocalizedCount.saved(receipt.itemCount, kind: receipt.itemKind))"
            }
        }
    }

    static func secondaryLine(for receipt: CaptureReceipt, reactionTitle: String) -> String {
        var parts: [String] = [reactionTitle, methodLabel(receipt.method)]
        if receipt.byteCount > 0 {
            parts.append(ItemFormatter.formatByteCount(receipt.byteCount))
        }
        if receipt.omittedMediaCount > 0 {
            parts.append(receipt.omittedMediaCount == 1
                ? String(localized: "1 attachment missing or retrying", bundle: .module)
                : String(localized: "\(receipt.omittedMediaCount) attachments missing or retrying", bundle: .module))
        }
        parts.append(receipt.timestamp.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }

    private static func methodLabel(_ method: Provenance.Method) -> String {
        switch method {
        case .drop: String(localized: "Button drop", bundle: .module)
        case .clipboard: String(localized: "Clipboard", bundle: .module)
        case .browserExtension: String(localized: "Browser extension", bundle: .module)
        case .externalReaction: String(localized: "Site reaction", bundle: .module)
        case .archiveImport: String(localized: "Archive import", bundle: .module)
        case .shareSheet: String(localized: "Services", bundle: .module)
        case .offlineSnapshot: String(localized: "Offline snapshot", bundle: .module)
        }
    }
}
