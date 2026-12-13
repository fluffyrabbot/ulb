// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// The Search & Indexing pane (shown when a Pro license is active): on-device Vision OCR
/// status, opt-in saved link & GitHub README indexing, and automatic offline `.md` copies.
struct SearchIndexingSettingsView: View {
    @Bindable var controller: ArchiveSettingsController

    var body: some View {
        Form {
            Section("On-Device Search") {
                LabeledContent {
                    Text(controller.ocrIndexSummary)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } label: {
                    Text("Images and PDFs")
                    Text("Processed locally on this Mac using Apple Vision OCR. Never accesses the network.")
                }

                if controller.indexStatus.isIndexing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Updating search index in background…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Saved Links & READMEs") {
                Toggle(isOn: $controller.linkIndexingEnabled) {
                    Text("Index saved links and GitHub READMEs")
                    Text("Reads saved web pages and GitHub READMEs locally for search. Off by default; never runs unless turned on and licensed.")
                }

                if controller.linkIndexingEnabled {
                    Toggle(isOn: $controller.autoSaveLinkSnapshots) {
                        Text("Save offline Markdown copies automatically")
                        Text("Writes a plain .md snapshot beside newly indexed links inside your reaction folders so saved pages remain readable if the original URL dies or caches clear.")
                    }
                }

                if controller.linkIndexingEnabled || controller.indexStatus.linkIndexedCount > 0 || controller.indexStatus.pendingLinkCount > 0 {
                    LabeledContent {
                        Text(controller.linkIndexSummary)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } label: {
                        Text("Saved links")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
