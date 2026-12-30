// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// The Search & Indexing pane (shown when a Pro license is active): on-device Vision OCR
/// status, opt-in saved link & GitHub README indexing, and automatic offline `.md` copies.
struct SearchIndexingSettingsView: View {
    @Bindable var controller: ArchiveSettingsController

    var body: some View {
        Form {
            Section(String(localized: "On-Device Search", bundle: .module)) {
                LabeledContent {
                    Text(controller.ocrIndexSummary)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } label: {
                    Text(String(localized: "Images and PDFs", bundle: .module))
                    Text(String(localized: "Processed locally on this Mac using Apple Vision OCR. Never accesses the network.", bundle: .module))
                }

                if controller.indexStatus.isIndexing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(String(localized: "Updating search index in background…", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(String(localized: "Saved Links & READMEs", bundle: .module)) {
                Toggle(isOn: $controller.linkIndexingEnabled) {
                    Text(String(localized: "Index saved links and GitHub READMEs", bundle: .module))
                    Text(String(localized: "Reads saved web pages and GitHub READMEs locally for search. Off by default; never runs unless turned on and licensed.", bundle: .module))
                }

                if controller.linkIndexingEnabled {
                    Toggle(isOn: $controller.autoSaveLinkSnapshots) {
                        Text(String(localized: "Save offline Markdown copies automatically", bundle: .module))
                        Text(String(localized: "Writes a plain .md snapshot beside newly indexed links inside your reaction folders so saved pages remain readable if the original URL dies or caches clear.", bundle: .module))
                    }
                }

                if controller.linkIndexingEnabled || controller.indexStatus.linkIndexedCount > 0 || controller.indexStatus.pendingLinkCount > 0 {
                    LabeledContent {
                        Text(controller.linkIndexSummary)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } label: {
                        Text(String(localized: "Saved links", bundle: .module))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
