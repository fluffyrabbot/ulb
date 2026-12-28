// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Verified replica destinations section and sync/verify/repair controls for Storage & Custody.
struct ReplicaCustodySection: View {
    let configuredReplicas: [ReplicaBindingRecord]
    let replicaCounts: [RootBindingID: Int]
    let storeProvider: () -> ItemStore
    let bindingStore: RootBindingStore
    let replicaJournal: ReplicaJournalStore
    @Binding var isShowingReplicaSheet: Bool
    @Binding var rebuildNotice: String?
    let onRefresh: () -> Void

    @State private var driftReports: [RootBindingID: ReplicaDriftReport] = [:]
    @State private var verifyingReplicaIDs: Set<RootBindingID> = []
    @State private var repairingReplicaIDs: Set<RootBindingID> = []

    var body: some View {
        Section {
            if configuredReplicas.isEmpty {
                LabeledContent {
                    Button("Add Replica…") { isShowingReplicaSheet = true }
                        .controlSize(.small)
                } label: {
                    Text("No replica destinations configured")
                    Text("Use Sync Now or the CLI to SHA-256 verify and copy finalized captures from a bucket to an external drive or folder while retaining your canonical archive copy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(configuredReplicas) { replica in
                    let replicaName = replica.destinationRootDirectory.lastPathComponent
                    let isVerifying = verifyingReplicaIDs.contains(replica.bindingID)
                    let isRepairing = repairingReplicaIDs.contains(replica.bindingID)
                    let drift = driftReports[replica.bindingID]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(replicaName, systemImage: "externaldrive.badge.checkmark")
                                .fontWeight(.medium)
                                .lineLimit(2)
                            Text("Replica")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                            if replica.autoReplicateOnCapture {
                                Text("Auto-sync")
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                            Spacer(minLength: 8)
                        }
                        HStack(spacing: 6) {
                            replicaActionButtons(
                                replica: replica,
                                replicaName: replicaName,
                                drift: drift,
                                isVerifying: isVerifying,
                                isRepairing: isRepairing
                            )
                        }
                        Text(verbatim: replica.targetDirectory.nativePath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        let committed = replicaCounts[replica.bindingID] ?? 0
                        Text("\(committed) delivered \(committed == 1 ? "copy" : "copies") (last sync) · \(replica.scope.displayDescription) · \(replica.metadataMode.rawValue)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle(
                            "Auto-replicate newly finalized captures (event-driven, zero polling)",
                            isOn: Binding(
                                get: { replica.autoReplicateOnCapture },
                                set: { newValue in toggleAutoReplicate(replica, enabled: newValue) }
                            )
                        )
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Auto-replicate newly finalized captures to \(replicaName)")
                        if let drift {
                            driftStatusView(drift)
                        }
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    Spacer()
                    Button("Add Replica…") { isShowingReplicaSheet = true }
                        .controlSize(.small)
                }
            }
        } header: {
            Text("Verified Replica Destinations")
        }
    }

    @ViewBuilder
    private func replicaActionButtons(
        replica: ReplicaBindingRecord,
        replicaName: String,
        drift: ReplicaDriftReport?,
        isVerifying: Bool,
        isRepairing: Bool
    ) -> some View {
        Button(isVerifying ? "Verifying…" : "Verify") {
            verifyReplica(replica)
        }
        .controlSize(.small)
        .disabled(isVerifying || isRepairing)
        .accessibilityLabel("Verify replica \(replicaName)")
        if let drift, drift.needsRepair {
            Button(isRepairing ? "Repairing…" : "Repair") {
                repairReplica(replica)
            }
            .controlSize(.small)
            .disabled(replica.isPaused || isVerifying || isRepairing)
            .accessibilityLabel("Repair replica \(replicaName)")
        }
        Button("Sync Now") {
            syncReplica(replica)
        }
        .controlSize(.small)
        .disabled(replica.isPaused || isRepairing)
        .accessibilityLabel("Sync replica \(replicaName) now")
        Button(replica.isPaused ? "Resume" : "Pause") {
            togglePauseReplica(replica)
        }
        .controlSize(.small)
        .accessibilityLabel(replica.isPaused ? "Resume replica \(replicaName)" : "Pause replica \(replicaName)")
        Button("Detach", role: .destructive) {
            detachReplica(replica)
        }
        .controlSize(.small)
        .accessibilityLabel("Detach replica \(replicaName)")
    }

    private func syncReplica(_ replica: ReplicaBindingRecord) {
        let store = storeProvider()
        let journal = self.replicaJournal
        Task.detached(priority: .userInitiated) {
            let pendingIDs = PendingMediaQueue.pendingItemIDs(for: store.rootDirectory)
            let result = ReplicaDeliveryEngine.deliver(
                for: store,
                binding: replica,
                journal: journal,
                pendingItemIDs: pendingIDs
            )
            await MainActor.run {
                self.rebuildNotice = "Replica sync: \(result.replicatedCount) copied, \(result.alreadyReplicatedCount) already present, \(result.failedCount) failed."
                self.onRefresh()
            }
        }
    }

    private func togglePauseReplica(_ replica: ReplicaBindingRecord) {
        do {
            _ = try bindingStore.updateReplica(bindingID: replica.bindingID, isPaused: !replica.isPaused)
            onRefresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }

    private func toggleAutoReplicate(_ replica: ReplicaBindingRecord, enabled: Bool) {
        do {
            _ = try bindingStore.updateReplica(bindingID: replica.bindingID, autoReplicateOnCapture: enabled)
            rebuildNotice = enabled
                ? "Enabled event-driven auto-replication for '\(replica.destinationRootDirectory.lastPathComponent)'."
                : "Disabled auto-replication for '\(replica.destinationRootDirectory.lastPathComponent)'."
            onRefresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }

    private func verifyReplica(_ replica: ReplicaBindingRecord) {
        let store = storeProvider()
        let journal = self.replicaJournal
        verifyingReplicaIDs.insert(replica.bindingID)
        Task.detached(priority: .userInitiated) {
            let pendingIDs = PendingMediaQueue.pendingItemIDs(for: store.rootDirectory)
            let drift = ReplicaDeliveryEngine.verifyDrift(
                for: store,
                binding: replica,
                journal: journal,
                pendingItemIDs: pendingIDs
            )
            await MainActor.run {
                self.verifyingReplicaIDs.remove(replica.bindingID)
                self.driftReports[replica.bindingID] = drift
                self.rebuildNotice = StorageCustodyView.driftSummaryLine(drift)
            }
        }
    }

    private func repairReplica(_ replica: ReplicaBindingRecord) {
        let store = storeProvider()
        let journal = self.replicaJournal
        repairingReplicaIDs.insert(replica.bindingID)
        Task.detached(priority: .userInitiated) {
            let pendingIDs = PendingMediaQueue.pendingItemIDs(for: store.rootDirectory)
            let repairReport = ReplicaDeliveryEngine.repair(
                for: store,
                binding: replica,
                journal: journal,
                pendingItemIDs: pendingIDs
            )
            let updatedDrift = ReplicaDeliveryEngine.verifyDrift(
                for: store,
                binding: replica,
                journal: journal,
                pendingItemIDs: pendingIDs
            )
            await MainActor.run {
                self.repairingReplicaIDs.remove(replica.bindingID)
                self.driftReports[replica.bindingID] = updatedDrift
                var summary = "Replica repair: \(repairReport.totalRepairedCount) repaired, \(repairReport.failedCount) failed."
                if !repairReport.preservedDriftedFiles.isEmpty {
                    summary += " Kept \(repairReport.preservedDriftedFiles.count) modified \(repairReport.preservedDriftedFiles.count == 1 ? "file" : "files") untouched."
                }
                self.rebuildNotice = summary
                self.onRefresh()
            }
        }
    }

    @ViewBuilder
    private func driftStatusView(_ drift: ReplicaDriftReport) -> some View {
        if !drift.isDestinationReachable || drift.volumeMismatch {
            Label(drift.errorMessage ?? "Replica destination is offline.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        } else if drift.isHealthy {
            let datalessSuffix = drift.datalessCount > 0 ? " · \(drift.datalessCount) cloud-evicted skipped" : ""
            Label("Verified live SHA-256: \(drift.verifiedCount) matching\(datalessSuffix)", systemImage: "checkmark.seal.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            Label(StorageCustodyView.driftSummaryLine(drift), systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private func detachReplica(_ replica: ReplicaBindingRecord) {
        do {
            _ = try bindingStore.detachReplica(bindingID: replica.bindingID)
            rebuildNotice = "Detached replica '\(replica.destinationRootDirectory.lastPathComponent)' without deleting any files."
            onRefresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }
}

extension StorageCustodyView {
    static func driftSummaryLine(_ drift: ReplicaDriftReport) -> String {
        if !drift.isDestinationReachable || drift.volumeMismatch {
            return drift.errorMessage ?? "Replica destination is offline."
        }
        if drift.isHealthy {
            return "Verified \(drift.verifiedCount) replica \(drift.verifiedCount == 1 ? "copy" : "copies") with matching SHA-256."
        }
        var parts: [String] = []
        if drift.verifiedCount > 0 { parts.append("\(drift.verifiedCount) verified") }
        if drift.missingCount > 0 { parts.append("\(drift.missingCount) missing") }
        if drift.changedCount > 0 { parts.append("\(drift.changedCount) changed") }
        if drift.pendingCount > 0 { parts.append("\(drift.pendingCount) pending") }
        if drift.datalessCount > 0 { parts.append("\(drift.datalessCount) cloud-evicted skipped") }
        return "Live drift check: \(parts.joined(separator: " · "))."
    }
}
