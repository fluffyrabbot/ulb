// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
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

    @State private var batch: IOSShareExtractor.StagedShareBatch?
    @State private var reactions: [Reaction] = []
    @State private var folderName = StoreBookmark.defaultFolderName
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var confirmationMessage: String?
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
                } else if let confirmationMessage {
                    Label(confirmationMessage, systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else if reactions.isEmpty {
                    Text("No reaction folders were found in \(folderName).")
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
                                        Text(reaction.emoji ?? "★")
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
                                .disabled(isSaving || (batch?.payloads.isEmpty ?? true))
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
                        onCancel()
                    }
                }
            }
            .task {
                await prepare()
            }
        }
    }

    @ViewBuilder
    private var previewCard: some View {
        if let first = batch?.payloads.first {
            HStack(spacing: 12) {
                if let imageData = first.image?.data, let uiImage = UIImage(data: imageData) {
                    Image(uiImage: uiImage)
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
        return "Shared image"
    }

    private func previewDetail(for payload: SharePayload) -> String? {
        let count = batch?.payloads.count ?? 0
        if count > 1 {
            return "\(count) items"
        }
        return payload.urls.first?.absoluteString
    }

    private func prepare() async {
        let storeMetaTask = Task.detached(priority: .userInitiated) { () -> Result<(String, [Reaction]), Error> in
            do {
                return try .success(StoreBookmark.withStore { store, resolved in
                    let reactions = StoreBookmark.buttonReactions(from: try store.prepareReactions())
                    return (resolved.displayName, reactions)
                })
            } catch {
                return .failure(error)
            }
        }
        let resolvedBatch = await IOSShareExtractor.extract(from: inputItems)
        let storeMeta = await storeMetaTask.value
        batch = resolvedBatch
        switch storeMeta {
        case .success(let (name, loadedReactions)):
            folderName = name
            reactions = loadedReactions
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
        if resolvedBatch.payloads.isEmpty {
            errorMessage = resolvedBatch.firstRejection?.localizedDescription ?? "No supported content was found in this share."
        }
        isLoading = false
    }

    private func save(to reaction: Reaction) {
        guard let currentBatch = batch else { return }
        isSaving = true
        errorMessage = nil

        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<IOSShareExtractor.BatchSaveOutcome, Error> in
                do {
                    return try .success(await StoreBookmark.withStoreAsync { store, _ in
                        await IOSShareExtractor.save(currentBatch, to: reaction, in: store)
                    })
                } catch {
                    return .failure(error)
                }
            }.value

            isSaving = false
            switch outcome {
            case .success(let saved):
                batch = nil
                if saved.savedItems.isEmpty {
                    errorMessage = saved.firstError?.localizedDescription ?? "Could not save the shared item."
                } else {
                    confirmationMessage = saved.savedItems.count == 1
                        ? "Saved to \(reaction.title)"
                        : "Saved \(saved.savedItems.count) items to \(reaction.title)"
                    try? await Task.sleep(for: .milliseconds(450))
                    onComplete()
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}
