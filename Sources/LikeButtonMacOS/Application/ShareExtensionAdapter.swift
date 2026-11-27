// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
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
    public static let maximumTextBytes = 1 << 20

    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "share-extension")

    /// Extracts a compound `SharePayload` from AppKit/UIKit `NSExtensionItem` attachments.
    @MainActor
    public static func payload(from items: [NSExtensionItem]) async -> SharePayload {
        var urls: [URL] = []
        var titleParts: [String] = []
        var textParts: [String] = []
        var image: Representation?
        var fileURL: URL?

        var processedAttachments = 0
        for item in items.prefix(maximumAttachmentsPerShare) {
            if let title = boundedText(item.attributedTitle?.string) {
                titleParts.append(title)
            }
            if let contentText = boundedText(item.attributedContentText?.string) {
                textParts.append(contentText)
            }
            for provider in item.attachments ?? [] {
                guard processedAttachments < maximumAttachmentsPerShare else { break }
                processedAttachments += 1

                if fileURL == nil, let loadedFile = await loadFileURL(from: provider) {
                    fileURL = loadedFile
                    continue
                }
                if let webURL = await loadWebURL(from: provider) {
                    if !urls.contains(webURL) {
                        urls.append(webURL)
                    }
                    continue
                }
                if image == nil, let loadedImage = await loadImage(from: provider) {
                    image = loadedImage
                    continue
                }
                if let loadedText = await loadText(from: provider) {
                    textParts.append(loadedText)
                }
            }
        }

        let joinedTitle = titleParts.first
        let combinedText = combinedUniqueText(textParts)
        return SharePayload(
            urls: urls,
            text: combinedText,
            title: joinedTitle,
            image: image,
            fileURL: fileURL
        )
    }

    /// Synchronously extracts a `SharePayload` from a macOS Services pasteboard.
    @MainActor
    public static func payload(fromServicePasteboard pasteboard: NSPasteboard) -> SharePayload? {
        let items = Array((pasteboard.pasteboardItems ?? []).prefix(maximumAttachmentsPerShare))
        guard !items.isEmpty else { return nil }

        var urls: [URL] = []
        var title: String?
        var textParts: [String] = []
        var image: Representation?
        var fileURL: URL?

        let representations = items.flatMap(PasteboardReader.representations(of:))

        for item in items {
            if fileURL == nil,
               let rawFile = item.string(forType: .fileURL)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedFile = URL(string: rawFile),
               let validatedFile = validatedLocalRegularFile(parsedFile)
            {
                fileURL = validatedFile
            }
            if let rawWeb = item.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedURL = validatedWebURL(URL(string: rawWeb)),
               !urls.contains(parsedURL)
            {
                urls.append(parsedURL)
            }
            if title == nil,
               let urlTitle = item.string(forType: NSPasteboard.PasteboardType(CaptureClassifier.urlNameType))
            {
                title = boundedText(urlTitle)
            }
            if let plain = item.string(forType: .string) ?? item.string(forType: NSPasteboard.PasteboardType(CaptureClassifier.plainTextType)),
               let bounded = boundedText(plain)
            {
                textParts.append(bounded)
            }
        }

        if image == nil {
            image = bestConvertedImage(in: representations)
        }

        let combinedText = combinedUniqueText(textParts)
        if urls.isEmpty, title == nil, combinedText == nil, image == nil, fileURL == nil {
            return nil
        }
        return SharePayload(
            urls: urls,
            text: combinedText,
            title: title,
            image: image,
            fileURL: fileURL
        )
    }

    /// Normalizes `payload` (resolving retail shortlinks safely when provided) and saves it to
    /// `store` with `Provenance.Method.shareSheet`, optionally notifying the main application.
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
        let saved = try store.save(
            normalized.capture,
            reaction: reaction,
            method: .shareSheet,
            application: application,
            date: date
        )
        if notifyHost {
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
        return saved
    }

    /// End-to-end Share Sheet ingestion: reads `[NSExtensionItem]`, resolves retail shortlinks,
    /// normalizes compound payloads, and saves the result to `store`.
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
        notifyHost: Bool = false
    ) async throws -> Item? {
        let extracted = await payload(from: extensionItems)
        return try await normalizeAndSave(
            payload: extracted,
            reaction: reaction,
            in: store,
            application: application,
            resolveShortlink: resolveShortlink,
            date: date,
            notifyHost: notifyHost
        )
    }

    // MARK: - Attachment Loading Helpers

    @MainActor
    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        let typeIdentifier = UTType.fileURL.identifier
        guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { return nil }
        let url: URL? = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let parsed = parseURLItem(item)
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: parsed)
                }
            }
        }
        return url.flatMap(validatedLocalRegularFile)
    }

    @MainActor
    private static func loadWebURL(from provider: NSItemProvider) async -> URL? {
        let urlType = UTType.url.identifier
        guard provider.hasItemConformingToTypeIdentifier(urlType),
              !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        else { return nil }
        let url: URL? = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            provider.loadItem(forTypeIdentifier: urlType, options: nil) { item, _ in
                let parsed = parseURLItem(item)
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: parsed)
                }
            }
        }
        return url.flatMap(validatedWebURL)
    }

    @MainActor
    private static func loadImage(from provider: NSItemProvider) async -> Representation? {
        let imageTypeOrder = CaptureClassifier.preferredImageTypes + [
            CaptureClassifier.leastPreferredImageType,
            UTType.image.identifier,
        ]
        for typeIdentifier in imageTypeOrder {
            guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { continue }
            var rawData = await loadDataRepresentation(from: provider, typeIdentifier: typeIdentifier)
            if rawData == nil {
                rawData = await loadImageFallbackData(from: provider, typeIdentifier: typeIdentifier)
            }
            if let rawData, let converted = convertedImageRepresentation(data: rawData, typeIdentifier: typeIdentifier) {
                return converted
            }
        }
        return nil
    }

    @MainActor
    private static func loadDataRepresentation(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            _ = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let error {
                    Self.logger.debug("Share attachment image load failed: \(String(describing: error), privacy: .public)")
                }
                let accepted: Data? = if let data, !data.isEmpty, data.count <= Self.maximumImageBytes {
                    data
                } else {
                    nil
                }
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: accepted)
                }
            }
        }
    }

    @MainActor
    private static func loadImageFallbackData(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let data: Data? = if let raw = item as? Data, !raw.isEmpty, raw.count <= Self.maximumImageBytes {
                    raw
                } else if let image = item as? NSImage,
                          let tiff = image.tiffRepresentation,
                          !tiff.isEmpty,
                          tiff.count <= Self.maximumImageBytes
                {
                    tiff
                } else {
                    nil
                }
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: data)
                }
            }
        }
    }

    @MainActor
    private static func loadText(from provider: NSItemProvider) async -> String? {
        let plainTextTypes = [UTType.plainText.identifier, CaptureClassifier.plainTextType]
        for typeIdentifier in plainTextTypes {
            guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else { continue }
            let text: String? = await withCheckedContinuation { continuation in
                let resumed = OSAllocatedUnfairLock(initialState: false)
                provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                    let parsed = parseTextItem(item)
                    let shouldResume = resumed.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: parsed)
                    }
                }
            }
            if let text = boundedText(text) {
                return text
            }
        }
        return nil
    }

    // MARK: - Normalization & Validation Helpers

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

    private nonisolated static func parseTextItem(_ item: (any NSSecureCoding)?) -> String? {
        if let string = item as? String {
            return string
        }
        if let attributed = item as? NSAttributedString {
            return attributed.string
        }
        if let data = item as? Data,
           data.count <= maximumTextBytes
        {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    private static func validatedLocalRegularFile(_ url: URL?) -> URL? {
        guard let url,
              (try? VerifiedPath.validate(url)) != nil
        else { return nil }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true,
              values?.isRegularFile == true
        else { return nil }
        let resolved = url.resolvingSymlinksInPath()
        guard (try? VerifiedPath.validate(resolved)) != nil else { return nil }
        return resolved
    }

    private static func validatedWebURL(_ url: URL?) -> URL? {
        guard let url,
              let normalized = WebURL(url)?.url,
              normalized.user() == nil,
              normalized.password() == nil
        else { return nil }
        return normalized
    }

    private static func boundedText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.utf8.count <= maximumTextBytes {
            return trimmed
        }
        var prefix = trimmed
        while prefix.utf8.count > maximumTextBytes, !prefix.isEmpty {
            prefix.removeLast()
        }
        let result = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func combinedUniqueText(_ parts: [String]) -> String? {
        var unique: [String] = []
        for part in parts where !part.isEmpty {
            if !unique.contains(part) {
                unique.append(part)
            }
        }
        guard !unique.isEmpty else { return nil }
        return boundedText(unique.joined(separator: "\n"))
    }

    private static func convertedImageRepresentation(data: Data, typeIdentifier: String) -> Representation? {
        guard !data.isEmpty, data.count <= maximumImageBytes else { return nil }
        let resolvedType: String
        if let sniffed = ImageFormat.typeIdentifier(ofFileStartingWith: data) {
            resolvedType = sniffed
        } else if typeIdentifier != UTType.image.identifier, ImageFormat.isImage(typeIdentifier: typeIdentifier) {
            resolvedType = typeIdentifier
        } else {
            return nil
        }
        if resolvedType == CaptureClassifier.leastPreferredImageType,
           let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        {
            return Representation(typeIdentifier: UTType.png.identifier, data: png)
        }
        return Representation(typeIdentifier: resolvedType, data: data)
    }

    private static func bestConvertedImage(in representations: [Representation]) -> Representation? {
        let order = CaptureClassifier.preferredImageTypes + [CaptureClassifier.leastPreferredImageType]
        for typeIdentifier in order {
            if let match = representations.first(where: { $0.typeIdentifier == typeIdentifier }),
               let converted = convertedImageRepresentation(data: match.data, typeIdentifier: match.typeIdentifier)
            {
                return converted
            }
        }
        return nil
    }
}
