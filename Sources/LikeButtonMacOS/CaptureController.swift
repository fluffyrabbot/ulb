import AppKit
import LikeButtonCore
import os

/// Saves pasteboard contents to the store under a reaction.
@MainActor
final class CaptureController {
    private static let logger = Logger(subsystem: "io.github.fluffyrabbot.universal-like-button", category: "capture")

    let store: ItemStore
    /// Called on the main actor after items are saved.
    var itemsDidChange: () -> Void = {}

    init(store: ItemStore) {
        self.store = store
    }

    /// Whether the pasteboard holds anything the button can save.
    func canSave(contentsOf pasteboard: NSPasteboard) -> Bool {
        !PasteboardReader.captures(from: pasteboard).isEmpty
            || !PasteboardReader.filePromiseReceivers(in: pasteboard).isEmpty
    }

    /// Saves every capturable pasteboard item.
    ///
    /// The pasteboard is read before this method returns, so it is safe to call from
    /// a drag operation whose pasteboard is only valid during the call. Promised
    /// files arrive later; the returned task finishes when everything is stored.
    @discardableResult
    func save(
        contentsOf pasteboard: NSPasteboard,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?
    ) -> Task<[Item], Never> {
        let captures = PasteboardReader.captures(from: pasteboard)
        let receivers = Self.prefersPromisedFiles(to: captures)
            ? PasteboardReader.filePromiseReceivers(in: pasteboard)
            : []
        guard !receivers.isEmpty else {
            let items = store(captures, reaction: reaction, method: method, application: application)
            return Task { items }
        }

        // A promised file is the original the source holds, so it is preferred to the
        // image bytes the same drag also carries.
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonPromises-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let promised = PromisedFiles(receivers: receivers, directory: directory)
        return Task {
            let files = await promised.urls()
            defer { try? FileManager.default.removeItem(at: directory) }
            guard !files.isEmpty else {
                return self.store(captures, reaction: reaction, method: method, application: application)
            }
            let fileCaptures = files.enumerated().map { index, file in
                // Address and title pair with a file only when the counts line up.
                let companion = captures.count == files.count ? captures[index] : nil
                return Capture(content: .file(file), sourceURL: companion?.sourceURL, title: companion?.title)
            }
            return self.store(fileCaptures, reaction: reaction, method: method, application: application)
        }
    }

    /// Whether files a drag promises should be stored in place of the captures read
    /// directly from its pasteboard.
    ///
    /// Only image bytes are replaced: the promised file is then the same image in its
    /// original encoding. A file is already on disk, and a link or text would lose
    /// its content, which a file capture has no place for.
    static func prefersPromisedFiles(to captures: [Capture]) -> Bool {
        captures.allSatisfy { capture in
            if case .image = capture.content { return true }
            return false
        }
    }

    private func store(
        _ captures: [Capture],
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?
    ) -> [Item] {
        let items = captures.compactMap { capture -> Item? in
            do {
                return try store.save(capture, reaction: reaction, method: method, application: application)
            } catch {
                Self.logger.error("Saving a capture failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
        if !items.isEmpty { itemsDidChange() }
        return items
    }
}
