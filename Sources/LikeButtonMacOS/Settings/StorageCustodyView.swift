// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Three-class Storage & Custody inspection pane under Settings → Archive.
///
/// Separates canonical user-owned archive folders and durable retry queues from local
/// host configuration and rebuildable OS caches so users can inspect every byte ULB
/// keeps without guessing what is safe to back up or clear.
struct StorageCustodyView: View {
    let storeProvider: () -> ItemStore
    let settings: HostSettingsStore
    var bindingStore: RootBindingStore = .defaultStore()
    var onRebuildCatalogCache: (() -> Void)? = nil

    @Environment(\.desktop) private var desktop
    @State private var report: StoreCustodyReport?
    @State private var mountedLibraries: [LibraryRootRecord] = []
    @State private var reachableLibraryIDs: Set<RootBindingID> = []
    @State private var existingReactionFolderPaths: Set<String> = []
    @State private var isLoading = false
    @State private var isShowingAdoptSheet = false
    @State private var isShowingDoctorSheet = false
    @State private var rebuildNotice: String?

    var body: some View {
        Group {
            if let report {
                Form {
                    summarySection(report)
                    externalLibrariesSection()
                    custodySection(report, custodyClass: .canonicalDurable)
                    custodySection(report, custodyClass: .durableConfiguration)
                    custodySection(report, custodyClass: .rebuildableDisposable)
                    reactionsSection(report)
                }
                .formStyle(.grouped)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(String(localized: "Inspecting archive folders and storage locations…", bundle: .module))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let rebuildNotice {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 8) {
                        Text(rebuildNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(String(localized: "Dismiss", bundle: .module)) {
                            self.rebuildNotice = nil
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .controlBackgroundColor))
                }
            }
        }
        .task { refresh() }
        .sheet(isPresented: $isShowingAdoptSheet) {
            LibraryAdoptionSheet(store: storeProvider(), bindingStore: bindingStore) {
                self.rebuildNotice = String(localized: "Adopted read-only external library.", bundle: .module)
                self.onRebuildCatalogCache?()
                self.refresh()
            }
        }
        .sheet(isPresented: $isShowingDoctorSheet) {
            StoreDoctorSheet(
                storeProvider: storeProvider,
                settings: settings,
                bindingStore: bindingStore
            )
        }
    }

    private func externalLibrariesSection() -> some View {
        Section {
            if mountedLibraries.isEmpty {
                LabeledContent {
                    Button(String(localized: "Adopt Folder…", bundle: .module)) { isShowingAdoptSheet = true }
                        .controlSize(.small)
                } label: {
                    Text(String(localized: "No external libraries mounted", bundle: .module))
                    Text(String(localized: "Adopt an existing folder tree read-only (zero bytes and zero dotfiles written) to browse and search it alongside your archive.", bundle: .module))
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
                            Text(String(localized: "Read-Only", bundle: .module))
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                            Spacer()
                            if reachableLibraryIDs.contains(library.bindingID) {
                                Button(String(localized: "Reveal", bundle: .module)) {
                                    desktop.revealInFinder([library.rootDirectory])
                                }
                                .controlSize(.small)
                                .accessibilityLabel(String(localized: "Reveal external library \(library.rootDirectory.lastPathComponent) in Finder", bundle: .module))
                            }
                            Button(String(localized: "Detach", bundle: .module), role: .destructive) {
                                detachLibrary(library)
                            }
                            .controlSize(.small)
                            .accessibilityLabel(String(localized: "Detach external library \(library.rootDirectory.lastPathComponent)", bundle: .module))
                        }
                        Text(verbatim: library.rootPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        let projectionSummary = library.projections.map(\.scope.displayPath).joined(separator: ", ")
                        Text(library.allowUnscopedLocalMCP
                            ? String(localized: "Projections: \(projectionSummary) · Max depth \(library.maxDepth) · Unscoped MCP: On", bundle: .module)
                            : String(localized: "Projections: \(projectionSummary) · Max depth \(library.maxDepth) · Unscoped MCP: Off", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    Spacer()
                    Button(String(localized: "Adopt Another Folder…", bundle: .module)) { isShowingAdoptSheet = true }
                        .controlSize(.small)
                }
            }
        } header: {
            Text(String(localized: "External Library Folders (Read-Only)", bundle: .module))
        }
    }

    private func detachLibrary(_ library: LibraryRootRecord) {
        let store = storeProvider()
        do {
            _ = try bindingStore.detachLibrary(bindingID: library.bindingID)
            store.invalidateMountedRoot(bindingID: library.bindingID)
            rebuildNotice = String(localized: "Detached '\(library.rootDirectory.lastPathComponent)' without modifying any files.", bundle: .module)
            onRebuildCatalogCache?()
            refresh()
        } catch {
            rebuildNotice = error.localizedDescription
        }
    }

    private func summarySection(_ report: StoreCustodyReport) -> some View {
        Section(String(localized: "Archive Summary", bundle: .module)) {
            LabeledContent {
                HStack(spacing: 8) {
                    Button {
                        isShowingDoctorSheet = true
                    } label: {
                        Label(String(localized: "Diagnostics", bundle: .module), systemImage: "stethoscope")
                    }
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Run archive diagnostics", bundle: .module))
                    Button {
                        refresh()
                    } label: {
                        Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(isLoading)
                    .accessibilityLabel(String(localized: "Refresh storage and custody report", bundle: .module))
                }
            } label: {
                Text(String(localized: "Maintenance", bundle: .module))
                Text(String(localized: "What Universal Like Button keeps on this Mac, where it lives, and what is safe to rebuild.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent(String(localized: "Saved items", bundle: .module)) {
                Text(String(localized: "\(report.totalItems) total · \(report.localItems) local · \(report.datalessItems) cloud-evicted", bundle: .module))
            }
            LabeledContent(String(localized: "Archive size", bundle: .module)) {
                Text(ItemFormatter.formatByteCount(report.totalBytes))
            }
            LabeledContent(String(localized: "Incomplete & retrying", bundle: .module)) {
                Text(String(localized: "\(report.incompleteItemCount) incomplete · \(report.pendingMediaJobCount) retrying", bundle: .module))
            }
            LabeledContent(String(localized: "Image provenance", bundle: .module)) {
                if report.provenanceScannedImages == 0 {
                    Text(String(localized: "No local images scanned", bundle: .module))
                        .foregroundStyle(.secondary)
                } else if report.provenanceIssueCount == 0 {
                    Text(String(localized: "\(report.provenanceHealthyImages) of \(report.provenanceScannedImages) healthy", bundle: .module))
                } else {
                    Text(String(localized: "\(report.provenanceHealthyImages) healthy · \(report.provenanceIssueCount) with missing or mismatched metadata", bundle: .module))
                        .foregroundStyle(.orange)
                }
            }
            LabeledContent(String(localized: "Store identity", bundle: .module)) {
                Text(report.storeIdentity ?? String(localized: "Not established yet", bundle: .module))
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
                            Button(String(localized: "Reveal", bundle: .module)) {
                                desktop.revealInFinder([URL(fileURLWithPath: location.path)])
                            }
                            .controlSize(.small)
                            .accessibilityLabel(String(localized: "Reveal \(location.label) in Finder", bundle: .module))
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
                    Button(String(localized: "Rebuild Catalog Cache", bundle: .module)) {
                        rebuildCatalogCache()
                    }
                    .controlSize(.small)
                } label: {
                    Text(String(localized: "Catalog cache maintenance", bundle: .module))
                    Text(String(localized: "Deletes only the rebuildable catalog cache and rescans your archive folders. Zero saved items or pending retries are affected.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text(custodyClass.localizedTitle)
        }
    }

    private func reactionsSection(_ report: StoreCustodyReport) -> some View {
        Section(String(localized: "Reaction Folders", bundle: .module)) {
            ForEach(report.reactions) { reaction in
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(reaction.title)
                            if reaction.isDetachOnly {
                                Text(String(localized: "Detach-only", bundle: .module))
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.15), in: Capsule())
                            }
                        }
                        if let reason = reaction.unreadableReason {
                            Text(String(localized: "Unreadable: \(reason)", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    if let count = reaction.itemCount {
                        Text(LocalizedCount.items(count))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "Unreadable", bundle: .module))
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if existingReactionFolderPaths.contains(reaction.folderPath) {
                        Button(String(localized: "Reveal", bundle: .module)) {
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
        isLoading = true
        Task.detached(priority: .userInitiated) {
            let built = StoreCustodyBuilder.build(store: store, settings: settings)
            let libraries = bindings.libraries(for: store.identity)
            var reachableLibraries: Set<RootBindingID> = []
            for library in libraries {
                let exists = (try? RootIOExecutor.shared.perform(for: library.bindingID) {
                    FileManager.default.fileExists(atPath: library.rootPath)
                }) ?? false
                if exists { reachableLibraries.insert(library.bindingID) }
            }
            var existingReactions: Set<String> = []
            for reaction in built.reactions where FileManager.default.fileExists(atPath: reaction.folderPath) {
                existingReactions.insert(reaction.folderPath)
            }
            await MainActor.run {
                self.report = built
                self.mountedLibraries = libraries
                self.reachableLibraryIDs = reachableLibraries
                self.existingReactionFolderPaths = existingReactions
                self.isLoading = false
            }
        }
    }

    private func rebuildCatalogCache() {
        let storeDirectory = storeProvider().rootDirectory
        Task.detached(priority: .userInitiated) {
            _ = StoreCatalogCache.clearCache(for: storeDirectory)
            await MainActor.run {
                self.rebuildNotice = String(localized: "Catalog cache cleared; rescanning archive folders.", bundle: .module)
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
            if location.id.hasPrefix("mounted-library-") {
                return String(localized: "Unavailable (disconnected)", bundle: .module)
            }
            return String(localized: "Not created yet", bundle: .module)
        }
        if !location.path.hasPrefix("/") { return String(localized: "macOS Keychain", bundle: .module) }
        var parts = [ItemFormatter.formatByteCount(location.byteCount)]
        if let itemCount = location.itemCount {
            parts.append(itemCount == 1 ? String(localized: "1 entry", bundle: .module) : String(localized: "\(itemCount) entries", bundle: .module))
        }
        return parts.joined(separator: " · ")
    }
}
