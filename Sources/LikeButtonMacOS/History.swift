import AppKit
import LikeButtonCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The stored items as the history window shows them.
@MainActor
@Observable
final class History {
    private(set) var items: [Item] = []
    /// The reaction whose items the window shows, or nil for every item.
    var selectedReactionIdentifier: String?
    let store: ItemStore
    let reactions: [Reaction]

    init(store: ItemStore, reactions: [Reaction]) {
        self.store = store
        self.reactions = reactions
        reload()
    }

    func reload() {
        items = (try? store.items()) ?? []
    }

    /// Moves an item's file to the Trash.
    func remove(_ item: Item) throws {
        defer { reload() }
        try store.remove(item)
    }

    func items(withReaction identifier: String?) -> [Item] {
        guard let identifier else { return items }
        return items.filter { $0.reactionIdentifier == identifier }
    }

    /// The items the window shows: those of the selected reaction, or every item.
    var visibleItems: [Item] { items(withReaction: selectedReactionIdentifier) }

    /// Whether a stored file is a video, judged by its name. A video the application
    /// fetched is named from its bytes; a dropped file keeps the name it had.
    nonisolated static func isVideo(fileName: String) -> Bool {
        let fileExtension = (fileName as NSString).pathExtension.lowercased()
        guard !fileExtension.isEmpty else { return false }
        // The system knows no type for some containers browsers play, such as Matroska.
        if ["webm", "mkv"].contains(fileExtension) { return true }
        guard let type = UTType(filenameExtension: fileExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    func symbol(of item: Item) -> String {
        reactions.first { $0.id == item.reactionIdentifier }?.symbol ?? "•"
    }
}

struct HistoryView: View {
    // The selection lives in the model, so a click on the button can choose the tab
    // of a window that is already open.
    @Bindable var history: History

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 12)]

    var body: some View {
        let items = history.visibleItems
        VStack(spacing: 0) {
            Picker("Reaction", selection: $history.selectedReactionIdentifier) {
                Text("All").tag(String?.none)
                ForEach(history.reactions) { reaction in
                    Text("\(reaction.symbol) \(reaction.title)").tag(String?.some(reaction.id))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            if items.isEmpty {
                ContentUnavailableView(
                    "Nothing here yet",
                    systemImage: "tray",
                    description: Text("Drag an image, a link, a file or text onto the floating button.")
                )
                // Fills the space under the bar; otherwise the whole column centres in the window.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(items) { item in
                            ItemCell(item: item, history: history)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity, alignment: .top)
    }
}

private struct ItemCell: View {
    let item: Item
    let history: History

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
                .frame(maxWidth: .infinity, minHeight: 110, maxHeight: 110)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                // Clipping hides what an image scaled to fill draws outside this frame,
                // but not where it takes clicks: a tall image would answer for the
                // cell above it. This limits clicks to the frame too.
                .contentShape(Rectangle())
            HStack(spacing: 4) {
                Text(history.symbol(of: item))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .contextMenu {
            if let url = openableURL {
                Button("Open") { NSWorkspace.shared.open(url) }
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([history.store.fileURL(of: item)])
            }
            if let source = item.provenance.sourceURL {
                Button("Open Source Address") { NSWorkspace.shared.open(source) }
            }
            if let page = item.provenance.pageURL {
                Button("Open Page") { NSWorkspace.shared.open(page) }
            }
            Divider()
            Button("Move to Trash", role: .destructive) {
                do {
                    try history.remove(item)
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch item.payload {
        case .image:
            if let file = history.store.payloadFileURL(of: item), let image = NSImage(contentsOf: file) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                placeholder(systemImage: "photo", text: "Image")
            }
        case .file(let fileName):
            if History.isVideo(fileName: fileName) {
                // A fetched video is always named "video": the page's title says more.
                placeholder(systemImage: "film", text: item.provenance.pageTitle ?? item.provenance.title ?? fileName)
            } else {
                placeholder(systemImage: "doc", text: fileName)
            }
        case .link(let url):
            placeholder(systemImage: "link", text: item.provenance.title ?? url.absoluteString)
        case .text(let text):
            Text(text)
                .font(.callout)
                .lineLimit(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func placeholder(systemImage: String, text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage).font(.title)
            Text(text).font(.callout).lineLimit(2).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var openableURL: URL? {
        if case .link(let url) = item.payload { return url }
        return history.store.payloadFileURL(of: item)
    }

    private var caption: String {
        let origin = item.provenance.pageURL?.host() ?? item.provenance.sourceURL?.host() ?? item.provenance.application?.name
        let date = item.captureDate.formatted(date: .abbreviated, time: .shortened)
        return [origin, date].compactMap { $0 }.joined(separator: " · ")
    }
}
