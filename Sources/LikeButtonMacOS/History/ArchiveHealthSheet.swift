// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// Sheet payload opening the Archive Health Cockpit scoped to one store session.
struct ArchiveHealthRequest: Identifiable, Sendable {
    let id = UUID()
    let sessionID: UUID
}

/// Three-tab Archive Health & Storage Hygiene cockpit:
/// 1. On-demand Link-Rot Auditor & explicit opt-in Wayback Machine rescue
/// 2. Storage breakdown, APFS copy-on-write duplicate preview, and iCloud `SF_DATALESS` readiness
/// 3. Lossless PNG/JPEG `ImageMetadata` ↔ extended-attribute provenance audit and repair
struct ArchiveHealthSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case links
        case storage
        case provenance

        var id: String { rawValue }

        var title: String {
            switch self {
            case .links: "Dying Links"
            case .storage: "Storage & Cloud"
            case .provenance: "Provenance"
            }
        }
    }

    let request: ArchiveHealthRequest
    @Bindable var history: History
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: Tab = .links
    @State private var overview: ArchiveHealthOverview = .empty
    @State private var isLoadingOverview = false
    @State private var showAllLinks = false

    @State private var isAuditingLinks = false
    @State private var auditProgress: (completed: Int, total: Int)?
    @State private var auditSummary: LinkAuditSummary?
    @State private var auditTask: Task<Void, Never>?

    @State private var lookingUpWaybackIDs: Set<ItemID> = []
    @State private var waybackNotFoundIDs: Set<ItemID> = []
    @State private var savingSnapshotIDs: Set<ItemID> = []

    @State private var isSharingStorage = false
    @State private var storageActionSummary: String?
    @State private var isRepairingProvenance = false
    @State private var provenanceActionSummary: String?
    @State private var errorMessage: String?

    private var allLinkItems: [Item] {
        history.allLinkItems
    }

    private var itemsByID: [ItemID: Item] {
        history.index.itemsByID
    }

    private var displayedLinkRecords: [LinkHealthRecord] {
        if showAllLinks {
            return overview.cachedLinkHealth
        }
        return overview.cachedLinkHealth.filter(\.state.needsAttention)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            tabBar
            if let errorMessage {
                statusBanner(text: errorMessage, isError: true) {
                    self.errorMessage = nil
                }
            }
            Divider()
            Group {
                if isLoadingOverview && overview == .empty {
                    ProgressView("Scanning archive health…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch selectedTab {
                    case .links:
                        linksTab
                    case .storage:
                        storageTab
                    case .provenance:
                        provenanceTab
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, idealWidth: 880, minHeight: 520, idealHeight: 620)
        .task(id: "\(history.sessionID)|\(history.enrichmentGeneration)|\(history.contents.generation)") {
            await reloadOverview()
        }
        .onDisappear {
            auditTask?.cancel()
            auditTask = nil
        }
        .accessibilityIdentifier("archive-health-sheet")
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Archive Health")
                    .font(.headline)
                Text("Inspect dying links, disk usage, cloud-evicted files, and image provenance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var tabBar: some View {
        HStack(spacing: 12) {
            Picker("Section", selection: $selectedTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tabLabel(for: tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            Spacer()
            if isLoadingOverview {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func tabLabel(for tab: Tab) -> String {
        switch tab {
        case .links:
            let attention = overview.cachedLinkHealth.count(where: \.state.needsAttention)
            return attention > 0 ? "Dying Links (\(attention))" : "Dying Links"
        case .storage:
            return "Storage & Cloud"
        case .provenance:
            let count = overview.provenance.issues.count
            return count > 0 ? "Provenance (\(count))" : "Provenance"
        }
    }

    // MARK: - Dying Links Tab

    private var linksTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if isAuditingLinks {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        if let progress = auditProgress {
                            Text("Checking \(progress.completed)/\(progress.total)…")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Auditing links…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Stop") {
                            auditTask?.cancel()
                            auditTask = nil
                            isAuditingLinks = false
                        }
                        .controlSize(.small)
                    }
                } else {
                    Button {
                        startLinkAudit()
                    } label: {
                        Label("Audit Links Now (\(allLinkItems.count))", systemImage: "network")
                    }
                    .disabled(allLinkItems.isEmpty)
                    .help("Check saved HTTP(S) links over SafeFetch (runs only when clicked)")
                    .accessibilityIdentifier("archive-health-audit-links-button")
                }

                Spacer()

                Toggle("Show all checked", isOn: $showAllLinks)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let summary = auditSummary {
                statusBanner(
                    text: "Checked \(summary.checkedCount): \(summary.healthyCount) healthy · \(summary.dyingCount) dying · \(summary.unreachableCount) unreachable · \(summary.restrictedCount) restricted",
                    isError: false
                ) {
                    auditSummary = nil
                }
            }

            Divider()

            if allLinkItems.isEmpty {
                ContentUnavailableView {
                    Label("No Saved Links", systemImage: "link")
                } description: {
                    Text("Saved web links appear here for on-demand link-rot checks and Wayback rescue.")
                }
            } else if overview.cachedLinkHealth.isEmpty {
                ContentUnavailableView {
                    Label("No Link Audit Run Yet", systemImage: "stethoscope")
                } description: {
                    Text("Click Audit Links Now to check your saved links on demand. No background checks run automatically.")
                }
            } else if displayedLinkRecords.isEmpty {
                ContentUnavailableView {
                    Label("No Dying Links Found", systemImage: "checkmark.seal")
                } description: {
                    Text("All \(overview.cachedLinkHealth.count) checked links are currently reachable. Enable Show all checked to review every link.")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(displayedLinkRecords) { record in
                            linkHealthRow(record)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func linkHealthRow(_ record: LinkHealthRecord) -> some View {
        let item = itemsByID[record.itemID]
        let title = item.map { History.title(of: $0) } ?? record.url.host() ?? record.url.absoluteString
        let hasSnapshot = item.flatMap { history.offlineSnapshot(for: $0) } != nil
        let isSaving = savingSnapshotIDs.contains(record.itemID)
        let isLookingUpWayback = lookingUpWaybackIDs.contains(record.itemID)
        let waybackUnavailable = waybackNotFoundIDs.contains(record.itemID)

        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: record.state.symbolName)
                .foregroundStyle(color(for: record.state))
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(record.httpStatusCode.map { "\(record.state.title) (HTTP \($0))" } ?? (record.errorSummary ?? record.state.title))
                        .foregroundStyle(color(for: record.state))
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(record.url.host() ?? record.url.absoluteString)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let item, let reaction = history.reaction(of: item) {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(reaction.title)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if let item, history.isLinkSnapshottingAvailable {
                    if hasSnapshot {
                        Button("Snapshot") {
                            if let snap = history.offlineSnapshot(for: item) {
                                dismiss()
                                history.revealItem(snap.id)
                            }
                        }
                        .controlSize(.small)
                    } else {
                        Button(isSaving ? "Saving…" : "Save Copy") {
                            saveOfflineCopy(for: item)
                        }
                        .controlSize(.small)
                        .disabled(isSaving)
                    }
                }

                if let waybackURL = record.waybackURL {
                    Button {
                        history.desktop.openURL(waybackURL)
                    } label: {
                        Text(record.waybackCapturedAt.map { "Wayback (\($0))" } ?? "Open Wayback")
                    }
                    .controlSize(.small)
                } else if let item, record.state.needsAttention {
                    Button(isLookingUpWayback ? "Searching…" : (waybackUnavailable ? "No Capture" : "Wayback")) {
                        lookupWayback(for: item)
                    }
                    .controlSize(.small)
                    .disabled(isLookingUpWayback || waybackUnavailable)
                    .help("Query archive.org for the closest Wayback Machine snapshot")
                }

                if item != nil {
                    Button("Reveal") {
                        dismiss()
                        history.revealItem(record.itemID)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Storage & Cloud Tab

    private var storageTab: some View {
        let storage = overview.storage
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    metricCard(
                        title: "Total Archive Size",
                        value: Self.formatBytes(storage.totalBytes),
                        subtitle: "\(storage.totalItems) items"
                    )
                    metricCard(
                        title: "Local & Cloud",
                        value: "\(storage.localItemCount) local",
                        subtitle: storage.datalessItemCount == 0
                            ? "All items downloaded"
                            : "\(storage.datalessItemCount) cloud-evicted"
                    )
                    metricCard(
                        title: "APFS Reclaimable",
                        value: Self.formatBytes(storage.reclaimableDuplicateBytes),
                        subtitle: storage.reclaimableDuplicateFileCount > 0
                            ? "\(storage.reclaimableDuplicateFileCount) duplicate copies"
                            : (storage.alreadySharedDuplicateFileCount > 0
                                ? "\(storage.alreadySharedDuplicateFileCount) already shared"
                                : "No duplicate bytes")
                    )
                }

                if storage.reclaimableDuplicateBytes > 0 || storageActionSummary != nil {
                    HStack(spacing: 10) {
                        Button {
                            shareDuplicateStorage()
                        } label: {
                            if isSharingStorage {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini)
                                    Text("Sharing Duplicate Blocks…")
                                }
                            } else {
                                Label("Share Duplicate Storage (APFS)", systemImage: "square.on.square")
                            }
                        }
                        .disabled(isSharingStorage || storage.reclaimableDuplicateBytes == 0)
                        .accessibilityIdentifier("archive-health-share-storage-button")

                        if let storageActionSummary {
                            Text(storageActionSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }

                if !storage.byReaction.isEmpty {
                    breakdownSection(title: "By Reaction Folder", buckets: storage.byReaction, totalBytes: storage.totalBytes)
                }
                if !storage.byKind.isEmpty {
                    breakdownSection(title: "By Kind", buckets: storage.byKind, totalBytes: storage.totalBytes)
                }
                if !storage.bySite.isEmpty {
                    breakdownSection(title: "Top Sites", buckets: storage.bySite, totalBytes: storage.totalBytes)
                }

                if !storage.datalessItemIDs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Cloud-Evicted Files (\(storage.datalessItemCount))")
                            .font(.subheadline.weight(.semibold))
                        Text("These files live in iCloud Drive and are not currently downloaded on this Mac. Revealing them in Finder lets you download them without triggering bulk downloads.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(storage.datalessItemIDs.prefix(40), id: \.self) { id in
                            HStack {
                                Image(systemName: "icloud")
                                    .foregroundStyle(.secondary)
                                Text(itemsByID[id].map { History.title(of: $0) } ?? id.rawValue)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Button("Reveal") {
                                    dismiss()
                                    history.revealItem(id)
                                }
                                .controlSize(.mini)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Provenance Tab

    private var provenanceTab: some View {
        let report = overview.provenance
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.scannedImageCount) PNG/JPEG images verified · \(report.healthyImageCount) healthy · \(report.issues.count) needing repair")
                        .font(.callout.weight(.medium))
                    if report.skippedDatalessCount > 0 {
                        Text("Skipped \(report.skippedDatalessCount) cloud-evicted images without downloading.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    repairAllProvenance()
                } label: {
                    if isRepairingProvenance {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Repairing…")
                        }
                    } else {
                        Label("Repair All Provenance", systemImage: "wrench.and.screwdriver")
                    }
                }
                .disabled(isRepairingProvenance || report.issues.isEmpty)
                .accessibilityIdentifier("archive-health-repair-provenance-button")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let provenanceActionSummary {
                statusBanner(text: provenanceActionSummary, isError: false) {
                    self.provenanceActionSummary = nil
                }
            }

            Divider()

            if report.issues.isEmpty {
                ContentUnavailableView {
                    Label("Image Provenance Verified", systemImage: "checkmark.shield")
                } description: {
                    Text("Every local PNG and JPEG image has matching extended attributes and embedded provenance chunks.")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(report.issues) { issue in
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.circle")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(itemsByID[issue.itemID].map { History.title(of: $0) } ?? issue.itemID.rawValue)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(issue.kind.title) — \(issue.detail)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Reveal") {
                                    dismiss()
                                    history.revealItem(issue.itemID)
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Subcomponents & Actions

    private func metricCard(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func breakdownSection(title: String, buckets: [StorageBreakdownBucket], totalBytes: Int64) -> some View {
        let denom = max(1, Double(totalBytes))
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            ForEach(buckets) { bucket in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(bucket.label)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text("\(bucket.itemCount) items · \(Self.formatBytes(bucket.totalBytes))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        let ratio = min(1, max(0.01, Double(bucket.totalBytes) / denom))
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.12))
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.accentColor.opacity(0.65))
                                .frame(width: geo.size.width * ratio)
                        }
                    }
                    .frame(height: 6)
                }
            }
        }
    }

    private func statusBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
            Text(text)
                .font(.caption)
            Spacer()
            Button("Dismiss", action: onDismiss)
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(isError ? Color.orange.opacity(0.1) : Color.secondary.opacity(0.08))
    }

    private func color(for state: LinkHealthState) -> Color {
        switch state {
        case .healthy: .green
        case .dying: .red
        case .restricted: .orange
        case .unreachable: .orange
        }
    }

    private func reloadOverview() async {
        isLoadingOverview = true
        defer { isLoadingOverview = false }
        let loaded = await history.loadArchiveHealthOverview()
        guard history.sessionID == request.sessionID else { return }
        overview = loaded
    }

    private func startLinkAudit() {
        guard !isAuditingLinks else { return }
        let targets = allLinkItems
        guard !targets.isEmpty else { return }
        isAuditingLinks = true
        auditSummary = nil
        errorMessage = nil
        auditProgress = (0, targets.count)

        auditTask = Task { @MainActor in
            defer {
                isAuditingLinks = false
                auditProgress = nil
                auditTask = nil
            }
            do {
                let summary = try await history.auditSavedLinks(for: targets) { completed, total in
                    Task { @MainActor in
                        auditProgress = (completed, total)
                    }
                }
                guard history.sessionID == request.sessionID else { return }
                auditSummary = summary
                await reloadOverview()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func lookupWayback(for item: Item) {
        guard !lookingUpWaybackIDs.contains(item.id) else { return }
        lookingUpWaybackIDs.insert(item.id)
        errorMessage = nil
        Task { @MainActor in
            defer { lookingUpWaybackIDs.remove(item.id) }
            do {
                let found = try await history.lookupWaybackSnapshot(for: item)
                guard history.sessionID == request.sessionID else { return }
                if found == nil {
                    waybackNotFoundIDs.insert(item.id)
                } else {
                    await reloadOverview()
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func saveOfflineCopy(for item: Item) {
        guard !savingSnapshotIDs.contains(item.id) else { return }
        savingSnapshotIDs.insert(item.id)
        errorMessage = nil
        Task { @MainActor in
            defer { savingSnapshotIDs.remove(item.id) }
            do {
                _ = try await history.saveOfflineSnapshot(of: item, sessionID: request.sessionID)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func shareDuplicateStorage() {
        guard !isSharingStorage else { return }
        isSharingStorage = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSharingStorage = false }
            do {
                let report = try await history.shareArchiveDuplicateStorage(sessionID: request.sessionID)
                guard history.sessionID == request.sessionID else { return }
                if !report.isSupported {
                    storageActionSummary = "Storage sharing is not supported on this volume or cloud folder."
                } else {
                    storageActionSummary = "Shared \(report.sharedFileCount) files, reclaiming \(Self.formatBytes(Int64(report.sharedByteCount)))."
                }
                await reloadOverview()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func repairAllProvenance() {
        guard !isRepairingProvenance else { return }
        let ids = overview.provenance.issues.map(\.itemID)
        guard !ids.isEmpty else { return }
        isRepairingProvenance = true
        errorMessage = nil
        Task { @MainActor in
            defer { isRepairingProvenance = false }
            do {
                let report = try await history.repairArchiveProvenance(for: ids, sessionID: request.sessionID)
                guard history.sessionID == request.sessionID else { return }
                provenanceActionSummary = "Repaired \(report.repairedCount) images (\(report.skippedCount) skipped, \(report.failedCount) failed)."
                await reloadOverview()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}
