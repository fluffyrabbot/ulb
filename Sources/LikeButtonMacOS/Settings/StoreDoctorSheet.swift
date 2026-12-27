// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Local privacy-safe archive self-diagnostics sheet (`StoreDoctor`), surfacing folder reachability,
/// mounted read-only library status, live replica drift, pending media retries, site button checks,
/// and image provenance with zero URLs, item titles, or secrets.
struct StoreDoctorSheet: View {
    let storeProvider: () -> ItemStore
    let settings: HostSettingsStore
    var bindingStore: RootBindingStore = .defaultStore()
    var replicaJournal: ReplicaJournalStore = .defaultStore()

    @Environment(\.dismiss) private var dismiss
    @State private var report: StoreDoctorReport?
    @State private var isRunning = false
    @State private var copiedNotice = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Archive Diagnostics")
                        .font(.headline)
                    Text("Privacy-safe local health check across folders, mounted libraries, replicas, and retries.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    runDiagnostics()
                } label: {
                    Label("Re-run", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isRunning)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            if let report {
                Form {
                    Section("Overall Status") {
                        HStack(spacing: 8) {
                            Image(systemName: iconName(for: report.overallSeverity))
                                .foregroundStyle(color(for: report.overallSeverity))
                            Text(overallHeadline(for: report.overallSeverity))
                                .fontWeight(.medium)
                            Spacer()
                            Text(report.overallSeverity.rawValue.uppercased())
                                .font(.caption.monospaced())
                                .foregroundStyle(color(for: report.overallSeverity))
                        }
                        LabeledContent("Store ID") {
                            Text(report.storeIdentity ?? "Not established")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("Checks") {
                        ForEach(report.checks) { check in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: iconName(for: check.severity))
                                        .foregroundStyle(color(for: check.severity))
                                        .accessibilityHidden(true)
                                    Text(check.title)
                                        .fontWeight(.medium)
                                    Spacer()
                                }
                                Text(check.summary)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let remediation = check.remediation {
                                    Text(remediation)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 2)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(
                                "\(check.title), \(check.severity.rawValue). \(check.summary)"
                                    + (check.remediation.map { " Remediation: \($0)" } ?? "")
                            )
                        }
                    }
                }
                .formStyle(.grouped)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Running local archive diagnostics…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack {
                if let report {
                    Button {
                        let text = StoreDoctor.renderText(report)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copiedNotice = true
                    } label: {
                        Label(copiedNotice ? "Copied Privacy-Safe Report" : "Copy Privacy-Safe Report", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 460, idealHeight: 500)
        .task { runDiagnostics() }
    }

    private func runDiagnostics() {
        isRunning = true
        copiedNotice = false
        let store = storeProvider()
        let settings = self.settings
        let bindings = self.bindingStore
        let journal = self.replicaJournal
        Task.detached(priority: .userInitiated) {
            let result = StoreDoctor.run(
                store: store,
                settings: settings,
                bindingStore: bindings,
                replicaJournal: journal
            )
            await MainActor.run {
                self.report = result
                self.isRunning = false
            }
        }
    }

    private func iconName(for severity: DoctorSeverity) -> String {
        switch severity {
        case .ok: "checkmark.seal.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func color(for severity: DoctorSeverity) -> Color {
        switch severity {
        case .ok: .green
        case .warning: .orange
        case .error: .red
        }
    }

    private func overallHeadline(for severity: DoctorSeverity) -> String {
        switch severity {
        case .ok: "All checks passed"
        case .warning: "Passed with warnings"
        case .error: "Action required"
        }
    }
}
