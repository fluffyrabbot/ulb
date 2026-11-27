// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Resolves HTTP/HTTPS redirect chains safely without reading response bodies, enforcing
/// `SafeFetch` SSRF, DNS-pinning, and HTTPS downgrade-blocking invariants.
public struct SafeRedirectResolver: Sendable {
    public static let defaultTimeout: TimeInterval = 6
    public static let defaultMaximumRedirects = 5

    private static let bodylessCompletionStatuses: Set<Int> = {
        var statuses = Set(200...299)
        statuses.formUnion([403, 405, 429])
        statuses.formUnion(500...599)
        return statuses
    }()

    public let allowLoopback: Bool
    public let timeout: TimeInterval
    public let maximumRedirects: Int

    private let resolveAddresses: SafeHTTPTransport.ResolveAddresses
    private let executeHop: SafeHTTPTransport.HopExecutor?

    public init(
        allowLoopback: Bool = false,
        timeout: TimeInterval = Self.defaultTimeout,
        maximumRedirects: Int = Self.defaultMaximumRedirects
    ) {
        self.allowLoopback = allowLoopback
        self.timeout = timeout
        self.maximumRedirects = maximumRedirects
        self.resolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:)
        self.executeHop = nil
    }

    package init(
        allowLoopback: Bool = false,
        timeout: TimeInterval = Self.defaultTimeout,
        maximumRedirects: Int = Self.defaultMaximumRedirects,
        resolveAddresses: @escaping SafeHTTPTransport.ResolveAddresses = SafeAddressValidator.resolveAllowedAddresses(for:allowLoopback:),
        executeHop: SafeHTTPTransport.HopExecutor? = nil
    ) {
        self.allowLoopback = allowLoopback
        self.timeout = timeout
        self.maximumRedirects = maximumRedirects
        self.resolveAddresses = resolveAddresses
        self.executeHop = executeHop
    }

    /// Follows redirects for `url` up to `maximumRedirects` without downloading any body bytes,
    /// returning the final destination URL.
    public func resolve(_ url: URL) async throws -> URL {
        let policy = SafeHTTPFetchPolicy(
            allowLoopback: allowLoopback,
            requireHTTPSForNonLoopback: true,
            maximumBytes: 0,
            maximumRedirects: maximumRedirects,
            timeout: timeout,
            acceptEncodingIdentity: true,
            allowedMIMETypes: nil,
            bodylessSuccessStatuses: Self.bodylessCompletionStatuses
        )
        let result = try await SafeHTTPTransport.run(
            url: url,
            policy: policy,
            onBodyChunk: { _ in
                throw SafeFetchError.responseTooLarge(maximumBytes: 0)
            },
            resolveAddresses: resolveAddresses,
            executeHop: executeHop
        )
        return result.finalURL
    }

    /// Resolves known mobile retail shortlinks (`a.co`, `amzn.to`, `etsy.me`, `ebay.us`) when
    /// running in production, returning `nil` for non-shortlinks or any network/SSRF failure.
    public func resolveRetailShortlink(_ url: URL) async -> URL? {
        guard allowLoopback || ProductURLCanonicalizer.isRetailShortlink(url) else { return nil }
        guard let resolved = try? await resolve(url),
              WebURL(resolved) != nil,
              resolved.user() == nil,
              resolved.password() == nil
        else { return nil }
        return resolved
    }
}
