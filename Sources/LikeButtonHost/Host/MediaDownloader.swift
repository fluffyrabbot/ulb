import Foundation
import LikeButtonCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import CWindowsHost
#endif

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
        guard isAllowedAddress(
            download.url, externalReaction: download.externalReaction, media: download.media, allowLoopback: allowLoopback
        ), resolvesOnlyToAllowedAddresses(download.url, allowLoopback: allowLoopback) else {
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
        guard let response = await DownloadSession.shared.run(
            download: download, to: file, maximumSize: maximumSize, timeout: totalTimeout, allowLoopback: allowLoopback
        ),
              (200..<300).contains(response.statusCode),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maximumSize
        else { return nil }

        switch download.media {
        case .image:
            guard let data = try? Data(contentsOf: file),
                  let typeIdentifier = imageType(of: data, mimeType: response.mimeType)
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
        if let externalReaction {
            return externalReaction.copy(of: media, at: url) != nil
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let rawHost = url.host()?.lowercased(), !rawHost.isEmpty
        else { return false }

        let stripped = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(separator: "%", maxSplits: 1).first.map(String.init) ?? rawHost
        let host = stripped.hasSuffix(".") ? String(stripped.dropLast()) : stripped
        guard !host.isEmpty else { return false }

        if let ipv4 = parseIPv4(host) {
            if isLoopbackIPv4(ipv4) { return allowLoopback }
            return !isPrivateOrReservedIPv4(ipv4)
        }
        if host.contains(":") {
            guard let ipv6 = parseIPv6(host) else { return false }
            if isLoopbackIPv6(ipv6) { return allowLoopback }
            return !isPrivateOrReservedIPv6(ipv6)
        }
        if host == "localhost" || host.hasSuffix(".localhost") {
            return allowLoopback
        }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return false
        }
        return true
    }

    private static func isLoopbackIPv4(_ bytes: [UInt8]) -> Bool {
        bytes[0] == 127
    }

    private static func isPrivateOrReservedIPv4(_ bytes: [UInt8]) -> Bool {
        let b0 = bytes[0], b1 = bytes[1], b2 = bytes[2]
        if b0 == 0 || b0 == 10 || b0 == 127 { return true }
        if b0 == 100 && (b1 & 0xC0) == 64 { return true }
        if b0 == 169 && b1 == 254 { return true }
        if b0 == 172 && (16...31).contains(b1) { return true }
        if b0 == 192 && b1 == 0 && b2 == 0 { return true }
        if b0 == 192 && b1 == 168 { return true }
        if b0 == 198 && (b1 == 18 || b1 == 19) { return true }
        if b0 >= 224 { return true }
        return false
    }

    private static func isLoopbackIPv6(_ bytes: [UInt8]) -> Bool {
        if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        if isIPv4Mapped(bytes) {
            return isLoopbackIPv4(Array(bytes[12..<16]))
        }
        return false
    }

    private static func isPrivateOrReservedIPv6(_ bytes: [UInt8]) -> Bool {
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        if isLoopbackIPv6(bytes) { return true }
        if (bytes[0] & 0xFE) == 0xFC { return true } // fc00::/7 ULA
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10 link-local
        if bytes[0] == 0xFF { return true } // ff00::/8 multicast
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return true } // 2001:0000::/32 Teredo
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return true } // 2001:db8::/32 documentation
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return true } // 64:ff9b:1::/48 local-use NAT64
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                return isPrivateOrReservedIPv4(Array(bytes[12..<16])) // 64:ff9b::/96 well-known NAT64
            }
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            return isPrivateOrReservedIPv4(Array(bytes[2..<6])) // 2002::/16 6to4
        }
        if isIPv4Mapped(bytes) || isIPv4Compatible(bytes) || isIPv4Translated(bytes) {
            return isPrivateOrReservedIPv4(Array(bytes[12..<16]))
        }
        return false
    }

    private static func isIPv4Mapped(_ bytes: [UInt8]) -> Bool {
        bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
    }

    private static func isIPv4Compatible(_ bytes: [UInt8]) -> Bool {
        bytes[0..<12].allSatisfy({ $0 == 0 })
    }

    private static func isIPv4Translated(_ bytes: [UInt8]) -> Bool {
        bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF && bytes[10] == 0 && bytes[11] == 0
    }

    private static func normalizedHost(of url: URL) -> String? {
        guard let rawHost = url.host()?.lowercased(), !rawHost.isEmpty else { return nil }
        let stripped = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(separator: "%", maxSplits: 1).first.map(String.init) ?? rawHost
        let host = stripped.hasSuffix(".") ? String(stripped.dropLast()) : stripped
        return host.isEmpty ? nil : host
    }

    fileprivate static func isAllowedPeerAddress(_ rawAddress: String, allowLoopback: Bool) -> Bool {
        let stripped = rawAddress.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(separator: "%", maxSplits: 1).first.map(String.init) ?? rawAddress
        if let ipv4 = parseIPv4(stripped) {
            return isLoopbackIPv4(ipv4) ? allowLoopback : !isPrivateOrReservedIPv4(ipv4)
        }
        if let ipv6 = parseIPv6(stripped) {
            return isLoopbackIPv6(ipv6) ? allowLoopback : !isPrivateOrReservedIPv6(ipv6)
        }
        return false
    }

    fileprivate static func resolvesOnlyToAllowedAddresses(_ url: URL, allowLoopback: Bool) -> Bool {
        guard let host = normalizedHost(of: url) else { return false }
        if let ipv4 = parseIPv4(host) {
            return isLoopbackIPv4(ipv4) ? allowLoopback : !isPrivateOrReservedIPv4(ipv4)
        }
        if host.contains(":") {
            guard let ipv6 = parseIPv6(host) else { return false }
            return isLoopbackIPv6(ipv6) ? allowLoopback : !isPrivateOrReservedIPv6(ipv6)
        }

        #if os(Windows)
        var packed = [UInt8](repeating: 0, count: 4096)
        let total = host.withCString(encodedAs: UTF16.self) { pointer in
            windows_resolve_host_addresses(pointer, &packed, UInt32(packed.count))
        }
        guard total > 0 else { return false }
        var index = 0
        var resolvedAny = false
        while index < Int(total) {
            let family = packed[index]
            index += 1
            if family == 4, index + 4 <= Int(total) {
                let ipv4 = Array(packed[index..<(index + 4)])
                index += 4
                resolvedAny = true
                if isLoopbackIPv4(ipv4) {
                    if !allowLoopback { return false }
                } else if isPrivateOrReservedIPv4(ipv4) {
                    return false
                }
            } else if family == 6, index + 16 <= Int(total) {
                let ipv6 = Array(packed[index..<(index + 16)])
                index += 16
                resolvedAny = true
                if isLoopbackIPv6(ipv6) {
                    if !allowLoopback { return false }
                } else if isPrivateOrReservedIPv6(ipv6) {
                    return false
                }
            } else {
                return false
            }
        }
        return resolvedAny
        #else
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &results) == 0, let first = results else { return false }
        defer { freeaddrinfo(first) }

        var resolvedAny = false
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ai_next }
            guard let sockaddrPointer = current.pointee.ai_addr else { continue }
            if current.pointee.ai_family == AF_INET,
               current.pointee.ai_addrlen >= socklen_t(MemoryLayout<sockaddr_in>.size) {
                let ipv4 = sockaddrPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                    withUnsafeBytes(of: pointer.pointee.sin_addr) { Array($0) }
                }
                resolvedAny = true
                if isLoopbackIPv4(ipv4) {
                    if !allowLoopback { return false }
                } else if isPrivateOrReservedIPv4(ipv4) {
                    return false
                }
            } else if current.pointee.ai_family == AF_INET6,
                      current.pointee.ai_addrlen >= socklen_t(MemoryLayout<sockaddr_in6>.size) {
                let ipv6 = sockaddrPointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                    withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
                }
                resolvedAny = true
                if isLoopbackIPv6(ipv6) {
                    if !allowLoopback { return false }
                } else if isPrivateOrReservedIPv6(ipv6) {
                    return false
                }
            }
        }
        return resolvedAny
        #endif
    }

    private static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt64] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty else { return nil }
            let value: UInt64?
            if part.hasPrefix("0x") || part.hasPrefix("0X") {
                let hex = part.dropFirst(2)
                value = !hex.isEmpty && hex.allSatisfy(\.isHexDigit) ? UInt64(hex, radix: 16) : nil
            } else if part.hasPrefix("0") && part.count > 1 {
                let oct = part.dropFirst()
                value = oct.allSatisfy({ ("0"..."7").contains($0) }) ? UInt64(oct, radix: 8) : nil
            } else {
                value = part.allSatisfy({ $0.isASCII && $0.isNumber }) ? UInt64(part, radix: 10) : nil
            }
            guard let value else { return nil }
            values.append(value)
        }
        let address: UInt32
        switch values.count {
        case 1:
            guard values[0] <= 0xFFFF_FFFF else { return nil }
            address = UInt32(values[0])
        case 2:
            guard values[0] <= 0xFF, values[1] <= 0xFF_FFFF else { return nil }
            address = UInt32((values[0] << 24) | values[1])
        case 3:
            guard values[0] <= 0xFF, values[1] <= 0xFF, values[2] <= 0xFFFF else { return nil }
            address = UInt32((values[0] << 24) | (values[1] << 16) | values[2])
        case 4:
            guard values.allSatisfy({ $0 <= 0xFF }) else { return nil }
            address = UInt32((values[0] << 24) | (values[1] << 16) | (values[2] << 8) | values[3])
        default:
            return nil
        }
        return [
            UInt8((address >> 24) & 0xFF),
            UInt8((address >> 16) & 0xFF),
            UInt8((address >> 8) & 0xFF),
            UInt8(address & 0xFF),
        ]
    }

    private static func parseIPv6(_ host: String) -> [UInt8]? {
        let halves = host.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        let hasCompression = halves.count == 2

        func parseGroup(_ segment: String, allowTrailingIPv4: Bool) -> [UInt16]? {
            if segment.isEmpty { return [] }
            let parts = segment.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            var result: [UInt16] = []
            for (index, part) in parts.enumerated() {
                guard !part.isEmpty else { return nil }
                if allowTrailingIPv4 && index == parts.count - 1 && part.contains(".") {
                    guard let v4 = parseIPv4(part) else { return nil }
                    result.append((UInt16(v4[0]) << 8) | UInt16(v4[1]))
                    result.append((UInt16(v4[2]) << 8) | UInt16(v4[3]))
                } else {
                    guard part.count <= 4, part.allSatisfy(\.isHexDigit), let value = UInt16(part, radix: 16) else {
                        return nil
                    }
                    result.append(value)
                }
            }
            return result
        }

        let left: [UInt16]
        let right: [UInt16]
        if hasCompression {
            guard let l = parseGroup(halves[0], allowTrailingIPv4: false),
                  let r = parseGroup(halves[1], allowTrailingIPv4: true),
                  l.count + r.count <= 7
            else { return nil }
            left = l
            right = r
        } else {
            guard let l = parseGroup(halves[0], allowTrailingIPv4: true), l.count == 8 else { return nil }
            left = l
            right = []
        }

        let zeros = hasCompression ? Array(repeating: UInt16(0), count: 8 - left.count - right.count) : []
        let words = left + zeros + right
        guard words.count == 8 else { return nil }
        return words.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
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

/// Shared ephemeral download session enforcing redirect limits, address policy, early
/// status rejection, size limits, and cancellation.
private final class DownloadSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = DownloadSession()
    static let maximumRedirects = 5

    private final class ActiveDownload {
        let download: BrowserMediaDownload
        let destination: URL
        let maximumSize: Int64
        let allowLoopback: Bool
        var continuation: CheckedContinuation<HTTPURLResponse?, Never>?
        var file: FileHandle?
        var byteCount: Int64 = 0
        var redirectCount = 0
        var didFail = false

        init(download: BrowserMediaDownload, destination: URL, maximumSize: Int64, allowLoopback: Bool) {
            self.download = download
            self.destination = destination
            self.maximumSize = maximumSize
            self.allowLoopback = allowLoopback
        }
    }

    private let lock = NSLock()
    private var activeByTaskID: [Int: ActiveDownload] = [:]
    private let queue: OperationQueue
    private var session: URLSession!

    private override init() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        self.queue = queue
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(10, MediaDownloader.totalTimeout)
        configuration.timeoutIntervalForResource = MediaDownloader.totalTimeout
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func run(
        download: BrowserMediaDownload, to destination: URL, maximumSize: Int, timeout: TimeInterval, allowLoopback: Bool
    ) async -> HTTPURLResponse? {
        var request = URLRequest(url: download.url, timeoutInterval: min(10, timeout))
        if let referrer = download.referrer {
            request.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        let active = ActiveDownload(
            download: download, destination: destination, maximumSize: Int64(maximumSize), allowLoopback: allowLoopback
        )
        let task = session.dataTask(with: request)
        let taskID = task.taskIdentifier
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    active.continuation = continuation
                    activeByTaskID[taskID] = active
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func lookup(_ taskID: Int) -> ActiveDownload? {
        lock.withLock { activeByTaskID[taskID] }
    }

    private func remove(_ taskID: Int) -> ActiveDownload? {
        lock.withLock { activeByTaskID.removeValue(forKey: taskID) }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let active = lookup(task.taskIdentifier),
              !active.didFail,
              active.redirectCount < Self.maximumRedirects,
              let nextURL = request.url,
              MediaDownloader.isAllowedAddress(
                  nextURL, externalReaction: active.download.externalReaction,
                  media: active.download.media, allowLoopback: active.allowLoopback
              ),
              MediaDownloader.resolvesOnlyToAllowedAddresses(nextURL, allowLoopback: active.allowLoopback)
        else {
            if let active = lookup(task.taskIdentifier) { active.didFail = true }
            completionHandler(nil)
            return
        }
        active.redirectCount += 1
        var redirected = request
        redirected.timeoutInterval = min(10, MediaDownloader.totalTimeout)
        if let referrer = ReferrerPolicy.referrer(for: nextURL, from: active.download.pageURL) {
            redirected.setValue(referrer, forHTTPHeaderField: "Referer")
        } else {
            redirected.setValue(nil, forHTTPHeaderField: "Referer")
        }
        completionHandler(redirected)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let active = lookup(dataTask.taskIdentifier),
              !active.didFail,
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              response.expectedContentLength <= active.maximumSize,
              FileManager.default.createFile(atPath: active.destination.path(percentEncoded: false), contents: nil),
              let file = try? FileHandle(forWritingTo: active.destination)
        else {
            lookup(dataTask.taskIdentifier)?.didFail = true
            completionHandler(.cancel)
            // Foundation outside Apple's platforms disregards that answer and goes on
            // reading, so the task is cancelled as well: a body that never ends would
            // otherwise hold the fetch until its time runs out.
            dataTask.cancel()
            return
        }
        active.file = file
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let active = lookup(dataTask.taskIdentifier), !active.didFail else { return }
        active.byteCount += Int64(data.count)
        guard active.byteCount <= active.maximumSize, (try? active.file?.write(contentsOf: data)) != nil else {
            active.didFail = true
            dataTask.cancel()
            return
        }
    }

    #if canImport(Darwin)
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let active = lookup(task.taskIdentifier), !active.didFail else { return }
        for transaction in metrics.transactionMetrics {
            if let remoteAddress = transaction.remoteAddress,
               !MediaDownloader.isAllowedPeerAddress(remoteAddress, allowLoopback: active.allowLoopback) {
                active.didFail = true
                return
            }
        }
    }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let active = remove(task.taskIdentifier) else { return }
        try? active.file?.close()
        active.file = nil
        let response = error == nil && !active.didFail ? task.response as? HTTPURLResponse : nil
        active.continuation?.resume(returning: response)
        active.continuation = nil
    }
}
