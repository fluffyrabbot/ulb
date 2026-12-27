// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import LikeButtonShare
import os

/// What a request to save the clipboard came to.
enum ClipboardSaveOutcome: Equatable {
    /// The contents were taken to be stored. Whether they were is told afterwards (see
    /// `CaptureController.saveDidSucceed` and `saveDidFail`).
    case saved
    /// These clipboard contents are already stored under the reaction, so nothing was added.
    case alreadySaved
    case nothingToSave
}

/// A save that stored less than it was given: under which reaction, how many of its
/// captures were not stored, and why the first of them was not.
struct SaveFailure {
    let reaction: Reaction
    let failedCount: Int
    let captureCount: Int
    let error: any Error

    /// What a person is told happened.
    var message: String {
        if captureCount == 1 { return "The item could not be saved under \(reaction.title)." }
        if failedCount == captureCount { return "The \(captureCount) items could not be saved under \(reaction.title)." }
        return "\(failedCount) of the \(captureCount) items could not be saved under \(reaction.title)."
    }

    /// Why, as the first failure says it.
    var explanation: String { error.localizedDescription }
}

/// What a save can fail of before the store is asked.
enum CaptureError: LocalizedError {
    /// A drag promised files and delivered none, and carried nothing else to save.
    case promisedFilesDidNotArrive

    var errorDescription: String? {
        switch self {
        case .promisedFilesDidNotArrive: "The application the drag came from did not hand over its files."
        }
    }
}

/// Posts non-visual VoiceOver announcements for capture outcomes on macOS.
@MainActor
enum CaptureAccessibilityAnnouncer {
    static func post(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        let userInfo: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: message,
            .priority: priority.rawValue,
        ]
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: userInfo
        )
    }
}

/// Saves pasteboard contents to the store under a reaction.
@MainActor
final class CaptureController {
    private nonisolated static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "capture")

    private struct SaveOutcome: Sendable {
        let items: [Item]
        let errors: [any Error]
    }

    private final class PendingSaveResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: SaveOutcome?
        private var continuation: CheckedContinuation<SaveOutcome, Never>?

        func complete(_ value: SaveOutcome) {
            let pending: CheckedContinuation<SaveOutcome, Never>? = lock.withLock {
                outcome = value
                let waiting = continuation
                continuation = nil
                return waiting
            }
            pending?.resume(returning: value)
        }

        func value() async -> SaveOutcome {
            await withCheckedContinuation { continuation in
                let immediate: SaveOutcome? = lock.withLock {
                    if let outcome { return outcome }
                    self.continuation = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                }
            }
        }
    }

    private struct ClipboardSave: Hashable {
        let pasteboardName: NSPasteboard.Name
        let reactionIdentifier: ReactionID
    }

    private(set) var store: ItemStore
    /// Media downloader used to rescue expiring desktop Discord attachment links locally.
    var downloader: MediaDownloader
    /// Called on the main actor after items are saved.
    var itemsDidChange: () -> Void = {}
    /// Called on the main actor once a save has stored something, with the reaction it
    /// was stored under: only then is the reaction marked on the button.
    var saveDidSucceed: (Reaction) -> Void = { _ in }
    /// Called on the main actor when a save stored less than it was given. A save that
    /// fails is never silent: the content the person meant to keep is not kept.
    var saveDidFail: (SaveFailure) -> Void = { _ in }
    /// Non-visual VoiceOver announcement hook for capture outcomes (injectable in tests).
    var announceAccessibility: @MainActor (String, NSAccessibilityPriorityLevel) -> Void = { message, priority in
        CaptureAccessibilityAnnouncer.post(message, priority: priority)
    }
    /// Where a clipboard's contents came from, where that was noted (see
    /// `ClipboardOriginController`); nothing was, until this is set.
    var clipboardOrigin: (NSPasteboard) -> ClipboardOrigin? = { _ in nil }
    /// Privacy-safe device-local capture receipt log (disabled for temporary stores unless injected).
    var receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog? = { CaptureReceiptLog.defaultLog(for: $0) }

    /// The change count each pasteboard had when it was last saved under each reaction.
    /// Kept in memory only: after a relaunch the same clipboard can be saved once more.
    private var savedChangeCounts: [ClipboardSave: Int] = [:]
    /// Dedicated serial background queue for file copies, `StoreLock` waits, and receipt writes
    /// so drag/clipboard saves never stall `MainActor`.
    private let saveQueue = DispatchQueue(label: "com.memorysynchub.universal-like-button.capture-save", qos: .userInitiated)
    private var activeSaveTasks: [UUID: Task<[Item], Never>] = [:]

    init(store: ItemStore, downloader: MediaDownloader = .live) {
        self.store = store
        self.downloader = downloader
    }

    func setStore(_ store: ItemStore) {
        self.store = store
        savedChangeCounts.removeAll()
    }

    /// Waits until every in-flight clipboard or drag save dispatched by this controller finishes.
    func waitForPendingSaves() async {
        while !activeSaveTasks.isEmpty {
            let pending = Array(activeSaveTasks.values)
            for task in pending {
                _ = await task.value
            }
        }
    }

    private func trackSave(_ operation: @escaping @MainActor () async -> [Item]) -> Task<[Item], Never> {
        let id = UUID()
        let task = Task<[Item], Never> { @MainActor [weak self] in
            defer { self?.activeSaveTasks.removeValue(forKey: id) }
            return await operation()
        }
        activeSaveTasks[id] = task
        return task
    }

    /// Whether the pasteboard holds anything the button can save.
    func canSave(contentsOf pasteboard: NSPasteboard) -> Bool {
        !PasteboardReader.captures(from: pasteboard, convertingImages: false).isEmpty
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
        let save = ClipboardSave(pasteboardName: pasteboard.name, reactionIdentifier: reaction.id)
        let changeCount = pasteboard.changeCount
        guard savedChangeCounts[save] != changeCount else {
            announceAccessibility("Already saved under \(reaction.title).", .low)
            return .alreadySaved
        }
        let origin = clipboardOrigin(pasteboard)
        guard let saving = saveIfAvailable(
            contentsOf: pasteboard, reaction: reaction, method: .clipboard, application: origin?.application, origin: origin
        ) else { return .nothingToSave }
        savedChangeCounts[save] = changeCount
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
        saveIfAvailable(contentsOf: pasteboard, reaction: reaction, method: method, application: application, origin: origin)
            ?? Task { [] }
    }

    func saveIfAvailable(
        contentsOf pasteboard: NSPasteboard,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?,
        origin: ClipboardOrigin? = nil
    ) -> Task<[Item], Never>? {
        let targetStore = self.store
        let downloader = self.downloader
        let captures = PasteboardReader.captures(from: pasteboard).map { origin?.applied(to: $0) ?? $0 }
        let receivers = Self.prefersPromisedFiles(to: captures)
            ? PasteboardReader.filePromiseReceivers(in: pasteboard)
            : []
        guard !captures.isEmpty || !receivers.isEmpty else { return nil }
        guard !receivers.isEmpty else {
            if !captures.contains(where: DiscordMediaPreparation.needsAsyncRescue) {
                let sanitized = captures.map(DiscordMediaPreparation.sanitizingProvenance(of:))
                return dispatchOffMainStore(
                    sanitized,
                    in: targetStore,
                    reaction: reaction,
                    method: method,
                    application: application
                )
            }
            return trackSave {
                await self.prepareAndStore(
                    captures,
                    in: targetStore,
                    reaction: reaction,
                    method: method,
                    application: application,
                    downloader: downloader
                )
            }
        }

        // A promised file is the original the source holds, so it is preferred to the
        // image bytes the same drag also carries.
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonPromises-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            saveDidFail(SaveFailure(reaction: reaction, failedCount: receivers.count, captureCount: receivers.count, error: error))
            return Task { [] }
        }
        let promised = PromisedFiles(receivers: receivers, directory: directory)
        return trackSave {
            let files = await promised.urls()
            defer { try? FileManager.default.removeItem(at: directory) }
            guard !files.isEmpty else {
                guard !captures.isEmpty else {
                    Self.logger.error("A drag's promised files did not arrive, and it carried nothing else.")
                    self.saveDidFail(SaveFailure(
                        reaction: reaction, failedCount: receivers.count, captureCount: receivers.count,
                        error: CaptureError.promisedFilesDidNotArrive
                    ))
                    return []
                }
                return await self.prepareAndStore(
                    captures,
                    in: targetStore,
                    reaction: reaction,
                    method: method,
                    application: application,
                    downloader: downloader
                )
            }
            let fileCaptures = files.enumerated().map { index, file in
                // Address and title pair with a file only when the counts line up.
                let companion = captures.count == files.count ? captures[index] : nil
                let capture = Capture(content: .file(file), sourceURL: companion?.sourceURL, title: companion?.title)
                return origin?.applied(to: capture) ?? capture
            }
            let sanitized = fileCaptures.map(DiscordMediaPreparation.sanitizingProvenance(of:))
            return await self.storeOffMainActor(
                sanitized,
                in: targetStore,
                reaction: reaction,
                method: method,
                application: application
            )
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

    private func prepareAndStore(
        _ captures: [Capture],
        in targetStore: ItemStore,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?,
        downloader: MediaDownloader
    ) async -> [Item] {
        let receiptProvider = self.receiptLogProvider
        var items: [Item] = []
        var errors: [any Error] = []
        for capture in captures {
            do {
                let prepared = try await DiscordMediaPreparation.prepare(capture, downloader: downloader)
                let saved: Item = try await runOnSaveQueue {
                    defer { prepared.cleanup() }
                    return try targetStore.save(
                        prepared.capture,
                        reaction: reaction,
                        method: method,
                        application: application
                    )
                }
                items.append(saved)
            } catch {
                Self.logger.error("Preparing or saving a capture failed: \(String(describing: error), privacy: .public)")
                errors.append(error)
            }
        }
        let savedItems = items
        let firstError = errors.first
        await runOnSaveQueue {
            if !savedItems.isEmpty {
                Self.recordSavedReceipt(
                    savedItems,
                    reaction: reaction,
                    method: method,
                    in: targetStore,
                    receiptLogProvider: receiptProvider
                )
            }
            if let firstError {
                Self.recordFailedReceipt(
                    reaction: reaction,
                    method: method,
                    error: firstError,
                    in: targetStore,
                    receiptLogProvider: receiptProvider
                )
            }
        }
        if !items.isEmpty {
            itemsDidChange()
            saveDidSucceed(reaction)
            let countPhrase = items.count == 1 ? "1 item" : "\(items.count) items"
            announceAccessibility("Saved \(countPhrase) under \(reaction.title).", .medium)
        }
        if let first = errors.first {
            let failure = SaveFailure(reaction: reaction, failedCount: errors.count, captureCount: captures.count, error: first)
            saveDidFail(failure)
            announceAccessibility(failure.message, .high)
        }
        return items
    }

    private func dispatchOffMainStore(
        _ captures: [Capture],
        in targetStore: ItemStore,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?
    ) -> Task<[Item], Never> {
        let receiptProvider = self.receiptLogProvider
        let box = PendingSaveResultBox()
        saveQueue.async {
            let outcome = Self.persist(
                captures,
                in: targetStore,
                reaction: reaction,
                method: method,
                application: application,
                receiptLogProvider: receiptProvider
            )
            box.complete(outcome)
        }
        return trackSave {
            let outcome = await box.value()
            self.deliverOutcome(outcome, captureCount: captures.count, reaction: reaction)
            return outcome.items
        }
    }

    private func storeOffMainActor(
        _ captures: [Capture],
        in targetStore: ItemStore,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?
    ) async -> [Item] {
        let receiptProvider = self.receiptLogProvider
        let outcome = await runOnSaveQueue {
            Self.persist(
                captures,
                in: targetStore,
                reaction: reaction,
                method: method,
                application: application,
                receiptLogProvider: receiptProvider
            )
        }
        deliverOutcome(outcome, captureCount: captures.count, reaction: reaction)
        return outcome.items
    }

    private func deliverOutcome(_ outcome: SaveOutcome, captureCount: Int, reaction: Reaction) {
        if !outcome.items.isEmpty {
            itemsDidChange()
            saveDidSucceed(reaction)
            let countPhrase = outcome.items.count == 1 ? "1 item" : "\(outcome.items.count) items"
            announceAccessibility("Saved \(countPhrase) under \(reaction.title).", .medium)
        }
        if let first = outcome.errors.first {
            let failure = SaveFailure(reaction: reaction, failedCount: outcome.errors.count, captureCount: captureCount, error: first)
            saveDidFail(failure)
            announceAccessibility(failure.message, .high)
        }
    }

    private nonisolated static func persist(
        _ captures: [Capture],
        in targetStore: ItemStore,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication?,
        receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog?
    ) -> SaveOutcome {
        var items: [Item] = []
        var errors: [any Error] = []
        for capture in captures {
            do {
                items.append(try targetStore.save(capture, reaction: reaction, method: method, application: application))
            } catch {
                Self.logger.error("Saving a capture failed: \(String(describing: error), privacy: .public)")
                errors.append(error)
            }
        }
        if !items.isEmpty {
            Self.recordSavedReceipt(
                items,
                reaction: reaction,
                method: method,
                in: targetStore,
                receiptLogProvider: receiptLogProvider
            )
        }
        if let first = errors.first {
            Self.recordFailedReceipt(
                reaction: reaction,
                method: method,
                error: first,
                in: targetStore,
                receiptLogProvider: receiptLogProvider
            )
        }
        return SaveOutcome(items: items, errors: errors)
    }

    private func runOnSaveQueue<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value
    ) async -> Value {
        let queue = saveQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    private func runOnSaveQueue<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let queue = saveQueue
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func recordSavedReceipt(
        _ items: [Item],
        reaction: Reaction,
        method: Provenance.Method,
        in targetStore: ItemStore,
        receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog?
    ) {
        guard let log = receiptLogProvider(targetStore.rootDirectory), let first = items.first else { return }
        let kind: String = switch first.payload {
        case .image: "image"
        case .file: "file"
        case .link: "link"
        case .text: "text"
        }
        let bytes = items.reduce(Int64(0)) { sum, item in
            let size = (try? FileManager.default.attributesOfItem(
                atPath: targetStore.fileURL(of: item).nativePath
            )[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
        log.append(
            CaptureReceipt(
                method: method,
                reactionID: reaction.id,
                itemUUIDs: items.compactMap { targetStore.itemUUID(of: $0) },
                itemKind: kind,
                itemCount: items.count,
                byteCount: bytes,
                outcome: .saved
            ),
            storeID: targetStore.identity,
            sessionKey: NativeMessagingHost.storePath(of: targetStore.rootDirectory)
        )
    }

    private nonisolated static func recordFailedReceipt(
        reaction: Reaction,
        method: Provenance.Method,
        error: any Error,
        in targetStore: ItemStore,
        receiptLogProvider: @Sendable (URL) -> CaptureReceiptLog?
    ) {
        guard let log = receiptLogProvider(targetStore.rootDirectory) else { return }
        log.append(
            CaptureReceipt(
                method: method,
                reactionID: reaction.id,
                itemKind: "item",
                itemCount: 0,
                outcome: .failed,
                errorCode: CaptureReceipt.ErrorCategory.classify(error)
            ),
            storeID: targetStore.identity,
            sessionKey: NativeMessagingHost.storePath(of: targetStore.rootDirectory)
        )
    }
}
