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

    /// Reason an attachment or file failed before payload normalization.
    public enum ExtractionFailure: Error, LocalizedError, Sendable, Equatable {
        case fileUnreadable
        case payloadTooLarge
        case providerTimedOut

        public var errorDescription: String? {
            switch self {
            case .fileUnreadable:
                "An attachment file could not be read."
            case .payloadTooLarge:
                "An attachment exceeded the share size or image limits."
            case .providerTimedOut:
                "A shared attachment timed out before loading."
            }
        }
    }

    /// Holds extracted `[SharePayload]` items along with any adapter-owned staging directory
    /// that must be removed after the batch finishes saving.
    public struct StagedShareBatch: Sendable, Equatable {
        public var payloads: [SharePayload]
        public let stagingDirectory: URL?
        public var rejectedCount: Int
        public var firstRejection: ExtractionFailure?

        init(
            payloads: [SharePayload],
            stagingDirectory: URL? = nil,
            rejectedCount: Int = 0,
            firstRejection: ExtractionFailure? = nil
        ) {
            self.payloads = payloads
            self.stagingDirectory = stagingDirectory
            self.rejectedCount = rejectedCount
            self.firstRejection = firstRejection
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

    private enum ImageOutcome: Sendable {
        case loaded(Representation)
        case tooLarge
        case timedOut
        case unavailable
    }

    private enum ProviderFetchResult<Value: Sendable>: Sendable {
        case loaded(Value)
        case timedOut
        case unavailable
    }

    private enum PasteboardImageResult: Sendable {
        case loaded(Representation)
        case tooLarge
        case unavailable
    }

    private final class ProviderLoadState<Value: Sendable>: @unchecked Sendable {
        private struct WeakProgressBox {
            weak var progress: Progress?
        }

        private struct State {
            var progress: Progress?
            var cancelledProgresses: [WeakProgressBox] = []
            var observations: [NSKeyValueObservation] = []
            var continuation: CheckedContinuation<Value?, Never>?
            var startFinished = false
            var hasPendingResult = false
            var pendingResult: Value?
            var finished = false
            var cancelled = false

            mutating func claimForCancellation(_ candidate: Progress?) -> Progress? {
                guard let candidate else { return nil }
                cancelledProgresses.removeAll { $0.progress == nil }
                if cancelledProgresses.contains(where: { $0.progress === candidate }) {
                    return nil
                }
                cancelledProgresses.append(WeakProgressBox(progress: candidate))
                return candidate
            }
        }

        private let deadline: ContinuousClock.Instant
        private let lock = OSAllocatedUnfairLock<State>(initialState: State())

        init(deadline: ContinuousClock.Instant) {
            self.deadline = deadline
        }

        var isInactive: Bool {
            lock.withLock { $0.cancelled || $0.finished }
        }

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

        func attachProgress(_ progress: Progress?, fileByteLimit: Int? = nil, exceedingValue: Value? = nil) {
            guard let progress else { return }
            if let fileByteLimit, let exceedingValue {
                let evaluate: @Sendable (Progress) -> Void = { [weak self] observed in
                    guard let self, !self.isInactive else { return }
                    if ShareExtensionAdapter.exceedsFileByteBudget(observed, maximumBytes: fileByteLimit) {
                        self.completeExceeding(exceedingValue, cancelling: observed)
                    }
                }
                if ShareExtensionAdapter.exceedsFileByteBudget(progress, maximumBytes: fileByteLimit) {
                    completeExceeding(exceedingValue, cancelling: progress)
                    return
                }
                let totalObs = progress.observe(\.totalUnitCount, options: [.new]) { observed, _ in evaluate(observed) }
                let completedObs = progress.observe(\.completedUnitCount, options: [.new]) { observed, _ in evaluate(observed) }
                let kindObs = progress.observe(\.kind, options: [.new]) { observed, _ in evaluate(observed) }
                let observations = [totalObs, completedObs, kindObs]
                let (cancelImmediately, toInvalidate) = lock.withLock { state -> (Progress?, [NSKeyValueObservation]) in
                    if state.cancelled {
                        return (state.claimForCancellation(progress), observations)
                    }
                    if state.finished {
                        return (nil, observations)
                    }
                    state.progress = progress
                    state.observations.append(contentsOf: observations)
                    return (nil, [])
                }
                toInvalidate.forEach { $0.invalidate() }
                cancelImmediately?.cancel()
                if !isInactive && ShareExtensionAdapter.exceedsFileByteBudget(progress, maximumBytes: fileByteLimit) {
                    completeExceeding(exceedingValue, cancelling: progress)
                }
                return
            }

            let cancelImmediately = lock.withLock { state -> Progress? in
                if state.cancelled {
                    return state.claimForCancellation(progress)
                }
                if state.finished {
                    return nil
                }
                state.progress = progress
                return nil
            }
            cancelImmediately?.cancel()
        }

        func finishStart() {
            if ContinuousClock.now >= deadline {
                cancel()
                return
            }
            let (observations, continuation, bufferedValue) = lock.withLock {
                state -> ([NSKeyValueObservation], CheckedContinuation<Value?, Never>?, Value?) in
                state.startFinished = true
                guard !state.finished, !state.cancelled, state.hasPendingResult else {
                    return ([], nil, nil)
                }
                state.hasPendingResult = false
                let resolved = state.pendingResult
                state.pendingResult = nil
                state.finished = true
                state.progress = nil
                let activeObservations = state.observations
                state.observations.removeAll()
                let existing = state.continuation
                state.continuation = nil
                return (activeObservations, existing, resolved)
            }
            observations.forEach { $0.invalidate() }
            continuation?.resume(returning: bufferedValue)
        }

        func complete(_ value: Value?) {
            if ContinuousClock.now >= deadline {
                cancel()
                return
            }
            let (observations, continuation) = lock.withLock { state -> ([NSKeyValueObservation], CheckedContinuation<Value?, Never>?) in
                guard !state.finished, !state.cancelled else {
                    let activeObservations = state.observations
                    state.observations.removeAll()
                    return (activeObservations, nil)
                }
                if !state.startFinished {
                    state.hasPendingResult = true
                    state.pendingResult = value
                    return ([], nil)
                }
                state.finished = true
                state.progress = nil
                let activeObservations = state.observations
                state.observations.removeAll()
                let existing = state.continuation
                state.continuation = nil
                return (activeObservations, existing)
            }
            observations.forEach { $0.invalidate() }
            continuation?.resume(returning: value)
        }

        func completeExceeding(_ value: Value, cancelling progress: Progress) {
            if ContinuousClock.now >= deadline {
                cancel(alsoCancelling: progress)
                return
            }
            // Claim terminal outcome and single cancellation ownership before cancelling progress
            // so early, synchronous, or concurrent callbacks cannot overwrite outcomes or double-cancel.
            let (claimedProgress, observations, continuation) = lock.withLock {
                state -> (Progress?, [NSKeyValueObservation], CheckedContinuation<Value?, Never>?) in
                state.hasPendingResult = false
                state.pendingResult = nil
                let activeObservations = state.observations
                state.observations.removeAll()
                if state.cancelled {
                    return (state.claimForCancellation(progress), activeObservations, nil)
                }
                if state.finished {
                    return (nil, activeObservations, nil)
                }
                state.finished = true
                state.progress = nil
                let existing = state.continuation
                state.continuation = nil
                return (state.claimForCancellation(progress), activeObservations, existing)
            }
            observations.forEach { $0.invalidate() }
            continuation?.resume(returning: value)
            claimedProgress?.cancel()
        }

        func cancel(alsoCancelling extraProgress: Progress? = nil) {
            let (toCancel, observations, continuation) = lock.withLock {
                state -> ([Progress], [NSKeyValueObservation], CheckedContinuation<Value?, Never>?) in
                state.cancelled = true
                state.hasPendingResult = false
                state.pendingResult = nil
                let activeProgress = state.progress
                state.progress = nil
                var progresses: [Progress] = []
                if let claimedActive = state.claimForCancellation(activeProgress) {
                    progresses.append(claimedActive)
                }
                if let claimedExtra = state.claimForCancellation(extraProgress) {
                    progresses.append(claimedExtra)
                }
                let activeObservations = state.observations
                state.observations.removeAll()
                guard !state.finished else { return (progresses, activeObservations, nil) }
                state.finished = true
                let activeContinuation = state.continuation
                state.continuation = nil
                return (progresses, activeObservations, activeContinuation)
            }
            observations.forEach { $0.invalidate() }
            toCancel.forEach { $0.cancel() }
            continuation?.resume(returning: nil)
        }
    }

    private nonisolated static func exceedsFileByteBudget(_ progress: Progress, maximumBytes: Int) -> Bool {
        guard progress.kind == .file else { return false }
        let limit = Int64(max(0, maximumBytes))
        return progress.totalUnitCount > limit || progress.completedUnitCount > limit
    }

    /// Extracts staged per-item `[SharePayload]` values from `NSExtensionItem` attachments,
    /// enforcing cumulative share byte limits, a single deadline per provider, and symlink-safe
    /// file staging (preserving Darwin metadata).
    @MainActor
    public static func stagedPayloads(
        from items: [NSExtensionItem],
        providerLoadTimeout: Duration = defaultProviderLoadTimeout
    ) async -> StagedShareBatch {
        await stagedPayloads(
            from: items,
            providerLoadTimeout: providerLoadTimeout,
            maximumTotalBytes: maximumTotalShareBytes
        )
    }

    @MainActor
    package static func stagedPayloads(
        from items: [NSExtensionItem],
        providerLoadTimeout: Duration = defaultProviderLoadTimeout,
        maximumTotalBytes: Int
    ) async -> StagedShareBatch {
        let stagingRoot = makeStagingDirectoryURL()
        var createdStagingDir = false
        defer {
            if !createdStagingDir {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
        }
        var remainingBytes = max(0, maximumTotalBytes)
        var processedAttachments = 0
        var stagedIndex = 0
        var payloads: [SharePayload] = []
        var rejectedCount = 0
        var firstRejection: ExtractionFailure?
        func noteFailure(_ failure: ExtractionFailure) {
            rejectedCount += 1
            if firstRejection == nil {
                firstRejection = failure
            }
        }

        let boundedItems = Array(items.prefix(maximumAttachmentsPerShare))
        for (itemOffset, item) in boundedItems.enumerated() {
            guard remainingBytes > 0 else {
                for skippedItem in boundedItems[itemOffset...] {
                    let attachmentCount = skippedItem.attachments?.count ?? 0
                    if attachmentCount > 0 {
                        let budgetLeft = max(0, maximumAttachmentsPerShare - processedAttachments)
                        let counted = min(attachmentCount, budgetLeft)
                        processedAttachments += counted
                        for _ in 0..<counted {
                            noteFailure(.payloadTooLarge)
                        }
                        if counted == 0 && hasInlineItemText(skippedItem) {
                            noteFailure(.payloadTooLarge)
                        }
                    } else if hasInlineItemText(skippedItem) {
                        noteFailure(.payloadTooLarge)
                    }
                }
                break
            }
            var itemURLs: [URL] = []
            var payloadIndexByURL: [URL: Int] = [:]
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

            let attachments = item.attachments ?? []
            for (providerOffset, provider) in attachments.enumerated() {
                guard processedAttachments < maximumAttachmentsPerShare else { break }
                guard remainingBytes > 0 else {
                    for _ in providerOffset..<attachments.count {
                        guard processedAttachments < maximumAttachmentsPerShare else { break }
                        processedAttachments += 1
                        noteFailure(.payloadTooLarge)
                    }
                    break
                }
                processedAttachments += 1
                let providerDeadline = ContinuousClock.now + providerLoadTimeout

                var providerFileURL: URL?
                var fileURLFailed = false
                var providerTimedOut = false
                if ContinuousClock.now < providerDeadline, remainingBytes > 0 {
                    switch await loadFileURL(from: provider, deadline: providerDeadline) {
                    case .loaded(let sourceFileURL):
                        switch stageLocalFile(
                            sourceFileURL,
                            under: stagingRoot,
                            index: stagedIndex,
                            maximumBytes: min(maximumImageBytes, remainingBytes)
                        ) {
                        case .success(let staged):
                            createdStagingDir = true
                            stagedIndex += 1
                            remainingBytes = max(0, remainingBytes - staged.byteCount)
                            providerFileURL = staged.url
                        case .failure(let error):
                            fileURLFailed = true
                            if let posix = error as? POSIXError, posix.code == .EFBIG {
                                noteFailure(.payloadTooLarge)
                            } else {
                                noteFailure(.fileUnreadable)
                            }
                        }
                    case .timedOut:
                        providerTimedOut = true
                        noteFailure(.providerTimedOut)
                    case .unavailable:
                        break
                    }
                }

                // Multi-representation providers often publish both a web URL and an image or text;
                // inspect every representation on the provider under the shared deadline.
                var providerWebURL: URL?
                var duplicateURL: URL?
                var duplicateTargetIndex: Int?
                if !providerTimedOut, !fileURLFailed, ContinuousClock.now < providerDeadline, remainingBytes > 0 {
                    switch await loadWebURL(from: provider, deadline: providerDeadline) {
                    case .loaded(let webURL):
                        if let existingIndex = payloadIndexByURL[webURL] {
                            duplicateURL = webURL
                            duplicateTargetIndex = existingIndex
                        } else {
                            let urlBytes = webURL.absoluteString.utf8.count
                            if urlBytes <= remainingBytes {
                                remainingBytes -= urlBytes
                                providerWebURL = webURL
                            } else {
                                noteFailure(.payloadTooLarge)
                            }
                        }
                    case .timedOut:
                        providerTimedOut = true
                        noteFailure(.providerTimedOut)
                    case .unavailable:
                        break
                    }
                }

                var providerImage: Representation?
                if !providerTimedOut, !fileURLFailed, ContinuousClock.now < providerDeadline, remainingBytes > 0 {
                    switch await loadImage(
                        from: provider,
                        maximumBytes: min(maximumImageBytes, remainingBytes),
                        deadline: providerDeadline
                    ) {
                    case .loaded(let loadedImage):
                        let byteCount = loadedImage.data.count
                        if byteCount <= remainingBytes {
                            remainingBytes -= byteCount
                            providerImage = loadedImage
                        } else {
                            noteFailure(.payloadTooLarge)
                        }
                    case .tooLarge:
                        noteFailure(.payloadTooLarge)
                    case .timedOut:
                        providerTimedOut = true
                        noteFailure(.providerTimedOut)
                    case .unavailable:
                        break
                    }
                }

                var providerText: String?
                if !providerTimedOut, !fileURLFailed, ContinuousClock.now < providerDeadline, remainingBytes > 0 {
                    switch await loadText(
                        from: provider,
                        maximumBytes: min(maximumTextBytes, remainingBytes),
                        deadline: providerDeadline
                    ) {
                    case .loaded(let loadedText):
                        let textBytes = loadedText.utf8.count
                        if textBytes <= remainingBytes {
                            remainingBytes -= textBytes
                            providerText = loadedText
                        } else if let trimmed = boundedText(loadedText, maximumBytes: remainingBytes) {
                            remainingBytes -= trimmed.utf8.count
                            providerText = trimmed
                        } else {
                            noteFailure(.payloadTooLarge)
                        }
                    case .timedOut:
                        providerTimedOut = true
                        noteFailure(.providerTimedOut)
                    case .unavailable:
                        break
                    }
                }

                if let duplicateTargetIndex, let duplicateURL {
                    guard providerFileURL != nil || providerImage != nil || providerText != nil else {
                        continue
                    }
                    if duplicateTargetIndex == 0 {
                        let canMergeIntoPrimary = (providerFileURL == nil || itemFileURL == nil)
                            && (providerImage == nil || itemImage == nil)
                        if !canMergeIntoPrimary {
                            let urlBytes = duplicateURL.absoluteString.utf8.count
                            guard urlBytes <= remainingBytes else {
                                noteFailure(.payloadTooLarge)
                                continue
                            }
                            remainingBytes -= urlBytes
                            extraPayloads.append(SharePayload(
                                urls: [duplicateURL],
                                text: providerText,
                                title: nil,
                                image: providerImage,
                                fileURL: providerFileURL
                            ))
                            continue
                        }
                    } else {
                        let extraIdx = duplicateTargetIndex - 1
                        let target = extraPayloads[extraIdx]
                        let canMergeIntoExtra = (providerFileURL == nil || target.fileURL == nil)
                            && (providerImage == nil || target.image == nil)
                        if canMergeIntoExtra {
                            var nextText = target.text
                            if let providerText, target.text != providerText {
                                if let existing = target.text {
                                    if remainingBytes >= 1 {
                                        remainingBytes -= 1
                                        nextText = combinedUniqueText([existing, providerText], maximumBytes: maximumTextBytes)
                                    } else if let trimmed = boundedText(providerText, maximumBytes: max(0, providerText.utf8.count - 1)) {
                                        nextText = combinedUniqueText([existing, trimmed], maximumBytes: maximumTextBytes)
                                    }
                                } else {
                                    nextText = providerText
                                }
                            }
                            extraPayloads[extraIdx] = SharePayload(
                                urls: target.urls,
                                text: nextText,
                                title: target.title,
                                image: target.image ?? providerImage,
                                fileURL: target.fileURL ?? providerFileURL,
                                product: target.product
                            )
                        } else {
                            let urlBytes = duplicateURL.absoluteString.utf8.count
                            guard urlBytes <= remainingBytes else {
                                noteFailure(.payloadTooLarge)
                                continue
                            }
                            remainingBytes -= urlBytes
                            extraPayloads.append(SharePayload(
                                urls: [duplicateURL],
                                text: providerText,
                                title: nil,
                                image: providerImage,
                                fileURL: providerFileURL
                            ))
                        }
                        continue
                    }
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
                    payloadIndexByURL[providerWebURL] = extraPayloads.count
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
                    payloadIndexByURL[providerWebURL] = 0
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
            stagingDirectory: createdStagingDir ? stagingRoot : nil,
            rejectedCount: rejectedCount,
            firstRejection: firstRejection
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
        stagedPayloads(fromServicePasteboard: pasteboard, maximumTotalBytes: maximumTotalShareBytes)
    }

    @MainActor
    package static func stagedPayloads(
        fromServicePasteboard pasteboard: NSPasteboard,
        maximumTotalBytes: Int
    ) -> StagedShareBatch? {
        let items = Array((pasteboard.pasteboardItems ?? []).prefix(maximumAttachmentsPerShare))
        guard !items.isEmpty else { return nil }

        let stagingRoot = makeStagingDirectoryURL()
        var createdStagingDir = false
        defer {
            if !createdStagingDir {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
        }
        var remainingBytes = max(0, maximumTotalBytes)
        var stagedIndex = 0
        var payloads: [SharePayload] = []
        var rejectedCount = 0
        var firstRejection: ExtractionFailure?
        func noteFailure(_ failure: ExtractionFailure) {
            rejectedCount += 1
            if firstRejection == nil {
                firstRejection = failure
            }
        }

        for (itemOffset, item) in items.enumerated() {
            guard remainingBytes > 0 else {
                for _ in itemOffset..<items.count {
                    noteFailure(.payloadTooLarge)
                }
                break
            }
            autoreleasepool {
                var urls: [URL] = []
                var title: String?
                var textParts: [String] = []
                var fileURL: URL?
                var image: Representation?

                let rawFile = item.string(forType: .fileURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasFileURL = rawFile.map { !$0.isEmpty } ?? false
                if hasFileURL {
                    if let rawFile, let parsedFile = URL(string: rawFile) {
                        switch stageLocalFile(
                            parsedFile,
                            under: stagingRoot,
                            index: stagedIndex,
                            maximumBytes: min(maximumImageBytes, remainingBytes)
                        ) {
                        case .success(let staged):
                            createdStagingDir = true
                            stagedIndex += 1
                            remainingBytes = max(0, remainingBytes - staged.byteCount)
                            fileURL = staged.url
                        case .failure(let error):
                            if let posix = error as? POSIXError, posix.code == .EFBIG {
                                noteFailure(.payloadTooLarge)
                            } else {
                                noteFailure(.fileUnreadable)
                            }
                        }
                    } else {
                        noteFailure(.fileUnreadable)
                    }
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
                    } else {
                        noteFailure(.payloadTooLarge)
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

                if !hasFileURL && fileURL == nil && remainingBytes > 0 {
                    switch lazilyExtractPasteboardImage(
                        from: item,
                        maximumBytes: min(maximumImageBytes, remainingBytes)
                    ) {
                    case .loaded(let extractedImage):
                        remainingBytes = max(0, remainingBytes - extractedImage.data.count)
                        image = extractedImage
                    case .tooLarge:
                        noteFailure(.payloadTooLarge)
                    case .unavailable:
                        break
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
        }

        if payloads.isEmpty {
            if createdStagingDir {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
            guard rejectedCount > 0 else {
                return nil
            }
            return StagedShareBatch(
                payloads: [],
                stagingDirectory: nil,
                rejectedCount: rejectedCount,
                firstRejection: firstRejection
            )
        }

        return StagedShareBatch(
            payloads: payloads,
            stagingDirectory: createdStagingDir ? stagingRoot : nil,
            rejectedCount: rejectedCount,
            firstRejection: firstRejection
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

    /// Whether normalizing and saving `payload` requires asynchronous shortlink redirect
    /// resolution or Discord attachment media rescue.
    public static func requiresAsyncResolution(for payload: SharePayload) -> Bool {
        SharePayloadNormalizer.hasRetailShortlink(in: payload)
            || SharePayloadNormalizer.hasDiscordAttachmentLink(in: payload)
    }

    /// Synchronously normalizes and saves a non-shortlink, non-Discord-attachment `SharePayload` under `.shareSheet`.
    public static func normalizeAndSaveSynchronously(
        payload: SharePayload,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        date: Date = Date(),
        notifyHost: Bool = false
    ) throws -> Item? {
        guard var normalized = SharePayloadNormalizer.normalize(payload) else {
            return nil
        }
        if DiscordMediaPreparation.needsAsyncRescue(normalized.capture) {
            throw DiscordMediaPreparationError.downloadFailed
        }
        normalized.capture = DiscordMediaPreparation.sanitizingProvenance(of: normalized.capture)
        return try saveNormalizedCapture(
            normalized,
            reaction: reaction,
            in: store,
            application: application,
            date: date,
            notifyHost: notifyHost
        )
    }

    /// Normalizes a `SharePayload` (resolving retail shortlinks and rescuing expiring Discord
    /// attachment links via `SafeFetch` when needed) and saves it to `store` under `.shareSheet`.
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
        try await normalizeAndSave(
            payload: payload,
            reaction: reaction,
            in: store,
            application: application,
            resolveShortlink: resolveShortlink,
            downloader: .live,
            date: date,
            notifyHost: notifyHost
        )
    }

    @discardableResult
    static func normalizeAndSave(
        payload: SharePayload,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        },
        downloader: MediaDownloader,
        date: Date = Date(),
        notifyHost: Bool = false
    ) async throws -> Item? {
        guard var normalized = await SharePayloadNormalizer.normalize(payload, resolveShortlink: resolveShortlink) else {
            return nil
        }
        let prepared = try await DiscordMediaPreparation.prepare(normalized.capture, downloader: downloader)
        defer { prepared.cleanup() }
        normalized.capture = prepared.capture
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
        var failedCount = batch.rejectedCount
        var firstError: (any Error)? = batch.firstRejection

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

    /// Asynchronously resolves shortlinks and Discord attachments and saves every payload in `batch`,
    /// returning partial successes and exact failure counts while always cleaning up staged files.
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
        await saveBatch(
            batch,
            reaction: reaction,
            in: store,
            application: application,
            resolveShortlink: resolveShortlink,
            downloader: .live,
            date: date,
            notifyHost: notifyHost
        )
    }

    @discardableResult
    static func saveBatch(
        _ batch: StagedShareBatch,
        reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: @escaping @Sendable (URL) async -> URL? = {
            await SafeRedirectResolver().resolveRetailShortlink($0)
        },
        downloader: MediaDownloader,
        date: Date = Date(),
        notifyHost: Bool = false
    ) async -> BatchSaveOutcome {
        defer { batch.cleanup() }
        var savedItems: [Item] = []
        var failedCount = batch.rejectedCount
        var firstError: (any Error)? = batch.firstRejection

        for payload in batch.payloads {
            do {
                if let saved = try await normalizeAndSave(
                    payload: payload,
                    reaction: reaction,
                    in: store,
                    application: application,
                    resolveShortlink: resolveShortlink,
                    downloader: downloader,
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

    @MainActor
    private static func hasInlineItemText(_ item: NSExtensionItem) -> Bool {
        let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let content = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !title.isEmpty || !content.isEmpty
    }

    // MARK: - Attachment Loading Helpers

    @MainActor
    private static func loadWithDeadline<Value: Sendable>(
        deadline: ContinuousClock.Instant,
        start: @MainActor (
            _ completion: @escaping @Sendable (Value?) -> Void,
            _ isInactive: @escaping @Sendable () -> Bool,
            _ attachProgress: @escaping @Sendable (Progress?, Int?, Value?) -> Void
        ) -> Void
    ) async -> Value? {
        let remaining = deadline - .now
        guard remaining > .zero else { return nil }
        let state = ProviderLoadState<Value>(deadline: deadline)
        let timeoutTask = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            state.cancel()
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard state.installContinuation(continuation) else { return }
                let complete: @Sendable (Value?) -> Void = { value in
                    state.complete(value)
                }
                let isInactive: @Sendable () -> Bool = {
                    state.isInactive
                }
                let attach: @Sendable (Progress?, Int?, Value?) -> Void = { progress, limit, exceedingValue in
                    state.attachProgress(progress, fileByteLimit: limit, exceedingValue: exceedingValue)
                }
                start(complete, isInactive, attach)
                state.finishStart()
            }
        } onCancel: {
            timeoutTask.cancel()
            state.cancel()
        }
    }

    @MainActor
    private static func loadFileURL(
        from provider: NSItemProvider,
        deadline: ContinuousClock.Instant
    ) async -> ProviderFetchResult<URL> {
        let typeIdentifier = UTType.fileURL.identifier
        guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { return .unavailable }
        let outcome: ProviderFetchResult<URL>? = await loadWithDeadline(deadline: deadline) { completion, isInactive, _ in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                guard !isInactive() else { return }
                if let url = parseURLItem(item) {
                    completion(.loaded(url))
                } else {
                    completion(.unavailable)
                }
            }
        }
        return outcome ?? .timedOut
    }

    @MainActor
    private static func loadWebURL(
        from provider: NSItemProvider,
        deadline: ContinuousClock.Instant
    ) async -> ProviderFetchResult<URL> {
        let urlType = UTType.url.identifier
        guard provider.hasItemConformingToTypeIdentifier(urlType) else { return .unavailable }
        let outcome: ProviderFetchResult<URL>? = await loadWithDeadline(deadline: deadline) { completion, isInactive, _ in
            provider.loadItem(forTypeIdentifier: urlType, options: nil) { item, _ in
                guard !isInactive() else { return }
                if let url = validatedWebURL(parseURLItem(item)) {
                    completion(.loaded(url))
                } else {
                    completion(.unavailable)
                }
            }
        }
        return outcome ?? .timedOut
    }

    @MainActor
    private static func loadImage(
        from provider: NSItemProvider,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> ImageOutcome {
        let imageTypeOrder = CaptureClassifier.preferredImageTypes + [
            CaptureClassifier.leastPreferredImageType,
            UTType.image.identifier,
        ]
        for typeIdentifier in imageTypeOrder {
            guard ContinuousClock.now < deadline else { return .timedOut }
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
            let rawData: Data
            switch outcome {
            case .loaded(let data):
                rawData = data
            case .tooLarge:
                // Never retry via loadItem when a file/data representation already observed an oversized payload.
                return .tooLarge
            case .timedOut:
                return .timedOut
            case .unavailable:
                guard ContinuousClock.now < deadline else { return .timedOut }
                let fallback = await loadImageFallbackData(
                    from: provider,
                    typeIdentifier: typeIdentifier,
                    maximumBytes: maximumBytes,
                    deadline: deadline
                )
                switch fallback {
                case .loaded(let data):
                    rawData = data
                case .tooLarge:
                    return .tooLarge
                case .timedOut:
                    return .timedOut
                case .unavailable:
                    continue
                }
            }
            switch convertedImageRepresentation(
                data: rawData,
                typeIdentifier: typeIdentifier,
                maximumBytes: maximumBytes
            ) {
            case .converted(let converted):
                return .loaded(converted)
            case .tooLarge:
                return .tooLarge
            case .unsupported:
                continue
            }
        }
        return ContinuousClock.now >= deadline ? .timedOut : .unavailable
    }

    @MainActor
    private static func loadFileRepresentationData(
        from provider: NSItemProvider,
        typeIdentifier: String,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> ImageLoadResult {
        let loaded = await loadWithDeadline(deadline: deadline) { completion, isInactive, attachProgress in
            let progress = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard !isInactive() else { return }
                if let error {
                    let nsError = error as NSError
                    Self.logger.debug(
                        "Share attachment file representation failed: domain=\(nsError.domain, privacy: .private) code=\(nsError.code, privacy: .public)"
                    )
                }
                guard let url else {
                    completion(ImageLoadResult.unavailable)
                    return
                }
                do {
                    let data = try VerifiedPath.readRegularData(
                        url,
                        maximumBytes: maximumBytes,
                        shouldCancel: isInactive
                    )
                    completion(data.isEmpty ? ImageLoadResult.unavailable : ImageLoadResult.loaded(data))
                } catch is CancellationError {
                    return
                } catch let posix as POSIXError where posix.code == .EFBIG {
                    completion(ImageLoadResult.tooLarge)
                } catch {
                    completion(ImageLoadResult.unavailable)
                }
            }
            attachProgress(progress, maximumBytes, ImageLoadResult.tooLarge)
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
        let loaded = await loadWithDeadline(deadline: deadline) { completion, isInactive, attachProgress in
            let progress = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                guard !isInactive() else { return }
                if let error {
                    let nsError = error as NSError
                    Self.logger.debug(
                        "Share attachment image load failed: domain=\(nsError.domain, privacy: .private) code=\(nsError.code, privacy: .public)"
                    )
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
            attachProgress(progress, maximumBytes, ImageLoadResult.tooLarge)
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
    ) async -> ImageLoadResult {
        let loaded: ImageLoadResult? = await loadWithDeadline(deadline: deadline) { completion, isInactive, _ in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                guard !isInactive() else { return }
                if let raw = item as? Data, !raw.isEmpty {
                    completion(raw.count <= maximumBytes ? .loaded(raw) : .tooLarge)
                } else if let fileURL = item as? URL, fileURL.isFileURL {
                    do {
                        let data = try VerifiedPath.readRegularData(
                            fileURL,
                            maximumBytes: maximumBytes,
                            shouldCancel: isInactive
                        )
                        completion(data.isEmpty ? .unavailable : .loaded(data))
                    } catch is CancellationError {
                        return
                    } catch let posix as POSIXError where posix.code == .EFBIG {
                        completion(.tooLarge)
                    } catch {
                        completion(.unavailable)
                    }
                } else if let image = item as? NSImage {
                    switch pngData(from: image, maximumBytes: maximumBytes) {
                    case .encoded(let png):
                        completion(.loaded(png))
                    case .tooLarge:
                        completion(.tooLarge)
                    case .failed:
                        completion(.unavailable)
                    }
                } else {
                    completion(.unavailable)
                }
            }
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
    private static func loadText(
        from provider: NSItemProvider,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant
    ) async -> ProviderFetchResult<String> {
        let plainTextTypes = [UTType.plainText.identifier, CaptureClassifier.plainTextType]
        for typeIdentifier in plainTextTypes {
            guard ContinuousClock.now < deadline else { return .timedOut }
            guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { continue }
            let outcome: ProviderFetchResult<String>? = await loadWithDeadline(deadline: deadline) { completion, isInactive, _ in
                provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                    guard !isInactive() else { return }
                    if let text = boundedText(parseTextItem(item, maximumBytes: maximumBytes), maximumBytes: maximumBytes) {
                        completion(.loaded(text))
                    } else {
                        completion(.unavailable)
                    }
                }
            }
            guard let outcome else {
                return .timedOut
            }
            if case .loaded = outcome {
                return outcome
            }
        }
        return .unavailable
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
    ) -> Result<(url: URL, byteCount: Int), any Error> {
        guard sourceURL.isFileURL else {
            return .failure(POSIXError(.EINVAL))
        }
        guard maximumBytes > 0 else {
            return .failure(POSIXError(.EFBIG))
        }
        let slotDirectory = stagingRoot.appending(path: String(index), directoryHint: .isDirectory)
        let originalName = sourceURL.lastPathComponent.isEmpty ? "Item" : sourceURL.lastPathComponent
        return Result {
            try VerifiedPath.stageRegularFile(
                sourceURL,
                into: slotDirectory,
                fileName: originalName,
                maximumBytes: maximumBytes
            )
        }
    }

    private static func lazilyExtractPasteboardImage(
        from item: NSPasteboardItem,
        maximumBytes: Int
    ) -> PasteboardImageResult {
        let order = CaptureClassifier.preferredImageTypes + [CaptureClassifier.leastPreferredImageType]
        let availableTypes = Set(item.types.map(\.rawValue))
        // AppKit's NSPasteboardItem exposes no pre-read flavor byte-size query, so inspect only
        // the first available representation in compressed-first order and abort if oversized.
        for typeIdentifier in order where availableTypes.contains(typeIdentifier) {
            let outcome: PasteboardImageResult? = autoreleasepool {
                guard let data = item.data(forType: NSPasteboard.PasteboardType(typeIdentifier)),
                      !data.isEmpty
                else { return nil }
                guard data.count <= maximumBytes else {
                    return .tooLarge
                }
                switch convertedImageRepresentation(
                    data: data,
                    typeIdentifier: typeIdentifier,
                    maximumBytes: maximumBytes
                ) {
                case .converted(let representation):
                    return .loaded(representation)
                case .tooLarge:
                    return .tooLarge
                case .unsupported:
                    return nil
                }
            }
            if let outcome {
                return outcome
            }
        }
        return .unavailable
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

    private nonisolated static func maximumRasterBytes(for maximumBytes: Int) -> Int {
        guard maximumBytes > 0 else { return 0 }
        let (scaled, overflow) = maximumBytes.multipliedReportingOverflow(by: 4)
        return overflow ? maximumImageBytes : min(maximumImageBytes, scaled)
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

    private nonisolated static func fitsRasterBudget(width: Int, height: Int, maximumBytes: Int) -> Bool {
        guard fitsImagePixelLimits(width: width, height: height) else {
            return false
        }
        let (pixelCount, pOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pOverflow else { return false }
        let (rgbaBytes, bOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        return !bOverflow && rgbaBytes <= maximumRasterBytes(for: maximumBytes)
    }

    private enum PNGEncodeResult: Sendable {
        case encoded(Data)
        case tooLarge
        case failed
    }

    private enum ImageConversionResult: Sendable {
        case converted(Representation)
        case tooLarge
        case unsupported
    }

    private enum PixelLimitCheck: Sendable {
        case withinLimits
        case tooLarge
        case invalid
    }

    private final class BoundedPNGSink {
        let maximumBytes: Int
        var data = Data()
        var exceededLimit = false

        init(maximumBytes: Int) {
            self.maximumBytes = maximumBytes
        }
    }

    private nonisolated static func encodePNG(_ cgImage: CGImage, maximumBytes: Int) -> PNGEncodeResult {
        guard cgImage.width > 0, cgImage.height > 0 else {
            return .failed
        }
        guard maximumBytes > 0,
              fitsRasterBudget(width: cgImage.width, height: cgImage.height, maximumBytes: maximumBytes)
        else {
            return .tooLarge
        }
        let (rowTotal, overflow) = cgImage.bytesPerRow.multipliedReportingOverflow(by: cgImage.height)
        guard !overflow, rowTotal <= maximumRasterBytes(for: maximumBytes) else {
            return .tooLarge
        }
        let sink = BoundedPNGSink(maximumBytes: maximumBytes)
        return withExtendedLifetime(sink) {
            var callbacks = CGDataConsumerCallbacks(
                putBytes: { info, buffer, count in
                    guard let info else { return 0 }
                    let sink = Unmanaged<BoundedPNGSink>.fromOpaque(info).takeUnretainedValue()
                    let (nextCount, addOverflow) = sink.data.count.addingReportingOverflow(count)
                    guard !addOverflow, nextCount <= sink.maximumBytes else {
                        sink.exceededLimit = true
                        sink.data.removeAll(keepingCapacity: false)
                        return 0
                    }
                    if count > 0 {
                        sink.data.append(buffer.assumingMemoryBound(to: UInt8.self), count: count)
                    }
                    return count
                },
                releaseConsumer: nil
            )
            let info = Unmanaged.passUnretained(sink).toOpaque()
            guard let consumer = CGDataConsumer(info: info, cbks: &callbacks),
                  let destination = CGImageDestinationCreateWithDataConsumer(
                      consumer,
                      UTType.png.identifier as CFString,
                      1,
                      nil
                  )
            else {
                return .failed
            }
            CGImageDestinationAddImage(destination, cgImage, nil)
            let finalized = CGImageDestinationFinalize(destination)
            if sink.exceededLimit {
                return .tooLarge
            }
            guard finalized, !sink.data.isEmpty else {
                return .failed
            }
            return .encoded(sink.data)
        }
    }

    private nonisolated static func checkImagePixelLimits(_ image: NSImage, maximumBytes: Int) -> PixelLimitCheck {
        let rasterLimit = maximumRasterBytes(for: maximumBytes)
        let reps = image.representations
        if !reps.isEmpty {
            var sawMeasuredRep = false
            var cumulativePixels = 0
            var cumulativeBytes = 0
            for rep in reps where rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
                sawMeasuredRep = true
                guard fitsImagePixelLimits(width: rep.pixelsWide, height: rep.pixelsHigh) else {
                    return .tooLarge
                }
                let pixels = rep.pixelsWide * rep.pixelsHigh
                let (nextTotal, overflow) = cumulativePixels.addingReportingOverflow(pixels)
                let (rgbaBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
                let (nextBytes, rOverflow) = cumulativeBytes.addingReportingOverflow(rgbaBytes)
                if overflow || bOverflow || rOverflow || nextTotal > maximumImagePixelCount || nextBytes > rasterLimit {
                    return .tooLarge
                }
                cumulativePixels = nextTotal
                cumulativeBytes = nextBytes
            }
            if sawMeasuredRep {
                return .withinLimits
            }
        }
        guard image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0
        else {
            return .invalid
        }
        guard image.size.width <= Double(maximumImageDimension),
              image.size.height <= Double(maximumImageDimension),
              fitsRasterBudget(
                  width: Int(image.size.width.rounded(.up)),
                  height: Int(image.size.height.rounded(.up)),
                  maximumBytes: maximumBytes
              )
        else {
            return .tooLarge
        }
        return .withinLimits
    }

    private nonisolated static func pngData(from image: NSImage, maximumBytes: Int) -> PNGEncodeResult {
        switch checkImagePixelLimits(image, maximumBytes: maximumBytes) {
        case .withinLimits:
            break
        case .tooLarge:
            return .tooLarge
        case .invalid:
            return .failed
        }
        guard maximumBytes > 0 else {
            return .tooLarge
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .failed
        }
        return encodePNG(cgImage, maximumBytes: maximumBytes)
    }

    private nonisolated static func checkImagePixelLimits(_ data: Data) -> PixelLimitCheck {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            return .invalid
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else {
            return .invalid
        }
        guard frameCount <= maximumImageFrameCount else {
            return .tooLarge
        }
        var cumulativePixels = 0
        for index in 0..<frameCount {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0
            else {
                return .invalid
            }
            guard fitsImagePixelLimits(width: width, height: height) else {
                return .tooLarge
            }
            let (nextTotal, overflow) = cumulativePixels.addingReportingOverflow(width * height)
            if overflow || nextTotal > maximumImagePixelCount {
                return .tooLarge
            }
            cumulativePixels = nextTotal
        }
        return .withinLimits
    }

    private static func convertedImageRepresentation(
        data: Data,
        typeIdentifier: String,
        maximumBytes: Int
    ) -> ImageConversionResult {
        guard !data.isEmpty else { return .unsupported }
        let resolvedType: String
        if let sniffed = ImageFormat.typeIdentifier(ofFileStartingWith: data) {
            resolvedType = sniffed
        } else if typeIdentifier != UTType.image.identifier, ImageFormat.isImage(typeIdentifier: typeIdentifier) {
            resolvedType = typeIdentifier
        } else {
            return .unsupported
        }
        guard maximumBytes > 0, data.count <= maximumBytes else { return .tooLarge }

        if resolvedType != "public.svg-image" {
            switch checkImagePixelLimits(data) {
            case .withinLimits:
                break
            case .tooLarge:
                return .tooLarge
            case .invalid:
                return .unsupported
            }
        }

        if resolvedType == CaptureClassifier.leastPreferredImageType {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0
            else {
                return .unsupported
            }
            guard fitsRasterBudget(width: width, height: height, maximumBytes: maximumBytes) else {
                return .tooLarge
            }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options) else {
                return .unsupported
            }
            switch encodePNG(cgImage, maximumBytes: maximumBytes) {
            case .encoded(let png):
                return .converted(Representation(typeIdentifier: UTType.png.identifier, data: png))
            case .tooLarge:
                return .tooLarge
            case .failed:
                return .unsupported
            }
        }
        return .converted(Representation(typeIdentifier: resolvedType, data: data))
    }
}
