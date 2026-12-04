// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation
import ImageIO
import LikeButtonCore
import os
import SafeFetch
import UniformTypeIdentifiers

/// Bridges iOS Share Sheet (`NSExtensionItem` / `NSItemProvider`) payloads into
/// `SharePayloadNormalizer`, `SafeRedirectResolver`, and `ItemStore` with strict
/// attachment, image-dimension, timeout, and total-byte bounds.
public enum IOSShareExtractor: Sendable {
    public static let maximumAttachmentsPerShare = 16
    public static let maximumImageBytes = 64 << 20
    public static let maximumTotalShareBytes = 64 << 20
    public static let maximumTextBytes = 1 << 20
    public static let maximumImageDimension = 16_384
    public static let maximumImagePixelCount = 64_000_000
    public static let maximumImageFrameCount = 512
    public static let defaultProviderLoadTimeout: Duration = .seconds(5)

    private static let stagingDirectoryPrefix = "ulb-ios-share-"

    public enum ExtractionFailure: Error, LocalizedError, Sendable, Equatable {
        case fileUnreadable
        case payloadTooLarge
        case providerTimedOut

        public var errorDescription: String? {
            switch self {
            case .fileUnreadable:
                "An attachment could not be read."
            case .payloadTooLarge:
                "An attachment exceeded the share size or image limits."
            case .providerTimedOut:
                "A shared attachment timed out before loading."
            }
        }
    }

    public struct StagedShareBatch: Sendable, Equatable {
        public var payloads: [SharePayload]
        public let stagingDirectory: URL?
        public var rejectedCount: Int
        public var firstRejection: ExtractionFailure?

        public init(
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
                  candidate.lastPathComponent.hasPrefix(IOSShareExtractor.stagingDirectoryPrefix)
            else {
                return
            }
            try? FileManager.default.removeItem(at: candidate)
        }
    }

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

    private struct Budget {
        private(set) var remainingBytes: Int
        private(set) var rejectedCount = 0
        private(set) var firstRejection: ExtractionFailure?

        init(maximumBytes: Int) {
            remainingBytes = max(0, maximumBytes)
        }

        mutating func consume(_ byteCount: Int) {
            remainingBytes = max(0, remainingBytes - byteCount)
        }

        mutating func reject(_ failure: ExtractionFailure) {
            rejectedCount += 1
            if firstRejection == nil { firstRejection = failure }
        }
    }

    private final class UncheckedBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private enum LoadOutcome<Value: Sendable>: Sendable {
        case loaded(Value)
        case tooLarge
        case timedOut
        case unavailable
    }

    /// Extracts bounded `SharePayload` items from iOS `NSExtensionItem` values.
    public static func extract(
        from extensionItems: [NSExtensionItem],
        providerLoadTimeout: Duration = defaultProviderLoadTimeout,
        isolation: isolated (any Actor)? = #isolation
    ) async -> StagedShareBatch {
        let stagingDirectory = makeStagingDirectory()
        var budget = Budget(maximumBytes: maximumTotalShareBytes)
        var payloads: [SharePayload] = []
        var usedStaging = false

        for item in extensionItems {
            let itemTitle = normalizedText(item.attributedTitle?.string)
            let itemContentText = normalizedText(item.attributedContentText?.string)
            let providers = Array((item.attachments ?? []).prefix(maximumAttachmentsPerShare))

            var urls: [URL] = []
            var texts: [String] = []
            if let itemContentText {
                texts.append(itemContentText)
            }
            var images: [Representation] = []
            var stagedFiles: [URL] = []

            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                {
                    let outcome = await loadImage(
                        from: provider,
                        remainingBytes: min(budget.remainingBytes, maximumImageBytes),
                        timeout: providerLoadTimeout
                    )
                    switch outcome {
                    case .loaded(let representation):
                        budget.consume(representation.data.count)
                        images.append(representation)
                    case .tooLarge:
                        budget.reject(.payloadTooLarge)
                    case .timedOut:
                        budget.reject(.providerTimedOut)
                    case .unavailable:
                        break
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.video.identifier)
                {
                    let typeIdentifier = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                        ? UTType.movie.identifier
                        : UTType.video.identifier
                    let outcome = await stageFile(
                        from: provider,
                        typeIdentifier: typeIdentifier,
                        into: stagingDirectory,
                        remainingBytes: budget.remainingBytes,
                        timeout: providerLoadTimeout
                    )
                    switch outcome {
                    case .loaded(let staged):
                        usedStaging = true
                        budget.consume(staged.byteCount)
                        stagedFiles.append(staged.url)
                    case .tooLarge:
                        budget.reject(.payloadTooLarge)
                    case .timedOut:
                        budget.reject(.providerTimedOut)
                    case .unavailable:
                        budget.reject(.fileUnreadable)
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    let outcome = await loadURL(from: provider, timeout: providerLoadTimeout)
                    switch outcome {
                    case .loaded(let url):
                        if url.isFileURL {
                            switch stageLocalFile(url, into: stagingDirectory, remainingBytes: budget.remainingBytes) {
                            case .loaded(let staged):
                                usedStaging = true
                                budget.consume(staged.byteCount)
                                stagedFiles.append(staged.url)
                            case .tooLarge:
                                budget.reject(.payloadTooLarge)
                            case .timedOut:
                                budget.reject(.providerTimedOut)
                            case .unavailable:
                                budget.reject(.fileUnreadable)
                            }
                        } else if WebURL(url) != nil, !urls.contains(url) {
                            urls.append(url)
                        }
                    case .timedOut:
                        budget.reject(.providerTimedOut)
                    case .tooLarge, .unavailable:
                        break
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    let outcome = await loadText(
                        from: provider,
                        remainingBytes: min(budget.remainingBytes, maximumTextBytes),
                        timeout: providerLoadTimeout
                    )
                    switch outcome {
                    case .loaded(let text):
                        budget.consume(text.utf8.count)
                        if let cleaned = normalizedText(text), !texts.contains(cleaned) {
                            texts.append(cleaned)
                        }
                    case .tooLarge:
                        budget.reject(.payloadTooLarge)
                    case .timedOut:
                        budget.reject(.providerTimedOut)
                    case .unavailable:
                        break
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
                    let outcome = await stageFile(
                        from: provider,
                        typeIdentifier: UTType.item.identifier,
                        into: stagingDirectory,
                        remainingBytes: budget.remainingBytes,
                        timeout: providerLoadTimeout
                    )
                    switch outcome {
                    case .loaded(let staged):
                        usedStaging = true
                        budget.consume(staged.byteCount)
                        stagedFiles.append(staged.url)
                    case .tooLarge:
                        budget.reject(.payloadTooLarge)
                    case .timedOut:
                        budget.reject(.providerTimedOut)
                    case .unavailable:
                        budget.reject(.fileUnreadable)
                    }
                }
            }

            let combinedText = texts.isEmpty ? nil : texts.joined(separator: "\n")

            if !stagedFiles.isEmpty {
                for (index, fileURL) in stagedFiles.enumerated() {
                    payloads.append(SharePayload(
                        urls: index == 0 ? urls : [],
                        text: index == 0 ? combinedText : nil,
                        title: index == 0 ? itemTitle : nil,
                        fileURL: fileURL
                    ))
                }
            }

            if !images.isEmpty {
                for (index, image) in images.enumerated() {
                    payloads.append(SharePayload(
                        urls: index == 0 && stagedFiles.isEmpty ? urls : [],
                        text: index == 0 && stagedFiles.isEmpty ? combinedText : nil,
                        title: index == 0 && stagedFiles.isEmpty ? itemTitle : nil,
                        image: image
                    ))
                }
            }

            if stagedFiles.isEmpty && images.isEmpty && (!urls.isEmpty || combinedText != nil) {
                payloads.append(SharePayload(
                    urls: urls,
                    text: combinedText,
                    title: itemTitle
                ))
            }
        }

        if !usedStaging, let stagingDirectory {
            try? FileManager.default.removeItem(at: stagingDirectory)
        }

        return StagedShareBatch(
            payloads: payloads,
            stagingDirectory: usedStaging ? stagingDirectory : nil,
            rejectedCount: budget.rejectedCount,
            firstRejection: budget.firstRejection
        )
    }

    /// Normalizes a `SharePayload`, resolving retail shortlinks via `SafeRedirectResolver` when enabled.
    public static func normalize(
        _ payload: SharePayload,
        resolveShortlink: (@Sendable (URL) async -> URL?)? = { url in
            await SafeRedirectResolver().resolveRetailShortlink(url)
        }
    ) async -> NormalizedShareCapture? {
        await SharePayloadNormalizer.normalize(payload, resolveShortlink: resolveShortlink)
    }

    /// Normalizes and saves every payload in `batch` into `reaction` inside `store`, cleaning up
    /// any staged temporary files before returning.
    public static func save(
        _ batch: StagedShareBatch,
        to reaction: Reaction,
        in store: ItemStore,
        application: SourceApplication? = nil,
        resolveShortlink: (@Sendable (URL) async -> URL?)? = { url in
            await SafeRedirectResolver().resolveRetailShortlink(url)
        }
    ) async -> BatchSaveOutcome {
        defer { batch.cleanup() }
        var savedItems: [Item] = []
        var failedCount = batch.rejectedCount
        var firstError: (any Error)? = batch.firstRejection

        for payload in batch.payloads {
            guard let normalized = await normalize(payload, resolveShortlink: resolveShortlink) else {
                failedCount += 1
                continue
            }
            do {
                let item = try store.save(
                    normalized.capture,
                    reaction: reaction,
                    method: .shareSheet,
                    application: application
                )
                savedItems.append(item)
            } catch {
                failedCount += 1
                if firstError == nil { firstError = error }
            }
        }
        return BatchSaveOutcome(savedItems: savedItems, failedCount: failedCount, firstError: firstError)
    }

    /// Validates raw image bytes via ImageIO without decoding pixel buffers.
    public static func validatedImageRepresentation(
        from data: Data,
        preferredType: UTType? = nil,
        maximumBytes: Int = maximumImageBytes
    ) -> Representation? {
        guard !data.isEmpty, data.count <= maximumBytes else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return nil
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0, frameCount <= maximumImageFrameCount else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options as CFDictionary) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              width <= maximumImageDimension,
              height <= maximumImageDimension
        else {
            return nil
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixelCount <= maximumImagePixelCount else { return nil }

        let detectedIdentifier = (CGImageSourceGetType(source) as String?) ?? preferredType?.identifier ?? UTType.png.identifier
        return Representation(typeIdentifier: detectedIdentifier, data: data)
    }

    // MARK: - Provider Loading

    private static func loadImage(
        from provider: NSItemProvider,
        remainingBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<Representation> {
        guard remainingBytes > 0 else { return .tooLarge }
        let preferredType = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .image
        let rawResult = await loadDataRepresentation(
            from: provider,
            typeIdentifier: preferredType.identifier,
            maximumBytes: remainingBytes,
            timeout: timeout
        )
        switch rawResult {
        case .loaded(let data):
            guard data.count <= remainingBytes else { return .tooLarge }
            if let rep = validatedImageRepresentation(from: data, preferredType: preferredType, maximumBytes: remainingBytes) {
                return .loaded(rep)
            }
            return .tooLarge
        case .tooLarge:
            return .tooLarge
        case .timedOut:
            return .timedOut
        case .unavailable:
            return .unavailable
        }
    }

    private static func loadURL(
        from provider: NSItemProvider,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<URL> {
        await runWithTimeout(timeout) { resume in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    resume(.loaded(url))
                } else if let data = item as? Data,
                          let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: text)
                {
                    resume(.loaded(url))
                } else if let text = item as? String,
                          let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
                {
                    resume(.loaded(url))
                } else {
                    resume(.unavailable)
                }
            }
        }
    }

    private static func loadText(
        from provider: NSItemProvider,
        remainingBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<String> {
        guard remainingBytes > 0 else { return .tooLarge }
        return await runWithTimeout(timeout) { resume in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let string: String?
                if let text = item as? String {
                    string = text
                } else if let attributed = item as? NSAttributedString {
                    string = attributed.string
                } else if let data = item as? Data {
                    guard data.count <= remainingBytes else {
                        resume(.tooLarge)
                        return
                    }
                    string = String(data: data, encoding: .utf8)
                } else {
                    string = nil
                }
                guard let string else {
                    resume(.unavailable)
                    return
                }
                guard string.utf8.count <= remainingBytes else {
                    resume(.tooLarge)
                    return
                }
                resume(.loaded(string))
            }
        }
    }

    private static func loadDataRepresentation(
        from provider: NSItemProvider,
        typeIdentifier: String,
        maximumBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<Data> {
        await runWithTimeout(timeout) { resume in
            _ = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                guard let data else {
                    resume(.unavailable)
                    return
                }
                guard data.count <= maximumBytes else {
                    resume(.tooLarge)
                    return
                }
                resume(.loaded(data))
            }
        }
    }

    private struct StagedFile: Sendable {
        let url: URL
        let byteCount: Int
    }

    private static func stageFile(
        from provider: NSItemProvider,
        typeIdentifier: String,
        into stagingDirectory: URL?,
        remainingBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<StagedFile> {
        guard remainingBytes > 0 else { return .tooLarge }
        return await runWithTimeout(timeout) { resume in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    resume(.unavailable)
                    return
                }
                resume(stageLocalFile(url, into: stagingDirectory, remainingBytes: remainingBytes))
            }
        }
    }

    private static func stageLocalFile(
        _ sourceURL: URL,
        into stagingDirectory: URL?,
        remainingBytes: Int
    ) -> LoadOutcome<StagedFile> {
        guard remainingBytes > 0 else { return .tooLarge }
        guard let stagingDirectory, sourceURL.isFileURL else { return .unavailable }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        let standardizedSource = sourceURL.standardizedFileURL
        guard !standardizedSource.pathComponents.contains(".."),
              !standardizedSource.pathComponents.contains(".")
        else { return .unavailable }

        let sourceDescriptor = standardizedSource.withUnsafeFileSystemRepresentation { pathPtr -> Int32 in
            guard let pathPtr else { return -1 }
            return Darwin.open(pathPtr, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard sourceDescriptor >= 0 else { return .unavailable }
        defer { Darwin.close(sourceDescriptor) }

        var info = stat()
        guard fstat(sourceDescriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0
        else { return .unavailable }
        guard info.st_size <= Int64(remainingBytes) else { return .tooLarge }

        let rawName = standardizedSource.lastPathComponent
        let sanitizedName = rawName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let leafName = sanitizedName.isEmpty || sanitizedName == "." || sanitizedName == ".."
            ? "Attachment"
            : String(sanitizedName.prefix(160))
        let destinationURL = stagingDirectory.appending(path: "\(UUID().uuidString.prefix(8))-\(leafName)")
        let destinationDescriptor = destinationURL.withUnsafeFileSystemRepresentation { pathPtr -> Int32 in
            guard let pathPtr else { return -1 }
            return Darwin.open(pathPtr, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard destinationDescriptor >= 0 else { return .unavailable }

        var succeeded = false
        defer {
            Darwin.close(destinationDescriptor)
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var totalWritten = 0
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                while true {
                    let count = Darwin.read(sourceDescriptor, base, raw.count)
                    if count < 0 && errno == EINTR { continue }
                    return count
                }
            }
            if bytesRead == 0 { break }
            guard bytesRead > 0 else { return .unavailable }
            guard totalWritten + bytesRead <= remainingBytes else { return .tooLarge }

            var offset = 0
            while offset < bytesRead {
                let wrote = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress?.advanced(by: offset) else { return -1 }
                    while true {
                        let count = Darwin.write(destinationDescriptor, base, bytesRead - offset)
                        if count < 0 && errno == EINTR { continue }
                        return count
                    }
                }
                guard wrote > 0 else { return .unavailable }
                offset += wrote
            }
            totalWritten += bytesRead
        }
        succeeded = true
        return .loaded(StagedFile(url: destinationURL, byteCount: totalWritten))
    }

    private static func makeStagingDirectory() -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: stagingDirectoryPrefix + UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        } catch {
            return nil
        }
    }

    private static func normalizedText(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private final class ResumeGate<Value: Sendable>: @unchecked Sendable {
        private struct State {
            var continuation: CheckedContinuation<LoadOutcome<Value>, Never>?
            var outcome: LoadOutcome<Value>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func install(_ continuation: CheckedContinuation<LoadOutcome<Value>, Never>) {
            let immediateOutcome = state.withLock { current -> LoadOutcome<Value>? in
                if let outcome = current.outcome {
                    return outcome
                }
                current.continuation = continuation
                return nil
            }
            if let immediateOutcome {
                continuation.resume(returning: immediateOutcome)
            }
        }

        func finish(_ outcome: LoadOutcome<Value>) {
            let continuation = state.withLock { current -> CheckedContinuation<LoadOutcome<Value>, Never>? in
                guard current.outcome == nil else { return nil }
                current.outcome = outcome
                let stored = current.continuation
                current.continuation = nil
                return stored
            }
            continuation?.resume(returning: outcome)
        }
    }

    private static func runWithTimeout<Value: Sendable>(
        _ timeout: Duration,
        isolation: isolated (any Actor)? = #isolation,
        start: (@escaping @Sendable (LoadOutcome<Value>) -> Void) -> Void
    ) async -> LoadOutcome<Value> {
        let gate = ResumeGate<Value>()
        let timer = Task {
            try? await Task.sleep(for: timeout)
            gate.finish(.timedOut)
        }
        let result = await withCheckedContinuation { continuation in
            gate.install(continuation)
            start { outcome in
                gate.finish(outcome)
            }
        }
        timer.cancel()
        return result
    }
}
