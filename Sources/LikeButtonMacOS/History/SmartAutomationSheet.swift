// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

enum SmartAutomationTab: String, CaseIterable, Identifiable, Sendable {
    case filingRules = "Filing Rules"
    case finderTags = "Finder Tags"
    case digestsAndRediscover = "Digests & Rediscover"

    var id: String { rawValue }
}

struct SmartAutomationRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sessionID: UUID
    let initialTab: SmartAutomationTab

    init(sessionID: UUID, initialTab: SmartAutomationTab = .filingRules) {
        self.sessionID = sessionID
        self.initialTab = initialTab
    }
}

/// Three-tab Pro `v2` automation console:
/// 1. Deterministic Filing Rules (with mandatory dry-run preview, APFS vs iCloud Drive disclosure, and undo journal)
/// 2. Opt-in macOS Finder Tags (`kMDItemUserTags`) mirroring
/// 3. Weekly/Monthly Local Sitting & Taste Digests + Rediscover Review Deck launcher
struct SmartAutomationSheet: View {
    let request: SmartAutomationRequest
    let history: History
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: SmartAutomationTab

    // Filing Rules state
    @State private var rules: [FilingRule] = []
    @State private var journalEntries: [FilingRuleJournalEntry] = []
    @State private var rulePreview: FilingRulePreview?
    @State private var ruleStatusMessage: String?
    @State private var isWorkingRules = false
    @State private var isShowingRuleEditor = false
    @State private var editingRuleID: UUID?
    @State private var draftRuleName = ""
    @State private var draftAction: FilingRuleAction = .move
    @State private var draftTargetReactionID: ReactionID?
    @State private var draftSourceReactionID: ReactionID?
    @State private var draftSiteContains = ""
    @State private var draftURLContains = ""
    @State private var draftTextContains = ""
    @State private var draftKind: ItemKind?
    @State private var draftProductsOnly = false
    @State private var draftMaxPriceText = ""
    @State private var draftFinderTagsText = ""

    // Finder Tags state
    @State private var tagSettings: FinderTagMirrorSettings = .disabled
    @State private var tagSyncReport: FinderTagSyncReport?
    @State private var isWorkingTags = false

    // Digests & Rediscover state
    @State private var digestPeriod: DigestPeriod = .weekly
    @State private var digestReport: ArchiveDigestReport?
    @State private var rediscoverMinimumDays = 30
    @State private var rediscoverPreview: [RediscoverEntry] = []
    @State private var isLoadingDigest = false
    @State private var generalStatusBanner: String?

    init(request: SmartAutomationRequest, history: History) {
        self.request = request
        self.history = history
        _selectedTab = State(initialValue: request.initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let generalStatusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(Color.accentColor)
                    Text(generalStatusBanner)
                        .font(.callout)
                    Spacer()
                    Button("Dismiss") { self.generalStatusBanner = nil }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.35))
                Divider()
            }
            Group {
                switch selectedTab {
                case .filingRules:
                    filingRulesTab
                case .finderTags:
                    finderTagsTab
                case .digestsAndRediscover:
                    digestsAndRediscoverTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 740, idealWidth: 820, minHeight: 540, idealHeight: 620)
        .task(id: "\(request.sessionID)|\(history.enrichmentGeneration)") {
            await loadAllState()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Rules, Finder Tags & Digests")
                    .font(.headline)
                Text("Deterministic local filing with dry-run undo, Spotlight Finder tags, and resurfacing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Section", selection: $selectedTab) {
                ForEach(SmartAutomationTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 390)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Tab 1: Filing Rules

    private var filingRulesTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Deterministic Auto-Filing Rules")
                            .font(.subheadline.weight(.semibold))
                        Text("Rules always run a dry-run preview before touching any folder and record a reversible undo journal.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        beginNewRuleDraft()
                    } label: {
                        Label("New Rule", systemImage: "plus")
                    }
                    .accessibilityIdentifier("automation-new-rule-button")

                    Button {
                        runRuleDryRun()
                    } label: {
                        Label(isWorkingRules ? "Previewing…" : "Preview Dry Run", systemImage: "eye")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorkingRules || rules.filter(\.isEnabled).isEmpty)
                    .accessibilityIdentifier("automation-preview-rules-button")
                }

                if isShowingRuleEditor {
                    ruleEditorCard
                }

                if rules.isEmpty {
                    ContentUnavailableView {
                        Label("No Filing Rules Yet", systemImage: "tray.and.arrow.down")
                    } description: {
                        Text("Create a rule matching a site, URL path, OCR/README keyword, or product price to file or cross-copy items deterministically.")
                    } actions: {
                        Button("New Rule") { beginNewRuleDraft() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        ForEach(rules) { rule in
                            ruleRow(rule)
                        }
                    }
                }

                if let ruleStatusMessage {
                    Text(ruleStatusMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if let preview = rulePreview {
                    dryRunPreviewCard(preview)
                }

                if !journalEntries.isEmpty {
                    undoJournalSection
                }
            }
            .padding(16)
        }
    }

    private func ruleRow(_ rule: FilingRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { newValue in toggleRule(rule.id, enabled: newValue) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.name.isEmpty ? "Untitled Rule" : rule.name)
                        .font(.callout.weight(.semibold))
                    Text(actionSummary(for: rule))
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary.opacity(0.5), in: Capsule())
                }
                Text(conditionSummary(for: rule.condition))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !rule.finderTags.isEmpty {
                    Text("Finder tags: \(rule.finderTags.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Edit") { beginEditRule(rule) }
                .controlSize(.small)
            Button(role: .destructive) {
                deleteRule(id: rule.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete rule")
        }
        .padding(10)
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    }

    private var ruleEditorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editingRuleID == nil ? "New Filing Rule" : "Edit Filing Rule")
                .font(.callout.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("e.g. File GitHub Rust Repos", text: $draftRuleName)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Action").foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Picker("Action", selection: $draftAction) {
                            ForEach(FilingRuleAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }
                        .labelsHidden()
                        if draftAction != .tagOnly {
                            Picker("Target", selection: $draftTargetReactionID) {
                                Text("Choose Reaction…").tag(ReactionID?.none)
                                ForEach(history.reactions) { reaction in
                                    Text(history.catalog.menuTitle(of: reaction)).tag(ReactionID?.some(reaction.id))
                                }
                            }
                            .labelsHidden()
                        }
                    }
                }
                GridRow {
                    Text("From Reaction").foregroundStyle(.secondary)
                    Picker("Source", selection: $draftSourceReactionID) {
                        Text("Any Reaction").tag(ReactionID?.none)
                        ForEach(history.reactions) { reaction in
                            Text(history.catalog.menuTitle(of: reaction)).tag(ReactionID?.some(reaction.id))
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Site / Domain").foregroundStyle(.secondary)
                    TextField("e.g. github.com", text: $draftSiteContains)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("URL Contains").foregroundStyle(.secondary)
                    TextField("e.g. /pricing or /issues", text: $draftURLContains)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Keywords").foregroundStyle(.secondary)
                    TextField("Matches title, text, OCR, README, transcript", text: $draftTextContains)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Kind / Product").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Picker("Kind", selection: $draftKind) {
                            Text("Any Kind").tag(ItemKind?.none)
                            ForEach(ItemKind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(ItemKind?.some(kind))
                            }
                        }
                        .labelsHidden()
                        Toggle("Products Only", isOn: $draftProductsOnly)
                        TextField("Max price", text: $draftMaxPriceText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                }
                GridRow {
                    Text("Finder Tags").foregroundStyle(.secondary)
                    TextField("Comma-separated tags (optional)", text: $draftFinderTagsText)
                        .textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { isShowingRuleEditor = false }
                Button("Save Rule") { commitRuleDraft() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isDraftValid)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
    }

    private func dryRunPreviewCard(_ preview: FilingRulePreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Dry-Run Preview", systemImage: "eye")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button {
                    applyPreview(preview)
                } label: {
                    Label(isWorkingRules ? "Applying…" : "Apply \(preview.actions.count) Action(s)", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorkingRules || preview.actions.isEmpty)
                .accessibilityIdentifier("automation-apply-rules-button")
            }

            HStack(spacing: 16) {
                metricPill("Move", value: "\(preview.moveCount)")
                metricPill("Copy", value: "\(preview.copyCount)")
                metricPill("Tag Only", value: "\(preview.tagOnlyCount)")
                metricPill("Already Filed", value: "\(preview.skippedAlreadyFiledCount)")
                metricPill("Skipped iCloud", value: "\(preview.skippedDatalessCount)")
            }

            if !preview.storageCopyNotice.isEmpty {
                Label(preview.storageCopyNotice, systemImage: preview.isUbiquitousStore ? "icloud" : "externaldrive")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if preview.actions.isEmpty {
                Text("No items currently require filing under the enabled rules.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(preview.actions.prefix(50)) { planned in
                        HStack(spacing: 8) {
                            Text(planned.action.title)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                            Text(planned.itemTitle)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            if let targetID = planned.targetReactionID {
                                Text("→ \(reactionTitle(for: targetID))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(planned.ruleName)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if preview.actions.count > 50 {
                        Text("Showing first 50 of \(preview.actions.count) planned actions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var undoJournalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Undo Journal")
                .font(.subheadline.weight(.semibold))
            ForEach(journalEntries.prefix(10)) { entry in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.ruleNames.isEmpty ? "Filing batch" : entry.ruleNames.joined(separator: ", "))
                            .font(.callout.weight(.medium))
                        Text("\(entry.actions.count) action(s) · \(entry.appliedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if entry.isUndone {
                        Text("Undone")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Undo Batch") {
                            undoJournalEntry(entry.id)
                        }
                        .controlSize(.small)
                        .disabled(isWorkingRules)
                        .accessibilityIdentifier("automation-undo-batch-button")
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    // MARK: - Tab 2: Finder Tags Mirroring

    private var finderTagsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("macOS Finder Tags (kMDItemUserTags) Mirroring")
                        .font(.subheadline.weight(.semibold))
                    Text("Opt-in sync mirroring reaction folder titles onto OS-native Finder tags for Spotlight, Alfred, and Finder Smart Folders. Existing user Finder tags outside the prefix namespace are always preserved, and cloud-evicted (SF_DATALESS) files are skipped without downloading.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Enable Finder Tag Mirroring", isOn: $tagSettings.isEnabled)
                    Toggle("Mirror Reaction Folder Titles", isOn: $tagSettings.mirrorReactionTitles)
                        .disabled(!tagSettings.isEnabled)
                    HStack {
                        Text("Managed Tag Prefix")
                            .foregroundStyle(.secondary)
                        TextField("e.g. ULB/", text: $tagSettings.tagPrefix)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                            .disabled(!tagSettings.isEnabled)
                        Spacer()
                        Button("Save Settings") { saveTagSettings() }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 10) {
                    Button {
                        runTagSync(dryRun: true)
                    } label: {
                        Label(isWorkingTags ? "Scanning…" : "Preview Sync", systemImage: "eye")
                    }
                    .disabled(isWorkingTags || !tagSettings.isEnabled)

                    Button {
                        runTagSync(dryRun: false)
                    } label: {
                        Label(isWorkingTags ? "Syncing…" : "Sync Finder Tags Now", systemImage: "tag")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorkingTags || !tagSettings.isEnabled)
                    .accessibilityIdentifier("automation-sync-finder-tags-button")
                }

                if let report = tagSyncReport {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(report.dryRun ? "Finder Tag Sync Preview" : "Finder Tag Sync Complete")
                            .font(.callout.weight(.semibold))
                        HStack(spacing: 16) {
                            metricPill("Scanned", value: "\(report.scannedCount)")
                            metricPill(report.dryRun ? "Would Update" : "Updated", value: "\(report.updatedCount)")
                            metricPill("Unchanged", value: "\(report.unchangedCount)")
                            metricPill("Skipped iCloud", value: "\(report.skippedDatalessCount)")
                        }
                        if !report.sampleChanges.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(report.sampleChanges.prefix(15)) { change in
                                    HStack(spacing: 8) {
                                        Text(change.itemID.rawValue)
                                            .font(.caption.monospaced())
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(change.resultingTags.joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(16)
        }
    }

    // MARK: - Tab 3: Digests & Rediscover

    private var digestsAndRediscoverTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Rediscover Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Rediscover Review Deck")
                                .font(.subheadline.weight(.semibold))
                            Text("Resurfaces forgotten high-signal saves from prior months into keyboard-driven Review mode.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Age", selection: $rediscoverMinimumDays) {
                            Text("30+ Days").tag(30)
                            Text("90+ Days").tag(90)
                            Text("180+ Days").tag(180)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        .onChange(of: rediscoverMinimumDays) {
                            Task { await refreshRediscoverPreview() }
                        }

                        Button {
                            launchRediscoverReview()
                        } label: {
                            Label("Review Rediscover (\(rediscoverPreview.count))", systemImage: "sparkles.rectangle.stack")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(rediscoverPreview.isEmpty)
                        .accessibilityIdentifier("automation-launch-rediscover-button")
                    }

                    if rediscoverPreview.isEmpty {
                        Text("No saved items are older than \(rediscoverMinimumDays) days yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(rediscoverPreview.prefix(4)) { entry in
                                HStack(spacing: 8) {
                                    Text(history.index.titlesByID[entry.itemID] ?? entry.itemID.rawValue)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(entry.reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))

                // Local Sitting & Taste Digest
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Local Sitting & Taste Digest")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Picker("Period", selection: $digestPeriod) {
                            ForEach(DigestPeriod.allCases) { period in
                                Text(period.title).tag(period)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 185)
                        .onChange(of: digestPeriod) {
                            Task { await refreshDigest() }
                        }

                        Button("Copy Markdown") {
                            if let md = digestReport?.markdown, !md.isEmpty {
                                HistoryActions.copyText(md)
                                generalStatusBanner = "Copied digest Markdown to clipboard."
                            }
                        }
                        .disabled(digestReport == nil)

                        Button("Save Markdown…") {
                            exportDigestMarkdown()
                        }
                        .disabled(digestReport == nil)
                    }

                    if isLoadingDigest {
                        ProgressView("Synthesizing local digest…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    } else if let report = digestReport {
                        HStack(spacing: 16) {
                            metricPill("Saved Items", value: "\(report.totalItems)")
                            metricPill("Sittings", value: "\(report.sessionCount)")
                            metricPill("Longest Sitting", value: "\(report.longestSessionItemCount)")
                            metricPill("Taste Sites", value: "\(report.tasteRates.count)")
                        }
                        Text(report.markdown)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)
        }
    }

    private func metricPill(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
        }
    }

    // MARK: - Actions & Loading

    private var isDraftValid: Bool {
        let condition = buildDraftCondition()
        guard condition.hasCriteria else { return false }
        switch draftAction {
        case .move, .copy:
            return draftTargetReactionID != nil
        case .tagOnly:
            return !parseTags(draftFinderTagsText).isEmpty
        }
    }

    private func loadAllState() async {
        rules = history.automation.filingRules()
        journalEntries = history.automation.filingRuleJournal(limit: 20)
        tagSettings = history.automation.finderTagMirrorSettings()
        await refreshDigest()
        await refreshRediscoverPreview()
    }

    private func beginNewRuleDraft() {
        editingRuleID = nil
        draftRuleName = ""
        draftAction = .move
        draftTargetReactionID = history.reactions.first?.id
        draftSourceReactionID = nil
        draftSiteContains = ""
        draftURLContains = ""
        draftTextContains = ""
        draftKind = nil
        draftProductsOnly = false
        draftMaxPriceText = ""
        draftFinderTagsText = ""
        isShowingRuleEditor = true
    }

    private func beginEditRule(_ rule: FilingRule) {
        editingRuleID = rule.id
        draftRuleName = rule.name
        draftAction = rule.action
        draftTargetReactionID = rule.targetReactionID ?? history.reactions.first?.id
        draftSourceReactionID = rule.condition.sourceReactionID
        draftSiteContains = rule.condition.siteContains ?? ""
        draftURLContains = rule.condition.urlContains ?? ""
        draftTextContains = rule.condition.textContains ?? ""
        draftKind = rule.condition.kind
        draftProductsOnly = rule.condition.productsOnly
        draftMaxPriceText = rule.condition.maximumProductPrice.map { String($0) } ?? ""
        draftFinderTagsText = rule.finderTags.joined(separator: ", ")
        isShowingRuleEditor = true
    }

    private func buildDraftCondition() -> FilingRuleCondition {
        let maxPrice = Double(draftMaxPriceText.trimmingCharacters(in: .whitespacesAndNewlines))
        return FilingRuleCondition(
            sourceReactionID: draftSourceReactionID,
            siteContains: draftSiteContains,
            urlContains: draftURLContains,
            textContains: draftTextContains,
            kind: draftKind,
            productsOnly: draftProductsOnly,
            maximumProductPrice: maxPrice
        )
    }

    private func parseTags(_ raw: String) -> [String] {
        FilingRule.normalizedTags(raw.split(separator: ",").map(String.init))
    }

    private func commitRuleDraft() {
        let condition = buildDraftCondition()
        guard condition.hasCriteria else { return }
        let tags = parseTags(draftFinderTagsText)
        let title = draftRuleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = title.isEmpty ? conditionSummary(for: condition) : title
        var updated = rules
        if let editingID = editingRuleID, let index = updated.firstIndex(where: { $0.id == editingID }) {
            updated[index].name = resolvedName
            updated[index].condition = condition
            updated[index].action = draftAction
            updated[index].targetReactionID = draftAction == .tagOnly ? nil : draftTargetReactionID
            updated[index].finderTags = tags
            updated[index].updatedAt = Date()
        } else {
            updated.append(
                FilingRule(
                    name: resolvedName,
                    condition: condition,
                    action: draftAction,
                    targetReactionID: draftAction == .tagOnly ? nil : draftTargetReactionID,
                    finderTags: tags
                )
            )
        }
        do {
            try history.automation.saveFilingRules(updated)
            rules = updated
            rulePreview = nil
            isShowingRuleEditor = false
        } catch {
            generalStatusBanner = error.localizedDescription
        }
    }

    private func toggleRule(_ id: UUID, enabled: Bool) {
        var updated = rules
        guard let idx = updated.firstIndex(where: { $0.id == id }) else { return }
        updated[idx].isEnabled = enabled
        updated[idx].updatedAt = Date()
        do {
            try history.automation.saveFilingRules(updated)
            rules = updated
            rulePreview = nil
        } catch {
            generalStatusBanner = error.localizedDescription
        }
    }

    private func deleteRule(id: UUID) {
        let updated = rules.filter { $0.id != id }
        do {
            try history.automation.saveFilingRules(updated)
            rules = updated
            rulePreview = nil
        } catch {
            generalStatusBanner = error.localizedDescription
        }
    }

    private func runRuleDryRun() {
        guard !isWorkingRules else { return }
        isWorkingRules = true
        let currentRules = rules
        Task { @MainActor in
            defer { isWorkingRules = false }
            do {
                rulePreview = try await history.previewFilingRules(currentRules)
                ruleStatusMessage = nil
            } catch {
                generalStatusBanner = error.localizedDescription
            }
        }
    }

    private func applyPreview(_ preview: FilingRulePreview) {
        guard !isWorkingRules else { return }
        isWorkingRules = true
        Task { @MainActor in
            defer { isWorkingRules = false }
            do {
                let report = try await history.applyFilingRulePreview(preview, sessionID: request.sessionID)
                rulePreview = nil
                journalEntries = history.automation.filingRuleJournal(limit: 20)
                ruleStatusMessage = "Applied \(report.totalAppliedCount) action(s): \(report.movedCount) moved, \(report.copiedCount) copied, \(report.taggedCount) tagged."
            } catch {
                generalStatusBanner = error.localizedDescription
            }
        }
    }

    private func undoJournalEntry(_ id: UUID) {
        guard !isWorkingRules else { return }
        isWorkingRules = true
        Task { @MainActor in
            defer { isWorkingRules = false }
            do {
                let report = try await history.undoFilingRuleJournalEntry(id: id, sessionID: request.sessionID)
                journalEntries = history.automation.filingRuleJournal(limit: 20)
                rulePreview = nil
                ruleStatusMessage = "Undid batch: \(report.movedBackCount) moved back, \(report.removedCopiesCount) copies removed, \(report.restoredTagsCount) tag lists restored."
            } catch {
                generalStatusBanner = error.localizedDescription
            }
        }
    }

    private func saveTagSettings() {
        do {
            try history.automation.saveFinderTagMirrorSettings(tagSettings)
            generalStatusBanner = "Saved Finder tag mirroring settings."
        } catch {
            generalStatusBanner = error.localizedDescription
        }
    }

    private func runTagSync(dryRun: Bool) {
        guard !isWorkingTags else { return }
        isWorkingTags = true
        let currentSettings = tagSettings
        Task { @MainActor in
            defer { isWorkingTags = false }
            do {
                try history.automation.saveFinderTagMirrorSettings(currentSettings)
                tagSyncReport = try await history.syncFinderTags(
                    settings: currentSettings,
                    dryRun: dryRun,
                    sessionID: request.sessionID
                )
            } catch {
                generalStatusBanner = error.localizedDescription
            }
        }
    }

    private func refreshDigest() async {
        isLoadingDigest = true
        defer { isLoadingDigest = false }
        digestReport = await history.generateArchiveDigest(period: digestPeriod)
    }

    private func refreshRediscoverPreview() async {
        rediscoverPreview = await history.loadRediscoverEntries(minimumAgeDays: rediscoverMinimumDays, limit: 25)
    }

    private func launchRediscoverReview() {
        let entries = rediscoverPreview
        guard !entries.isEmpty else { return }
        dismiss()
        history.beginRediscoverReview(entries: entries)
    }

    private func exportDigestMarkdown() {
        guard let report = digestReport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "ulb-\(report.period.rawValue)-digest.md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try Data(report.markdown.utf8).write(to: destination, options: .atomic)
            generalStatusBanner = "Saved digest to \(destination.lastPathComponent)."
        } catch {
            generalStatusBanner = error.localizedDescription
        }
    }

    private func reactionTitle(for id: ReactionID) -> String {
        history.catalog.reaction(id)?.title ?? id.rawValue
    }

    private func actionSummary(for rule: FilingRule) -> String {
        switch rule.action {
        case .move:
            "Move → \(rule.targetReactionID.map(reactionTitle(for:)) ?? "?")"
        case .copy:
            "Copy → \(rule.targetReactionID.map(reactionTitle(for:)) ?? "?")"
        case .tagOnly:
            "Tag Only"
        }
    }

    private func conditionSummary(for condition: FilingRuleCondition) -> String {
        var parts: [String] = []
        if let source = condition.sourceReactionID {
            parts.append("in \(reactionTitle(for: source))")
        }
        if let site = condition.siteContains { parts.append("site ~ \(site)") }
        if let url = condition.urlContains { parts.append("url ~ \(url)") }
        if let text = condition.textContains { parts.append("text ~ \"\(text)\"") }
        if let kind = condition.kind { parts.append("kind: \(kind.title)") }
        if condition.productsOnly { parts.append("products") }
        if let maxPrice = condition.maximumProductPrice { parts.append("price <= \(maxPrice)") }
        return parts.isEmpty ? "No criteria" : parts.joined(separator: " · ")
    }
}
