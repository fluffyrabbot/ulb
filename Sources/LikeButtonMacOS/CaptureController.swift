import AppKit
import LikeButtonCore
import os

/// What a request to save the clipboard came to.
enum ClipboardSaveOutcome: Equatable {
    case saved
    /// These clipboard contents are already stored under the reaction, so nothing was added.
    case alreadySaved
    case nothingToSave
}

/// Saves pasteboard contents to the store under a reaction.
@MainActor
final class CaptureController {
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "capture")

    private struct ClipboardSave: Hashable {
        let pasteboardName: NSPasteboard.Name
        let reactionIdentifier: String
    }

    let store: ItemStore
    /// Called on the main actor after items are saved.
    var itemsDidChange: () -> Void = {}
    /// Where a clipboard's contents came from, where that was noted (see
    /// `ClipboardOriginController`); nothing was, until this is set.
    var clipboardOrigin: (NSPasteboard) -> ClipboardOrigin? = { _ in nil }

    /// The change count each pasteboard had when it was last saved under each reaction.
    /// Kept in memory only: after a relaunch the same clipboard can be saved once more.
    private var savedChangeCounts: [ClipboardSave: Int] = [:]

    init(store: ItemStore) {
        self.store = store
    }

    /// Whether the pasteboard holds anything the button can save.
    func canSave(contentsOf pasteboard: NSPasteboard) -> Bool {
        !PasteboardReader.captures(from: pasteboard).isEmpty
            || !PasteboardReader.filePromiseReceivers(in: pasteboard).isEmpty
    }

    /// Saves the clipboard under a reaction, at most once for the same contents.
    ///
    /// A pasteboard's change count rises whenever its contents are replaced, so an equal
    /// count means the same contents: a second request, such as the second click of a
    /// double-click, adds nothing. The same contents can still be saved under another
    /// reaction, and copying again makes them new.
    @discardableResult
    func saveClipboard(_ pasteboard: NSPasteboard, under reaction: Reaction) -> ClipboardSaveOutcome {
        guard canSave(contentsOf: pasteboard) else { return .nothingToSave }
        let save = ClipboardSave(pasteboardName: pasteboard.name, reactionIdentifier: reaction.id)
        let changeCount = pasteboard.changeCount
        guard savedChangeCounts[save] != changeCount else { return .alreadySaved }
        savedChangeCounts[save] = changeCount
        let origin = clipboardOrigin(pasteboard)
        let saving = self.save(
            contentsOf: pasteboard, reaction: reaction, method: .clipboard, application: origin?.application, origin: origin
        )
        Task {
            // A save that stored nothing is forgotten, so it can be tried again.
            if await saving.value.isEmpty, savedChangeCounts[save] == changeCount {
                savedChangeCounts[save] = nil
            }
        }
        return .saved
    }

    /// Saves every capturable pasteboard item.
    ///
    /// The pasteboard is read before this method returns, so it is safe to call from
    /// a drag operation whose pasteboard is only valid during the call. Promised
    /// files arrive later; the returned task finishes when everything is stored.
    ///
    /// - Parameter origin: where a clipboard's contents came from, which gives each
    ///   capture the page it was copied on; nil for a drag, which says its own.
    @discardableResult
    func save(
        contentsOf pasteboard: NSPasteboard,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?,
        origin: ClipboardOrigin? = nil
    ) -> Task<[Item], Never> {
        let captures = PasteboardReader.captures(from: pasteboard).map { origin?.applied(to: $0) ?? $0 }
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
                let capture = Capture(content: .file(file), sourceURL: companion?.sourceURL, title: companion?.title)
                return origin?.applied(to: capture) ?? capture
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
