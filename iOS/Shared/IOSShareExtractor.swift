// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonShare
import os
import UniformTypeIdentifiers

/// Reads what the iOS Share Sheet hands the Share extension, `NSExtensionItem` values and their
/// `NSItemProvider` attachments, into a batch to save, within `ShareLimits` and a deadline for
/// each attachment. Reading and saving are bounded the same way as Services on the Mac.
public enum IOSShareExtractor: Sendable {
    public static let defaultProviderLoadTimeout: Duration = .seconds(5)

    private enum LoadOutcome<Value: Sendable>: Sendable {
        case loaded(Value)
        case rejected(ShareExtractionFailure)
        case unavailable
    }

    private struct StagedFile: Sendable {
        let url: URL
        let byteCount: Int
    }

    /// The batch in `extensionItems`. Attachments past the attachment limit or the byte limit,
    /// unreadable files, and attachments that miss the deadline are left out and counted.
    public static func extract(
        from extensionItems: [NSExtensionItem],
        providerLoadTimeout: Duration = defaultProviderLoadTimeout,
        isolation: isolated (any Actor)? = #isolation
    ) async -> StagedShareBatch {
        let staging = ShareStaging()
        var staged = false
        var budget = ShareBudget()
        var payloads: [SharePayload] = []
        var attachmentCount = 0

        func boundedText(_ raw: String?) -> String? {
            let maximumBytes = min(ShareLimits.maximumTextBytes, budget.remainingBytes)
            guard let text = ShareContent.boundedText(raw, maximumBytes: maximumBytes) else { return nil }
            budget.consume(text.utf8.count)
            return text
        }

        for item in extensionItems {
            let title = boundedText(item.attributedTitle?.string)
            var texts = [boundedText(item.attributedContentText?.string)].compactMap { $0 }
            var urls: [URL] = []
            var images: [Representation] = []
            var stagedFiles: [URL] = []

            for provider in item.attachments ?? [] {
                guard attachmentCount < ShareLimits.maximumAttachments, budget.remainingBytes > 0 else {
                    budget.reject(.payloadTooLarge)
                    continue
                }
                attachmentCount += 1

                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                {
                    switch await loadImage(
                        from: provider,
                        maximumBytes: min(ShareLimits.maximumImageBytes, budget.remainingBytes),
                        timeout: providerLoadTimeout
                    ) {
                    case .loaded(let representation):
                        budget.consume(representation.data.count)
                        images.append(representation)
                    case .rejected(let failure):
                        budget.reject(failure)
                    case .unavailable:
                        break
                    }
                    continue
                }

                if let fileType = fileType(of: provider) {
                    switch await stageFile(
                        from: provider,
                        typeIdentifier: fileType.identifier,
                        into: staging,
                        maximumBytes: budget.remainingBytes,
                        timeout: providerLoadTimeout
                    ) {
                    case .loaded(let file):
                        staged = true
                        budget.consume(file.byteCount)
                        stagedFiles.append(file.url)
                    case .rejected(let failure):
                        budget.reject(failure)
                    case .unavailable:
                        budget.reject(.fileUnreadable)
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    switch await loadURL(from: provider, timeout: providerLoadTimeout) {
                    case .loaded(let url) where url.isFileURL:
                        switch staging.stage(url, maximumBytes: budget.remainingBytes) {
                        case .success(let file):
                            staged = true
                            budget.consume(file.byteCount)
                            stagedFiles.append(file.url)
                        case .failure(let failure):
                            budget.reject(failure)
                        }
                    case .loaded(let url):
                        guard let webAddress = ShareContent.webAddress(url), !urls.contains(webAddress) else { break }
                        let byteCount = webAddress.absoluteString.utf8.count
                        if byteCount <= budget.remainingBytes {
                            budget.consume(byteCount)
                            urls.append(webAddress)
                        } else {
                            budget.reject(.payloadTooLarge)
                        }
                    case .rejected(let failure):
                        budget.reject(failure)
                    case .unavailable:
                        break
                    }
                    continue
                }

                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    switch await loadText(
                        from: provider,
                        maximumBytes: min(ShareLimits.maximumTextBytes, budget.remainingBytes),
                        timeout: providerLoadTimeout
                    ) {
                    case .loaded(let raw):
                        if let text = boundedText(raw), !texts.contains(text) {
                            texts.append(text)
                        }
                    case .rejected(let failure):
                        budget.reject(failure)
                    case .unavailable:
                        break
                    }
                }
            }

            // The item's links, text and title go with its first file or image, or stand alone.
            let text = ShareContent.combinedText(texts)
            var context: (urls: [URL], text: String?, title: String?)? = (urls, text, title)
            for fileURL in stagedFiles {
                payloads.append(SharePayload(urls: context?.urls ?? [], text: context?.text, title: context?.title, fileURL: fileURL))
                context = nil
            }
            for image in images {
                payloads.append(SharePayload(urls: context?.urls ?? [], text: context?.text, title: context?.title, image: image))
                context = nil
            }
            if let context, !context.urls.isEmpty || context.text != nil {
                payloads.append(SharePayload(urls: context.urls, text: context.text, title: context.title))
            }
        }

        if !staged { staging.discard() }
        return StagedShareBatch(payloads: payloads, budget: budget, stagingDirectory: staged ? staging.directory : nil)
    }

    // MARK: - Provider Loading

    /// The type to stage the provider's file as: a movie or video, or any other item that is
    /// neither a link nor text.
    private static func fileType(of provider: NSItemProvider) -> UTType? {
        for type in [UTType.movie, .video] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            return type
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        {
            return nil
        }
        return provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) ? .item : nil
    }

    private static func loadImage(
        from provider: NSItemProvider,
        maximumBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<Representation> {
        let preferredType = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .image
        switch await loadDataRepresentation(
            from: provider,
            typeIdentifier: preferredType.identifier,
            maximumBytes: maximumBytes,
            timeout: timeout
        ) {
        case .loaded(let data):
            switch ShareContent.image(from: data, typeIdentifier: preferredType.identifier, maximumBytes: maximumBytes) {
            case .read(let representation):
                return .loaded(representation)
            case .tooLarge:
                return .rejected(.payloadTooLarge)
            case .unsupported:
                return .rejected(.fileUnreadable)
            }
        case .rejected(let failure):
            return .rejected(failure)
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
                let candidate: URL? = if let url = item as? URL {
                    url
                } else if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
                    URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let text = item as? String {
                    URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    nil
                }
                resume(candidate.map { .loaded($0) } ?? .unavailable)
            }
        }
    }

    private static func loadText(
        from provider: NSItemProvider,
        maximumBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<String> {
        await runWithTimeout(timeout) { resume in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let data = item as? Data, data.count > maximumBytes {
                    resume(.rejected(.payloadTooLarge))
                    return
                }
                let text: String? = if let string = item as? String {
                    string
                } else if let attributed = item as? NSAttributedString {
                    attributed.string
                } else if let data = item as? Data {
                    String(data: data, encoding: .utf8)
                } else {
                    nil
                }
                guard let text else {
                    resume(.unavailable)
                    return
                }
                resume(text.utf8.count <= maximumBytes ? .loaded(text) : .rejected(.payloadTooLarge))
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
                resume(data.count <= maximumBytes ? .loaded(data) : .rejected(.payloadTooLarge))
            }
        }
    }

    /// Stages the provider's file while it exists: the system removes it once the handler returns.
    private static func stageFile(
        from provider: NSItemProvider,
        typeIdentifier: String,
        into staging: ShareStaging,
        maximumBytes: Int,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation
    ) async -> LoadOutcome<StagedFile> {
        await runWithTimeout(timeout) { resume in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    resume(.unavailable)
                    return
                }
                switch staging.stage(url, maximumBytes: maximumBytes) {
                case .success(let file):
                    resume(.loaded(StagedFile(url: file.url, byteCount: file.byteCount)))
                case .failure(let failure):
                    resume(.rejected(failure))
                }
            }
        }
    }

    // MARK: - Deadline

    /// Resumes its waiter once, with whichever comes first: the provider's answer or the deadline.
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
            gate.finish(.rejected(.providerTimedOut))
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
