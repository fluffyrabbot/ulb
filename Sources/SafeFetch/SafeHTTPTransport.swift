// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
#if canImport(FoundationNetworking)
import FoundationNetworking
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
            for part in raw.split(separator: ",") {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let value = Int64(trimmed), value >= 0 else { return -1 }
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

    package static func parse(from data: Data) throws -> (head: SafeHTTPResponseHead, bodyStartIndex: Data.Index)? {
        let crlfDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let lfDelimiter = Data([0x0A, 0x0A])
        let delimiterRange: Range<Data.Index>
        let lineSeparator: String
        if let range = data.range(of: crlfDelimiter) {
            delimiterRange = range
            lineSeparator = "\r\n"
        } else if let range = data.range(of: lfDelimiter) {
            delimiterRange = range
            lineSeparator = "\n"
        } else {
            return nil
        }

        let headerData = data[..<delimiterRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1)
        else {
            throw SafeFetchError.invalidResponse
        }

        let lines = headerText.components(separatedBy: lineSeparator)
        guard let statusLine = lines.first, !statusLine.isEmpty else {
            throw SafeFetchError.invalidResponse
        }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard statusParts.count >= 2,
              statusParts[0].uppercased().hasPrefix("HTTP/"),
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
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw SafeFetchError.invalidResponse }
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
    package let timeout: TimeInterval
    package let maximumBytes: Int64
    package let allowLoopback: Bool

    package init(
        url: URL,
        resolvedAddresses: [SafeResolvedAddress],
        acceptEncodingIdentity: Bool,
        referer: String?,
        timeout: TimeInterval,
        maximumBytes: Int64,
        allowLoopback: Bool
    ) {
        self.url = url
        self.resolvedAddresses = resolvedAddresses
        self.acceptEncodingIdentity = acceptEncodingIdentity
        self.referer = referer
        self.timeout = timeout
        self.maximumBytes = maximumBytes
        self.allowLoopback = allowLoopback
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
        bodylessSuccessStatuses: Set<Int> = []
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

    package static func run(
        url initialURL: URL,
        policy: SafeHTTPFetchPolicy,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void,
        resetBody: @escaping @Sendable () throws -> Void = {},
        resolveAddresses: ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: HopExecutor? = nil
    ) async throws -> SafeHTTPFetchResult {
        try validateInitialURL(initialURL, policy: policy)

        var currentURL = initialURL
        var hadHTTPSHop = initialURL.scheme?.lowercased() == "https"
        var redirectCount = 0
        var referer = policy.initialReferer
        let deadline = Date().addingTimeInterval(policy.timeout)
        let runHop = executeHop ?? defaultHopExecutor

        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw SafeFetchError.timedOut
            }
            guard let resolvedAddresses = resolveAddresses(currentURL, policy.allowLoopback),
                  !resolvedAddresses.isEmpty
            else {
                throw SafeFetchError.disallowedAddress
            }

            let hopRequest = SafeHTTPHopRequest(
                url: currentURL,
                resolvedAddresses: resolvedAddresses,
                acceptEncodingIdentity: policy.acceptEncodingIdentity,
                referer: referer,
                timeout: remaining,
                maximumBytes: policy.maximumBytes,
                allowLoopback: policy.allowLoopback
            )

            final class HopState: @unchecked Sendable {
                private let lock = NSLock()
                var headerAction: SafeHTTPHeaderAction?
                var didWriteBody = false

                func setAction(_ action: SafeHTTPHeaderAction) {
                    lock.withLock { headerAction = action }
                }

                func markWroteBody() {
                    lock.withLock { didWriteBody = true }
                }

                func snapshot() -> (action: SafeHTTPHeaderAction?, didWriteBody: Bool) {
                    lock.withLock { (headerAction, didWriteBody) }
                }
            }

            let hopState = HopState()
            let head = try await runHop(
                hopRequest,
                { responseHead in
                    let action = try evaluateHeaders(responseHead, policy: policy)
                    hopState.setAction(action)
                    return action
                },
                { chunk in
                    hopState.markWroteBody()
                    try onBodyChunk(chunk)
                }
            )

            let (recordedAction, didWriteBody) = hopState.snapshot()
            guard let action = recordedAction else {
                throw SafeFetchError.invalidResponse
            }

            switch action {
            case .stopForRedirect:
                if didWriteBody {
                    try resetBody()
                }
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

    private static func validateInitialURL(_ url: URL, policy: SafeHTTPFetchPolicy) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw SafeFetchError.disallowedScheme(url.scheme)
        }
        guard url.host() != nil else {
            throw SafeFetchError.invalidURL
        }
        if let externalReaction = policy.externalReaction {
            guard externalReaction.copy(of: policy.media, at: url) != nil else {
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
        if [301, 302, 303, 307, 308].contains(head.statusCode) {
            return .stopForRedirect
        }
        if policy.bodylessSuccessStatuses.contains(head.statusCode) {
            return .stopWithoutBody
        }
        guard (200..<300).contains(head.statusCode) else {
            throw SafeFetchError.unexpectedStatusCode(head.statusCode)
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
        return URLSessionHopTransport.executeHop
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
    private var buffer = Data()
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
        guard !isFinished else { return }
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        while !isFinished {
            switch state {
            case .readingSizeLine:
                guard let lineEnd = findLineEnd(in: buffer) else {
                    if buffer.count > 4096 {
                        throw SafeFetchError.invalidResponse
                    }
                    return
                }
                let lineData = buffer[..<lineEnd.lineEnd]
                buffer.removeSubrange(..<lineEnd.nextStart)
                guard let line = String(data: lineData, encoding: .ascii) else {
                    throw SafeFetchError.invalidResponse
                }
                let sizeToken = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                    .first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                guard !sizeToken.isEmpty,
                      sizeToken.allSatisfy(\.isHexDigit),
                      let chunkSize = Int(sizeToken, radix: 16),
                      chunkSize >= 0
                else {
                    throw SafeFetchError.invalidResponse
                }
                if chunkSize == 0 {
                    state = .readingTrailers
                } else {
                    let proposed = totalDecoded + Int64(chunkSize)
                    if proposed > maximumBytes {
                        throw SafeFetchError.responseTooLarge(maximumBytes: maximumBytes)
                    }
                    state = .readingData(remaining: chunkSize)
                }

            case .readingData(let remaining):
                guard !buffer.isEmpty else { return }
                let take = min(remaining, buffer.count)
                let slice = Data(buffer.prefix(take))
                buffer.removeFirst(take)
                totalDecoded += Int64(take)
                if totalDecoded > maximumBytes {
                    throw SafeFetchError.responseTooLarge(maximumBytes: maximumBytes)
                }
                try emit(slice)
                let newRemaining = remaining - take
                state = newRemaining == 0 ? .readingChunkCRLF : .readingData(remaining: newRemaining)

            case .readingChunkCRLF:
                if buffer.starts(with: [0x0D, 0x0A]) {
                    buffer.removeFirst(2)
                    state = .readingSizeLine
                } else if buffer.starts(with: [0x0A]) {
                    buffer.removeFirst(1)
                    state = .readingSizeLine
                } else if buffer.count >= 2 {
                    throw SafeFetchError.invalidResponse
                } else {
                    return
                }

            case .readingTrailers:
                guard let lineEnd = findLineEnd(in: buffer) else {
                    if buffer.count > 16_384 {
                        throw SafeFetchError.invalidResponse
                    }
                    return
                }
                let isEmptyLine = lineEnd.lineEnd == buffer.startIndex
                buffer.removeSubrange(..<lineEnd.nextStart)
                if isEmptyLine {
                    state = .finished
                    return
                }

            case .finished:
                return
            }
        }
    }

    private func findLineEnd(in data: Data) -> (lineEnd: Data.Index, nextStart: Data.Index)? {
        guard let lf = data.firstIndex(of: 0x0A) else { return nil }
        if lf > data.startIndex {
            let before = data.index(before: lf)
            if data[before] == 0x0D {
                return (before, data.index(after: lf))
            }
        }
        return (lf, data.index(after: lf))
    }
}

// MARK: - Darwin IP-Pinned NWConnection Transport

#if canImport(Network)
private enum DarwinPinnedTransport {
    private static let maximumHeaderBytes = 64 * 1024

    static func executeHop(
        _ request: SafeHTTPHopRequest,
        onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead {
        var lastError: Error = SafeFetchError.disallowedAddress
        for address in request.resolvedAddresses {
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
                    SecTrustSetPolicies(secTrust, policy)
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
        private var didSendRequest = false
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
            self.continuation = continuation

            let work = DispatchWorkItem { [weak self] in
                self?.fail(with: SafeFetchError.timedOut)
            }
            timeoutWorkItem = work
            queue.asyncAfter(deadline: .now() + request.timeout, execute: work)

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
                guard !didSendRequest else { return }
                guard verifyPeerEndpoint() else {
                    fail(with: SafeFetchError.disallowedAddress)
                    return
                }
                didSendRequest = true
                sendHTTPRequest()
            case .waiting(let error):
                if !didSendRequest {
                    fail(with: ConnectionEstablishFailure(underlying: SafeFetchError.networkFailure(error.localizedDescription)))
                }
            case .failed(let error):
                if !didSendRequest {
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

        private func verifyPeerEndpoint() -> Bool {
            guard let remote = connection.currentPath?.remoteEndpoint else {
                return true
            }
            guard case .hostPort(let remoteHost, _) = remote else {
                return false
            }
            switch remoteHost {
            case .ipv4(let v4):
                let bytes = Array(v4.rawValue)
                return bytes == targetAddress.bytes
                    && SafeAddressValidator.isAllowedIPv4(bytes, allowLoopback: request.allowLoopback)
            case .ipv6(let v6):
                let bytes = Array(v6.rawValue)
                return bytes == targetAddress.bytes
                    && SafeAddressValidator.isAllowedIPv6(bytes, allowLoopback: request.allowLoopback)
            case .name:
                return false
            @unknown default:
                return false
            }
        }

        private func sendHTTPRequest() {
            let safeTarget = sanitizeHeaderValue(requestTarget)
            let safeHost = sanitizeHeaderValue(hostHeader)
            var lines = [
                "GET \(safeTarget) HTTP/1.1",
                "Host: \(safeHost)",
                "User-Agent: UniversalLikeButton/1.0",
                "Connection: close",
            ]
            if request.acceptEncodingIdentity {
                lines.append("Accept-Encoding: identity")
            }
            if let referer = request.referer {
                let cleanReferer = sanitizeHeaderValue(referer)
                if !cleanReferer.isEmpty {
                    lines.append("Referer: \(cleanReferer)")
                }
            }
            let payload = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
            connection.send(content: payload, completion: .contentProcessed { [weak self] error in
                guard let self, !self.didFinish else { return }
                if let error {
                    self.fail(with: SafeFetchError.networkFailure(error.localizedDescription))
                    return
                }
                self.receiveNext()
            })
        }

        private func sanitizeHeaderValue(_ value: String) -> String {
            value.filter { $0 != "\r" && $0 != "\n" && $0 != "\0" }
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
                    if self.parsedHead != nil && self.isCleanCompletionAtEOF() {
                        self.succeed(with: self.parsedHead!)
                    } else {
                        self.fail(with: SafeFetchError.networkFailure(error.localizedDescription))
                    }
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
                if headerBuffer.count > DarwinPinnedTransport.maximumHeaderBytes {
                    throw SafeFetchError.invalidResponse
                }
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

            let slice: Data
            if let expectedBodyLength {
                let remaining = expectedBodyLength - receivedBodyBytes
                if remaining <= 0 {
                    if let head = parsedHead { succeed(with: head) }
                    return
                }
                if Int64(data.count) > remaining {
                    slice = data.prefix(Int(remaining))
                } else {
                    slice = data
                }
            } else {
                slice = data
            }

            let proposed = receivedBodyBytes + Int64(slice.count)
            if proposed > request.maximumBytes {
                throw SafeFetchError.responseTooLarge(maximumBytes: request.maximumBytes)
            }
            receivedBodyBytes = proposed
            if !slice.isEmpty {
                try onBodyChunk(slice)
            }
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
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}
#endif

// MARK: - FoundationNetworking / URLSession Fallback (Linux & Windows)

#if !canImport(Network)
private final class URLSessionHopTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = URLSessionHopTransport()

    private final class ActiveHop {
        let onHeaders: @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction
        let onBodyChunk: @Sendable (Data) throws -> Void
        let maximumBytes: Int64
        var continuation: CheckedContinuation<SafeHTTPResponseHead, Error>?
        var receivedBytes: Int64 = 0
        var head: SafeHTTPResponseHead?
        var action: SafeHTTPHeaderAction?
        var terminalError: Error?

        init(
            maximumBytes: Int64,
            onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
            onBodyChunk: @escaping @Sendable (Data) throws -> Void
        ) {
            self.maximumBytes = maximumBytes
            self.onHeaders = onHeaders
            self.onBodyChunk = onBodyChunk
        }
    }

    private let lock = NSLock()
    private var activeByTaskID: [Int: ActiveHop] = [:]
    private let queue: OperationQueue
    private var session: URLSession!

    private override init() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        self.queue = queue
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    static func executeHop(
        _ request: SafeHTTPHopRequest,
        onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead {
        try await shared.run(request, onHeaders: onHeaders, onBodyChunk: onBodyChunk)
    }

    private func run(
        _ hopRequest: SafeHTTPHopRequest,
        onHeaders: @escaping @Sendable (SafeHTTPResponseHead) throws -> SafeHTTPHeaderAction,
        onBodyChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> SafeHTTPResponseHead {
        var urlRequest = pinnedURLRequest(for: hopRequest)
        urlRequest.timeoutInterval = hopRequest.timeout
        if hopRequest.acceptEncodingIdentity {
            urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        if let referer = hopRequest.referer {
            urlRequest.setValue(referer, forHTTPHeaderField: "Referer")
        }

        let active = ActiveHop(maximumBytes: hopRequest.maximumBytes, onHeaders: onHeaders, onBodyChunk: onBodyChunk)
        let task = session.dataTask(with: urlRequest)
        let taskID = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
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

    /// Pins `http://` URLs directly to the validated resolved IP address while preserving the
    /// `Host` header so `libcurl` does not re-resolve DNS before `connect()`.
    private func pinnedURLRequest(for hopRequest: SafeHTTPHopRequest) -> URLRequest {
        guard hopRequest.url.scheme?.lowercased() == "http",
              let first = hopRequest.resolvedAddresses.first,
              var components = URLComponents(url: hopRequest.url, resolvingAgainstBaseURL: false),
              let originalHost = hopRequest.url.host()
        else {
            return URLRequest(url: hopRequest.url)
        }
        let unbracketedOriginal = originalHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let hostHeaderBase = unbracketedOriginal.contains(":") ? "[\(unbracketedOriginal)]" : unbracketedOriginal
        let hostHeader = hopRequest.url.port.map { "\($0)" != "80" ? "\(hostHeaderBase):\($0)" : hostHeaderBase } ?? hostHeaderBase
        components.percentEncodedHost = first.family == .ipv6 ? "[\(first.addressString)]" : first.addressString
        guard let pinnedURL = components.url else {
            return URLRequest(url: hopRequest.url)
        }
        var request = URLRequest(url: pinnedURL)
        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        return request
    }

    private func lookup(_ taskID: Int) -> ActiveHop? {
        lock.withLock { activeByTaskID[taskID] }
    }

    private func remove(_ taskID: Int) -> ActiveHop? {
        lock.withLock { activeByTaskID.removeValue(forKey: taskID) }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let active = lookup(task.taskIdentifier) {
            let head = responseHead(from: response)
            active.head = head
            do {
                active.action = try active.onHeaders(head)
            } catch {
                active.terminalError = error
            }
        }
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let active = lookup(dataTask.taskIdentifier), active.terminalError == nil else {
            completionHandler(.cancel)
            dataTask.cancel()
            return
        }
        guard let http = response as? HTTPURLResponse else {
            active.terminalError = SafeFetchError.invalidResponse
            completionHandler(.cancel)
            dataTask.cancel()
            return
        }
        let head = responseHead(from: http)
        active.head = head
        do {
            let action = try active.onHeaders(head)
            active.action = action
            switch action {
            case .streamBody:
                completionHandler(.allow)
            case .stopForRedirect, .stopWithoutBody:
                completionHandler(.cancel)
                dataTask.cancel()
            }
        } catch {
            active.terminalError = error
            completionHandler(.cancel)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let active = lookup(dataTask.taskIdentifier),
              active.terminalError == nil,
              active.action == .streamBody
        else { return }
        let proposed = active.receivedBytes + Int64(data.count)
        if proposed > active.maximumBytes {
            active.terminalError = SafeFetchError.responseTooLarge(maximumBytes: active.maximumBytes)
            dataTask.cancel()
            return
        }
        active.receivedBytes = proposed
        do {
            try active.onBodyChunk(data)
        } catch {
            active.terminalError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let active = remove(task.taskIdentifier) else { return }
        if let terminalError = active.terminalError {
            active.continuation?.resume(throwing: terminalError)
        } else if let head = active.head, let action = active.action, action != .streamBody {
            active.continuation?.resume(returning: head)
        } else if let error {
            active.continuation?.resume(throwing: SafeFetchError.networkFailure(error.localizedDescription))
        } else if let head = active.head {
            active.continuation?.resume(returning: head)
        } else {
            active.continuation?.resume(throwing: SafeFetchError.invalidResponse)
        }
        active.continuation = nil
    }

    private func responseHead(from http: HTTPURLResponse) -> SafeHTTPResponseHead {
        let pairs: [(name: String, value: String)] = http.allHeaderFields.compactMap { key, value in
            guard let name = key as? String else { return nil }
            return (name: name, value: String(describing: value))
        }
        return SafeHTTPResponseHead(statusCode: http.statusCode, headers: pairs)
    }
}
#endif
