import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// The Archive pane: on-device search index status and personal archive import into Finder folders.
struct ArchiveSettingsView: View {
    @Bindable var controller: ArchiveSettingsController

    var body: some View {
        Form {
            Section("Search Index") {
                LabeledContent {
                    if controller.isOCRAvailable {
                        Button("Rebuild Index") {
                            controller.rebuildIndex()
                        }
                        .disabled(controller.enrichmentStatus.isIndexing)
                    }
                } label: {
                    Text("On-device OCR")
                    Text(controller.indexStatusSummary)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Personal Archive Import") {
                Picker("Format", selection: $controller.selectedFormat) {
                    ForEach(ArchiveImportFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Choose File…") {
                            chooseArchiveFile()
                        }
                        .disabled(controller.isImporting)
                        Button("Import") {
                            controller.runImport()
                        }
                        .disabled(controller.selectedFileURL == nil || controller.isImporting)
                    }
                } label: {
                    Text("Source file")
                    Text(controller.selectedFileURL?.lastPathComponent ?? "No file chosen")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !controller.isArchiveImportUnlocked {
                    Text("Free sample imports up to \(ArchiveImportCoordinator.freeSampleLimit) items into your folders. Pro removes the limit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let preview = controller.previewSummary {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let result = controller.importResultSummary {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = controller.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseArchiveFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let types = controller.selectedFormat.acceptedExtensions.compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty {
            panel.allowedContentTypes = types
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller.selectFile(url)
    }
}
