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
    case policyRejected
    case cancelled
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

    private let timeout: TimeInterval
    private let scheduler: AttachmentScheduler
    private let operation: @Sendable (BrowserMediaDownload, ContinuousClock.Instant) async -> MediaDownloadResult

    package func download(_ request: BrowserMediaDownload) async -> MediaDownloadResult {
        await operation(request, .now.advanced(by: .seconds(timeout)))
    }

    package init(download: @escaping @Sendable (BrowserMediaDownload) async -> MediaDownloadResult) {
        self.init(scheduler: .shared, download: download)
    }

    init(
        scheduler: AttachmentScheduler,
        download: @escaping @Sendable (BrowserMediaDownload) async -> MediaDownloadResult
    ) {
        self.init(timeout: Self.totalTimeout, scheduler: scheduler) { request, _ in await download(request) }
    }

    package init(fetch: @escaping @Sendable (BrowserMediaDownload) async -> DownloadedMedia?) {
        self.init(download: { request in
            if let media = await fetch(request) { return .downloaded(media) }
            return .transportError
        })
    }

    private init(
        timeout: TimeInterval,
        scheduler: AttachmentScheduler = .shared,
        operation: @escaping @Sendable (BrowserMediaDownload, ContinuousClock.Instant) async -> MediaDownloadResult
    ) {
        self.timeout = timeout
        self.scheduler = scheduler
        self.operation = operation
    }

    func attachments(_ requests: [BrowserMediaDownload]) async -> AttachmentBatch {
        await scheduler.fetch(requests, timeout: timeout, using: operation)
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

    package static let live = production(timeout: totalTimeout)
    package static let background = production(timeout: backgroundTimeout)

    private static func production(timeout: TimeInterval) -> MediaDownloader {
        MediaDownloader(timeout: timeout) { request, deadline in
            await downloadResultLive(
                request,
                allowLoopback: ProcessInfo.processInfo.environment[allowLoopbackEnvironmentKey] == "1",
                deadline: deadline
            )
        }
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
        clock: (@Sendable () -> ContinuousClock.Instant)? = nil,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil,
        deadline: ContinuousClock.Instant? = nil
    ) async -> MediaDownloadResult {
        guard timeout.isFinite, timeout > 0 else { return .transportError }
        let deadline = deadline ?? .now.advanced(by: .seconds(timeout))
        let clockStart = clock?()
        let candidates: [URL]
        if let attachment = DiscordAddress.attachment(from: download.url) {
            guard !attachment.isExpired(at: now()) else { return .expired }
            candidates = attachment.fetchCandidates
        } else {
            candidates = [download.url]
        }

        for (index, candidateURL) in candidates.enumerated() {
            guard !Task.isCancelled else { return .cancelled }
            let effectiveDeadline = if let clock, let clockStart {
                deadline.advanced(by: clock().duration(to: clockStart))
            } else {
                deadline
            }
            guard effectiveDeadline > .now else { return .transportError }
            let candidate = BrowserMediaDownload(
                media: download.media, url: candidateURL, title: download.title, pageURL: download.pageURL,
                pageTitle: download.pageTitle, externalReaction: download.externalReaction, product: download.product
            )
            let outcome = await downloadSingleURL(
                candidate, allowLoopback: allowLoopback, temporaryDirectory: temporaryDirectory,
                deadline: effectiveDeadline, resolveAddresses: resolveAddresses, executeHop: executeHop
            )
            if case .httpError(let status) = outcome, (status == 403 || status == 404), index + 1 < candidates.count {
                continue
            }
            return outcome
        }
        return .policyRejected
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
        guard timeout.isFinite, timeout > 0 else { return .transportError }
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
            deadline: .now.advanced(by: .seconds(timeout)),
            maximumBytesOverride: maximumDiscordEmojiSize,
            resolveAddresses: resolveAddresses,
            executeHop: executeHop
        )
    }

    private static func downloadSingleURL(
        _ download: BrowserMediaDownload,
        allowLoopback: Bool,
        temporaryDirectory: URL,
        deadline: ContinuousClock.Instant,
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
            return .policyRejected
        }

        let maximumSize = maximumBytesOverride ?? maximumSize(of: download.media)
        let remaining = deadline.secondsRemaining(from: .now)
        guard remaining > 0 else { return .transportError }
        let policy = SafeHTTPFetchPolicy(
            allowLoopback: allowLoopback,
            requireHTTPSForNonLoopback: false,
            externalReaction: download.externalReaction,
            media: download.media,
            maximumBytes: Int64(maximumSize),
            maximumRedirects: 5,
            timeout: remaining,
            acceptEncodingIdentity: true,
            initialReferer: download.referrer,
            redirectReferer: { nextURL in ReferrerPolicy.referrer(for: nextURL, from: download.pageURL) },
            allowedMIMETypes: nil,
            bodylessSuccessStatuses: []
        )

        let videoDirectory: URL?
        let videoFile: URL?
        let videoSink: FileDownloadSink?
        var keepsDirectory = false
        let imageBuffer: BoundedDataBuffer?

        switch download.media {
        case .image:
            videoDirectory = nil
            videoFile = nil
            videoSink = nil
            imageBuffer = BoundedDataBuffer(maximumBytes: maximumSize)
        case .video:
            let directory = temporaryDirectory
                .appending(path: "LikeButtonDownload-\(UUID().uuidString)", directoryHint: .isDirectory)
            guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil else {
                return .transportError
            }
            let file = directory.appending(path: "download")
            videoDirectory = directory
            videoFile = file
            videoSink = FileDownloadSink(destination: file, maximumSize: Int64(maximumSize))
            imageBuffer = nil
        }
        defer {
            if !keepsDirectory, let videoDirectory {
                try? FileManager.default.removeItem(at: videoDirectory)
            }
        }

        let result: SafeHTTPFetchResult
        do {
            result = try await SafeHTTPTransport.run(
                url: download.url,
                policy: policy,
                onBodyChunk: { chunk in
                    if let imageBuffer {
                        try imageBuffer.append(chunk)
                    } else if let videoSink {
                        try videoSink.append(chunk)
                    }
                },
                resolveAddresses: resolveAddresses,
                executeHop: executeHop,
                deadline: deadline
            )
            try videoSink?.close()
        } catch let error as SafeFetchError {
            try? videoSink?.close()
            switch error {
            case .unexpectedStatusCode(let status):
                return .httpError(status)
            case .responseTooLarge:
                return .sizeExceeded
            case .invalidURL, .disallowedScheme, .disallowedAddress, .downgradeRedirect, .tooManyRedirects, .disallowedMIMEType:
                return .policyRejected
            default:
                return .transportError
            }
        } catch {
            try? videoSink?.close()
            return error is CancellationError ? .cancelled : .transportError
        }
        guard !Task.isCancelled else { return .cancelled }

        guard result.receivedBody,
              (200..<300).contains(result.head.statusCode)
        else { return .httpError(result.head.statusCode) }

        let mimeType = result.head.contentTypeComponents.mimeType
        guard !isXMLType(mimeType) else { return .invalidFormat }
        switch download.media {
        case .image:
            let data = imageBuffer?.snapshot() ?? Data()
            guard !data.isEmpty else { return .invalidFormat }
            guard data.count <= maximumSize else { return .sizeExceeded }
            guard let typeIdentifier = rasterImageType(of: data) else { return .invalidFormat }
            return .downloaded(.image(data, typeIdentifier: typeIdentifier))
        case .video:
            guard let directory = videoDirectory,
                  let file = videoFile,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0
            else { return .invalidFormat }
            guard size <= maximumSize else { return .sizeExceeded }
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
        return rasterImageType(of: data)
    }

    private static func rasterImageType(of data: Data) -> String? {
        guard let identifier = ImageFormat.typeIdentifier(ofFileStartingWith: data),
              !containsXMLMarkup(data) else { return nil }
        return identifier
    }

    private static func isXMLType(_ mimeType: String?) -> Bool {
        let type = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        return type == "text/xml" || type == "application/xml" || type?.hasSuffix("+xml") == true
    }

    private static func containsXMLMarkup(_ data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count >= 4 else { return false }
            var i = 0
            while i < count - 3 {
                if bytes[i] == 60 { // '<'
                    let b1 = bytes[i + 1]
                    let lower1 = (b1 >= 65 && b1 <= 90) ? b1 | 0x20 : b1
                    if lower1 == 0x73 { // 's' -> "svg"
                        let b2 = bytes[i + 2]
                        let b3 = bytes[i + 3]
                        if ((b2 | 0x20) == 0x76) && ((b3 | 0x20) == 0x67) {
                            return true
                        }
                    } else if b1 == 0x3F, i + 4 < count { // '?' -> "?xml"
                        if ((bytes[i + 2] | 0x20) == 0x78)
                            && ((bytes[i + 3] | 0x20) == 0x6D)
                            && ((bytes[i + 4] | 0x20) == 0x6C)
                        {
                            return true
                        }
                    } else if b1 == 0x21, i + 8 < count { // '!' -> "!doctype"
                        if ((bytes[i + 2] | 0x20) == 0x64)
                            && ((bytes[i + 3] | 0x20) == 0x6F)
                            && ((bytes[i + 4] | 0x20) == 0x63)
                            && ((bytes[i + 5] | 0x20) == 0x74)
                            && ((bytes[i + 6] | 0x20) == 0x79)
                            && ((bytes[i + 7] | 0x20) == 0x70)
                            && ((bytes[i + 8] | 0x20) == 0x65)
                        {
                            return true
                        }
                    }
                }
                i += 1
            }
            return false
        }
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

enum AttachmentOutcome: Sendable {
    case succeeded(DownloadedMedia)
    case permanentRejection
    case retryableFailure
    case cancelled

    init(_ result: MediaDownloadResult) {
        switch result {
        case .downloaded(let media): self = .succeeded(media)
        case .expired, .sizeExceeded, .invalidFormat, .policyRejected: self = .permanentRejection
        case .httpError(let status) where (400..<500).contains(status) && status != 408 && status != 429:
            self = .permanentRejection
        case .httpError, .transportError: self = .retryableFailure
        case .cancelled: self = .cancelled
        }
    }

    var shouldRetry: Bool {
        if case .retryableFailure = self { return true }
        return false
    }

    var isCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }
}

/// Owns the reservation until the caller has finished persisting the ordered results.
struct AttachmentBatch: Sendable {
    let outcomes: [AttachmentOutcome]
    fileprivate var reservation: AttachmentScheduler.Reservation? = nil
}

private extension ContinuousClock.Instant {
    func secondsRemaining(from current: Self) -> TimeInterval {
        let duration = current.duration(to: self).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }
}

actor AttachmentScheduler {
    static let shared = AttachmentScheduler()

    private struct Capacity {
        var downloads = 0
        var bytes = 0
        var imageBytes = 0

        static let limit = Self(
            downloads: ExternalReaction.maximumCopyCount,
            bytes: ExternalReaction.maximumCopyCount * MediaDownloader.maximumVideoSize,
            imageBytes: ExternalReaction.maximumCopyCount * MediaDownloader.maximumImageSize
        )

        init(downloads: Int, bytes: Int, imageBytes: Int) {
            self.downloads = downloads
            self.bytes = bytes
            self.imageBytes = imageBytes
        }

        init(_ requests: [BrowserMediaDownload]) {
            for request in requests {
                let bytes = MediaDownloader.maximumSize(of: request.media)
                downloads += 1
                self.bytes += bytes
                if request.media == .image { imageBytes += bytes }
            }
        }

        func hasRoom(for other: Self) -> Bool {
            downloads >= other.downloads && bytes >= other.bytes && imageBytes >= other.imageBytes
        }

        mutating func subtract(_ other: Self) {
            downloads -= other.downloads
            bytes -= other.bytes
            imageBytes -= other.imageBytes
        }

        mutating func add(_ other: Self) {
            downloads += other.downloads
            bytes += other.bytes
            imageBytes += other.imageBytes
        }
    }

    final class Reservation: Sendable {
        private let release: @Sendable () -> Void

        init(release: @escaping @Sendable () -> Void) { self.release = release }

        deinit { release() }
    }

    private struct WaitingRequest {
        let id: UUID
        let capacity: Capacity
        let continuation: CheckedContinuation<Reservation?, Never>
    }

    private var available = Capacity.limit
    private var waiting: [WaitingRequest] = []

    private func acquire(_ capacity: Capacity, until deadline: ContinuousClock.Instant) async -> Reservation? {
        guard !Task.isCancelled, .now < deadline else { return nil }
        if waiting.isEmpty, available.hasRoom(for: capacity) {
            return reserve(capacity)
        }
        let id = UUID()
        let expiration = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                withdraw(id)
            } catch is CancellationError {
                return
            } catch {
                withdraw(id)
            }
        }
        defer { expiration.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append(WaitingRequest(id: id, capacity: capacity, continuation: $0)) }
        } onCancel: {
            Task { await self.withdraw(id) }
        }
    }

    private func reserve(_ capacity: Capacity) -> Reservation {
        available.subtract(capacity)
        return Reservation {
            Task { await self.release(capacity) }
        }
    }

    private func withdraw(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(returning: nil)
        admitWaitingRequests()
    }

    private func release(_ capacity: Capacity) {
        available.add(capacity)
        admitWaitingRequests()
    }

    private func admitWaitingRequests() {
        while let first = waiting.first, available.hasRoom(for: first.capacity) {
            waiting.removeFirst()
            first.continuation.resume(returning: reserve(first.capacity))
        }
    }

    nonisolated func fetch(
        _ requests: [BrowserMediaDownload], timeout: TimeInterval,
        using download: @escaping @Sendable (BrowserMediaDownload, ContinuousClock.Instant) async -> MediaDownloadResult
    ) async -> AttachmentBatch {
        guard !requests.isEmpty else { return AttachmentBatch(outcomes: []) }
        let capacity = Capacity(requests)
        guard Capacity.limit.hasRoom(for: capacity) else {
            return AttachmentBatch(outcomes: Array(repeating: .permanentRejection, count: requests.count))
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        guard let reservation = await acquire(capacity, until: deadline) else {
            let failure: AttachmentOutcome = Task.isCancelled ? .cancelled : .retryableFailure
            return AttachmentBatch(outcomes: Array(repeating: failure, count: requests.count))
        }
        return await withTaskGroup(of: (Int, AttachmentOutcome).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask {
                    guard !Task.isCancelled else { return (index, .cancelled) }
                    guard deadline > .now else { return (index, .retryableFailure) }
                    return (index, AttachmentOutcome(await download(request, deadline)))
                }
            }
            var outcomes = Array(repeating: AttachmentOutcome.cancelled, count: requests.count)
            for await (index, outcome) in group { outcomes[index] = outcome }
            return AttachmentBatch(outcomes: outcomes, reservation: reservation)
        }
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
