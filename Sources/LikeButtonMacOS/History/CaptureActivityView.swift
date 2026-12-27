// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Window presenting pending media retries and privacy-safe device-local capture activity.
@MainActor
final class CaptureActivityWindow: NSWindow {
    init(
        history: History,
        desktop: Desktop = .live,
        onRetryNow: @escaping @MainActor (String?) -> Void,
        onOpenIncompleteSaves: @escaping @MainActor () -> Void,
        onRevealInHistory: @escaping @MainActor (Item.ID) -> Void
    ) {
        let size = NSSize(width: 560, height: 480)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        title = "Capture Activity"
        contentMinSize = NSSize(width: 460, height: 340)

        let rootView = CaptureActivityView(
            history: history,
            onRetryNow: onRetryNow,
            onOpenIncompleteSaves: onOpenIncompleteSaves,
            onRevealInHistory: onRevealInHistory
        )
        .environment(\.desktop, desktop)

        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        contentViewController = hosting
        setContentSize(size)
        center()
    }
}

/// Live-resolved target of a privacy-safe `CaptureReceipt`, computed by matching
/// `CaptureReceipt.itemUUIDs` against the current store snapshot.
enum CaptureReceiptResolution: Equatable {
    case matched(Item)
    case ambiguous(count: Int, first: Item)
    case movedOrRemoved
    case none
}

/// Shows active `PendingMediaQueue` retries and recent `CaptureReceiptLog` activity
/// for the active archive folder.
struct CaptureActivityView: View {
    @Bindable var history: History
    var onRetryNow: (String?) -> Void
    var onOpenIncompleteSaves: () -> Void
    var onRevealInHistory: (Item.ID) -> Void

    @Environment(\.desktop) private var desktop
    @State private var pendingJobs: [PendingMediaJob] = []
    @State private var receipts: [CaptureReceipt] = []
    @State private var itemsByUUID: [UUID: [Item]] = [:]
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Capture Activity")
                        .font(.headline)
                    Text("This Mac only — historical activity. Archive folders remain the sole source of truth.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if history.count(in: .incomplete) > 0 {
                    Button("Incomplete Saves (\(history.count(in: .incomplete)))") {
                        onOpenIncompleteSaves()
                    }
                    .controlSize(.small)
                }
                Button {
                    refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isLoading)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            List {
                if !pendingJobs.isEmpty {
                    Section {
                        ForEach(pendingJobs, id: \.id) { job in
                            pendingJobRow(job)
                        }
                    } header: {
                        HStack {
                            Text("Pending Media Retries (\(pendingJobs.count))")
                            Spacer()
                            Button("Retry Now") {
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
                            Text("No recent capture activity recorded on this Mac.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text("Saves from the browser extension, floating button, clipboard, Services, and imports appear here.")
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
                        Text("Recent Activity")
                        Spacer()
                        if !receipts.isEmpty {
                            Button("Clear Activity") {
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
    }

    private func pendingJobRow(_ job: PendingMediaJob) -> some View {
        let reactionTitle = history.catalog.reaction(job.reactionIdentifier)?.title ?? job.reactionIdentifier.rawValue
        let nextTry = Date.fromUnixMilliseconds(job.nextAttemptMilliseconds)
        let countLabel = job.downloads.count == 1 ? "1 attachment" : "\(job.downloads.count) attachments"
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(reactionTitle) · \(countLabel)")
                    .font(.callout.weight(.medium))
                Text("Attempt \(min(job.attempts + 1, PendingMediaQueue.maximumAttempts)) of \(PendingMediaQueue.maximumAttempts) · Next try \(nextTry.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Retry") {
                onRetryNow(job.id)
                refresh()
            }
            .controlSize(.small)
            .accessibilityLabel("Retry \(countLabel) for \(reactionTitle) now")
            Button("Dismiss") {
                dismissPendingJob(job)
            }
            .controlSize(.small)
            .accessibilityLabel("Dismiss pending retry for \(reactionTitle)")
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
                    Button("Show") {
                        onRevealInHistory(item.id)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Show \(primaryTitle) in History")
                    Button("Reveal") {
                        desktop.revealInFinder([history.store.fileURL(of: item)])
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Reveal \(primaryTitle) in Finder")
                }
            case .ambiguous(_, let first):
                Button("Show") {
                    onRevealInHistory(first.id)
                }
                .controlSize(.small)
                .accessibilityLabel("Show \(primaryTitle) in History")
            case .movedOrRemoved, .none:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
    }

    private func outcomeBadge(_ outcome: CaptureReceipt.Outcome) -> some View {
        let (label, color): (String, Color) = switch outcome {
        case .saved: ("Saved", .green)
        case .upgradedFromQueue: ("Upgraded", .teal)
        case .queuedMedia: ("Retrying", .orange)
        case .partialFailure: ("Partial", .orange)
        case .linkFallback: ("Link Fallback", .blue)
        case .duplicateSkipped: ("Duplicate", .secondary)
        case .superseded: ("Superseded", .secondary)
        case .importedSummary: ("Imported", .indigo)
        case .failed: ("Failed", .red)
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
                self.history.reloadPendingMediaIDs()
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
            return "Multiple matching copies (\(count))"
        case .movedOrRemoved:
            return "Moved or removed"
        case .none:
            switch receipt.outcome {
            case .importedSummary:
                let imported = "\(receipt.itemCount) \(receipt.itemCount == 1 ? "item" : "items")"
                return receipt.skippedCount > 0
                    ? "Imported \(imported) (\(receipt.skippedCount) already saved)"
                    : "Imported \(imported)"
            case .duplicateSkipped:
                return "Already saved under \(reactionTitle)"
            case .superseded:
                return "Superseded before saving"
            case .failed:
                return receipt.errorCode?.summary ?? "Capture failed"
            default:
                return "\(reactionTitle) · \(receipt.itemCount) \(receipt.itemKind)"
            }
        }
    }

    static func secondaryLine(for receipt: CaptureReceipt, reactionTitle: String) -> String {
        var parts: [String] = [reactionTitle, methodLabel(receipt.method)]
        if receipt.byteCount > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: receipt.byteCount, countStyle: .file))
        }
        if receipt.omittedMediaCount > 0 {
            let word = receipt.omittedMediaCount == 1 ? "attachment" : "attachments"
            parts.append("\(receipt.omittedMediaCount) \(word) missing or retrying")
        }
        parts.append(receipt.timestamp.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }

    private static func methodLabel(_ method: Provenance.Method) -> String {
        switch method {
        case .drop: "Button drop"
        case .clipboard: "Clipboard"
        case .browserExtension: "Browser extension"
        case .externalReaction: "Site reaction"
        case .archiveImport: "Archive import"
        case .shareSheet: "Services"
        case .offlineSnapshot: "Offline snapshot"
        }
    }
}
