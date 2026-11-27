// SPDX-License-Identifier: MIT

import Foundation

/// Response returned by `SafeWebFetcher` for `2xx` pages and retryable `403`, `429`, and `5xx` statuses.
public struct SafeWebFetchResponse: Sendable, Equatable {
    public var finalURL: URL
    public var statusCode: Int
    public var mimeType: String?
    public var charsetEncoding: String?
    public var retryAfterSeconds: Int?
    public var body: Data

    public init(
        finalURL: URL,
        statusCode: Int,
        mimeType: String? = nil,
        charsetEncoding: String? = nil,
        retryAfterSeconds: Int? = nil,
        body: Data = Data()
    ) {
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.mimeType = mimeType
        self.charsetEncoding = charsetEncoding
        self.retryAfterSeconds = retryAfterSeconds
        self.body = body
    }
}

/// Fetches web pages safely with strict SSRF protection, HTTPS enforcement, redirect
/// downgrade blocking, `Accept-Encoding: identity`, streaming size caps, and MIME allowlisting.
public struct SafeWebFetcher: Sendable {
    public static let defaultMaximumBytes = 2 * 1024 * 1024
    public static let defaultTimeout: TimeInterval = 20
    public static let defaultMaximumRedirects = 5
    public static let allowedMIMETypes: Set<String> = [
        "text/html",
        "application/xhtml+xml",
        "text/plain",
        "text/markdown",
    ]
    private static let retryableStatuses: Set<Int> = {
        var statuses: Set<Int> = [403, 429]
        statuses.formUnion(500...599)
        return statuses
    }()

    public let allowLoopback: Bool
    public let maximumBytes: Int
    public let timeout: TimeInterval
    public let maximumRedirects: Int

    private let resolveAddresses: SafeHTTPTransport.ResolveAddresses
    private let executeHop: SafeHTTPTransport.HopExecutor?
    private let now: @Sendable () -> Date

    public init(
        allowLoopback: Bool = false,
        maximumBytes: Int = Self.defaultMaximumBytes,
        timeout: TimeInterval = Self.defaultTimeout,
        maximumRedirects: Int = Self.defaultMaximumRedirects
    ) {
        self.allowLoopback = allowLoopback
        self.maximumBytes = maximumBytes
        self.timeout = timeout
        self.maximumRedirects = maximumRedirects
        self.resolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:)
        self.executeHop = nil
        self.now = Date.init
    }

    package init(
        allowLoopback: Bool = false,
        maximumBytes: Int = Self.defaultMaximumBytes,
        timeout: TimeInterval = Self.defaultTimeout,
        maximumRedirects: Int = Self.defaultMaximumRedirects,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.allowLoopback = allowLoopback
        self.maximumBytes = maximumBytes
        self.timeout = timeout
        self.maximumRedirects = maximumRedirects
        self.resolveAddresses = resolveAddresses
        self.executeHop = executeHop
        self.now = now
    }

    public func fetch(_ url: URL) async throws -> SafeWebFetchResponse {
        let storage = BodyBuffer(maximumBytes: maximumBytes)
        let policy = SafeHTTPFetchPolicy(
            allowLoopback: allowLoopback,
            requireHTTPSForNonLoopback: true,
            maximumBytes: Int64(maximumBytes),
            maximumRedirects: maximumRedirects,
            timeout: timeout,
            acceptEncodingIdentity: true,
            allowedMIMETypes: Self.allowedMIMETypes,
            bodylessSuccessStatuses: Self.retryableStatuses
        )

        let result = try await SafeHTTPTransport.run(
            url: url,
            policy: policy,
            onBodyChunk: { chunk in try storage.append(chunk) },
            resetBody: { storage.reset() },
            resolveAddresses: resolveAddresses,
            executeHop: executeHop
        )

        let (mimeType, charsetEncoding) = result.head.contentTypeComponents
        let retryAfter = Self.parseRetryAfter(result.head.headerValue(named: "retry-after"), now: now())
        return SafeWebFetchResponse(
            finalURL: result.finalURL,
            statusCode: result.head.statusCode,
            mimeType: mimeType,
            charsetEncoding: charsetEncoding,
            retryAfterSeconds: retryAfter,
            body: result.receivedBody ? storage.snapshot() : Data()
        )
    }

    /// Parses an HTTP `Retry-After` header value as either non-negative integer seconds or an HTTP-date.
    public static func parseRetryAfter(_ rawValue: String?, now: Date = Date()) -> Int? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let seconds = Int(trimmed) {
            return max(0, seconds)
        }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
            "EEE MMM  d HH:mm:ss yyyy",
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return max(0, Int(ceil(date.timeIntervalSince(now))))
            }
        }
        return nil
    }
}

private final class BodyBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private var data = Data()

    init(maximumBytes: Int) {
        self.maximumBytes = maximumBytes
    }

    func append(_ chunk: Data) throws {
        try lock.withLock {
            if data.count + chunk.count > maximumBytes {
                throw SafeFetchError.responseTooLarge(maximumBytes: Int64(maximumBytes))
            }
            data.append(chunk)
        }
    }

    func reset() {
        lock.withLock {
            data.removeAll(keepingCapacity: false)
        }
    }

    func snapshot() -> Data {
        lock.withLock { data }
    }
}
