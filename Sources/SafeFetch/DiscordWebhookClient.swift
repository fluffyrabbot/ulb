// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Validated, canonicalized Discord Channel / Thread Webhook URL.
///
/// Accepts `https://discord.com/api/[v10/]webhooks/<snowflake>/<opaque_token>` (normalizing
/// recognized input aliases `ptb.discord.com`, `canary.discord.com`, `discordapp.com` to
/// `discord.com`), preserving at most one validated `thread_id=<snowflake>` query parameter,
/// and rejecting userinfo, ports, fragments, encoded slashes, extra path segments, and
/// unknown or duplicate query keys.
public struct DiscordWebhookURL: Sendable, Equatable, Hashable {
    private static let acceptedInputHosts: Set<String> = [
        "discord.com",
        "ptb.discord.com",
        "canary.discord.com",
        "discordapp.com",
    ]
    private static let maximumTokenLength = 256

    public let webhookID: String
    public let token: String
    public let threadID: String?

    public var hasThreadTarget: Bool { threadID != nil }

    /// Canonical webhook URL stored in Keychain (without `wait=true`, preserving `thread_id`).
    public var canonicalStorageURL: URL {
        var base = "https://discord.com/api/v10/webhooks/\(webhookID)/\(token)"
        if let threadID {
            base += "?thread_id=\(threadID)"
        }
        return URL(string: base)!
    }

    /// Canonical execution URL sent on the wire (`wait=true` + optional `thread_id`).
    public var executionURL: URL {
        var base = "https://discord.com/api/v10/webhooks/\(webhookID)/\(token)?wait=true"
        if let threadID {
            base += "&thread_id=\(threadID)"
        }
        return URL(string: base)!
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let parsed = Self(url: url)
        else { return nil }
        self = parsed
    }

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              let rawHost = components.host?.lowercased(),
              Self.acceptedInputHosts.contains(rawHost)
        else { return nil }

        // Reject ambiguous percent-encoded path separators or backslashes.
        let encodedPath = components.percentEncodedPath
        let lowerEncodedPath = encodedPath.lowercased()
        guard !lowerEncodedPath.contains("%2f"),
              !lowerEncodedPath.contains("%5c"),
              !encodedPath.contains("\\")
        else { return nil }

        let segments = encodedPath.split(separator: "/", omittingEmptySubsequences: false)
        // Expected leading slash -> ["", "api", "webhooks", id, token] or ["", "api", "v10", "webhooks", id, token]
        let webhookID: String
        let token: String
        if segments.count == 5,
           segments[0].isEmpty,
           segments[1].lowercased() == "api",
           segments[2].lowercased() == "webhooks"
        {
            webhookID = String(segments[3])
            token = String(segments[4])
        } else if segments.count == 6,
                  segments[0].isEmpty,
                  segments[1].lowercased() == "api",
                  segments[2].lowercased() == "v10",
                  segments[3].lowercased() == "webhooks"
        {
            webhookID = String(segments[4])
            token = String(segments[5])
        } else {
            return nil
        }

        guard DiscordAddress.isValidSnowflake(webhookID),
              Self.isValidOpaqueToken(token)
        else { return nil }

        var parsedThreadID: String?
        if let queryItems = components.percentEncodedQueryItems {
            var seenKeys: Set<String> = []
            for item in queryItems {
                let lowerKey = item.name.lowercased()
                guard !seenKeys.contains(lowerKey) else { return nil }
                seenKeys.insert(lowerKey)
                switch lowerKey {
                case "thread_id":
                    guard let value = item.value, DiscordAddress.isValidSnowflake(value) else { return nil }
                    parsedThreadID = value
                case "wait":
                    // Allow wait=true/false if copied from a tool, normalized to wait=true on execution.
                    guard item.value == "true" || item.value == "false" else { return nil }
                default:
                    return nil
                }
            }
        }

        self.webhookID = webhookID
        self.token = token
        self.threadID = parsedThreadID
    }

    private static func isValidOpaqueToken(_ token: String) -> Bool {
        guard (1...maximumTokenLength).contains(token.count) else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (0x30...0x39).contains(v) // 0-9
                || (0x41...0x5A).contains(v) // A-Z
                || (0x61...0x7A).contains(v) // a-z
                || v == 0x2D // -
                || v == 0x5F // _
                || v == 0x2E // .
                || v == 0x7E // ~
        }
    }
}

/// Outbound Discord webhook message payload (JSON or up to 4 multipart attachments).
public struct DiscordWebhookPayload: Sendable, Equatable {
    public struct Attachment: Sendable, Equatable {
        public let fileName: String
        public let mimeType: String
        public let data: Data

        public init(fileName: String, mimeType: String, data: Data) {
            self.fileName = fileName
            self.mimeType = mimeType
            self.data = data
        }
    }

    public let content: String?
    public let attachments: [Attachment]

    public init(content: String? = nil, attachments: [Attachment] = []) {
        self.content = content
        self.attachments = attachments
    }
}

/// Typed outcome of a `DiscordWebhookClient` delivery attempt.
public enum DiscordWebhookDeliveryResult: Sendable, Equatable {
    /// HTTP 200 with verified returned message ID and channel ID (`wait=true`).
    case confirmed(messageID: String, channelID: String)
    /// HTTP 429 rate limited; callers must honor `retryAfterSeconds` before any manual retry.
    case rateLimited(retryAfterSeconds: Double, isGlobal: Bool)
    /// HTTP 401/404 with Discord error code `10015` (Unknown Webhook) or `50027` (Invalid Webhook Token).
    case webhookRevoked(code: Int, message: String)
    /// Target channel or thread unavailable (e.g. `10003` Unknown Channel); webhook itself may still be valid.
    case targetChannelUnavailable(code: Int?, message: String)
    /// Pre-flight or HTTP 413 payload size limit exceeded.
    case payloadTooLarge(message: String)
    /// Request failed before transmission or was rejected cleanly without mutating the channel.
    case unsent(reason: String)
    /// Connection dropped or timed out after transmission began; user should check the channel before resending.
    case deliveryUnknown(reason: String)
}

/// Encodes `DiscordWebhookPayload` into strict JSON or RFC 7578 CRLF-delimited `multipart/form-data`
/// with `"allowed_mentions": { "parse": [] }` asserted on every message.
package enum DiscordWebhookWireEncoder: Sendable {
    package static let maximumContentLength = 2_000
    package static let maximumAttachmentsPerMessage = 4
    /// Discord's documented default per-file webhook attachment limit (20 MiB).
    package static let maximumFileBytes = 20 * 1024 * 1024
    /// Total encoded request body budget leaving headroom below Discord's 25 MiB Create Message ceiling.
    package static let maximumRequestBytes = 24 * 1024 * 1024

    package struct EncodedBody: Sendable, Equatable {
        package let contentType: String
        package let body: Data
    }

    package enum EncodingError: Error, Equatable, Sendable {
        case emptyPayload
        case tooManyAttachments
        case fileTooLarge(fileName: String)
        case requestTooLarge
    }

    package static func encode(_ payload: DiscordWebhookPayload, boundary: String? = nil) throws -> EncodedBody {
        let trimmedContent = payload.content.map { String($0.prefix(maximumContentLength)) }
        let hasContent = trimmedContent.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        guard hasContent || !payload.attachments.isEmpty else {
            throw EncodingError.emptyPayload
        }
        guard payload.attachments.count <= maximumAttachmentsPerMessage else {
            throw EncodingError.tooManyAttachments
        }
        for attachment in payload.attachments {
            guard attachment.data.count <= maximumFileBytes else {
                throw EncodingError.fileTooLarge(fileName: attachment.fileName)
            }
        }

        var jsonObject: [String: Any] = [
            "allowed_mentions": ["parse": [String]()],
        ]
        if let trimmedContent, hasContent {
            jsonObject["content"] = trimmedContent
        }

        if payload.attachments.isEmpty {
            let jsonData = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
            guard jsonData.count <= maximumRequestBytes else { throw EncodingError.requestTooLarge }
            return EncodedBody(contentType: "application/json; charset=utf-8", body: jsonData)
        }

        let sanitizedNames: [String] = payload.attachments.enumerated().map { index, attachment in
            sanitizeMultipartFileName(attachment.fileName, fallbackIndex: index)
        }
        jsonObject["attachments"] = sanitizedNames.enumerated().map { index, name in
            ["id": index, "filename": name]
        }
        let payloadJSON = try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])

        let chosenBoundary = chooseBoundary(preferred: boundary, avoiding: [payloadJSON] + payload.attachments.map(\.data))
        var body = Data()
        let crlf = Data("\r\n".utf8)

        // Part 0: payload_json
        body.append(Data("--\(chosenBoundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"payload_json\"\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=utf-8\r\n\r\n".utf8))
        body.append(payloadJSON)
        body.append(crlf)

        // Parts 1..N: files[0], files[1], ...
        for (index, attachment) in payload.attachments.enumerated() {
            let safeName = sanitizedNames[index]
            let safeMime = sanitizeMIMEType(attachment.mimeType)
            body.append(Data("--\(chosenBoundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"files[\(index)]\"; filename=\"\(safeName)\"\r\n".utf8))
            body.append(Data("Content-Type: \(safeMime)\r\n\r\n".utf8))
            body.append(attachment.data)
            body.append(crlf)
        }
        body.append(Data("--\(chosenBoundary)--\r\n".utf8))

        guard body.count <= maximumRequestBytes else {
            throw EncodingError.requestTooLarge
        }
        return EncodedBody(
            contentType: "multipart/form-data; boundary=\(chosenBoundary)",
            body: body
        )
    }

    private static func chooseBoundary(preferred: String?, avoiding payloads: [Data]) -> String {
        if let preferred, !preferred.isEmpty {
            let marker = Data(preferred.utf8)
            if payloads.allSatisfy({ $0.range(of: marker) == nil }) {
                return preferred
            }
        }
        while true {
            let candidate = "ULBWebhookBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            let marker = Data(candidate.utf8)
            if payloads.allSatisfy({ $0.range(of: marker) == nil }) {
                return candidate
            }
        }
    }

    private static func sanitizeMultipartFileName(_ raw: String, fallbackIndex: Int) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let cleaned = base.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
                && scalar != "\"" && scalar != "\\" && scalar != "/" && scalar != "\r" && scalar != "\n"
        }
        let result = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? "attachment-\(fallbackIndex).bin" : String(result.prefix(120))
    }

    private static func sanitizeMIMEType(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (0x30...0x39).contains(v) || (0x61...0x7A).contains(v)
                || v == 0x2F || v == 0x2D || v == 0x2E || v == 0x2B
        }
        return (!trimmed.isEmpty && trimmed.contains("/") && allowed) ? trimmed : "application/octet-stream"
    }
}

/// SSRF-hardened, non-redirecting Discord Channel / Thread Webhook client.
///
/// Always uses `wait=true`, IP-pinned Darwin TLS (`NWConnection`, never `curl` subprocesses),
/// `allowLoopback = false` in production, `maximumRedirects = 0`, and Discord's documented
/// `DiscordBot (<projectURL>, <version>)` User-Agent.
public struct DiscordWebhookClient: Sendable {
    public static let defaultTimeout: TimeInterval = 20
    public static let maximumResponseBytes: Int64 = 256 * 1024
    public static let projectURL = "https://github.com/fluffyrabbot/ulb"
    public static let maximumFileBytes = DiscordWebhookWireEncoder.maximumFileBytes
    public static let maximumRequestBytes = DiscordWebhookWireEncoder.maximumRequestBytes

    public let appVersion: String
    public let timeout: TimeInterval

    private let resolveAddresses: SafeHTTPTransport.ResolveAddresses
    private let executeHop: SafeHTTPTransport.HopExecutor?

    public init(appVersion: String = "1.0", timeout: TimeInterval = defaultTimeout) {
        self.appVersion = appVersion
        self.timeout = timeout
        self.resolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:)
        self.executeHop = nil
    }

    package init(
        appVersion: String = "1.0",
        timeout: TimeInterval = defaultTimeout,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil
    ) {
        self.appVersion = appVersion
        self.timeout = timeout
        self.resolveAddresses = resolveAddresses
        self.executeHop = executeHop
    }

    public var userAgent: String {
        "DiscordBot (\(Self.projectURL), \(appVersion))"
    }

    /// Sends a single test message (`Universal Like Button webhook connected.`) verifying `wait=true` confirmation.
    public func sendTestMessage(to webhookURL: DiscordWebhookURL) async -> DiscordWebhookDeliveryResult {
        await send(DiscordWebhookPayload(content: "Universal Like Button webhook connected."), to: webhookURL)
    }

    /// Sends `payload` to `webhookURL` with `wait=true`, zero redirects, and strict public-IP pinning.
    public func send(
        _ payload: DiscordWebhookPayload,
        to webhookURL: DiscordWebhookURL
    ) async -> DiscordWebhookDeliveryResult {
        let encoded: DiscordWebhookWireEncoder.EncodedBody
        do {
            encoded = try DiscordWebhookWireEncoder.encode(payload)
        } catch DiscordWebhookWireEncoder.EncodingError.fileTooLarge(let name) {
            return .payloadTooLarge(message: "\(name) exceeds the 20 MiB Discord webhook attachment limit.")
        } catch DiscordWebhookWireEncoder.EncodingError.requestTooLarge {
            return .payloadTooLarge(message: "The message and attachments exceed the 24 MiB request limit.")
        } catch DiscordWebhookWireEncoder.EncodingError.tooManyAttachments {
            return .unsent(reason: "At most 4 attachments can be sent in one Discord message.")
        } catch {
            return .unsent(reason: "There is nothing to send.")
        }

        final class ResponseCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private let limit: Int

            init(limit: Int) { self.limit = limit }

            func append(_ chunk: Data) throws {
                try lock.withLock {
                    guard data.count + chunk.count <= limit else {
                        throw SafeFetchError.responseTooLarge(maximumBytes: Int64(limit))
                    }
                    data.append(chunk)
                }
            }

            func snapshot() -> Data { lock.withLock { data } }
        }

        let collector = ResponseCollector(limit: Int(Self.maximumResponseBytes))
        let head: SafeHTTPResponseHead
        do {
            let runner: SafeHTTPTransport.HopExecutor
            if let executeHop {
                runner = executeHop
            } else {
                #if canImport(Network)
                runner = DarwinPinnedTransport.executeHop
                #else
                return .unsent(reason: "Outbound Discord webhooks are not supported on this platform transport.")
                #endif
            }
            let targetURL = webhookURL.executionURL
            let policy = SafeHTTPFetchPolicy(
                allowLoopback: false, requireHTTPSForNonLoopback: true,
                maximumBytes: Self.maximumResponseBytes, maximumRedirects: 0, timeout: timeout
            )
            guard timeout.isFinite, timeout > 0 else { throw SafeFetchError.timedOut }
            let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
            let addresses = try await SafeHTTPTransport.validatedHop(
                targetURL, policy: policy, deadline: deadline, using: resolveAddresses
            )
            let hopRequest = SafeHTTPHopRequest(
                url: targetURL, resolvedAddresses: addresses, acceptEncodingIdentity: true,
                referer: nil, timeout: timeout, maximumBytes: Self.maximumResponseBytes,
                allowLoopback: false, method: "POST", contentType: encoded.contentType,
                userAgent: userAgent, body: encoded.body, deadline: deadline
            )
            head = try await runner(
                hopRequest,
                { responseHead in
                    // Refuse all 3xx redirects without streaming or replaying body/token.
                    if (300..<400).contains(responseHead.statusCode) {
                        return .stopWithoutBody
                    }
                    return .streamBody
                },
                { chunk in try collector.append(chunk) }
            )
        } catch SafeFetchError.deliveryUnknown(let detail) {
            return .deliveryUnknown(reason: detail)
        } catch {
            return .unsent(reason: error.localizedDescription)
        }

        return interpretResponse(head: head, body: collector.snapshot(), expectedThreadID: webhookURL.threadID)
    }

    private func interpretResponse(
        head: SafeHTTPResponseHead,
        body: Data,
        expectedThreadID: String?
    ) -> DiscordWebhookDeliveryResult {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let errorCode = json?["code"] as? Int
        let errorMessage = (json?["message"] as? String) ?? "HTTP \(head.statusCode)"

        switch head.statusCode {
        case 200:
            guard let messageID = json?["id"] as? String,
                  DiscordAddress.isValidSnowflake(messageID),
                  let channelID = json?["channel_id"] as? String,
                  DiscordAddress.isValidSnowflake(channelID)
            else {
                return .deliveryUnknown(reason: "Discord returned HTTP 200 without a verifiable message ID.")
            }
            if let expectedThreadID, channelID != expectedThreadID {
                return .deliveryUnknown(reason: "Discord confirmed a message in a different channel than the configured thread.")
            }
            return .confirmed(messageID: messageID, channelID: channelID)

        case 204:
            return .deliveryUnknown(reason: "Discord returned HTTP 204 without confirmation metadata.")

        case 300..<400:
            return .unsent(reason: "Discord returned an unexpected redirect. Webhook delivery was refused.")

        case 429:
            let jsonRetry = (json?["retry_after"] as? NSNumber)?.doubleValue
            let headerRetry = head.headerValue(named: "retry-after").flatMap(Double.init)
                ?? head.headerValue(named: "x-ratelimit-reset-after").flatMap(Double.init)
            let retryAfter = max(0.1, jsonRetry ?? headerRetry ?? 5.0)
            let isGlobal = (json?["global"] as? Bool)
                ?? (head.headerValue(named: "x-ratelimit-scope")?.lowercased() == "global")
            return .rateLimited(retryAfterSeconds: retryAfter, isGlobal: isGlobal)

        case 413:
            return .payloadTooLarge(message: errorMessage)

        case 401, 404:
            if errorCode == 10015 || errorCode == 50027 {
                return .webhookRevoked(code: errorCode ?? head.statusCode, message: errorMessage)
            }
            if errorCode == 10003 || errorCode == 10008 || errorCode == 50083 {
                return .targetChannelUnavailable(code: errorCode, message: errorMessage)
            }
            return .unsent(reason: errorMessage)

        default:
            if errorCode == 10003 || errorCode == 50083 {
                return .targetChannelUnavailable(code: errorCode, message: errorMessage)
            }
            return .unsent(reason: errorMessage)
        }
    }
}
