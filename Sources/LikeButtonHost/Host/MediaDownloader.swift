// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SafeFetch

/// What a fetch produced.
enum DownloadedMedia: Sendable, Equatable {
    case image(Data, typeIdentifier: String)
    /// A video file alone in a temporary directory, which whoever receives it removes.
    case video(file: URL)
}

/// Fetches an image or video the browser extension named by address.
struct MediaDownloader: Sendable {
    static let maximumImageSize = 50 * 1024 * 1024
    static let maximumSVGSize = 5 * 1024 * 1024
    static let maximumVideoSize = 250 * 1024 * 1024
    static let allowLoopbackEnvironmentKey = "LIKE_BUTTON_ALLOW_LOOPBACK_DOWNLOADS"

    /// The fetched content, or `nil` when the address does not yield an image or video
    /// of acceptable size in time.
    var fetch: @Sendable (BrowserMediaDownload) async -> DownloadedMedia?

    /// The whole fetch must end well inside the half minute a browser keeps an idle
    /// extension worker alive. The browser kills this process outright when the worker
    /// goes, so a fetch still running then would store nothing and say nothing.
    static let totalTimeout: TimeInterval = 20

    static func maximumSize(of media: BrowserMedia) -> Int {
        switch media {
        case .image: maximumImageSize
        case .video: maximumVideoSize
        }
    }

    static let live = MediaDownloader { download in
        await downloadLive(download, allowLoopback: ProcessInfo.processInfo.environment[allowLoopbackEnvironmentKey] == "1")
    }

    static func downloadLive(_ download: BrowserMediaDownload, allowLoopback: Bool) async -> DownloadedMedia? {
        await downloadLive(
            download,
            allowLoopback: allowLoopback,
            resolveAddresses: SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
            executeHop: nil
        )
    }

    package static func downloadLive(
        _ download: BrowserMediaDownload,
        allowLoopback: Bool,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil
    ) async -> DownloadedMedia? {
        guard isAllowedAddress(
            download.url,
            externalReaction: download.externalReaction,
            media: download.media,
            allowLoopback: allowLoopback
        ) else {
            return nil
        }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonDownload-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        var keepsDirectory = false
        defer { if !keepsDirectory { try? FileManager.default.removeItem(at: directory) } }

        let maximumSize = maximumSize(of: download.media)
        let file = directory.appending(path: "download")
        let sink = FileDownloadSink(destination: file, maximumSize: Int64(maximumSize))

        let policy = SafeHTTPFetchPolicy(
            allowLoopback: allowLoopback,
            requireHTTPSForNonLoopback: false,
            externalReaction: download.externalReaction,
            media: download.media,
            maximumBytes: Int64(maximumSize),
            maximumRedirects: 5,
            timeout: totalTimeout,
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
                resetBody: { sink.reset() },
                resolveAddresses: resolveAddresses,
                executeHop: executeHop
            )
        } catch {
            sink.close()
            return nil
        }
        sink.close()

        guard result.receivedBody,
              (200..<300).contains(result.head.statusCode),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maximumSize
        else { return nil }

        let mimeType = result.head.contentTypeComponents.mimeType
        switch download.media {
        case .image:
            guard let data = try? Data(contentsOf: file),
                  let typeIdentifier = imageType(of: data, mimeType: mimeType)
            else { return nil }
            return .image(data, typeIdentifier: typeIdentifier)
        case .video:
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            let start = (try? handle.read(upToCount: 64)) ?? Data()
            try? handle.close()
            // The stored name comes from the bytes, never from the address.
            guard let fileExtension = videoFileExtension(ofFileStartingWith: start) else { return nil }
            let video = directory.appending(path: "video.\(fileExtension)")
            guard (try? FileManager.default.moveItem(at: file, to: video)) != nil else { return nil }
            keepsDirectory = true
            return .video(file: video)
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
        if let identifier = ImageFormat.typeIdentifier(ofFileStartingWith: data) { return identifier }
        if mimeType?.lowercased() == "image/svg+xml", isSVG(data) {
            return "public.svg-image"
        }
        return nil
    }

    private static func isSVG(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maximumSVGSize, !data.contains(0),
              var text = String(data: data, encoding: .utf8)
        else { return false }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var rest = text[...]
        while true {
            rest = rest.drop { $0.isWhitespace || $0.isNewline }
            if rest.hasPrefix("<?") {
                guard let end = rest.range(of: "?>") else { return false }
                rest = rest[end.upperBound...]
            } else if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return false }
                rest = rest[end.upperBound...]
            } else if rest.prefix(9).caseInsensitiveCompare("<!DOCTYPE") == .orderedSame {
                var index = rest.startIndex
                var closed = false
                while index < rest.endIndex {
                    let ch = rest[index]
                    // Reject internal DTD subsets (`<!ENTITY ...>`) to prevent XXE and entity-expanded scripts.
                    if ch == "[" { return false }
                    if ch == ">" {
                        rest = rest[rest.index(after: index)...]
                        closed = true
                        break
                    }
                    index = rest.index(after: index)
                }
                guard closed else { return false }
            } else {
                break
            }
        }
        guard rest.prefix(4).caseInsensitiveCompare("<svg") == .orderedSame else { return false }
        let after = rest.dropFirst(4).first
        guard after == nil || after == ">" || after == "/" || after?.isWhitespace == true || after?.isNewline == true else {
            return false
        }
        let activeTagPattern = /<\s*(?:[a-z0-9_-]+:)?(?:script|foreignobject|iframe|embed|object|applet)\b/.ignoresCase()
        let activeAttributePattern = /[\s"'\/]on[a-z]+\s*=/.ignoresCase()
        let activeSchemePattern = /(?:javascript|vbscript)\s*:|data\s*:\s*text\/html/.ignoresCase()
        if text.firstMatch(of: activeTagPattern) != nil { return false }
        if text.firstMatch(of: activeAttributePattern) != nil { return false }
        let decodedReferences = decodeXMLNumericReferences(in: text)
        if decodedReferences.firstMatch(of: activeSchemePattern) != nil { return false }
        return true
    }

    private static func decodeXMLNumericReferences(in text: String) -> String {
        guard text.contains("&#") else { return text }
        var output = String()
        output.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&",
               let afterAmp = text.index(index, offsetBy: 1, limitedBy: text.endIndex),
               afterAmp < text.endIndex, text[afterAmp] == "#",
               let semi = text[afterAmp...].firstIndex(of: ";"),
               text.distance(from: afterAmp, to: semi) <= 10 {
                let digits = text[text.index(after: afterAmp)..<semi]
                let scalarValue: UInt32?
                if digits.hasPrefix("x") || digits.hasPrefix("X") {
                    scalarValue = UInt32(digits.dropFirst(), radix: 16)
                } else {
                    scalarValue = UInt32(digits, radix: 10)
                }
                if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                    if scalarValue > 0x20 { output.unicodeScalars.append(scalar) }
                    index = text.index(after: semi)
                    continue
                }
            }
            output.append(text[index])
            index = text.index(after: index)
        }
        return output
    }

    /// The file name extension for a video whose file starts with these bytes, or `nil`
    /// when they are not the start of a video container this application keeps:
    /// MPEG-4 and QuickTime (a `ftyp` box first), or WebM and Matroska (an EBML header).
    static func videoFileExtension(ofFileStartingWith start: Data) -> String? {
        VideoFormat.filenameExtension(ofFileStartingWith: start)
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
            let proposed = writtenBytes + Int64(chunk.count)
            guard proposed <= maximumSize else {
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
            writtenBytes = proposed
        }
    }

    func reset() {
        lock.withLock {
            try? file?.close()
            file = nil
            writtenBytes = 0
            try? FileManager.default.removeItem(at: destination)
        }
    }

    func close() {
        lock.withLock {
            try? file?.close()
            file = nil
        }
    }
}
