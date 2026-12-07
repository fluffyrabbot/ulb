// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

enum ContextPacksTab: String, CaseIterable, Identifiable, Sendable {
    case packs = "Context Packs"
    case localhostMCP = "Localhost MCP"
    case localLLM = "Local LLM"
    case vaultsAndAudit = "Vaults & Audit"

    var id: String { rawValue }
}

struct ContextPacksRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sessionID: UUID
    let initialTab: ContextPacksTab

    init(sessionID: UUID, initialTab: ContextPacksTab = .packs) {
        self.sessionID = sessionID
        self.initialTab = initialTab
    }
}

/// Four-tab Pro `v2` governance console for:
/// 1. Deny-by-default Scoped MCP Context Packs (`mcp-policy.json`)
/// 2. Warm `127.0.0.1` Streamable HTTP MCP endpoint & `0o600` per-client bearer tokens
/// 3. Local-first LLM backend settings (loopback-only Ollama/LM Studio by default, Apple Foundation Models, Extractive)
/// 4. Named Multi-Vault Workspaces & Append-Only MCP Read Audit Log
struct ContextPacksAndVaultsSheet: View {
    let request: ContextPacksRequest
    let history: History
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: ContextPacksTab
    @State private var statusBanner: String?

    // Tab 1: Context Packs
    @State private var packs: [MCPContextPack] = []
    @State private var isEditingPack = false
    @State private var editingPackID: UUID?
    @State private var draftPackName = ""
    @State private var draftPackTitle = ""
    @State private var draftPackSummary = ""
    @State private var draftAllowedReactions: Set<ReactionID> = []
    @State private var draftAllowedSitesText = ""
    @State private var draftExcludeDMs = true
    @State private var draftExcludeReceipts = true
    @State private var draftRedactSecrets = true
    @State private var draftAllowImages = false
    @State private var draftMaxCharsText = "24000"

    // Tab 2: Localhost MCP & Tokens
    @State private var warmConfig: WarmMCPServerConfiguration = .disabled
    @State private var warmPortText = "48175"
    @State private var tokens: [MCPClientTokenSummary] = []
    @State private var newTokenClientLabel = ""
    @State private var newTokenPackName = ""
    @State private var recentlyMintedToken: MintedMCPClientToken?

    // Tab 3: Local LLM
    @State private var llmSettings: LocalLLMSettings = .default

    // Tab 4: Named Vaults & Audit Log
    @State private var namedVaults: [NamedVault] = []
    @State private var newVaultName = ""
    @State private var newVaultDefaultPack: String?
    @State private var auditEntries: [MCPAuditEntry] = []

    init(request: ContextPacksRequest, history: History) {
        self.request = request
        self.history = history
        _selectedTab = State(initialValue: request.initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(Color.accentColor)
                    Text(statusBanner).font(.callout)
                    Spacer()
                    Button("Dismiss") { self.statusBanner = nil }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.3))
                Divider()
            }
            Group {
                switch selectedTab {
                case .packs:
                    contextPacksTab
                case .localhostMCP:
                    localhostMCPTab
                case .localLLM:
                    localLLMTab
                case .vaultsAndAudit:
                    vaultsAndAuditTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, idealWidth: 860, minHeight: 560, idealHeight: 640)
        .onAppear { reloadState() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MCP Context Packs, Local LLM & Vaults")
                    .font(.headline)
                Text("Deny-by-default AI scoping, 127.0.0.1 Bearer HTTP MCP, local Q&A, and multi-vault switching")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Section", selection: $selectedTab) {
                ForEach(ContextPacksTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 440)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Tab 1: Context Packs

    private var contextPacksTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Deny-by-Default Scoped MCP Context Packs")
                            .font(.subheadline.weight(.semibold))
                        Text("Every pack starts empty (zero reactions exposed). Explicitly allow reactions and optional sites; secrets, API keys, PII, receipts, and Discord DMs are scrubbed by default.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        beginNewPackDraft()
                    } label: {
                        Label("New Context Pack", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("context-packs-new-button")
                }

                if isEditingPack {
                    packEditorCard
                }

                if packs.isEmpty {
                    ContentUnavailableView {
                        Label("No Context Packs Defined", systemImage: "lock.shield")
                    } description: {
                        Text("Create a scoped pack such as 'engineering' or 'design' to share only selected reactions with Claude, Cursor, or local tools.")
                    } actions: {
                        Button("New Context Pack") { beginNewPackDraft() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(packs) { pack in
                        packRow(pack)
                    }
                }
            }
            .padding(16)
        }
    }

    private func packRow(_ pack: MCPContextPack) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(pack.title)
                    .font(.callout.weight(.semibold))
                Text("--pack \(pack.name)")
                    .font(.caption.monospaced())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.45), in: Capsule())
                Spacer()
                Button("Copy CLI Flag") {
                    HistoryActions.copyText("serve-mcp --pack \(pack.name)")
                    statusBanner = "Copied 'serve-mcp --pack \(pack.name)' to clipboard."
                }
                .controlSize(.small)
                Button("Edit") { beginEditPack(pack) }
                    .controlSize(.small)
                Button(role: .destructive) {
                    deletePack(id: pack.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            let reactionLabels = pack.allowedReactionIDs.map { id in
                history.catalog.reaction(id)?.title ?? id.rawValue
            }
            Text("Allowed reactions (\(reactionLabels.count)): \(reactionLabels.isEmpty ? "None (all denied)" : reactionLabels.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if !pack.allowedSites.isEmpty {
                    Text("Sites: \(pack.allowedSites.joined(separator: ", "))")
                }
                Text("Max chars: \(pack.defaultMaxChars)")
                if pack.redactSecretsAndPII { Text("Redacts secrets/PII") }
                if pack.excludeDiscordDirectMessages { Text("Excludes Discord DMs") }
                if pack.excludeReceiptsAndOrders { Text("Excludes receipts") }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    }

    private var packEditorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editingPackID == nil ? "New Context Pack" : "Edit Context Pack")
                .font(.callout.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Slug Name").foregroundStyle(.secondary)
                    TextField("e.g. engineering", text: $draftPackName)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Title").foregroundStyle(.secondary)
                    TextField("e.g. Engineering References", text: $draftPackTitle)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Allowed Sites").foregroundStyle(.secondary)
                    TextField("Optional comma-separated hosts (e.g. github.com, swift.org)", text: $draftAllowedSitesText)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Max Chars").foregroundStyle(.secondary)
                    TextField("24000", text: $draftMaxCharsText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Allowed Reactions (explicit allowlist — unchecked reactions are denied):")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], alignment: .leading, spacing: 6) {
                    ForEach(history.reactions + history.catalog.externalReactions) { reaction in
                        Toggle(history.catalog.menuTitle(of: reaction), isOn: Binding(
                            get: { draftAllowedReactions.contains(reaction.id) },
                            set: { on in
                                if on { draftAllowedReactions.insert(reaction.id) }
                                else { draftAllowedReactions.remove(reaction.id) }
                            }
                        ))
                        .controlSize(.small)
                    }
                }
            }
            HStack(spacing: 14) {
                Toggle("Redact Secrets & PII", isOn: $draftRedactSecrets)
                Toggle("Exclude Discord DMs", isOn: $draftExcludeDMs)
                Toggle("Exclude Receipts", isOn: $draftExcludeReceipts)
                Toggle("Allow Inline Images", isOn: $draftAllowImages)
            }
            .controlSize(.small)

            HStack {
                Spacer()
                Button("Cancel") { isEditingPack = false }
                Button("Save Context Pack") { commitPackDraft() }
                    .buttonStyle(.borderedProminent)
                    .disabled(draftPackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Tab 2: Localhost MCP & Per-Client Tokens

    private var localhostMCPTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Warm Streamable HTTP Localhost MCP Server")
                                .font(.subheadline.weight(.semibold))
                            Text("Binds strictly to 127.0.0.1 (never LAN/0.0.0.0), rejects foreign Host & Origin headers against DNS rebinding, and requires a per-client 0o600 Bearer token scoped to a Context Pack.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let activePort = history.warmMCPServerPort?() {
                            Label("Listening on 127.0.0.1:\(activePort)", systemImage: "circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        } else {
                            Label("Stopped", systemImage: "circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 12) {
                        Toggle("Enable Warm Localhost MCP Server", isOn: $warmConfig.isEnabled)
                        Text("Port:")
                            .foregroundStyle(.secondary)
                        TextField("48175", text: $warmPortText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                        Button("Apply Server Settings") { saveWarmServerConfig() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 10) {
                    Text("Per-Client Bearer Tokens (0o600 SHA-256 Stored)")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        TextField("Client label (e.g. Cursor, Claude Desktop)", text: $newTokenClientLabel)
                            .textFieldStyle(.roundedBorder)
                        Picker("Pack", selection: $newTokenPackName) {
                            Text("Select Pack…").tag("")
                            ForEach(packs) { pack in
                                Text("\(pack.title) (\(pack.name))").tag(pack.name)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                        Button("Mint Bearer Token") { mintToken() }
                            .disabled(newTokenClientLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newTokenPackName.isEmpty)
                    }

                    if let minted = recentlyMintedToken {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Token minted for '\(minted.summary.clientLabel)' (shown once — copy now):")
                                .font(.caption.weight(.semibold))
                            HStack {
                                Text(minted.rawBearerToken)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                Spacer()
                                Button("Copy Token") {
                                    HistoryActions.copyText(minted.rawBearerToken)
                                    statusBanner = "Copied Bearer token to clipboard."
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    }

                    if tokens.isEmpty {
                        Text("No client tokens minted yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(tokens) { token in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(token.clientLabel).font(.callout.weight(.medium))
                                    Text("\(token.tokenPrefix) · Pack: \(token.packName) · Created \(token.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if token.isRevoked {
                                    Text("Revoked").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Button("Revoke", role: .destructive) { revokeToken(id: token.id) }
                                        .controlSize(.small)
                                }
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)
        }
    }

    // MARK: - Tab 3: Local LLM Configuration

    private var localLLMTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\"Ask Your Archive\" (⌘K) Local LLM Backend")
                        .font(.subheadline.weight(.semibold))
                    Text("Zero server COGS: runs deterministically locally, via Apple on-device Foundation Models when available, or against a loopback-only Ollama / LM Studio server.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Picker("Backend", selection: $llmSettings.backend) {
                        ForEach(LocalLLMBackendKind.allCases) { backend in
                            Text(backend.title).tag(backend)
                        }
                    }
                    .onChange(of: llmSettings.backend) { _, next in
                        if !next.defaultEndpoint.isEmpty && llmSettings.endpointURLString.isEmpty {
                            llmSettings.endpointURLString = next.defaultEndpoint
                        }
                        if !next.defaultModelName.isEmpty && llmSettings.modelName.isEmpty {
                            llmSettings.modelName = next.defaultModelName
                        }
                    }

                    if llmSettings.backend == .ollama || llmSettings.backend == .lmStudio {
                        TextField("Endpoint URL (default \(llmSettings.backend.defaultEndpoint))", text: $llmSettings.endpointURLString)
                            .textFieldStyle(.roundedBorder)
                        TextField("Model name (e.g. \(llmSettings.backend.defaultModelName))", text: $llmSettings.modelName)
                            .textFieldStyle(.roundedBorder)
                        Toggle("Explicitly allow non-loopback LAN or remote LLM host (off by default)", isOn: $llmSettings.allowRemoteHost)
                            .controlSize(.small)
                    }

                    Stepper("Grounded context items: \(llmSettings.maximumContextItems)", value: $llmSettings.maximumContextItems, in: 1...20)

                    HStack {
                        Spacer()
                        Button("Save Local LLM Settings") { saveLLMSettings() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)
        }
    }

    // MARK: - Tab 4: Named Vaults & MCP Audit Log

    private var vaultsAndAuditTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Named Vaults
                VStack(alignment: .leading, spacing: 10) {
                    Text("Named Multi-Vault Workspaces")
                        .font(.subheadline.weight(.semibold))
                    Text("Switch isolated archives (Personal, Work Engineering, Client Moodboard) directly from the menu bar. Switching vaults cleanly resets selection, sheets, Inspector, filters, and default MCP Context Pack.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        TextField("Vault name (e.g. Work Engineering)", text: $newVaultName)
                            .textFieldStyle(.roundedBorder)
                        Picker("Default Pack", selection: $newVaultDefaultPack) {
                            Text("No Default Pack").tag(String?.none)
                            ForEach(packs) { pack in
                                Text(pack.title).tag(String?.some(pack.name))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                        Button("Add Current Folder") { addCurrentStoreAsVault() }
                            .disabled(newVaultName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Choose Folder…") { addChosenFolderAsVault() }
                            .disabled(newVaultName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    let currentPath = StoreLocation.comparablePath(of: history.store.rootDirectory)
                    if namedVaults.isEmpty {
                        Text("No named vaults saved yet. Add the current folder or choose another folder.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(namedVaults) { vault in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(vault.name).font(.callout.weight(.semibold))
                                        if vault.directoryPath == currentPath {
                                            Text("Active")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                        }
                                        if let pack = vault.defaultMCPPackName {
                                            Text("Pack: \(pack)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text((vault.directoryPath as NSString).abbreviatingWithTildeInPath)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if vault.directoryPath != currentPath {
                                    Button("Switch") {
                                        dismiss()
                                        history.onSwitchVault?(vault)
                                    }
                                    .controlSize(.small)
                                }
                                Button(role: .destructive) {
                                    removeVault(id: vault.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))

                // Append-Only Local MCP Read Audit Log
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Local MCP Read Audit Log")
                                .font(.subheadline.weight(.semibold))
                            Text("Durable append-only log stored strictly on this Mac in Application Support (mcp-audit.jsonl, 0o600).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Refresh") { auditEntries = history.contextPacks.recentAuditEntries(limit: 50) }
                            .controlSize(.small)
                        Button("Clear Log", role: .destructive) { clearAuditLog() }
                            .controlSize(.small)
                            .disabled(auditEntries.isEmpty)
                    }

                    if auditEntries.isEmpty {
                        Text("No MCP reads recorded yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(auditEntries.prefix(30)) { entry in
                            HStack(spacing: 8) {
                                Image(systemName: entry.wasDenied ? "xmark.shield" : "checkmark.shield")
                                    .foregroundStyle(entry.wasDenied ? .red : .green)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(entry.method) · \(entry.target) (\(entry.transport))")
                                        .font(.caption.weight(.semibold))
                                    let meta = [
                                        entry.clientLabel.map { "client: \($0)" },
                                        entry.packName.map { "pack: \($0)" },
                                        "items: \(entry.returnedItemCount)",
                                        entry.redactionCount > 0 ? "redacted: \(entry.redactionCount)" : nil,
                                        entry.denialReason,
                                    ].compactMap { $0 }.joined(separator: " · ")
                                    Text(meta)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(6)
                            .background(.quaternary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)
        }
    }

    // MARK: - Actions

    private func reloadState() {
        packs = history.contextPacks.contextPacks()
        warmConfig = history.contextPacks.warmServerConfiguration()
        warmPortText = String(warmConfig.port)
        tokens = history.contextPacks.clientTokens()
        if newTokenPackName.isEmpty, let firstPack = packs.first {
            newTokenPackName = firstPack.name
        }
        llmSettings = history.contextPacks.localLLMSettings()
        namedVaults = history.contextPacks.namedVaults()
        auditEntries = history.contextPacks.recentAuditEntries(limit: 50)
    }

    private func beginNewPackDraft() {
        editingPackID = nil
        draftPackName = ""
        draftPackTitle = ""
        draftPackSummary = ""
        draftAllowedReactions = []
        draftAllowedSitesText = ""
        draftExcludeDMs = true
        draftExcludeReceipts = true
        draftRedactSecrets = true
        draftAllowImages = false
        draftMaxCharsText = String(MCPContextPack.defaultMaxCharsLimit)
        isEditingPack = true
    }

    private func beginEditPack(_ pack: MCPContextPack) {
        editingPackID = pack.id
        draftPackName = pack.name
        draftPackTitle = pack.title
        draftPackSummary = pack.summary
        draftAllowedReactions = Set(pack.allowedReactionIDs)
        draftAllowedSitesText = pack.allowedSites.joined(separator: ", ")
        draftExcludeDMs = pack.excludeDiscordDirectMessages
        draftExcludeReceipts = pack.excludeReceiptsAndOrders
        draftRedactSecrets = pack.redactSecretsAndPII
        draftAllowImages = pack.allowInlineImages
        draftMaxCharsText = String(pack.defaultMaxChars)
        isEditingPack = true
    }

    private func commitPackDraft() {
        let sites = draftAllowedSitesText.split(separator: ",").map(String.init)
        let maxChars = Int(draftMaxCharsText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? MCPContextPack.defaultMaxCharsLimit
        let pack = MCPContextPack(
            id: editingPackID ?? UUID(),
            name: draftPackName,
            title: draftPackTitle.isEmpty ? draftPackName : draftPackTitle,
            summary: draftPackSummary,
            allowedReactionIDs: Array(draftAllowedReactions).sorted { $0.rawValue < $1.rawValue },
            allowedSites: sites,
            excludeDiscordDirectMessages: draftExcludeDMs,
            excludeReceiptsAndOrders: draftExcludeReceipts,
            redactSecretsAndPII: draftRedactSecrets,
            allowInlineImages: draftAllowImages,
            defaultMaxChars: maxChars
        )
        var updated = packs
        if let idx = updated.firstIndex(where: { $0.id == pack.id }) {
            updated[idx] = pack
        } else {
            updated.append(pack)
        }
        do {
            try history.contextPacks.saveContextPacks(updated)
            packs = updated
            if newTokenPackName.isEmpty { newTokenPackName = pack.name }
            isEditingPack = false
            statusBanner = "Saved Context Pack '\(pack.name)'."
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func deletePack(id: UUID) {
        let updated = packs.filter { $0.id != id }
        do {
            try history.contextPacks.saveContextPacks(updated)
            packs = updated
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func saveWarmServerConfig() {
        let parsedPort = UInt16(warmPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? WarmMCPServerConfiguration.defaultPort
        let config = WarmMCPServerConfiguration(isEnabled: warmConfig.isEnabled, port: parsedPort)
        do {
            try history.contextPacks.saveWarmServerConfiguration(config)
            warmConfig = config
            warmPortText = String(config.port)
            history.onWarmMCPServerChanged?()
            statusBanner = config.isEnabled
                ? "Warm localhost MCP server enabled on http://127.0.0.1:\(config.port)/mcp."
                : "Warm localhost MCP server stopped."
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func mintToken() {
        do {
            let minted = try history.contextPacks.mintClientToken(
                clientLabel: newTokenClientLabel,
                packName: newTokenPackName
            )
            recentlyMintedToken = minted
            newTokenClientLabel = ""
            tokens = history.contextPacks.clientTokens()
            statusBanner = "Minted bearer token for '\(minted.summary.clientLabel)' scoped to '\(minted.summary.packName)'."
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func revokeToken(id: UUID) {
        do {
            try history.contextPacks.revokeClientToken(id: id)
            tokens = history.contextPacks.clientTokens()
            statusBanner = "Revoked client token."
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func saveLLMSettings() {
        do {
            try history.contextPacks.saveLocalLLMSettings(llmSettings)
            statusBanner = "Saved local LLM configuration (\(llmSettings.backend.title))."
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func addCurrentStoreAsVault() {
        appendVault(name: newVaultName, directory: history.store.rootDirectory)
    }

    private func addChosenFolderAsVault() {
        guard let chosen = history.desktop.chooseFolder(history.store.rootDirectory.deletingLastPathComponent()) else { return }
        appendVault(name: newVaultName, directory: chosen)
    }

    private func appendVault(name: String, directory: URL) {
        let vault = NamedVault(
            name: name,
            directoryPath: directory.path(percentEncoded: false),
            defaultMCPPackName: newVaultDefaultPack
        )
        var updated = namedVaults.filter { $0.directoryPath != vault.directoryPath }
        updated.append(vault)
        do {
            try history.contextPacks.saveNamedVaults(updated)
            namedVaults = updated
            newVaultName = ""
            statusBanner = "Added named vault '\(vault.name)'."
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func removeVault(id: UUID) {
        let updated = namedVaults.filter { $0.id != id }
        do {
            try history.contextPacks.saveNamedVaults(updated)
            namedVaults = updated
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private func clearAuditLog() {
        do {
            try history.contextPacks.clearAuditLog()
            auditEntries = []
            statusBanner = "Cleared local MCP audit log."
        } catch {
            statusBanner = error.localizedDescription
        }
    }
}
