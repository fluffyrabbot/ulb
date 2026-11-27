// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import ImageIO
import LikeButtonCore
import LikeButtonHost
import os
import SafeFetch
import UniformTypeIdentifiers

/// Bridges Apple Share Sheet (`NSExtensionItem` / `NSItemProvider`) and macOS Services
/// (`NSPasteboard`) payloads into `SharePayloadNormalizer` and `ItemStore`.
public enum ShareExtensionAdapter: Sendable {
    public static let maximumAttachmentsPerShare = 16
    public static let maximumImageBytes = 64 << 20
    public static let maximumTotalShareBytes = 64 << 20
    public static let maximumTextBytes = 1 << 20
    public static let maximumImageDimension = 16_384
    public static let maximumImagePixelCount = 64_000_000
    public static let maximumImageFrameCount = 512
    public static let defaultProviderLoadTimeout: Duration = .seconds(5)

    private static let stagingDirectoryPrefix = "ulb-share-"
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "share-extension")

    /// Holds extracted `[SharePayload]` items along with any adapter-owned staging directory
    /// that must be removed after the batch finishes saving.
    public struct StagedShareBatch: Sendable, Equatable {
        public var payloads: [SharePayload]
        public let stagingDirectory: URL?

        init(payloads: [SharePayload], stagingDirectory: URL? = nil) {
            self.payloads = payloads
            self.stagingDirectory = stagingDirectory
        }

        public func cleanup() {
            guard let stagingDirectory else { return }
            let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL
            let candidate = stagingDirectory.standardizedFileURL
            guard candidate.deletingLastPathComponent() == tempRoot,
                  candidate.lastPathComponent.hasPrefix(ShareExtensionAdapter.stagingDirectoryPrefix)
            else {
                return
            }
            try? FileManager.default.removeItem(at: candidate)
        }
    }

    /// Aggregate outcome of saving every payload in a batch, preserving partial successes
    /// alongside accurate failure counts.
    public struct BatchSaveOutcome: Sendable {
        public let savedItems: [Item]
        public let failedCount: Int
        public let firstError: (any Error)?

        public init(savedItems: [Item], failedCount: Int, firstError: (any Error)? = nil) {
            self.savedItems = savedItems
            self.failedCount = failedCount
            self.firstError = firstError
        }
    }

    private enum ImageLoadResult: Sendable {
        case loaded(Data)
        case tooLarge
        case timedOut
        case unavailable
    }

    private final class ProviderLoadState<Value: Sendable>: @unchecked Sendable {
        private struct State {
            var progress: Progress?
            var continuation: CheckedContinuation<Value?, Never>?
            var finished = false
            var cancelled = false
        }

        private let lock = OSAllocatedUnfairLock<State>(initialState: State())

        func installContinuation(_ continuation: CheckedContinuation<Value?, Never>) -> Bool {
            let shouldInstall = lock.withLock { state -> Bool in
                if state.cancelled || state.finished {
                    return false
                }
                state.continuation = continuation
                return true
            }
            if !shouldInstall {
                continuation.resume(returning: nil)
            }
            return shouldInstall
        }

        func setProgress(_ progress: Progress?) {
            let cancelImmediately = lock.withLock { state -> Progress? in
                if state.cancelled {
                    return progress
                }
                if state.finished {
                    return nil
                }
                state.progress = progress
                return nil
            }
            cancelImmediately?.cancel()
        }

        func complete(_ value: Value?) {
            let continuation = lock.withLock { state -> CheckedContinuation<Value?, Never>? in
                guard !state.finished else { return nil }
                state.finished = true
                state.progress = nil
                let existing = state.continuation
                state.continuation = nil
                return existing
            }
            continuation?.resume(returning: value)
        }

        func cancel() {
            let (progress, continuation) = lock.withLock { state -> (Progress?, CheckedContinuation<Value?, Never>?) in
                state.cancelled = true
                let activeProgress = state.progress
                state.progress = nil
                guard !state.finished else { return (activeProgress, nil) }
                state.finished = true
                let activeContinuation = state.continuation
                state.continuation = nil
                return (activeProgress, activeContinuation)
            }
            progress?.cancel()
            continuation?.resume(returning: nil)
        }
    }

    /// Extracts staged per-item `[SharePayload]` values from `NSExtensionItem` attachments,
    /// enforcing cumulative share byte limits, a single deadline per provider, and symlink-safe
    /// file staging (preserving Darwin metadata).
    @MainActor
    public static func stagedPayloads(
        from items: [NSExtensionItem],
        providerLoadTimeout: Duration = defaultProviderLoadTimeout
    ) async -> StagedShareBatch {
        let stagingRoot = makeStagingDirectoryURL()
        var createdStagingDir = false
        defer {
            if !createdStagingDir {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
        }
        var remainingBytes = maximumTotalShareBytes
        var processedAttachments = 0
        var stagedIndex = 0
        var payloads: [SharePayload] = []

        for item in items.prefix(maximumAttachmentsPerShare) {
            guard remainingBytes > 0 else { break }
            var itemURLs: [URL] = []
            var seenURLs: Set<URL> = []
            let itemTitle = boundedText(item.attributedTitle?.string, maximumBytes: min(maximumTextBytes, remainingBytes))
            if let itemTitle {
                remainingBytes = max(0, remainingBytes - itemTitle.utf8.count)
            }
            var textParts: [String] = []
            if remainingBytes > 0,
               let contentText = boundedText(item.attributedContentText?.string, maximumBytes: min(maximumTextBytes, remainingBytes))
            {
                textParts.append(contentText)
                remainingBytes = max(0, remainingBytes - contentText.utf8.count)
            }
            var itemImage: Representation?
            var itemFileURL: URL?
            var extraPayloads: [SharePayload] = []

            for provider in item.attachments ?? [] {
                guard processedAttachments < maximumAttachmentsPerShare, remainingBytes > 0 else { break }
                processedAttachments += 1
                let providerDeadline = ContinuousClock.now + providerLoadTimeout

                var providerFileURL: URL?
                if ContinuousClock.now < providerDeadline,
                   remainingBytes > 0,
                   let sourceFileURL = await loadFileURL(from: provider, deadline: providerDeadline),
                   let staged = stageLocalFile(
                       sourceFileURL,
                       under: stagingRoot,
                       index: stagedIndex,
                       maximumBytes: min(maximumImageBytes, remainingBytes)
                   )
                {
                    createdStagingDir = true
                    stagedIndex += 1
                    remainingBytes = max(0, remainingBytes - staged.byteCount)
                    providerFileURL = staged.url
                }

                // Multi-representation providers often publish both a web URL and an image or text;
                // inspect every representation on the provider under the shared deadline.
                var providerWebURL: URL?
                var isDuplicateProviderURL = false
                if ContinuousClock.now < providerDeadline,
                   remainingBytes > 0,
                   let webURL = await loadWebURL(from: provider, deadline: providerDeadline)
                {
                    if seenURLs.contains(webURL) {
                        isDuplicateProviderURL = true
                    } else {
                        let urlBytes = webURL.absoluteString.utf8.count
                        if urlBytes <= remainingBytes {
                            remainingBytes -= urlBytes
                            seenURLs.insert(webURL)
                            providerWebURL = webURL
                        }
                    }
                }

                var providerImage: Representation?
                if ContinuousClock.now < providerDeadline, remainingBytes > 0 {
                    let imageOutcome = await loadImage(
                        from: provider,
                        maximumBytes: min(maximumImageBytes, remainingBytes),
                        deadline: providerDeadline
                    )
                    if let loadedImage = imageOutcome.representation {
                        let byteCount = loadedImage.data.count
                        if byteCount <= remainingBytes {
                            remainingBytes -= byteCount
                            providerImage = loadedImage
                        }
                    }
                }

                var providerText: String?
                if ContinuousClock.now < providerDeadline,
                   remainingBytes > 0,
                   let loadedText = await loadText(
                       from: provider,
                       maximumBytes: min(maximumTextBytes, remainingBytes),
                       deadline: providerDeadline
                   )
                {
                    let textBytes = loadedText.utf8.count
                    if textBytes <= remainingBytes {
                        remainingBytes -= textBytes
                        providerText = loadedText
                    }
                }

                if isDuplicateProviderURL && providerFileURL == nil && providerImage == nil && providerText == nil {
                    continue
                }

                let isDistinctAdditionalURL = providerWebURL != nil && !itemURLs.isEmpty

                if isDistinctAdditionalURL, let providerWebURL {
                    extraPayloads.append(SharePayload(
                        urls: [providerWebURL],
                        text: providerText,
                        title: nil,
                        image: providerImage,
                        fileURL: providerFileURL
                    ))
                    continue
                }

                if let providerFileURL {
                    if itemFileURL == nil {
                        itemFileURL = providerFileURL
                    } else {
                        extraPayloads.append(SharePayload(
                            urls: providerWebURL.map { [$0] } ?? [],
                            text: providerText,
                            image: providerImage,
                            fileURL: providerFileURL
                        ))
                        continue
                    }
                }
                if let providerWebURL {
                    itemURLs.append(providerWebURL)
                }
                if let providerImage {
                    if itemImage == nil {
                        itemImage = providerImage
                    } else {
                        extraPayloads.append(SharePayload(text: providerText, image: providerImage))
                        continue
                    }
                }
                if let providerText, !textParts.contains(providerText) {
                    let newlineByte = textParts.isEmpty ? 0 : 1
                    if newlineByte <= remainingBytes {
                        remainingBytes -= newlineByte
                        textParts.append(providerText)
                    } else if let trimmed = boundedText(providerText, maximumBytes: max(0, providerText.utf8.count - newlineByte)) {
                        textParts.append(trimmed)
                    }
                }
            }

            let combinedText = combinedUniqueText(textParts, maximumBytes: maximumTextBytes)
            if !itemURLs.isEmpty || combinedText != nil || itemImage != nil || itemFileURL != nil {
                payloads.append(SharePayload(
                    urls: itemURLs,
                    text: combinedText,
                    title: itemTitle,
                    image: itemImage,
                    fileURL: itemFileURL
                ))
            }
            payloads.append(contentsOf: extraPayloads)
        }

        return StagedShareBatch(
            payloads: payloads,
            stagingDirectory: createdStagingDir ? stagingRoot : nil
        )
    }

    /// Convenience summary extractor for URL/text/image shares without retaining staged temp files
    /// (`fileURL` is always `nil`; use `stagedPayloads(from:)` or `ingest` when handling files).
    @MainActor
    public static func payload(
        from items: [NSExtensionItem],
        providerLoadTimeout: Duration = defaultProviderLoadTimeout
    ) async -> SharePayload {
        let batch = await stagedPayloads(from: items, providerLoadTimeout: providerLoadTimeout)
        defer { batch.cleanup() }
        guard let first = batch.payloads.first else { return SharePayload() }
        if batch.payloads.count == 1 {
            return SharePayload(
                urls: first.urls,
                text: first.text,
                title: first.title,
                image: first.image,
                fileURL: nil,
                product: first.product
            )
        }
        let allURLs = batch.payloads.flatMap(\.urls)
        var uniqueURLs: [URL] = []
        for url in allURLs where !uniqueURLs.contains(url) {
            uniqueURLs.append(url)
        }
        return SharePayload(
            urls: uniqueURLs,
            text: combinedUniqueText(batch.payloads.compactMap(\.text), maximumBytes: maximumTextBytes),
            title: batch.payloads.compactMap(\.title).first,
            image: batch.payloads.compactMap(\.image).first,
            fileURL: nil
        )
    }

    /// Lazily extracts staged `[SharePayload]` items from a macOS Services pasteboard without eagerly
    /// materializing unneeded TIFF/image representations across items.
    @MainActor
    public static func stagedPayloads(fromServicePasteboard pasteboard: NSPasteboard) -> StagedShareBatch? {
        let items = Array((pasteboard.pasteboardItems ?? []).prefix(maximumAttachmentsPerShare))
        guard !items.isEmpty else { return nil }

        let stagingRoot = makeStagingDirectoryURL()
        var createdStagingDir = false
        defer {
            if !createdStagingDir {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
        }
        var remainingBytes = maximumTotalShareBytes
        var stagedIndex = 0
        var payloads: [SharePayload] = []

        for item in items {
            guard remainingBytes > 0 else { break }
            var urls: [URL] = []
            var title: String?
            var textParts: [String] = []
            var fileURL: URL?
            var image: Representation?

            if let rawFile = item.string(forType: .fileURL)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedFile = URL(string: rawFile),
               let staged = stageLocalFile(
                   parsedFile,
                   under: stagingRoot,
                   index: stagedIndex,
                   maximumBytes: min(maximumImageBytes, remainingBytes)
               )
            {
                createdStagingDir = true
                stagedIndex += 1
                remainingBytes = max(0, remainingBytes - staged.byteCount)
                fileURL = staged.url
            }

            if remainingBytes > 0,
               let rawWeb = item.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedURL = validatedWebURL(URL(string: rawWeb)),
               !urls.contains(parsedURL)
            {
                let urlBytes = parsedURL.absoluteString.utf8.count
                if urlBytes <= remainingBytes {
                    remainingBytes -= urlBytes
                    urls.append(parsedURL)
                }
            }

            if remainingBytes > 0,
               let urlTitle = item.string(forType: NSPasteboard.PasteboardType(CaptureClassifier.urlNameType)),
               let boundedTitle = boundedText(urlTitle, maximumBytes: min(maximumTextBytes, remainingBytes))
            {
                remainingBytes = max(0, remainingBytes - boundedTitle.utf8.count)
                title = boundedTitle
            }

            if remainingBytes > 0,
               let plain = item.string(forType: .string) ?? item.string(forType: NSPasteboard.PasteboardType(CaptureClassifier.plainTextType)),
               let bounded = boundedText(plain, maximumBytes: min(maximumTextBytes, remainingBytes))
            {
                textParts.append(bounded)
                remainingBytes = max(0, remainingBytes - bounded.utf8.count)
            }

            if fileURL == nil && remainingBytes > 0 {
                if let extractedImage = lazilyExtractPasteboardImage(
                    from: item,
                    maximumBytes: min(maximumImageBytes, remainingBytes)
                ) {
                    remainingBytes = max(0, remainingBytes - extractedImage.data.count)
                    image = extractedImage
                }
            }

            let combinedText = combinedUniqueText(textParts, maximumBytes: maximumTextBytes)
            if !urls.isEmpty || combinedText != nil || image != nil || fileURL != nil {
                payloads.append(SharePayload(
                    urls: urls,
                    text: combinedText,
                    title: title,
                    image: image,
                    fileURL: fileURL
                ))
            }
        }

        if payloads.isEmpty {
            if createdStagingDir {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
            return nil
        }

        return StagedShareBatch(
            payloads: payloads,
            stagingDirectory: createdStagingDir ? stagingRoot : nil
        )
    }

    /// Convenience extractor for single-item Services URL/text/image inspection (`fileURL` is
    /// cleaned up and omitted; use `stagedPayloads(fromServicePasteboard:)` to retain files).
    @MainActor
    public static func payload(fromServicePasteboard pasteboard: NSPasteboard) -> SharePayload? {
        guard let batch = stagedPayloads(fromServicePasteboard: pasteboard) else { return nil }
        defer { batch.cleanup() }
        guard let first = batch.payloads.first else { return nil }
        return SharePayload(
            urls: first.urls,
            text: first.text,
            title: first.title,
            image: first.image,
            fileURL: nil,
            product: first.product
        )
    }

    /// Whether normalizing and saving `payload` requires asynchronous shortlink redirect resolution.
    public static func requiresAsyncResolution(for payload: SharePayload) -> Bool {
        SharePayloadNormalizer.hasRetailShortlink(in: payload)
    }

    /// Synchronously normalizes and saves a non-shortlink `SharePayload` under `.shareSheet`.
    public static func normalizeAndSaveSynchronously(
        payload: SharePayload,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        date: Date = Date(),
        notifyHost: Bool = false
    ) throws -> Item? {
        guard let normalized = SharePayloadNormalizer.normalize(payload) else {
            return nil
        }
        return try saveNormalizedCapture(
            normalized,
            reaction: reaction,
            in: store,
            application: application,
            date: date,
            notifyHost: notifyHost
        )
    }

    /// Normalizes a `SharePayload` (resolving retail shortlinks via `SafeFetch` when needed) and
    /// saves it to `store` under `.shareSheet` provenance.
    @discardableResult
    public static func normalizeAndSave(
        payload: SharePayload,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        },
        date: Date = Date(),
        notifyHost: Bool = false
    ) async throws -> Item? {
        guard let normalized = await SharePayloadNormalizer.normalize(payload, resolveShortlink: resolveShortlink) else {
            return nil
        }
        return try saveNormalizedCapture(
            normalized,
            reaction: reaction,
            in: store,
            application: application,
            date: date,
            notifyHost: notifyHost
        )
    }

    private static func saveNormalizedCapture(
        _ normalized: NormalizedShareCapture,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication?,
        date: Date,
        notifyHost: Bool
    ) throws -> Item {
        let saved = try store.save(
            normalized.capture,
            reaction: reaction,
            method: .shareSheet,
            application: application,
            date: date
        )
        if notifyHost {
            announceStoreChange(reaction: reaction, in: store)
        }
        return saved
    }

    /// Synchronously saves every payload in `batch`, returning partial successes and failure counts
    /// while always cleaning up any staged temporary directory.
    @discardableResult
    public static func saveBatchSynchronously(
        _ batch: StagedShareBatch,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        date: Date = Date(),
        notifyHost: Bool = false
    ) -> BatchSaveOutcome {
        defer { batch.cleanup() }
        var savedItems: [Item] = []
        var failedCount = 0
        var firstError: (any Error)?

        for payload in batch.payloads {
            do {
                if let saved = try normalizeAndSaveSynchronously(
                    payload: payload,
                    reaction: reaction,
                    in: store,
                    application: application,
                    date: date,
                    notifyHost: false
                ) {
                    savedItems.append(saved)
                } else {
                    failedCount += 1
                    if firstError == nil {
                        firstError = CocoaError(.fileReadCorruptFile)
                    }
                }
            } catch {
                failedCount += 1
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if notifyHost && !savedItems.isEmpty {
            announceStoreChange(reaction: reaction, in: store)
        }
        return BatchSaveOutcome(savedItems: savedItems, failedCount: failedCount, firstError: firstError)
    }

    /// Asynchronously resolves shortlinks and saves every payload in `batch`, returning partial
    /// successes and exact failure counts while always cleaning up staged temporary files.
    @discardableResult
    public static func saveBatch(
        _ batch: StagedShareBatch,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        },
        date: Date = Date(),
        notifyHost: Bool = false
    ) async -> BatchSaveOutcome {
        defer { batch.cleanup() }
        var savedItems: [Item] = []
        var failedCount = 0
        var firstError: (any Error)?

        for payload in batch.payloads {
            do {
                if let saved = try await normalizeAndSave(
                    payload: payload,
                    reaction: reaction,
                    in: store,
                    application: application,
                    resolveShortlink: resolveShortlink,
                    date: date,
                    notifyHost: false
                ) {
                    savedItems.append(saved)
                } else {
                    failedCount += 1
                    if firstError == nil {
                        firstError = CocoaError(.fileReadCorruptFile)
                    }
                }
            } catch {
                failedCount += 1
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if notifyHost && !savedItems.isEmpty {
            announceStoreChange(reaction: reaction, in: store)
        }
        return BatchSaveOutcome(savedItems: savedItems, failedCount: failedCount, firstError: firstError)
    }

    /// Normalizes and saves every `SharePayload` in `batch`, throwing `firstError` after partial saves
    /// are persisted and announced.
    @discardableResult
    public static func normalizeAndSaveBatch(
        _ batch: StagedShareBatch,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        },
        date: Date = Date(),
        notifyHost: Bool = false
    ) async throws -> [Item] {
        let outcome = await saveBatch(
            batch,
            reaction: reaction,
            in: store,
            application: application,
            resolveShortlink: resolveShortlink,
            date: date,
            notifyHost: notifyHost
        )
        if let firstError = outcome.firstError {
            throw firstError
        }
        return outcome.savedItems
    }

    /// End-to-end Share Sheet ingestion: reads `[NSExtensionItem]`, stages local files securely,
    /// preserves per-item payloads, resolves retail shortlinks, and saves the result to `store`.
    @MainActor
    @discardableResult
    public static func ingest(
        extensionItems: [NSExtensionItem],
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        },
        date: Date = Date(),
        notifyHost: Bool = false,
        providerLoadTimeout: Duration = defaultProviderLoadTimeout
    ) async throws -> Item? {
        let batch = await stagedPayloads(from: extensionItems, providerLoadTimeout: providerLoadTimeout)
        let saved = try await normalizeAndSaveBatch(
            batch,
            reaction: reaction,
            in: store,
            application: application,
            resolveShortlink: resolveShortlink,
            date: date,
            notifyHost: notifyHost
        )
        return saved.first
    }

    private static func announceStoreChange(reaction: Reaction, in store: ItemStore) {
        let info = NativeMessagingHost.Announcement(
            reactionIdentifier: reaction.id,
            storePath: NativeMessagingHost.storePath(of: store.rootDirectory)
        ).userInfo
        DistributedNotificationCenter.default().postNotificationName(
            NativeMessagingHost.itemsDidChangeNotification,
            object: nil,
            userInfo: info,
            deliverImmediately: true
        )
    }

    // MARK: - Attachment Loading Helpers

    @MainActor
    private static func loadWithDeadline<Value: Sendable>(
        deadline: ContinuousClock.Instant,
        start: @MainActor (@escaping @Sendable (Value?) -> Void) -> Progress?
    ) async -> Value? {
        let remaining = deadline - .now
        guard remaining > .zero else { return nil }
        let state = ProviderLoadState<Value>()
        let timeoutTask = Task {
            try? await Task.sleep(for: remaining)
            state.cancel()
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard state.installContinuation(continuation) else { return }
                let progress = start { value in
                    state.complete(value)
                }
                state.setProgress(progress)
            }
        } onCancel: {
            timeoutTask.cancel()
            state.cancel()
        }
    }

    @MainActor
    private static func loadFileURL(from provider: NSItemProvider, deadline: ContinuousClock.Instant) async -> URL? {
        let typeIdentifier = UTType.fileURL.identifier
        guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { return nil }
        return await loadWithDeadline(deadline: deadline) { completion in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                completion(parseURLItem(item))
            }
            return nil
        }
    }

    @MainActor
    private static func loadWebURL(from provider: NSItemProvider, deadline: ContinuousClock.Instant) async -> URL? {
        let urlType = UTType.url.identifier
        guard provider.hasItemConformingToTypeIdentifier(urlType) else { return nil }
        let url: URL? = await loadWithDeadline(deadline: deadline) { completion in
            provider.loadItem(forTypeIdentifier: urlType, options: nil) { item, _ in
                completion(parseURLItem(item))
            }
            return nil
        }
        return url.flatMap(validatedWebURL)
    }

    @MainActor
    private static func loadImage(
        from provider: NSItemProvider,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> (representation: Representation?, timedOut: Bool) {
        let imageTypeOrder = CaptureClassifier.preferredImageTypes + [
            CaptureClassifier.leastPreferredImageType,
            UTType.image.identifier,
        ]
        for typeIdentifier in imageTypeOrder {
            guard ContinuousClock.now < deadline else { return (nil, true) }
            guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { continue }
            let hasRegisteredTypes = !provider.registeredTypeIdentifiers.isEmpty
            var outcome = if hasRegisteredTypes {
                await loadFileRepresentationData(
                    from: provider,
                    typeIdentifier: typeIdentifier,
                    maximumBytes: maximumBytes,
                    deadline: deadline
                )
            } else {
                await loadDataRepresentation(
                    from: provider,
                    typeIdentifier: typeIdentifier,
                    maximumBytes: maximumBytes,
                    deadline: deadline
                )
            }
            if hasRegisteredTypes, case .unavailable = outcome, ContinuousClock.now < deadline {
                outcome = await loadDataRepresentation(
                    from: provider,
                    typeIdentifier: typeIdentifier,
                    maximumBytes: maximumBytes,
                    deadline: deadline
                )
            }
            let rawData: Data?
            switch outcome {
            case .loaded(let data):
                rawData = data
            case .tooLarge:
                // Never retry via loadItem when a file/data representation already observed an oversized payload.
                return (nil, false)
            case .timedOut:
                return (nil, true)
            case .unavailable:
                guard ContinuousClock.now < deadline else { return (nil, true) }
                rawData = await loadImageFallbackData(
                    from: provider,
                    typeIdentifier: typeIdentifier,
                    maximumBytes: maximumBytes,
                    deadline: deadline
                )
            }
            if let rawData,
               let converted = convertedImageRepresentation(
                   data: rawData,
                   typeIdentifier: typeIdentifier,
                   maximumBytes: maximumBytes
               )
            {
                return (converted, false)
            }
        }
        return (nil, ContinuousClock.now >= deadline)
    }

    @MainActor
    private static func loadFileRepresentationData(
        from provider: NSItemProvider,
        typeIdentifier: String,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> ImageLoadResult {
        let loaded = await loadWithDeadline(deadline: deadline) { completion in
            let progress = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                if let error {
                    Self.logger.debug("Share attachment file representation failed: \(String(describing: error), privacy: .public)")
                }
                guard let url else {
                    completion(ImageLoadResult.unavailable)
                    return
                }
                do {
                    let data = try VerifiedPath.readRegularData(url, maximumBytes: maximumBytes)
                    completion(data.isEmpty ? ImageLoadResult.unavailable : ImageLoadResult.loaded(data))
                } catch let posix as POSIXError where posix.code == .EFBIG {
                    completion(ImageLoadResult.tooLarge)
                } catch {
                    completion(ImageLoadResult.unavailable)
                }
            }
            if let fileTotal = progress.fileTotalCount, Int64(fileTotal) > Int64(maximumBytes) {
                progress.cancel()
                completion(ImageLoadResult.tooLarge)
                return nil
            }
            return progress
        }
        guard let loaded else {
            return .timedOut
        }
        if case .unavailable = loaded, ContinuousClock.now >= deadline {
            return .timedOut
        }
        return loaded
    }

    @MainActor
    private static func loadDataRepresentation(
        from provider: NSItemProvider,
        typeIdentifier: String,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> ImageLoadResult {
        let loaded = await loadWithDeadline(deadline: deadline) { completion in
            let progress = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let error {
                    Self.logger.debug("Share attachment image load failed: \(String(describing: error), privacy: .public)")
                }
                guard let data, !data.isEmpty else {
                    completion(ImageLoadResult.unavailable)
                    return
                }
                if data.count > maximumBytes {
                    completion(ImageLoadResult.tooLarge)
                    return
                }
                completion(ImageLoadResult.loaded(data))
            }
            if let fileTotal = progress.fileTotalCount, Int64(fileTotal) > Int64(maximumBytes) {
                progress.cancel()
                completion(ImageLoadResult.tooLarge)
                return nil
            }
            return progress
        }
        guard let loaded else {
            return .timedOut
        }
        if case .unavailable = loaded, ContinuousClock.now >= deadline {
            return .timedOut
        }
        return loaded
    }

    @MainActor
    private static func loadImageFallbackData(
        from provider: NSItemProvider,
        typeIdentifier: String,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> Data? {
        await loadWithDeadline(deadline: deadline) { completion in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let raw = item as? Data, !raw.isEmpty, raw.count <= maximumBytes {
                    completion(raw)
                } else if let image = item as? NSImage,
                          let png = pngData(from: image, maximumBytes: maximumBytes)
                {
                    completion(png)
                } else {
                    completion(nil)
                }
            }
            return nil
        }
    }

    @MainActor
    private static func loadText(
        from provider: NSItemProvider,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> String? {
        let plainTextTypes = [UTType.plainText.identifier, CaptureClassifier.plainTextType]
        for typeIdentifier in plainTextTypes {
            guard ContinuousClock.now < deadline else { return nil }
            guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { continue }
            let rawText: String? = await loadWithDeadline(deadline: deadline) { completion in
                provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                    completion(parseTextItem(item, maximumBytes: maximumBytes))
                }
                return nil
            }
            if let text = boundedText(rawText, maximumBytes: maximumBytes) {
                return text
            }
        }
        return nil
    }

    // MARK: - Staging, Normalization & Validation Helpers

    private static func makeStagingDirectoryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "\(stagingDirectoryPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private static func stageLocalFile(
        _ sourceURL: URL,
        under stagingRoot: URL,
        index: Int,
        maximumBytes: Int
    ) -> (url: URL, byteCount: Int)? {
        guard maximumBytes > 0, sourceURL.isFileURL else { return nil }
        let slotDirectory = stagingRoot.appending(path: String(index), directoryHint: .isDirectory)
        let originalName = sourceURL.lastPathComponent.isEmpty ? "Item" : sourceURL.lastPathComponent
        return try? VerifiedPath.stageRegularFile(
            sourceURL,
            into: slotDirectory,
            fileName: originalName,
            maximumBytes: maximumBytes
        )
    }

    private static func lazilyExtractPasteboardImage(
        from item: NSPasteboardItem,
        maximumBytes: Int
    ) -> Representation? {
        let order = CaptureClassifier.preferredImageTypes + [CaptureClassifier.leastPreferredImageType]
        let availableTypes = Set(item.types.map(\.rawValue))
        for typeIdentifier in order where availableTypes.contains(typeIdentifier) {
            guard let data = item.data(forType: NSPasteboard.PasteboardType(typeIdentifier)),
                  !data.isEmpty,
                  data.count <= maximumBytes
            else { continue }
            if let representation = convertedImageRepresentation(
                data: data,
                typeIdentifier: typeIdentifier,
                maximumBytes: maximumBytes
            ) {
                return representation
            }
        }
        return nil
    }

    private nonisolated static func parseURLItem(_ item: (any NSSecureCoding)?) -> URL? {
        if let url = item as? URL {
            return url
        }
        if let data = item as? Data,
           data.count <= maximumTextBytes,
           let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        {
            return URL(string: raw)
        }
        if let raw = item as? String {
            return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private nonisolated static func parseTextItem(_ item: (any NSSecureCoding)?, maximumBytes: Int) -> String? {
        if let string = item as? String {
            return string
        }
        if let attributed = item as? NSAttributedString {
            return attributed.string
        }
        if let data = item as? Data,
           data.count <= maximumBytes
        {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    private static func validatedWebURL(_ url: URL?) -> URL? {
        guard let url,
              let normalized = WebURL(url)?.url,
              normalized.user() == nil,
              normalized.password() == nil
        else { return nil }
        return normalized
    }

    private nonisolated static func boundedText(_ raw: String?, maximumBytes: Int) -> String? {
        guard let raw, maximumBytes > 0 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.utf8.count <= maximumBytes {
            return trimmed
        }
        var prefix = trimmed
        while prefix.utf8.count > maximumBytes, !prefix.isEmpty {
            prefix.removeLast()
        }
        let result = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func combinedUniqueText(_ parts: [String], maximumBytes: Int) -> String? {
        var unique: [String] = []
        for part in parts where !part.isEmpty {
            if !unique.contains(part) {
                unique.append(part)
            }
        }
        guard !unique.isEmpty else { return nil }
        return boundedText(unique.joined(separator: "\n"), maximumBytes: maximumBytes)
    }

    private nonisolated static func fitsImagePixelLimits(width: Int, height: Int) -> Bool {
        guard width > 0,
              height > 0,
              width <= maximumImageDimension,
              height <= maximumImageDimension
        else { return false }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && pixelCount <= maximumImagePixelCount
    }

    private nonisolated static func withinImagePixelLimits(_ image: NSImage) -> Bool {
        let reps = image.representations
        if !reps.isEmpty {
            var sawMeasuredRep = false
            var cumulativePixels = 0
            for rep in reps where rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
                sawMeasuredRep = true
                guard fitsImagePixelLimits(width: rep.pixelsWide, height: rep.pixelsHigh) else {
                    return false
                }
                let (nextTotal, overflow) = cumulativePixels.addingReportingOverflow(rep.pixelsWide * rep.pixelsHigh)
                if overflow || nextTotal > maximumImagePixelCount {
                    return false
                }
                cumulativePixels = nextTotal
            }
            if sawMeasuredRep {
                return true
            }
        }
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0,
              image.size.width <= Double(maximumImageDimension),
              image.size.height <= Double(maximumImageDimension)
        else { return false }
        return fitsImagePixelLimits(
            width: Int(image.size.width.rounded(.up)),
            height: Int(image.size.height.rounded(.up))
        )
    }

    private nonisolated static func pngData(from image: NSImage, maximumBytes: Int) -> Data? {
        guard withinImagePixelLimits(image),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              fitsImagePixelLimits(width: cgImage.width, height: cgImage.height),
              let mutableData = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil)
        else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        let data = mutableData as Data
        return (!data.isEmpty && data.count <= maximumBytes) ? data : nil
    }

    private nonisolated static func withinImagePixelLimits(_ data: Data) -> Bool {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            return false
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0, frameCount <= maximumImageFrameCount else {
            return false
        }
        var cumulativePixels = 0
        for index in 0..<frameCount {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  fitsImagePixelLimits(width: width, height: height)
            else {
                return false
            }
            let (nextTotal, overflow) = cumulativePixels.addingReportingOverflow(width * height)
            if overflow || nextTotal > maximumImagePixelCount {
                return false
            }
            cumulativePixels = nextTotal
        }
        return true
    }

    private static func convertedImageRepresentation(
        data: Data,
        typeIdentifier: String,
        maximumBytes: Int
    ) -> Representation? {
        guard !data.isEmpty, data.count <= maximumBytes else { return nil }
        let resolvedType: String
        if let sniffed = ImageFormat.typeIdentifier(ofFileStartingWith: data) {
            resolvedType = sniffed
        } else if typeIdentifier != UTType.image.identifier, ImageFormat.isImage(typeIdentifier: typeIdentifier) {
            resolvedType = typeIdentifier
        } else {
            return nil
        }

        if resolvedType != "public.svg-image" && !withinImagePixelLimits(data) {
            return nil
        }

        if resolvedType == CaptureClassifier.leastPreferredImageType {
            guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]),
                  png.count <= maximumBytes
            else {
                return nil
            }
            return Representation(typeIdentifier: UTType.png.identifier, data: png)
        }
        return Representation(typeIdentifier: resolvedType, data: data)
    }
}
