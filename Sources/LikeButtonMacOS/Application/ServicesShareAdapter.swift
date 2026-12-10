// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import LikeButtonCore
import LikeButtonShare

/// Reads what macOS Services hands the application, the selection on a pasteboard, into a
/// batch to save: each item's file staged, its web address, title and text bounded, and an
/// image read only when the item has no file. Items past the attachment limit are left out
/// and counted.
enum ServicesShareAdapter {
    private enum PasteboardImage {
        case loaded(Representation)
        case tooLarge
        case unavailable
    }

    /// The batch on `pasteboard`, or nil when it holds nothing to save and nothing was left out.
    @MainActor
    static func stagedBatch(
        from pasteboard: NSPasteboard,
        maximumTotalBytes: Int = ShareLimits.maximumTotalBytes
    ) -> StagedShareBatch? {
        let allItems = pasteboard.pasteboardItems ?? []
        guard !allItems.isEmpty else { return nil }
        let items = Array(allItems.prefix(ShareLimits.maximumAttachments))

        let staging = ShareStaging()
        var staged = false
        var budget = ShareBudget(maximumBytes: maximumTotalBytes)
        var payloads: [SharePayload] = []

        for (itemOffset, item) in items.enumerated() {
            guard budget.remainingBytes > 0 else {
                for _ in itemOffset..<items.count {
                    budget.reject(.payloadTooLarge)
                }
                break
            }
            autoreleasepool {
                var urls: [URL] = []
                var title: String?
                var text: String?
                var fileURL: URL?
                var image: Representation?

                let rawFile = item.string(forType: .fileURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasFileURL = rawFile.map { !$0.isEmpty } ?? false
                if hasFileURL {
                    if let rawFile, let parsedFile = URL(string: rawFile) {
                        switch staging.stage(parsedFile, maximumBytes: budget.remainingBytes) {
                        case .success(let file):
                            staged = true
                            budget.consume(file.byteCount)
                            fileURL = file.url
                        case .failure(let failure):
                            budget.reject(failure)
                        }
                    } else {
                        budget.reject(.fileUnreadable)
                    }
                }

                if budget.remainingBytes > 0,
                   let rawWeb = item.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let parsedURL = ShareContent.webAddress(URL(string: rawWeb))
                {
                    let urlBytes = parsedURL.absoluteString.utf8.count
                    if urlBytes <= budget.remainingBytes {
                        budget.consume(urlBytes)
                        urls.append(parsedURL)
                    } else {
                        budget.reject(.payloadTooLarge)
                    }
                }

                if budget.remainingBytes > 0,
                   let urlTitle = item.string(forType: NSPasteboard.PasteboardType(CaptureClassifier.urlNameType)),
                   let boundedTitle = ShareContent.boundedText(
                       urlTitle,
                       maximumBytes: min(ShareLimits.maximumTextBytes, budget.remainingBytes)
                   )
                {
                    budget.consume(boundedTitle.utf8.count)
                    title = boundedTitle
                }

                if budget.remainingBytes > 0,
                   let plain = item.string(forType: .string)
                       ?? item.string(forType: NSPasteboard.PasteboardType(CaptureClassifier.plainTextType)),
                   let bounded = ShareContent.boundedText(plain, maximumBytes: min(ShareLimits.maximumTextBytes, budget.remainingBytes))
                {
                    budget.consume(bounded.utf8.count)
                    text = bounded
                }

                if !hasFileURL && budget.remainingBytes > 0 {
                    switch pasteboardImage(from: item, maximumBytes: min(ShareLimits.maximumImageBytes, budget.remainingBytes)) {
                    case .loaded(let extractedImage):
                        budget.consume(extractedImage.data.count)
                        image = extractedImage
                    case .tooLarge:
                        budget.reject(.payloadTooLarge)
                    case .unavailable:
                        break
                    }
                }

                if !urls.isEmpty || text != nil || image != nil || fileURL != nil {
                    payloads.append(SharePayload(urls: urls, text: text, title: title, image: image, fileURL: fileURL))
                }
            }
        }

        for _ in 0..<(allItems.count - items.count) {
            budget.reject(.payloadTooLarge)
        }
        if !staged { staging.discard() }
        if payloads.isEmpty && budget.rejectedCount == 0 { return nil }
        return StagedShareBatch(payloads: payloads, budget: budget, stagingDirectory: staged ? staging.directory : nil)
    }

    /// The item's image, read from the first image representation it has in compressed-first
    /// order. AppKit gives no size of a representation before reading it, so only that one
    /// is read, and refused when it is over `maximumBytes`.
    private static func pasteboardImage(from item: NSPasteboardItem, maximumBytes: Int) -> PasteboardImage {
        let order = CaptureClassifier.preferredImageTypes + [CaptureClassifier.leastPreferredImageType]
        let availableTypes = Set(item.types.map(\.rawValue))
        for typeIdentifier in order where availableTypes.contains(typeIdentifier) {
            let outcome: PasteboardImage? = autoreleasepool {
                guard let data = item.data(forType: NSPasteboard.PasteboardType(typeIdentifier)), !data.isEmpty else {
                    return nil
                }
                guard data.count <= maximumBytes else { return .tooLarge }
                switch ShareContent.image(from: data, typeIdentifier: typeIdentifier, maximumBytes: maximumBytes) {
                case .read(let representation):
                    return .loaded(representation)
                case .tooLarge:
                    return .tooLarge
                case .unsupported:
                    return nil
                }
            }
            if let outcome { return outcome }
        }
        return .unavailable
    }
}
