// SPDX-License-Identifier: GPL-3.0-only

import ImageIO
import LikeButtonCore
import LikeButtonShare
import SwiftUI
import UIKit

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private var hostController: UIHostingController<ShareSheetView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let inputItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let rootView = ShareSheetView(
            inputItems: inputItems,
            onComplete: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(
                    withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
                )
            }
        )

        let controller = UIHostingController(rootView: rootView)
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controller.view)
        NSLayoutConstraint.activate([
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controller.view.topAnchor.constraint(equalTo: view.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        controller.didMove(toParent: self)
        hostController = controller
    }
}

private struct ShareSheetView: View {
    let inputItems: [NSExtensionItem]
    let onComplete: () -> Void
    let onCancel: () -> Void

    @State private var batch: StagedShareBatch?
    @State private var previewThumbnail: UIImage?
    @State private var leasedStore: StoreBookmark.ResolvedStore?
    @State private var reactions: [Reaction] = []
    @State private var folderName = StoreBookmark.defaultFolderName
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var confirmationMessage: String?
    @State private var partialFailureMessage: String?
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 96), spacing: 10),
    ]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                previewCard

                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Preparing shared content…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                } else if let partialFailureMessage {
                    VStack(spacing: 12) {
                        Label(partialFailureMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                        Button("Done") {
                            releaseLease()
                            onComplete()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
                } else if let confirmationMessage {
                    Label(confirmationMessage, systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else if reactions.isEmpty {
                    Text(errorMessage == nil ? "No reaction folders were found in \(folderName)." : "Reconnect your folder in Universal Like Button to save.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Save to \(folderName)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(reactions) { reaction in
                                Button {
                                    save(to: reaction)
                                } label: {
                                    VStack(spacing: 6) {
                                        Text(verbatim: reaction.emoji ?? "★")
                                            .font(.title2)
                                        Text(reaction.title)
                                            .font(.caption)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 72)
                                    .padding(8)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .disabled(isSaving || (batch?.payloads.isEmpty ?? true) || leasedStore == nil)
                            }
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("Save to Like Button")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        batch?.cleanup()
                        releaseLease()
                        onCancel()
                    }
                }
            }
            .task {
                await prepare()
            }
            .onDisappear {
                releaseLease()
            }
        }
    }

    private func releaseLease() {
        leasedStore?.endAccess()
        leasedStore = nil
    }

    @ViewBuilder
    private var previewCard: some View {
        if let first = batch?.payloads.first {
            HStack(spacing: 12) {
                if let previewThumbnail {
                    Image(uiImage: previewThumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: first.fileURL != nil ? "doc" : (first.urls.isEmpty ? "text.quote" : "link"))
                        .font(.title2)
                        .frame(width: 52, height: 52)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(previewTitle(for: first))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    if let detail = previewDetail(for: first) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func previewTitle(for payload: SharePayload) -> String {
        if let title = payload.title, !title.isEmpty { return title }
        if let text = payload.text, !text.isEmpty { return text }
        if let url = payload.urls.first { return url.host() ?? url.absoluteString }
        if let file = payload.fileURL { return file.lastPathComponent }
        return String(localized: "Shared image")
    }

    private func previewDetail(for payload: SharePayload) -> String? {
        let count = batch?.payloads.count ?? 0
        if count > 1 {
            return String(localized: "\(count) items")
        }
        return payload.urls.first?.absoluteString
    }

    private func prepare() async {
        // Acquire ONE security-scoped store lease and hold it through save() so the target folder
        // never shifts or loses access between preview and commit.
        let storeMetaTask = Task.detached(priority: .userInitiated) { () -> Result<(StoreBookmark.ResolvedStore, [Reaction]), Error> in
            do {
                let resolved = try StoreBookmark.resolveStore()
                do {
                    let store = ItemStore(rootDirectory: resolved.directory)
                    let reactions = StoreBookmark.buttonReactions(from: try store.prepareReactions())
                    return .success((resolved, reactions))
                } catch {
                    resolved.endAccess()
                    return .failure(error)
                }
            } catch {
                return .failure(error)
            }
        }
        let resolvedBatch = await IOSShareExtractor.extract(from: inputItems)
        let thumbnailTask = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = resolvedBatch.payloads.first?.image?.data else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 156,
            ]
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            {
                return UIImage(cgImage: cgImage)
            }
            return UIImage(data: data)
        }
        let storeMeta = await storeMetaTask.value
        let loadedThumbnail = await thumbnailTask.value
        batch = resolvedBatch
        previewThumbnail = loadedThumbnail
        switch storeMeta {
        case .success(let (resolved, loadedReactions)):
            releaseLease()
            leasedStore = resolved
            folderName = resolved.displayName
            reactions = loadedReactions
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
        if resolvedBatch.payloads.isEmpty {
            errorMessage = resolvedBatch.firstRejection?.localizedDescription ?? String(localized: "No supported content was found in this share.")
        }
        isLoading = false
    }

    private func save(to reaction: Reaction) {
        guard let currentBatch = batch, let activeLease = leasedStore else { return }
        isSaving = true
        errorMessage = nil
        let targetDirectory = activeLease.directory

        Task {
            let saved = await Task.detached(priority: .userInitiated) {
                let store = ItemStore(rootDirectory: targetDirectory)
                return await currentBatch.save(to: reaction, in: store)
            }.value

            isSaving = false
            batch = nil
            if saved.savedItems.isEmpty {
                errorMessage = saved.firstError?.localizedDescription ?? String(localized: "Could not save the shared item.")
            } else if saved.failedCount > 0 {
                let total = saved.savedItems.count + saved.failedCount
                partialFailureMessage = if let error = saved.firstError {
                    String(localized: "Saved \(saved.savedItems.count) of \(total) items to \(reaction.title). \(saved.failedCount) could not be saved (\(error.localizedDescription)).")
                } else {
                    String(localized: "Saved \(saved.savedItems.count) of \(total) items to \(reaction.title). \(saved.failedCount) could not be saved.")
                }
                releaseLease()
            } else {
                confirmationMessage = saved.savedItems.count == 1
                    ? String(localized: "Saved to \(reaction.title)")
                    : String(localized: "Saved \(saved.savedItems.count) items to \(reaction.title)")
                releaseLease()
                try? await Task.sleep(for: .milliseconds(450))
                onComplete()
            }
        }
    }
}
