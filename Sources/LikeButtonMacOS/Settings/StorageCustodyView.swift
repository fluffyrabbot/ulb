// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Three-class Storage & Custody inspection sheet presented from Settings → General.
///
/// Separates canonical user-owned archive folders and durable retry queues from local
/// host configuration and rebuildable OS caches so users can inspect every byte ULB
/// keeps without guessing what is safe to back up or clear.
struct StorageCustodyView: View {
    let storeProvider: () -> ItemStore
    let settings: HostSettingsStore
    var bindingStore: RootBindingStore = .defaultStore()
    var replicaJournal: ReplicaJournalStore = .defaultStore()
    var onRebuildCatalogCache: (() -> Void)? = nil

    @Environment(\.desktop) private var desktop
    @Environment(\.dismiss) private var dismiss
    @State private var report: StoreCustodyReport?
    @State private var mountedLibraries: [LibraryRootRecord] = []
    @State private var configuredReplicas: [ReplicaBindingRecord] = []
    @State private var replicaCounts: [RootBindingID: Int] = [:]
    @State private var isLoading = false
    @State private var isShowingAdoptSheet = false
    @State private var isShowingReplicaSheet = false
    @State private var rebuildNotice: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Storage & Custody")
                        .font(.headline)
                    Text("What Universal Like Button keeps on this Mac, where it lives, and what is safe to rebuild.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isLoading)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            if let report {
                Form {
                    summarySection(report)
                    externalLibrariesSection()
                    managedReplicasSection()
                    custodySection(report, custodyClass: .canonicalDurable)
                    custodySection(report, custodyClass: .durableConfiguration)
                    custodySection(report, custodyClass: .rebuildableDisposable)
                    reactionsSection(report)
                }
                .formStyle(.grouped)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Inspecting archive folders and storage locations…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack {
                if let rebuildNotice {
                    Text(rebuildNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 600, height: 540)
        .task { refresh() }
        .sheet(isPresented: $isShowingAdoptSheet) {
            LibraryAdoptionSheet(store: storeProvider(), bindingStore: bindingStore) {
                self.rebuildNotice = "Adopted read-only external library."
                self.onRebuildCatalogCache?()
                self.refresh()
            }
        }
        .sheet(isPresented: $isShowingReplicaSheet) {
            ReplicaSetupSheet(store: storeProvider(), bindingStore: bindingStore) {
                self.rebuildNotice = "Configured verified replica destination."
                self.refresh()
            }
        }
    }

    private func managedReplicasSection() -> some View {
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
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(replica.destinationRootDirectory.lastPathComponent, systemImage: "externaldrive.badge.checkmark")
                                .fontWeight(.medium)
                            Text(replica.retiresPrimaryAfterCommit ? "Migration" : "Replica")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                            Spacer()
                            Button("Sync Now") {
                                syncReplica(replica)
                            }
                            .controlSize(.small)
                            .disabled(replica.isPaused)
                            Button(replica.isPaused ? "Resume" : "Pause") {
                                togglePauseReplica(replica)
                            }
                            .controlSize(.small)
                            Button("Detach", role: .destructive) {
                                detachReplica(replica)
                            }
                            .controlSize(.small)
                        }
                        Text(verbatim: replica.targetDirectory.nativePath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        let committed = replicaCounts[replica.bindingID] ?? 0
                        Text("\(committed) delivered \(committed == 1 ? "copy" : "copies") (last sync) · \(replica.scope.displayDescription) · \(replica.metadataMode.rawValue)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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

    private func syncReplica(_ replica: ReplicaBindingRecord) {
        let store = storeProvider()
        let journal = self.replicaJournal
        let pendingQueue = PendingMediaQueue.defaultQueue(for: store.rootDirectory)
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        let pendingIDs = Set(
            (pendingQueue?.jobs() ?? [])
                .filter { $0.storePath == storePath }
                .map(\.placeholderItemIdentifier)
        )
        Task.detached(priority: .userInitiated) {
            let result = ReplicaDeliveryEngine.deliver(
                for: store,
                binding: replica,
                journal: journal,
                pendingItemIDs: pendingIDs
            )
            await MainActor.run {
                self.rebuildNotice = "Replica sync: \(result.replicatedCount) copied, \(result.alreadyReplicatedCount) already present, \(result.failedCount) failed."
                self.refresh()
            }
        }
    }

    private func togglePauseReplica(_ replica: ReplicaBindingRecord) {
        do {
            _ = try bindingStore.updateReplica(bindingID: replica.bindingID, isPaused: !replica.isPaused)
            refresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }

    private func detachReplica(_ replica: ReplicaBindingRecord) {
        do {
            _ = try bindingStore.detachReplica(bindingID: replica.bindingID)
            rebuildNotice = "Detached replica '\(replica.destinationRootDirectory.lastPathComponent)' without deleting any files."
            refresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }

    private func externalLibrariesSection() -> some View {
        Section {
            if mountedLibraries.isEmpty {
                LabeledContent {
                    Button("Adopt Folder…") { isShowingAdoptSheet = true }
                        .controlSize(.small)
                } label: {
                    Text("No external libraries mounted")
                    Text("Adopt an existing folder tree read-only (zero bytes and zero dotfiles written) to browse and search it alongside your archive.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(mountedLibraries) { library in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(library.rootDirectory.lastPathComponent, systemImage: "folder.badge.gearshape")
                                .fontWeight(.medium)
                            Text("Read-Only")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                            Spacer()
                            if FileManager.default.fileExists(atPath: library.rootPath) {
                                Button("Reveal") {
                                    desktop.revealInFinder([library.rootDirectory])
                                }
                                .controlSize(.small)
                            }
                            Button("Detach", role: .destructive) {
                                detachLibrary(library)
                            }
                            .controlSize(.small)
                        }
                        Text(verbatim: library.rootPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        let projectionSummary = library.projections.map(\.scope.displayPath).joined(separator: ", ")
                        Text("Projections: \(projectionSummary) · Max depth \(library.maxDepth) · Unscoped MCP: \(library.allowUnscopedLocalMCP ? "On" : "Off")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    Spacer()
                    Button("Adopt Another Folder…") { isShowingAdoptSheet = true }
                        .controlSize(.small)
                }
            }
        } header: {
            Text("External Library Folders (Read-Only)")
        }
    }

    private func detachLibrary(_ library: LibraryRootRecord) {
        let store = storeProvider()
        do {
            _ = try bindingStore.detachLibrary(bindingID: library.bindingID)
            store.invalidateMountedRoot(bindingID: library.bindingID)
            rebuildNotice = "Detached '\(library.rootDirectory.lastPathComponent)' without modifying any files."
            onRebuildCatalogCache?()
            refresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }

    private func summarySection(_ report: StoreCustodyReport) -> some View {
        Section("Archive Summary") {
            LabeledContent("Saved items") {
                Text("\(report.totalItems) total · \(report.localItems) local · \(report.datalessItems) cloud-evicted")
            }
            LabeledContent("Archive size") {
                Text(ByteCountFormatter.string(fromByteCount: report.totalBytes, countStyle: .file))
            }
            LabeledContent("Incomplete & retrying") {
                Text("\(report.incompleteItemCount) incomplete · \(report.pendingMediaJobCount) retrying")
            }
            LabeledContent("Image provenance") {
                if report.provenanceScannedImages == 0 {
                    Text("No local images scanned")
                        .foregroundStyle(.secondary)
                } else if report.provenanceIssueCount == 0 {
                    Text("\(report.provenanceHealthyImages) of \(report.provenanceScannedImages) healthy")
                } else {
                    Text("\(report.provenanceHealthyImages) healthy · \(report.provenanceIssueCount) with missing or mismatched metadata")
                        .foregroundStyle(.orange)
                }
            }
            LabeledContent("Store identity") {
                Text(report.storeIdentity ?? "Not established yet")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func custodySection(
        _ report: StoreCustodyReport,
        custodyClass: StorageCustodyClass
    ) -> some View {
        let matching = report.locations.filter { $0.custodyClass == custodyClass }
        return Section {
            ForEach(matching) { location in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(location.label)
                            .fontWeight(.medium)
                        Spacer()
                        Text(Self.sizeDescription(for: location))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if Self.canReveal(location) {
                            Button("Reveal") {
                                desktop.revealInFinder([URL(fileURLWithPath: location.path)])
                            }
                            .controlSize(.small)
                        }
                    }
                    Text(verbatim: location.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = location.note {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
            }
            if custodyClass == .rebuildableDisposable {
                LabeledContent {
                    Button("Rebuild Catalog Cache") {
                        rebuildCatalogCache()
                    }
                    .controlSize(.small)
                } label: {
                    Text("Catalog cache maintenance")
                    Text("Deletes only the rebuildable catalog cache and rescans your archive folders. Zero saved items or pending retries are affected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text(custodyClass.title)
        }
    }

    private func reactionsSection(_ report: StoreCustodyReport) -> some View {
        Section("Reaction Folders") {
            ForEach(report.reactions) { reaction in
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(reaction.title)
                            if reaction.isDetachOnly {
                                Text("Detach-only")
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.15), in: Capsule())
                            }
                        }
                        if let reason = reaction.unreadableReason {
                            Text("Unreadable: \(reason)")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    if let count = reaction.itemCount {
                        Text("\(count) \(count == 1 ? "item" : "items")")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Unreadable")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if FileManager.default.fileExists(atPath: reaction.folderPath) {
                        Button("Reveal") {
                            desktop.revealInFinder([URL(fileURLWithPath: reaction.folderPath, isDirectory: true)])
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func refresh() {
        let store = storeProvider()
        let settings = self.settings
        let bindings = self.bindingStore
        let journal = self.replicaJournal
        isLoading = true
        Task.detached(priority: .userInitiated) {
            let built = StoreCustodyBuilder.build(store: store, settings: settings)
            let libraries = bindings.libraries(for: store.identity)
            let replicas = bindings.replicas(for: store.identity)
            var counts: [RootBindingID: Int] = [:]
            for replica in replicas {
                counts[replica.bindingID] = journal.ledgerEntries(for: store.identity, bindingID: replica.bindingID).count
            }
            await MainActor.run {
                self.report = built
                self.mountedLibraries = libraries
                self.configuredReplicas = replicas
                self.replicaCounts = counts
                self.isLoading = false
            }
        }
    }

    private func rebuildCatalogCache() {
        let storeDirectory = storeProvider().rootDirectory
        Task.detached(priority: .userInitiated) {
            _ = StoreCatalogCache.clearCache(for: storeDirectory)
            await MainActor.run {
                self.rebuildNotice = "Catalog cache cleared; rescanning archive folders."
                self.onRebuildCatalogCache?()
                self.refresh()
            }
        }
    }

    static func canReveal(_ location: CustodyLocation) -> Bool {
        location.exists && location.path.hasPrefix("/")
    }

    static func sizeDescription(for location: CustodyLocation) -> String {
        guard location.exists else {
            if location.id.hasPrefix("mounted-library-") || location.id.hasPrefix("replica-") {
                return "Unavailable (disconnected)"
            }
            return "Not created yet"
        }
        if !location.path.hasPrefix("/") { return "macOS Keychain" }
        var parts = [ByteCountFormatter.string(fromByteCount: location.byteCount, countStyle: .file)]
        if let itemCount = location.itemCount {
            parts.append("\(itemCount) \(itemCount == 1 ? "entry" : "entries")")
        }
        return parts.joined(separator: " · ")
    }
}
