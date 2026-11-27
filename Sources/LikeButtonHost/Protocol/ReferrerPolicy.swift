// SPDX-License-Identifier: MIT

import Foundation

/// HTTP referrer policy used by `MediaDownloader` when fetching media on behalf of the browser.
package enum ReferrerPolicy: Sendable {
    /// Computes the `Referer` header for fetching `targetURL` from `pageURL`:
    /// - dropped on HTTPS-to-HTTP downgrades or when `pageURL` is missing,
    /// - full URL (without fragment or credentials) when targeting the same origin,
    /// - origin (`scheme://host[:port]/`) on cross-origin requests.
    package static func referrer(for targetURL: URL, from pageURL: URL?) -> String? {
        guard let pageURL,
              let pageScheme = pageURL.scheme?.lowercased(), let pageHost = pageURL.host()?.lowercased(),
              let targetScheme = targetURL.scheme?.lowercased(), let targetHost = targetURL.host()?.lowercased()
        else { return nil }
        if pageScheme == "https" && targetScheme != "https" { return nil }

        var origin = URLComponents()
        origin.scheme = pageScheme
        origin.host = pageHost
        origin.port = pageURL.port
        origin.path = "/"
        let isSameOrigin = pageScheme == targetScheme && pageHost == targetHost
            && effectivePort(of: pageURL) == effectivePort(of: targetURL)
        guard isSameOrigin, var page = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) else {
            return origin.string
        }
        page.fragment = nil
        page.user = nil
        page.password = nil
        return page.string
    }

    private static func effectivePort(of url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }
}
