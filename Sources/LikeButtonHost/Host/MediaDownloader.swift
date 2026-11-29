// SPDX-License-Identifier: MIT

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import LikeButtonCore
import SafeFetch

/// What a fetch produced.
package enum DownloadedMedia: Sendable, Equatable {
    case image(Data, typeIdentifier: String)
    /// A video file alone in a temporary directory, which whoever receives it removes.
    case video(file: URL)
}

/// Typed outcome of a `MediaDownloader` attempt so callers can distinguish HTTP `403`/`404`
/// fallback conditions from `429` rate limits, expired signed URLs, size limits, and format errors.
package enum MediaDownloadResult: Sendable, Equatable {
    case downloaded(DownloadedMedia)
    case httpError(Int)
    case expired
    case sizeExceeded
    case invalidFormat
    case transportError

    package var media: DownloadedMedia? {
        guard case .downloaded(let media) = self else { return nil }
        return media
    }
}

/// Fetches an image or video the browser extension named by address.
package struct MediaDownloader: Sendable {
    package static let maximumImageSize = 50 * 1024 * 1024
    package static let maximumSVGSize = 5 * 1024 * 1024
    package static let maximumDiscordEmojiSize = 5 * 1024 * 1024
    package static let maximumVideoSize = 250 * 1024 * 1024
    package static let allowLoopbackEnvironmentKey = "LIKE_BUTTON_ALLOW_LOOPBACK_DOWNLOADS"

    /// Typed download operation returning `MediaDownloadResult`.
    package var download: @Sendable (BrowserMediaDownload) async -> MediaDownloadResult

    /// The fetched content, or `nil` when the address does not yield an image or video
    /// of acceptable size in time.
    package func fetch(_ request: BrowserMediaDownload) async -> DownloadedMedia? {
        await download(request).media
    }

    package init(download: @escaping @Sendable (BrowserMediaDownload) async -> MediaDownloadResult) {
        self.download = download
    }

    package init(fetch: @escaping @Sendable (BrowserMediaDownload) async -> DownloadedMedia?) {
        self.download = { request in
            if let media = await fetch(request) {
                return .downloaded(media)
            }
            return .transportError
        }
    }

    /// The whole fetch must end well inside the half minute a browser keeps an idle
    /// extension worker alive. The browser kills this process outright when the worker
    /// goes, so a fetch still running then would store nothing and say nothing.
    package static let totalTimeout: TimeInterval = 20

    /// Extended timeout for detached app- or CLI-owned background media upgrades that
    /// run outside the browser's native-messaging lifecycle.
    package static let backgroundTimeout: TimeInterval = 120

    static func maximumSize(of media: BrowserMedia) -> Int {
        switch media {
        case .image: maximumImageSize
        case .video: maximumVideoSize
        }
    }

    package static let live = MediaDownloader(download: { request in
        await downloadResultLive(
            request,
            allowLoopback: ProcessInfo.processInfo.environment[allowLoopbackEnvironmentKey] == "1",
            timeout: totalTimeout
        )
    })

    package static let background = MediaDownloader(download: { request in
        await downloadResultLive(
            request,
            allowLoopback: ProcessInfo.processInfo.environment[allowLoopbackEnvironmentKey] == "1",
            timeout: backgroundTimeout
        )
    })

    static func downloadLive(
        _ download: BrowserMediaDownload,
        allowLoopback: Bool,
        timeout: TimeInterval = totalTimeout
    ) async -> DownloadedMedia? {
        await downloadResultLive(
            download,
            allowLoopback: allowLoopback,
            timeout: timeout,
            resolveAddresses: SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
            executeHop: nil
        ).media
    }

    package static func downloadLive(
        _ download: BrowserMediaDownload,
        allowLoopback: Bool,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        timeout: TimeInterval = totalTimeout,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil
    ) async -> DownloadedMedia? {
        await downloadResultLive(
            download,
            allowLoopback: allowLoopback,
            temporaryDirectory: temporaryDirectory,
            timeout: timeout,
            resolveAddresses: resolveAddresses,
            executeHop: executeHop
        ).media
    }

    package static func downloadResultLive(
        _ download: BrowserMediaDownload,
        allowLoopback: Bool,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        timeout: TimeInterval = totalTimeout,
        now: @escaping @Sendable () -> Date = Date.init,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil
    ) async -> MediaDownloadResult {
        if let attachment = DiscordAddress.attachment(from: download.url) {
            if attachment.isExpired(at: now()) {
                return .expired
            }
            let candidates = attachment.fetchCandidates
            for (index, candidateURL) in candidates.enumerated() {
                let candidateDownload = BrowserMediaDownload(
                    media: download.media,
                    url: candidateURL,
                    title: download.title,
                    pageURL: download.pageURL,
                    pageTitle: download.pageTitle,
                    externalReaction: download.externalReaction,
                    product: download.product
                )
                let outcome = await downloadSingleURL(
                    candidateDownload,
                    allowLoopback: allowLoopback,
                    temporaryDirectory: temporaryDirectory,
                    timeout: timeout,
                    resolveAddresses: resolveAddresses,
                    executeHop: executeHop
                )
                switch outcome {
                case .downloaded:
                    return outcome
                case .httpError(let status) where (status == 403 || status == 404) && index + 1 < candidates.count:
                    continue
                default:
                    return outcome
                }
            }
            return .transportError
        }

        return await downloadSingleURL(
            download,
            allowLoopback: allowLoopback,
            temporaryDirectory: temporaryDirectory,
            timeout: timeout,
            resolveAddresses: resolveAddresses,
            executeHop: executeHop
        )
    }

    /// Fetches a validated Discord custom emoji (`?size=128`) under a strict 5 MiB streaming byte cap.
    package static func downloadDiscordEmoji(
        _ emoji: DiscordCustomEmoji,
        allowLoopback: Bool = false,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        timeout: TimeInterval = totalTimeout,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil
    ) async -> MediaDownloadResult {
        let request = BrowserMediaDownload(
            media: .image,
            url: emoji.fetchURL,
            title: nil,
            pageURL: nil,
            pageTitle: nil,
            externalReaction: nil,
            product: nil
        )
        return await downloadSingleURL(
            request,
            allowLoopback: allowLoopback,
            temporaryDirectory: temporaryDirectory,
            timeout: timeout,
            maximumBytesOverride: maximumDiscordEmojiSize,
            resolveAddresses: resolveAddresses,
            executeHop: executeHop
        )
    }

    private static func downloadSingleURL(
        _ download: BrowserMediaDownload,
        allowLoopback: Bool,
        temporaryDirectory: URL,
        timeout: TimeInterval,
        maximumBytesOverride: Int? = nil,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses,
        executeHop: SafeHTTPTransport.HopExecutor?
    ) async -> MediaDownloadResult {
        guard isAllowedAddress(
            download.url,
            externalReaction: download.externalReaction,
            media: download.media,
            allowLoopback: allowLoopback
        ) else {
            return .transportError
        }

        let directory = temporaryDirectory
            .appending(path: "LikeButtonDownload-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil else {
            return .transportError
        }
        var keepsDirectory = false
        defer { if !keepsDirectory { try? FileManager.default.removeItem(at: directory) } }

        let maximumSize = maximumBytesOverride ?? maximumSize(of: download.media)
        let file = directory.appending(path: "download")
        let sink = FileDownloadSink(destination: file, maximumSize: Int64(maximumSize))

        let policy = SafeHTTPFetchPolicy(
            allowLoopback: allowLoopback,
            requireHTTPSForNonLoopback: false,
            externalReaction: download.externalReaction,
            media: download.media,
            maximumBytes: Int64(maximumSize),
            maximumRedirects: 5,
            timeout: timeout,
            acceptEncodingIdentity: true,
            initialReferer: download.referrer,
            redirectReferer: { nextURL in ReferrerPolicy.referrer(for: nextURL, from: download.pageURL) },
            allowedMIMETypes: nil,
            bodylessSuccessStatuses: []
        )

        let result: SafeHTTPFetchResult
        do {
            result = try await SafeHTTPTransport.run(
                url: download.url,
                policy: policy,
                onBodyChunk: { chunk in try sink.append(chunk) },
                resolveAddresses: resolveAddresses,
                executeHop: executeHop
            )
            try sink.close()
        } catch let error as SafeFetchError {
            try? sink.close()
            switch error {
            case .unexpectedStatusCode(let status):
                return .httpError(status)
            case .responseTooLarge:
                return .sizeExceeded
            default:
                return .transportError
            }
        } catch {
            try? sink.close()
            return .transportError
        }

        guard result.receivedBody,
              (200..<300).contains(result.head.statusCode)
        else { return .httpError(result.head.statusCode) }

        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0
        else { return .invalidFormat }
        guard size <= maximumSize else { return .sizeExceeded }

        let mimeType = result.head.contentTypeComponents.mimeType
        guard !isXMLType(mimeType) else { return .invalidFormat }
        switch download.media {
        case .image:
            guard let data = try? Data(contentsOf: file),
                  let typeIdentifier = imageType(of: data, mimeType: mimeType)
            else { return .invalidFormat }
            return .downloaded(.image(data, typeIdentifier: typeIdentifier))
        case .video:
            guard let handle = try? FileHandle(forReadingFrom: file) else { return .transportError }
            let start = (try? handle.read(upToCount: 64)) ?? Data()
            try? handle.close()
            // The stored name comes from the bytes, never from the address.
            guard !containsXMLMarkup(start), let fileExtension = videoFileExtension(ofFileStartingWith: start) else { return .invalidFormat }
            let video = directory.appending(path: "video.\(fileExtension)")
            guard (try? FileManager.default.moveItem(at: file, to: video)) != nil else { return .transportError }
            keepsDirectory = true
            return .downloaded(.video(file: video))
        }
    }

    /// Whether `url` is safe to fetch: external reactions enforce HTTPS + their CDN
    /// allowlist; general fetches require http/https and block private/link-local
    /// networks (and loopback unless `allowLoopback` is enabled for tests).
    static func isAllowedAddress(
        _ url: URL, externalReaction: ExternalReaction? = nil, media: BrowserMedia = .image, allowLoopback: Bool = false
    ) -> Bool {
        SafeAddressValidator.isAllowedAddress(
            url,
            externalReaction: externalReaction,
            media: media,
            allowLoopback: allowLoopback
        )
    }

    /// The image format of the bytes, judged from the signature they start with. A
    /// server's declared type is trusted only for SVG, which has no signature to check.
    static func imageType(of data: Data, mimeType: String?) -> String? {
        if isXMLType(mimeType) {
            guard mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "image/svg+xml",
                  isSVG(data) else { return nil }
            return "public.svg-image"
        }
        guard let identifier = ImageFormat.typeIdentifier(ofFileStartingWith: data),
              !containsXMLMarkup(data) else { return nil }
        return identifier
    }

    private static func isXMLType(_ mimeType: String?) -> Bool {
        let type = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        return type == "text/xml" || type == "application/xml" || type?.hasSuffix("+xml") == true
    }

    private static func containsXMLMarkup(_ data: Data) -> Bool {
        var bytes = data[...]
        while let index = bytes.firstIndex(of: 60) {
            bytes = bytes[bytes.index(after: index)...]
            let prefix = String(decoding: bytes.prefix(8), as: UTF8.self).lowercased()
            if prefix.hasPrefix("svg") || prefix.hasPrefix("?xml") || prefix.hasPrefix("!doctype") { return true }
        }
        return false
    }

    private static func isSVG(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maximumSVGSize, !data.contains(0),
              let text = String(data: data, encoding: .utf8),
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              let decoded = decodeXMLNumericReferences(in: text)
        else { return false }
        let scheme = /(?:javascript|vbscript)\s*:|data\s*:\s*text\/html/.ignoresCase()
        guard decoded.firstMatch(of: scheme) == nil else { return false }
        let parser = XMLParser(data: data)
        let validator = PassiveSVGValidator()
        parser.delegate = validator
        parser.shouldResolveExternalEntities = false
        return parser.parse() && parser.parserError == nil && validator.hasRoot && validator.isValid
    }

    private static func decodeXMLNumericReferences(in text: String) -> String? {
        var rest = text[...]
        var result = ""
        while let start = rest.range(of: "&#") {
            result += rest[..<start.lowerBound]
            rest = rest[start.upperBound...]
            let hex = rest.first == "x"
            if hex { rest = rest.dropFirst() }
            let digits = rest.prefix(hex ? 7 : 8).prefix { character in
                character.isASCII && (hex ? character.isHexDigit : character.isNumber)
            }
            guard !digits.isEmpty, digits.count <= (hex ? 6 : 7), rest[digits.endIndex...].first == ";",
                  let value = UInt32(digits, radix: hex ? 16 : 10), let scalar = UnicodeScalar(value),
                  [9, 10, 13].contains(value) || (0x20...0xD7FF).contains(value)
                    || (0xE000...0xFFFD).contains(value) || (0x10000...0x10FFFF).contains(value)
            else { return nil }
            if value > 0x20 { result.unicodeScalars.append(scalar) }
            rest = rest[rest.index(after: digits.endIndex)...]
        }
        result += rest
        return result
    }

    /// The file name extension for a video whose file starts with these bytes, or `nil`
    /// when they are not the start of a video container this application keeps:
    /// MPEG-4 and QuickTime (a `ftyp` box first), or WebM and Matroska (an EBML header).
    static func videoFileExtension(ofFileStartingWith start: Data) -> String? {
        VideoFormat.filenameExtension(ofFileStartingWith: start)
    }
}

private final class PassiveSVGValidator: NSObject, XMLParserDelegate {
    private static let elements: Set<String> = [
        "svg", "g", "defs", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
        "title", "desc", "text", "tspan", "lineargradient", "radialgradient", "stop", "clippath",
    ]
    private(set) var hasRoot = false
    private(set) var isValid = true

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let name = elementName.lowercased()
        guard (hasRoot || name == "svg"), Self.elements.contains(name),
              attributes.allSatisfy({ key, value in
                  let key = key.lowercased()
                  if key == "xmlns" { return value == "http://www.w3.org/2000/svg" }
                  return !key.hasPrefix("on") && !key.contains(":") && key != "href" && key != "style"
                      && !value.contains("\\") && !value.contains("/*")
                      && (value.range(of: "url", options: .caseInsensitive) == nil
                          || value.wholeMatch(of: /url\(#[A-Za-z0-9_-]+\)/) != nil)
              })
        else {
            isValid = false
            parser.abortParsing()
            return
        }
        hasRoot = true
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        isValid = false
        parser.abortParsing()
    }
}

private final class FileDownloadSink: @unchecked Sendable {
    private let lock = NSLock()
    private let destination: URL
    private let maximumSize: Int64
    private var file: FileHandle?
    private var writtenBytes: Int64 = 0

    init(destination: URL, maximumSize: Int64) {
        self.destination = destination
        self.maximumSize = maximumSize
    }

    func append(_ chunk: Data) throws {
        try lock.withLock {
            guard Int64(chunk.count) <= maximumSize - writtenBytes else {
                throw SafeFetchError.responseTooLarge(maximumBytes: maximumSize)
            }
            if file == nil {
                let path = destination.path(percentEncoded: false)
                guard FileManager.default.createFile(atPath: path, contents: nil),
                      let opened = try? FileHandle(forWritingTo: destination)
                else {
                    throw SafeFetchError.invalidResponse
                }
                file = opened
            }
            try file?.write(contentsOf: chunk)
            writtenBytes += Int64(chunk.count)
        }
    }

    func close() throws {
        try lock.withLock {
            defer { file = nil }
            try file?.close()
        }
    }
}
