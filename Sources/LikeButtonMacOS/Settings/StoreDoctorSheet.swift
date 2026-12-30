// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import SwiftUI

/// Local privacy-safe archive self-diagnostics sheet (`StoreDoctor`), surfacing folder reachability,
/// mounted read-only library status, pending media retries, site button checks,
/// and image provenance with zero URLs, item titles, or secrets.
struct StoreDoctorSheet: View {
    let storeProvider: () -> ItemStore
    let settings: HostSettingsStore
    var bindingStore: RootBindingStore = .defaultStore()

    @Environment(\.dismiss) private var dismiss
    @State private var report: StoreDoctorReport?
    @State private var isRunning = false
    @State private var copiedNotice = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Archive Diagnostics", bundle: .module))
                        .font(.headline)
                    Text(String(localized: "Privacy-safe local health check across folders, mounted libraries, and retries.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    runDiagnostics()
                } label: {
                    Label(String(localized: "Re-run", bundle: .module), systemImage: "arrow.clockwise")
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
                    Section(String(localized: "Overall Status", bundle: .module)) {
                        HStack(spacing: 8) {
                            Image(systemName: iconName(for: report.overallSeverity))
                                .foregroundStyle(color(for: report.overallSeverity))
                            Text(overallHeadline(for: report.overallSeverity))
                                .fontWeight(.medium)
                            Spacer()
                            Text(report.overallSeverity.localizedTitle.localizedUppercase)
                                .font(.caption.monospaced())
                                .foregroundStyle(color(for: report.overallSeverity))
                        }
                        LabeledContent(String(localized: "Store ID", bundle: .module)) {
                            Text(report.storeIdentity ?? String(localized: "Not established", bundle: .module))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section(String(localized: "Checks", bundle: .module)) {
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
                            .accessibilityLabel(Self.spokenDescription(of: check))
                        }
                    }
                }
                .formStyle(.grouped)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(String(localized: "Running local archive diagnostics…", bundle: .module))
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
                        Label(copiedNotice ? String(localized: "Copied Privacy-Safe Report", bundle: .module) : String(localized: "Copy Privacy-Safe Report", bundle: .module), systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button(String(localized: "Done", bundle: .module)) { dismiss() }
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
        Task.detached(priority: .userInitiated) {
            let result = StoreDoctor.run(
                store: store,
                settings: settings,
                bindingStore: bindings
            )
            await MainActor.run {
                self.report = result
                self.isRunning = false
            }
        }
    }

    private static func spokenDescription(of check: DoctorCheck) -> String {
        let result = "\(check.title), \(check.severity.localizedTitle). \(check.summary)"
        guard let remediation = check.remediation else { return result }
        return String(localized: "\(result) Remediation: \(remediation)", bundle: .module)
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
        case .ok: String(localized: "All checks passed", bundle: .module)
        case .warning: String(localized: "Passed with warnings", bundle: .module)
        case .error: String(localized: "Action required", bundle: .module)
        }
    }
}
