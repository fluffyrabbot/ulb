// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Sheet for designating an external folder as a verified `replica` destination for a reaction
/// or bucket, running `ReplicaCapabilityProbe` live before binding.
struct ReplicaSetupSheet: View {
    let store: ItemStore
    let bindingStore: RootBindingStore
    let onConfigured: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDirectory: URL?
    @State private var probeResult: ReplicaTargetCapabilities?
    @State private var isProbing = false
    @State private var selectedReactionID: ReactionID?
    @State private var useManagedSubfolder = true
    @State private var managedSubfolderName = ReplicaScope.defaultManagedSubdirectoryName
    @State private var metadataMode: ReplicaMetadataMode = .nativeXattr
    @State private var autoReplicateOnCapture = false
    @State private var errorMessage: String?
    @State private var nonExternalReactions: [Reaction] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Verified Replica Destination")
                        .font(.headline)
                    Text("Finalized captures are SHA-256 verified and copied to the external folder while your primary copy stays canonical.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            Form {
                Section("Destination Folder") {
                    LabeledContent {
                        Button("Choose Folder…") { chooseFolder() }
                            .accessibilityLabel("Choose external folder for verified replica")
                    } label: {
                        Text(selectedDirectory?.lastPathComponent ?? "No folder selected")
                        if let selectedDirectory {
                            Text(verbatim: selectedDirectory.path(percentEncoded: false))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Pick an external drive, NAS mount, or vault folder to probe for atomic no-replace placement.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if isProbing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Probing atomic no-replace rename and metadata capabilities…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else if let probeResult {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(
                                probeResult.supportsAtomicNoReplace
                                    ? "Native atomic no-replace placement verified"
                                    : (probeResult.failureReason ?? "Atomic no-replace placement unavailable"),
                                systemImage: probeResult.supportsAtomicNoReplace ? "checkmark.seal.fill" : "xmark.octagon.fill"
                            )
                            .foregroundStyle(probeResult.supportsAtomicNoReplace ? .green : .red)
                            .font(.callout)
                            Text(
                                probeResult.supportsExtendedAttributes
                                    ? "Extended attributes supported · Reliable Trash: \(probeResult.supportsReliableTrash ? "Yes" : "No")"
                                    : "Extended attributes unsupported on this filesystem — portable .ulb.json companions required."
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                if let probeResult, probeResult.isEligibleForReplica {
                    Section("Bucket & Scope") {
                        Picker("Replicate bucket", selection: $selectedReactionID) {
                            ForEach(nonExternalReactions) { reaction in
                                Text(reaction.title).tag(Optional(reaction.id))
                            }
                        }

                        Toggle("Use dedicated managed subfolder (recommended)", isOn: $useManagedSubfolder)
                        if useManagedSubfolder {
                            TextField("Subfolder name", text: $managedSubfolderName)
                            Text("Keeps replicated files isolated from pre-existing files in this folder.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Only registered ULB deliveries are tracked; pre-existing files are never overwritten.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Picker("Metadata format", selection: $metadataMode) {
                            if probeResult.supportsExtendedAttributes {
                                Text("Native extended attributes").tag(ReplicaMetadataMode.nativeXattr)
                            }
                            Text("Portable .ulb.json companion").tag(ReplicaMetadataMode.portableCompanion)
                            if probeResult.supportsExtendedAttributes {
                                Text("Both xattr and .ulb.json companion").tag(ReplicaMetadataMode.nativeXattrAndCompanion)
                            }
                        }

                        Toggle("Auto-replicate newly finalized captures", isOn: $autoReplicateOnCapture)
                        Text("Opt-in event-driven sync: runs after captures finish or when this drive reconnects (zero background polling). Pre-existing items are never auto-swept without an explicit backfill.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Enable Verified Replica") { saveReplica() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 500, idealWidth: 540, minHeight: 460, idealHeight: 500)
        .onAppear {
            if nonExternalReactions.isEmpty {
                nonExternalReactions = store.reactions().filter { !$0.isExternal }
            }
            if selectedReactionID == nil {
                selectedReactionID = nonExternalReactions.first?.id
            }
        }
    }

    private var canSave: Bool {
        guard let probeResult, probeResult.isEligibleForReplica, !isProbing, selectedReactionID != nil else {
            return false
        }
        if useManagedSubfolder {
            return ReplicaScope.managedSubdirectory(name: managedSubfolderName.trimmingCharacters(in: .whitespacesAndNewlines)).isValid
        }
        return true
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Probe Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedDirectory = url
        probeResult = nil
        errorMessage = nil

        // Enforce protected-root and read-only library non-overlap BEFORE running any write probe
        // so selecting an already-adopted read-only library writes zero bytes and zero xattrs.
        do {
            try bindingStore.validateNonProtectedReplicaDirectory(
                url,
                primaryStoreDirectory: store.rootDirectory
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        isProbing = true
        Task.detached(priority: .userInitiated) {
            let result = ReplicaCapabilityProbe.probe(directory: url)
            await MainActor.run {
                self.isProbing = false
                self.probeResult = result
                self.metadataMode = result.recommendedMetadataMode
            }
        }
    }

    private func saveReplica() {
        guard let selectedDirectory, let reactionID = selectedReactionID else { return }
        errorMessage = nil
        do {
            try store.establishIdentity()
            let scope: ReplicaScope = useManagedSubfolder
                ? .managedSubdirectory(name: managedSubfolderName.trimmingCharacters(in: .whitespacesAndNewlines))
                : .registeredOccurrencesOnly
            _ = try bindingStore.attachReplica(
                directory: selectedDirectory,
                to: store.identity,
                reactionID: reactionID,
                primaryStoreDirectory: store.rootDirectory,
                scope: scope,
                metadataMode: metadataMode,
                autoReplicateOnCapture: autoReplicateOnCapture
            )
            onConfigured()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
