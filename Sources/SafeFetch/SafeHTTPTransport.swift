// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if canImport(Network)
import Network
import Security
#endif

/// Failures raised while validating or fetching a remote resource via `SafeFetch`.
public enum SafeFetchError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL
    case disallowedScheme(String?)
    case disallowedAddress
    case downgradeRedirect
    case tooManyRedirects
    case disallowedMIMEType(String?)
    case responseTooLarge(maximumBytes: Int64)
    case unexpectedStatusCode(Int)
    case invalidResponse
    case networkFailure(String)
    case timedOut
    case deliveryUnknown(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "The URL is invalid."
        case .disallowedScheme(let scheme):
            "The URL scheme \(scheme ?? "nil") is not allowed."
        case .disallowedAddress:
            "The target host or resolved IP address is blocked by SSRF policy."
        case .downgradeRedirect:
            "The redirect attempted an insecure downgrade from HTTPS."
        case .tooManyRedirects:
            "Too many redirects."
        case .disallowedMIMEType(let mime):
            "The response content type \(mime ?? "nil") is not allowed."
        case .responseTooLarge(let maximumBytes):
            "The response exceeded the \(maximumBytes)-byte limit."
        case .unexpectedStatusCode(let status):
            "Unexpected HTTP status code \(status)."
        case .invalidResponse:
            "The server returned an invalid HTTP response."
        case .networkFailure(let detail):
            "The network request failed: \(detail)"
        case .timedOut:
            "The request timed out."
        case .deliveryUnknown(let detail):
            "The connection ended after sending the request (\(detail)). Check the destination channel before resending."
        }
    }
}

package struct SafeHTTPResponseHead: Sendable, Equatable {
    package let statusCode: Int
    package let headers: [(name: String, value: String)]

    package init(statusCode: Int, headers: [(name: String, value: String)] = []) {
        self.statusCode = statusCode
        self.headers = headers
    }

    package static func == (lhs: SafeHTTPResponseHead, rhs: SafeHTTPResponseHead) -> Bool {
        lhs.statusCode == rhs.statusCode
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }

    package func headerValue(named target: String) -> String? {
        let lower = target.lowercased()
        return headers.last { $0.name.lowercased() == lower }?.value
    }

    package func headerValues(named target: String) -> [String] {
        let lower = target.lowercased()
        return headers.filter { $0.name.lowercased() == lower }.map(\.value)
    }

    package var contentLength: Int64? {
        let rawValues = headerValues(named: "content-length")
        guard !rawValues.isEmpty else { return nil }
        var parsedValue: Int64?
        for raw in rawValues {
            for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int64(trimmed) else { return -1 }
                if let existing = parsedValue, existing != value {
                    return -1
                }
                parsedValue = value
            }
        }
        return parsedValue
    }

    package var isChunkedTransferEncoding: Bool {
        headerValues(named: "transfer-encoding").contains { raw in
            raw.split(separator: ",").contains { token in
                token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "chunked"
            }
        }
    }

    package var contentTypeComponents: (mimeType: String?, charsetEncoding: String?) {
        guard let raw = headerValue(named: "content-type") else { return (nil, nil) }
        return Self.parseContentType(raw)
    }

    package static func parseContentType(_ raw: String) -> (mimeType: String?, charsetEncoding: String?) {
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let mime = parts.first.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        var charset: String?
        for parameter in parts.dropFirst() {
            guard let equals = parameter.firstIndex(of: "=") else { continue }
            let key = parameter[..<equals].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard key == "charset" else { continue }
            var value = parameter[parameter.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            if !value.isEmpty {
                charset = value
            }
        }
        return (mime, charset)
    }

    static func isFieldName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || "!#$%&'*+-.^_`|~".utf8.contains($0)
        }
    }

    package static let maximumHeaderBytes = 64 * 1024

    package static func parse(from data: Data) throws -> (head: SafeHTTPResponseHead, bodyStartIndex: Data.Index)? {
        let delimiter = Data([13, 10, 13, 10])
        let prefix = data.prefix(maximumHeaderBytes)
        guard let delimiterRange = prefix.range(of: delimiter) else {
            guard data.count < maximumHeaderBytes else { throw SafeFetchError.invalidResponse }
            return nil
        }
        let lineSeparator = "\r\n"
        let headerData = data[..<delimiterRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1)
        else {
            throw SafeFetchError.invalidResponse
        }

        let lines = headerText.components(separatedBy: lineSeparator)
        guard lines.count <= 101, let statusLine = lines.first, !statusLine.isEmpty,
              statusLine.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else {
            throw SafeFetchError.invalidResponse
        }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard statusParts.count >= 2,
              ["HTTP/1.0", "HTTP/1.1"].contains(statusParts[0]),
              statusParts[1].utf8.count == 3, statusParts[1].utf8.allSatisfy({ (48...57).contains($0) }),
              let statusCode = Int(statusParts[1]),
              (100...599).contains(statusCode)
        else {
            throw SafeFetchError.invalidResponse
        }

        var headers: [(name: String, value: String)] = []
        headers.reserveCapacity(max(0, lines.count - 1))
        for line in lines.dropFirst() {
            guard !line.isEmpty else { continue }
            guard let colon = line.firstIndex(of: ":") else {
                throw SafeFetchError.invalidResponse
            }
            let name = String(line[..<colon])
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard isFieldName(name), line.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else { throw SafeFetchError.invalidResponse }
            headers.append((name: name, value: value))
        }

        return (SafeHTTPResponseHead(statusCode: statusCode, headers: headers), delimiterRange.upperBound)
    }
}

package enum SafeHTTPHeaderAction: Equatable, Sendable {
    case streamBody
    case stopForRedirect
    case stopWithoutBody
}

package struct SafeHTTPHopRequest: Sendable {
    package let url: URL
    package let resolvedAddresses: [SafeResolvedAddress]
    package let acceptEncodingIdentity: Bool
    package let referer: String?
    let deadline: ContinuousClock.Instant
    package var timeout: TimeInterval { SafeHTTPTransport.remainingSeconds(until: deadline) }
    package let maximumBytes: Int64
    package let allowLoopback: Bool
    package let method: String
    package let contentType: String?
    package let userAgent: String
    package let additionalHeaders: [(name: String, value: String)]
    package let body: Data?

    package init(
        url: URL,
        resolvedAddresses: [SafeResolvedAddress],
        acceptEncodingIdentity: Bool,
        referer: String?,
        timeout: TimeInterval,
        maximumBytes: Int64,
        allowLoopback: Bool,
        method: String = "GET",
        contentType: String? = nil,
        userAgent: String = "UniversalLikeButton/1.0",
        additionalHeaders: [(name: String, value: String)] = [],
        body: Data? = nil,
        deadline: ContinuousClock.Instant? = nil
    ) {
        self.url = url
        self.resolvedAddresses = resolvedAddresses
        self.acceptEncodingIdentity = acceptEncodingIdentity
        self.referer = referer
        self.deadline = deadline ?? .now.advanced(by: .seconds(timeout))
        self.maximumBytes = maximumBytes
        self.allowLoopback = allowLoopback
        self.method = method
        self.contentType = contentType
        self.userAgent = userAgent
        self.additionalHeaders = additionalHeaders
        self.body = body
    }
}

package struct SafeHTTPFetchPolicy: Sendable {
    package let allowLoopback: Bool
    package let requireHTTPSForNonLoopback: Bool
    package let externalReaction: ExternalReaction?
    package let media: BrowserMedia
    package let maximumBytes: Int64
    package let maximumRedirects: Int
    package let timeout: TimeInterval
    package let acceptEncodingIdentity: Bool
    package let initialReferer: String?
    package let redirectReferer: (@Sendable (URL) -> String?)?
    package let allowedMIMETypes: Set<String>?
    package let bodylessSuccessStatuses: Set<Int>
    package let additionalHeaders: [(name: String, value: String)]

    package init(
        allowLoopback: Bool,
        requireHTTPSForNonLoopback: Bool,
        externalReaction: ExternalReaction? = nil,
        media: BrowserMedia = .image,
        maximumBytes: Int64,
        maximumRedirects: Int = 5,
        timeout: TimeInterval = 20,
        acceptEncodingIdentity: Bool = true,
        initialReferer: String? = nil,
        redirectReferer: (@Sendable (URL) -> String?)? = nil,
        allowedMIMETypes: Set<String>? = nil,
        bodylessSuccessStatuses: Set<Int> = [],
        additionalHeaders: [(name: String, value: String)] = []
    ) {
        self.allowLoopback = allowLoopback
        self.requireHTTPSForNonLoopback = requireHTTPSForNonLoopback
        self.externalReaction = externalReaction
        self.media = media
        self.maximumBytes = maximumBytes
        self.maximumRedirects = maximumRedirects
        self.timeout = timeout
        self.acceptEncodingIdentity = acceptEncodingIdentity
        self.initialReferer = initialReferer
        self.redirectReferer = redirectReferer
        self.allowedMIMETypes = allowedMIMETypes
        self.bodylessSuccessStatuses = bodylessSuccessStatuses
        self.additionalHeaders = additionalHeaders
    }
}

package struct SafeHTTPFetchResult: Sendable {
    package let finalURL: URL
    package let head: SafeHTTPResponseHead
    package let receivedBody: Bool
}

package enum SafeHTTPTransport: Sendable {
    package typealias ResolveAddresses = @Sendable (URL, Bool) -> [SafeResolvedAddress]?
    package typealias HopExecutor = @Sendable (
        SafeHTTPHopRequest,
        @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead

    private final class HopState: @unchecked Sendable {
        private let lock = NSLock()
        private var action: SafeHTTPHeaderAction?
        private var bodyBytes: Int64 = 0

        func setAction(_ value: SafeHTTPHeaderAction) throws {
            try lock.withLock {
                guard action == nil else { throw SafeFetchError.invalidResponse }
                action = value
            }
        }

        func accept(_ count: Int, maximum: Int64) throws {
            try lock.withLock {
                guard action == .streamBody else { throw SafeFetchError.invalidResponse }
                guard Int64(count) <= maximum - bodyBytes else {
                    throw SafeFetchError.responseTooLarge(maximumBytes: maximum)
                }
                bodyBytes += Int64(count)
            }
        }

        func completedAction(contentLength: Int64?) throws -> SafeHTTPHeaderAction {
            try lock.withLock {
                guard let action else { throw SafeFetchError.invalidResponse }
                if action == .streamBody, let contentLength, contentLength != bodyBytes {
                    throw SafeFetchError.invalidResponse
                }
                return action
            }
        }
    }

    package static func run(
        url initialURL: URL,
        policy: SafeHTTPFetchPolicy,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void,
        resolveAddresses: @escaping ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: HopExecutor? = nil,
        deadline: ContinuousClock.Instant? = nil
    ) async throws -> SafeHTTPFetchResult {
        guard policy.maximumBytes >= 0, policy.timeout.isFinite, policy.timeout > 0 else { throw SafeFetchError.invalidURL }

        var currentURL = initialURL
        var hadHTTPSHop = initialURL.scheme?.lowercased() == "https"
        var redirectCount = 0
        var referer = policy.initialReferer
        var currentHeaders = try validatedAdditionalHeaders(policy.additionalHeaders)
        let deadline = deadline ?? .now.advanced(by: .seconds(policy.timeout))
        let runHop = executeHop ?? defaultHopExecutor

        while true {
            let addresses = try await validatedHop(currentURL, policy: policy, deadline: deadline, using: resolveAddresses)
            if let referer, !referer.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) { throw SafeFetchError.invalidURL }
            let hopRequest = SafeHTTPHopRequest(
                url: currentURL,
                resolvedAddresses: addresses,
                acceptEncodingIdentity: policy.acceptEncodingIdentity,
                referer: referer,
                timeout: policy.timeout,
                maximumBytes: policy.maximumBytes,
                allowLoopback: policy.allowLoopback,
                additionalHeaders: currentHeaders,
                deadline: deadline
            )

            let hopState = HopState()
            let head = try await runHop(
                hopRequest,
                { responseHead in
                    let action = try evaluateHeaders(responseHead, policy: policy)
                    try hopState.setAction(action)
                    return action
                },
                { chunk in
                    try hopState.accept(chunk.count, maximum: policy.maximumBytes)
                    try onBodyChunk(chunk)
                }
            )

            switch try hopState.completedAction(contentLength: head.contentLength) {
            case .stopForRedirect:
                guard redirectCount < policy.maximumRedirects else {
                    throw SafeFetchError.tooManyRedirects
                }
                guard let rawLocation = head.headerValue(named: "location")?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawLocation.isEmpty,
                      let nextURL = URL(string: rawLocation, relativeTo: currentURL)?.absoluteURL
                else {
                    throw SafeFetchError.invalidResponse
                }
                if hadHTTPSHop, nextURL.scheme?.lowercased() != "https" {
                    throw SafeFetchError.downgradeRedirect
                }
                guard SafeAddressValidator.isAllowedRedirect(
                    from: currentURL,
                    to: nextURL,
                    hadHTTPSHop: hadHTTPSHop,
                    externalReaction: policy.externalReaction,
                    media: policy.media,
                    allowLoopback: policy.allowLoopback,
                    requireHTTPSForNonLoopback: policy.requireHTTPSForNonLoopback
                ) else {
                    throw SafeFetchError.disallowedAddress
                }
                if !sameOrigin(currentURL, nextURL) {
                    currentHeaders.removeAll { header in
                        let lower = header.name.lowercased()
                        return lower == "authorization" || lower == "cookie"
                    }
                }
                redirectCount += 1
                currentURL = nextURL
                hadHTTPSHop = hadHTTPSHop || nextURL.scheme?.lowercased() == "https"
                referer = policy.redirectReferer?(nextURL)

            case .stopWithoutBody:
                return SafeHTTPFetchResult(finalURL: currentURL, head: head, receivedBody: false)

            case .streamBody:
                return SafeHTTPFetchResult(finalURL: currentURL, head: head, receivedBody: true)
            }
        }
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        let leftScheme = lhs.scheme?.lowercased()
        let rightScheme = rhs.scheme?.lowercased()
        guard let leftScheme, leftScheme == rightScheme else { return false }
        let leftHost = SafeAddressValidator.normalizedHost(of: lhs)
        let rightHost = SafeAddressValidator.normalizedHost(of: rhs)
        guard let leftHost, leftHost == rightHost else { return false }
        let defaultPort = leftScheme == "https" ? 443 : 80
        return (lhs.port ?? defaultPort) == (rhs.port ?? defaultPort)
    }

    private static func validatedAdditionalHeaders(_ headers: [(name: String, value: String)]) throws -> [(name: String, value: String)] {
        let reserved: Set<String> = ["host", "connection", "content-length", "transfer-encoding", "accept-encoding", "referer", "user-agent"]
        var validated: [(name: String, value: String)] = []
        validated.reserveCapacity(headers.count)
        for header in headers {
            guard SafeHTTPResponseHead.isFieldName(header.name),
                  !reserved.contains(header.name.lowercased()),
                  header.value.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
            else {
                throw SafeFetchError.invalidURL
            }
            validated.append(header)
        }
        return validated
    }

    static func validatedHop(
        _ url: URL, policy: SafeHTTPFetchPolicy, deadline: ContinuousClock.Instant, using resolver: @escaping ResolveAddresses
    ) async throws -> [SafeResolvedAddress] {
        try Task.checkCancellation()
        try validateInitialURL(url, policy: policy)
        guard deadline > .now else { throw SafeFetchError.timedOut }
        let addresses = try await resolve(url, policy: policy, deadline: deadline, using: resolver)
        guard deadline > .now else { throw SafeFetchError.timedOut }
        return addresses
    }

    /// A non-idempotent request becomes ambiguous as soon as bytes are handed to the transport.
    static func transmissionFailure(
        _ error: any Error, method: String, transmissionStarted: Bool
    ) -> any Error {
        guard method == "POST", transmissionStarted else { return error }
        return SafeFetchError.deliveryUnknown(error.localizedDescription)
    }

    fileprivate static func remainingSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let remaining = ContinuousClock.now.duration(to: deadline).components
        return Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
    }

    private static func resolve(
        _ url: URL, policy: SafeHTTPFetchPolicy, deadline: ContinuousClock.Instant, using resolver: @escaping ResolveAddresses
    ) async throws -> [SafeResolvedAddress] {
        // getaddrinfo is synchronous. A stalled resolver must not hold up the caller or start a late connection.
        let (results, continuation) = AsyncStream<Result<[SafeResolvedAddress], SafeFetchError>>
            .makeStream(bufferingPolicy: .bufferingOldest(1))
        let timeout = DispatchWorkItem {
            continuation.yield(.failure(.timedOut))
            continuation.finish()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, remainingSeconds(until: deadline)), execute: timeout)
        defer { timeout.cancel() }
        DispatchQueue.global().async {
            if let addresses = resolver(url, policy.allowLoopback), !addresses.isEmpty,
               addresses.allSatisfy({ $0.isAllowed(allowLoopback: policy.allowLoopback) }),
               !policy.requireHTTPSForNonLoopback || url.scheme?.lowercased() == "https" || addresses.allSatisfy(\.isLoopback) {
                continuation.yield(.success(addresses))
            } else {
                continuation.yield(.failure(.disallowedAddress))
            }
            continuation.finish()
        }
        for await result in results {
            try Task.checkCancellation()
            return try result.get()
        }
        throw CancellationError()
    }

    private static func validateInitialURL(_ url: URL, policy: SafeHTTPFetchPolicy) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw SafeFetchError.disallowedScheme(url.scheme)
        }
        guard url.host() != nil else {
            throw SafeFetchError.invalidURL
        }
        if let externalReaction = policy.externalReaction {
            guard SafeAddressValidator.isAllowedAddress(url, externalReaction: externalReaction, media: policy.media, allowLoopback: policy.allowLoopback) else {
                throw SafeFetchError.disallowedAddress
            }
            return
        }
        if policy.requireHTTPSForNonLoopback {
            guard SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: policy.allowLoopback) else {
                if scheme != "https" && !(scheme == "http" && policy.allowLoopback && SafeAddressValidator.isLoopbackHost(url)) {
                    throw SafeFetchError.disallowedScheme(url.scheme)
                }
                throw SafeFetchError.disallowedAddress
            }
        } else {
            guard SafeAddressValidator.isAllowedAddress(url, allowLoopback: policy.allowLoopback) else {
                throw SafeFetchError.disallowedAddress
            }
        }
    }

    private static func evaluateHeaders(
        _ head: SafeHTTPResponseHead,
        policy: SafeHTTPFetchPolicy
    ) throws -> SafeHTTPHeaderAction {
        guard head.headerValues(named: "content-type").count <= 1,
              head.headerValues(named: "location").count <= 1 else { throw SafeFetchError.invalidResponse }
        let encodings = head.headerValues(named: "transfer-encoding").map { $0.lowercased() }
        guard head.headers.count <= 100,
              head.headers.reduce(0, { $0 + $1.name.utf8.count + $1.value.utf8.count + 4 }) <= SafeHTTPResponseHead.maximumHeaderBytes,
              head.contentLength != -1,
              encodings.isEmpty || (encodings == ["chunked"] && head.contentLength == nil)
        else { throw SafeFetchError.invalidResponse }
        if [301, 302, 303, 307, 308].contains(head.statusCode) {
            return .stopForRedirect
        }
        if policy.bodylessSuccessStatuses.contains(head.statusCode) {
            return .stopWithoutBody
        }
        guard (200..<300).contains(head.statusCode) else {
            throw SafeFetchError.unexpectedStatusCode(head.statusCode)
        }
        if policy.acceptEncodingIdentity, head.headerValues(named: "content-encoding").contains(where: { $0.lowercased() != "identity" }) {
            throw SafeFetchError.invalidResponse
        }
        if let allowedMIMETypes = policy.allowedMIMETypes {
            let mime = head.contentTypeComponents.mimeType
            guard let mime, allowedMIMETypes.contains(mime) else {
                throw SafeFetchError.disallowedMIMEType(mime)
            }
        }
        if let contentLength = head.contentLength {
            if contentLength < 0 {
                throw SafeFetchError.invalidResponse
            }
            if contentLength > policy.maximumBytes {
                throw SafeFetchError.responseTooLarge(maximumBytes: policy.maximumBytes)
            }
        }
        return .streamBody
    }

    private static var defaultHopExecutor: HopExecutor {
        #if canImport(Network)
        return DarwinPinnedTransport.executeHop
        #else
        return CurlPinnedTransport.executeHop
        #endif
    }
}

// MARK: - Chunked HTTP/1.1 Body Decoder

package struct HTTPChunkedBodyDecoder: Sendable {
    private enum State: Sendable {
        case readingSizeLine
        case readingData(remaining: Int)
        case readingChunkCRLF
        case readingTrailers
        case finished
    }

    private var state: State = .readingSizeLine
    private var line = Data()
    private var trailerBytes = 0
    private var trailerCount = 0
    private var totalDecoded: Int64 = 0
    private let maximumBytes: Int64

    package init(maximumBytes: Int64) {
        self.maximumBytes = maximumBytes
    }

    package var isFinished: Bool {
        if case .finished = state { return true }
        return false
    }

    package mutating func feed(_ chunk: Data, emit: (Data) throws -> Void) throws {
        var input = chunk[...]
        while !input.isEmpty {
            switch state {
            case .readingData(let remaining):
                let count = min(remaining, input.count)
                try emit(input.prefix(count))
                input = input.dropFirst(count)
                totalDecoded += Int64(count)
                state = count == remaining ? .readingChunkCRLF : .readingData(remaining: remaining - count)
            case .finished:
                throw SafeFetchError.invalidResponse
            default:
                let byte = input.removeFirst()
                if case .readingTrailers = state {
                    trailerBytes += 1
                    guard trailerBytes <= 16_384 else { throw SafeFetchError.invalidResponse }
                }
                guard line.count < 4096 else { throw SafeFetchError.invalidResponse }
                if byte != 10 {
                    if case .readingChunkCRLF = state {
                        guard line.isEmpty && byte == 13 else { throw SafeFetchError.invalidResponse }
                    }
                    line.append(byte)
                    continue
                }
                guard line.last == 13 else { throw SafeFetchError.invalidResponse }
                line.removeLast()
                switch state {
                case .readingSizeLine:
                    guard let text = String(data: line, encoding: .ascii),
                          text.wholeMatch(of: /[0-9a-fA-F]+(?:[ \t]*;[ \t]*[!#$%&'*+.^_`|~A-Za-z0-9-]+(?:[ \t]*=[ \t]*(?:[!#$%&'*+.^_`|~A-Za-z0-9-]+|"(?:[ !#-\[\]-~]|\\[ -~])*"))?)*/) != nil,
                          let size = Int(text.prefix(while: \.isHexDigit), radix: 16)
                    else { throw SafeFetchError.invalidResponse }
                    guard maximumBytes >= totalDecoded, Int64(size) <= maximumBytes - totalDecoded else {
                        throw SafeFetchError.responseTooLarge(maximumBytes: maximumBytes)
                    }
                    state = size == 0 ? .readingTrailers : .readingData(remaining: size)
                case .readingChunkCRLF:
                    state = .readingSizeLine
                case .readingTrailers:
                    if line.isEmpty {
                        state = .finished
                    } else {
                        trailerCount += 1
                        guard trailerCount <= 100, let colon = line.firstIndex(of: 58),
                              SafeHTTPResponseHead.isFieldName(String(decoding: line[..<colon], as: UTF8.self)),
                              line.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
                        else { throw SafeFetchError.invalidResponse }
                    }
                default:
                    throw SafeFetchError.invalidResponse
                }
                line.removeAll(keepingCapacity: true)
            }
        }
    }
}

// MARK: - Darwin IP-Pinned NWConnection Transport

#if canImport(Network)
package enum DarwinPinnedTransport {

    package static func verifyPeerEndpoint(_ endpoint: NWEndpoint?, address: SafeResolvedAddress, port: Int, allowLoopback: Bool) throws {
        guard case .hostPort(let host, let actualPort)? = endpoint,
              Int(actualPort.rawValue) == port, address.isAllowed(allowLoopback: allowLoopback)
        else { throw SafeFetchError.disallowedAddress }
        switch host {
        case .ipv4(let ip) where address.family == .ipv4 && ip.rawValue.elementsEqual(address.bytes): return
        case .ipv6(let ip) where address.family == .ipv6 && ip.rawValue.elementsEqual(address.bytes): return
        default: throw SafeFetchError.disallowedAddress
        }
    }

    static func executeHop(
        _ request: SafeHTTPHopRequest,
        onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead {
        var lastError: Error = SafeFetchError.disallowedAddress
        for address in request.resolvedAddresses {
            guard request.deadline > .now else { throw SafeFetchError.timedOut }
            try Task.checkCancellation()
            do {
                return try await attemptConnection(
                    address: address,
                    request: request,
                    onHeaders: onHeaders,
                    onBodyChunk: onBodyChunk
                )
            } catch let error as ConnectionEstablishFailure {
                lastError = error.underlying
                continue
            }
        }
        throw lastError
    }

    private struct ConnectionEstablishFailure: Error {
        let underlying: Error
    }

    private static func attemptConnection(
        address: SafeResolvedAddress,
        request: SafeHTTPHopRequest,
        onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead {
        guard let scheme = request.url.scheme?.lowercased(),
              let rawHost = request.url.host(), !rawHost.isEmpty
        else {
            throw SafeFetchError.invalidURL
        }
        let isHTTPS = scheme == "https"
        let defaultPort = isHTTPS ? 443 : 80
        let portNumber = request.url.port ?? defaultPort
        guard (1...65535).contains(portNumber),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(portNumber))
        else {
            throw SafeFetchError.invalidURL
        }

        let nwHost: NWEndpoint.Host
        switch address.family {
        case .ipv4:
            guard let ipv4 = IPv4Address(Data(address.bytes)) else { throw SafeFetchError.disallowedAddress }
            nwHost = .ipv4(ipv4)
        case .ipv6:
            guard let ipv6 = IPv6Address(Data(address.bytes)) else { throw SafeFetchError.disallowedAddress }
            nwHost = .ipv6(ipv6)
        }

        let originalHost = SafeAddressValidator.normalizedHost(of: request.url) ?? rawHost
        let queue = DispatchQueue(label: "SafeFetch.NWConnection.\(UUID().uuidString)")
        let parameters: NWParameters
        if isHTTPS {
            let tlsOptions = NWProtocolTLS.Options()
            if SafeAddressValidator.parseIPv4(originalHost) == nil && SafeAddressValidator.parseIPv6(originalHost) == nil {
                sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, originalHost)
            }
            sec_protocol_options_add_tls_application_protocol(tlsOptions.securityProtocolOptions, "http/1.1")
            sec_protocol_options_set_verify_block(
                tlsOptions.securityProtocolOptions,
                { _, trust, complete in
                    let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                    let policy = SecPolicyCreateSSL(true, originalHost as CFString)
                    guard SecTrustSetPolicies(secTrust, policy) == errSecSuccess else {
                        complete(false)
                        return
                    }
                    SecTrustEvaluateAsyncWithError(secTrust, queue) { _, trusted, _ in
                        complete(trusted)
                    }
                },
                queue
            )
            parameters = NWParameters(tls: tlsOptions)
        } else {
            parameters = NWParameters.tcp
        }
        parameters.preferNoProxies = true

        let connection = NWConnection(host: nwHost, port: nwPort, using: parameters)
        let session = ConnectionSession(
            connection: connection,
            queue: queue,
            targetAddress: address,
            request: request,
            hostHeader: hostHeaderValue(for: request.url, rawHost: rawHost, defaultPort: defaultPort),
            requestTarget: requestTarget(for: request.url),
            onHeaders: onHeaders,
            onBodyChunk: onBodyChunk
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    session.start(continuation: continuation)
                }
            }
        } onCancel: {
            queue.async {
                session.cancel(with: CancellationError())
            }
        }
    }

    private static func hostHeaderValue(for url: URL, rawHost: String, defaultPort: Int) -> String {
        let unbracketed = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let hostPart = unbracketed.contains(":") ? "[\(unbracketed)]" : unbracketed
        if let port = url.port, port != defaultPort {
            return "\(hostPart):\(port)"
        }
        return hostPart
    }

    private static func requestTarget(for url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            let path = url.path
            return path.isEmpty ? "/" : path
        }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery {
            return "\(path)?\(query)"
        }
        return path
    }

    private final class ConnectionSession: @unchecked Sendable {
        private let connection: NWConnection
        private let queue: DispatchQueue
        private let targetAddress: SafeResolvedAddress
        private let request: SafeHTTPHopRequest
        private let hostHeader: String
        private let requestTarget: String
        private let onHeaders: @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction
        private let onBodyChunk: @Sendable (Data) throws -> Void

        private var continuation: CheckedContinuation<SafeHTTPResponseHead, Error>?
        private var timeoutWorkItem: DispatchWorkItem?
        private var transmissionStarted = false
        private var didFinish = false

        private var headerBuffer = Data()
        private var parsedHead: SafeHTTPResponseHead?
        private var expectedBodyLength: Int64?
        private var receivedBodyBytes: Int64 = 0
        private var chunkedDecoder: HTTPChunkedBodyDecoder?

        init(
            connection: NWConnection,
            queue: DispatchQueue,
            targetAddress: SafeResolvedAddress,
            request: SafeHTTPHopRequest,
            hostHeader: String,
            requestTarget: String,
            onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
            onBodyChunk: @escaping @Sendable (Data) throws -> Void
        ) {
            self.connection = connection
            self.queue = queue
            self.targetAddress = targetAddress
            self.request = request
            self.hostHeader = hostHeader
            self.requestTarget = requestTarget
            self.onHeaders = onHeaders
            self.onBodyChunk = onBodyChunk
        }

        func start(continuation: CheckedContinuation<SafeHTTPResponseHead, Error>) {
            guard !didFinish else { continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            guard request.deadline > .now else { fail(with: SafeFetchError.timedOut); return }

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.fail(with: SafeFetchError.timedOut)
            }
            timeoutWorkItem = work
            queue.asyncAfter(deadline: .now() + max(0, request.timeout), execute: work)

            connection.stateUpdateHandler = { [weak self] state in
                self?.handleState(state)
            }
            connection.start(queue: queue)
        }

        func cancel(with error: Error) {
            fail(with: error)
        }

        private func handleState(_ state: NWConnection.State) {
            guard !didFinish else { return }
            switch state {
            case .ready:
                guard !transmissionStarted else { return }
                do {
                    try DarwinPinnedTransport.verifyPeerEndpoint(connection.currentPath?.remoteEndpoint, address: targetAddress,
                        port: request.url.port ?? (request.url.scheme?.lowercased() == "https" ? 443 : 80), allowLoopback: request.allowLoopback)
                } catch {
                    fail(with: error)
                    return
                }
                sendHTTPRequest()
            case .waiting(let error):
                if !transmissionStarted {
                    fail(with: ConnectionEstablishFailure(underlying: SafeFetchError.networkFailure(error.localizedDescription)))
                }
            case .failed(let error):
                if !transmissionStarted {
                    fail(with: ConnectionEstablishFailure(underlying: SafeFetchError.networkFailure(error.localizedDescription)))
                } else {
                    fail(with: SafeFetchError.networkFailure(error.localizedDescription))
                }
            case .cancelled:
                if !didFinish {
                    fail(with: CancellationError())
                }
            default:
                break
            }
        }

        private func sendHTTPRequest() {
            var lines = [
                "\(request.method) \(requestTarget) HTTP/1.1",
                "Host: \(hostHeader)",
                "User-Agent: \(request.userAgent)",
                "Connection: close",
            ]
            if request.acceptEncodingIdentity {
                lines.append("Accept-Encoding: identity")
            }
            if let referer = request.referer, !referer.isEmpty {
                lines.append("Referer: \(referer)")
            }
            if let contentType = request.contentType, !contentType.isEmpty {
                lines.append("Content-Type: \(contentType)")
            }
            for header in request.additionalHeaders {
                lines.append("\(header.name): \(header.value)")
            }
            if let body = request.body {
                lines.append("Content-Length: \(body.count)")
            }
            var payload = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
            if let body = request.body {
                payload.append(body)
            }
            guard request.deadline > .now else { fail(with: SafeFetchError.timedOut); return }
            transmissionStarted = true
            connection.send(content: payload, completion: .contentProcessed { [weak self] error in
                guard let self, !self.didFinish else { return }
                if let error {
                    self.fail(with: SafeFetchError.networkFailure(error.localizedDescription))
                    return
                }
                self.receiveNext()
            })
        }

        private func receiveNext() {
            guard !didFinish else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
                guard let self, !self.didFinish else { return }
                if let content, !content.isEmpty {
                    do {
                        try self.processReceived(content)
                    } catch {
                        self.fail(with: error)
                        return
                    }
                }
                if didFinish { return }
                if let error {
                    self.fail(with: SafeFetchError.networkFailure(error.localizedDescription))
                    return
                }
                if isComplete {
                    if let head = self.parsedHead, self.isCleanCompletionAtEOF() {
                        self.succeed(with: head)
                    } else {
                        self.fail(with: SafeFetchError.invalidResponse)
                    }
                    return
                }
                self.receiveNext()
            }
        }

        private func processReceived(_ data: Data) throws {
            if parsedHead == nil {
                headerBuffer.append(data)
                guard let parsed = try SafeHTTPResponseHead.parse(from: headerBuffer) else {
                    return
                }
                let remainder = Data(headerBuffer[parsed.bodyStartIndex...])
                headerBuffer.removeAll(keepingCapacity: false)
                parsedHead = parsed.head

                let action = try onHeaders(parsed.head)
                switch action {
                case .stopForRedirect, .stopWithoutBody:
                    succeed(with: parsed.head)
                    return
                case .streamBody:
                    if parsed.head.isChunkedTransferEncoding {
                        chunkedDecoder = HTTPChunkedBodyDecoder(maximumBytes: request.maximumBytes)
                    } else {
                        expectedBodyLength = parsed.head.contentLength
                        if expectedBodyLength == 0 {
                            guard remainder.isEmpty else { throw SafeFetchError.invalidResponse }
                            succeed(with: parsed.head)
                            return
                        }
                    }
                    if !remainder.isEmpty {
                        try processBodyBytes(remainder)
                    }
                }
            } else {
                try processBodyBytes(data)
            }
        }

        private func processBodyBytes(_ data: Data) throws {
            if var decoder = chunkedDecoder {
                try decoder.feed(data) { slice in
                    receivedBodyBytes += Int64(slice.count)
                    try onBodyChunk(slice)
                }
                chunkedDecoder = decoder
                if decoder.isFinished, let head = parsedHead {
                    succeed(with: head)
                }
                return
            }

            let count = Int64(data.count)
            if let expectedBodyLength, count > expectedBodyLength - receivedBodyBytes {
                throw SafeFetchError.invalidResponse
            }
            guard count <= request.maximumBytes - receivedBodyBytes else {
                throw SafeFetchError.responseTooLarge(maximumBytes: request.maximumBytes)
            }
            receivedBodyBytes += count
            try onBodyChunk(data)
            if let expectedBodyLength, receivedBodyBytes >= expectedBodyLength, let head = parsedHead {
                succeed(with: head)
            }
        }

        private func isCleanCompletionAtEOF() -> Bool {
            if let decoder = chunkedDecoder {
                return decoder.isFinished
            }
            if let expectedBodyLength {
                return receivedBodyBytes >= expectedBodyLength
            }
            return true
        }

        private func succeed(with head: SafeHTTPResponseHead) {
            guard !didFinish else { return }
            didFinish = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation?.resume(returning: head)
            continuation = nil
        }

        private func fail(with error: Error) {
            guard !didFinish else { return }
            didFinish = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            if request.method == "POST", let head = parsedHead, (300..<600).contains(head.statusCode) {
                // The response head confirms rejection even if its explanatory body is lost.
                continuation?.resume(returning: head)
            } else {
                continuation?.resume(throwing: SafeHTTPTransport.transmissionFailure(
                    error, method: request.method, transmissionStarted: transmissionStarted
                ))
            }
            continuation = nil
        }
    }
}
#endif

/// Builds process arguments and private stdin `--config -` input for `curl` so URLs
/// (including signed Discord attachment tokens) and referers never appear in `argv`.
package enum CurlPinnedConfig: Sendable {
    package static func arguments(for request: SafeHTTPHopRequest, address: SafeResolvedAddress) -> [String] {
        let port = request.url.port ?? (request.url.scheme?.lowercased() == "https" ? 443 : 80)
        let host = address.family == .ipv6 ? "[\(address.addressString)]" : address.addressString
        var arguments = [
            "--disable", "--silent", "--globoff", "--http1.1", "--proto", "=http,https",
            "--noproxy", "*", "--connect-to", "::\(host):\(port)", "--include", "--raw", "--no-buffer",
            "--max-time", String(max(request.timeout, 0.001)),
            "--config", "-",
        ]
        if request.acceptEncodingIdentity {
            arguments += ["--header", "Accept-Encoding: identity"]
        }
        return arguments
    }

    package static func standardInputConfig(for request: SafeHTTPHopRequest) throws -> Data {
        var lines: [String] = []
        if let referer = request.referer {
            guard let escapedReferer = escapeConfigValue(referer) else {
                throw SafeFetchError.invalidURL
            }
            lines.append("referer = \"\(escapedReferer)\"")
        }
        for header in request.additionalHeaders {
            guard let escapedHeader = escapeConfigValue("\(header.name): \(header.value)") else {
                throw SafeFetchError.invalidURL
            }
            lines.append("header = \"\(escapedHeader)\"")
        }
        guard let escapedURL = escapeConfigValue(request.url.absoluteString) else {
            throw SafeFetchError.invalidURL
        }
        lines.append("url = \"\(escapedURL)\"")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func escapeConfigValue(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        return raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// The system curl supports connecting to a numeric address independently of TLS
// hostname verification and SNI. Each invocation performs exactly one HTTP hop.
#if !canImport(Network)
private enum CurlPinnedTransport {
    static func executeHop(
        _ request: SafeHTTPHopRequest,
        onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead {
        guard let address = request.resolvedAddresses.first, address.isAllowed(allowLoopback: request.allowLoopback)
        else { throw SafeFetchError.disallowedAddress }
        let configData = try CurlPinnedConfig.standardInputConfig(for: request)
        let process = Process()
        #if os(Windows)
        var directory = [WCHAR](repeating: 0, count: 32768)
        let capacity = UINT(directory.count)
        let length = Int(GetSystemDirectoryW(&directory, capacity))
        guard length > 0, length < directory.count else { throw SafeFetchError.networkFailure("Missing system directory.") }
        process.executableURL = URL(fileURLWithPath: String(decoding: directory.prefix(length), as: UTF16.self))
            .appendingPathComponent("curl.exe")
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        #endif
        let pipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = pipe
        process.standardInput = stdinPipe
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        guard request.deadline > .now else { throw SafeFetchError.timedOut }
        process.arguments = CurlPinnedConfig.arguments(for: request, address: address)
        try process.run()
        try? stdinPipe.fileHandleForReading.close()
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: configData)
            try stdinPipe.fileHandleForWriting.close()
        } catch {
            try? stdinPipe.fileHandleForWriting.close()
            abort(process)
            throw SafeFetchError.networkFailure("Failed to deliver request configuration to curl.")
        }
        return try await withTaskCancellationHandler {
            let head: SafeHTTPResponseHead = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(with: Result {
                        try readResponse(process, pipe: pipe, request: request, onHeaders: onHeaders, onBodyChunk: onBodyChunk)
                    })
                }
            }
            try Task.checkCancellation()
            return head
        } onCancel: {
            abort(process)
        }
    }

    /// Terminates an in-flight `curl` subprocess even when the host inherited a blocked `SIGTERM` mask on Linux.
    private static func abort(_ process: Process) {
        guard process.isRunning else { return }
        #if os(Windows)
        process.terminate()
        #else
        let pid = process.processIdentifier
        if pid > 0 {
            _ = kill(pid, SIGKILL)
        } else {
            process.terminate()
        }
        #endif
    }

    private static func readResponse(
        _ process: Process, pipe: Pipe, request: SafeHTTPHopRequest,
        onHeaders: (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction, onBodyChunk: (Data) throws -> Void
    ) throws -> SafeHTTPResponseHead {
        defer {
            try? pipe.fileHandleForReading.close()
            abort(process)
            process.waitUntilExit()
        }
        var buffer = Data()
        var head: SafeHTTPResponseHead?
        var decoder: HTTPChunkedBodyDecoder?
        var count: Int64 = 0
        while let data = try readAvailableBytes(from: pipe.fileHandleForReading, maximumCount: 65536), !data.isEmpty {
            var body = data
            if head == nil {
                buffer.append(data)
                guard let parsed = try SafeHTTPResponseHead.parse(from: buffer) else { continue }
                head = parsed.head
                guard try onHeaders(parsed.head) == .streamBody else { return parsed.head }
                if parsed.head.isChunkedTransferEncoding { decoder = HTTPChunkedBodyDecoder(maximumBytes: request.maximumBytes) }
                body = buffer[parsed.bodyStartIndex...]
                buffer = Data()
            }
            if decoder != nil {
                try decoder?.feed(body, emit: onBodyChunk)
                continue
            }
            guard Int64(body.count) <= request.maximumBytes - count else {
                throw SafeFetchError.responseTooLarge(maximumBytes: request.maximumBytes)
            }
            count += Int64(body.count)
            if !body.isEmpty { try onBodyChunk(body) }
        }
        process.waitUntilExit()
        if process.terminationStatus == 28 { throw SafeFetchError.timedOut }
        guard process.terminationStatus == 0, let head, decoder?.isFinished != false,
              head.contentLength.map({ $0 == count }) ?? true
        else { throw SafeFetchError.networkFailure("Incomplete HTTP transfer.") }
        return head
    }
}
#endif
