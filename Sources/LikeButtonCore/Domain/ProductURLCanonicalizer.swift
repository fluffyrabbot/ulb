// SPDX-License-Identifier: MIT

import Foundation

/// Marketplace URL canonicalization, retail shortlink identification, and checkout-page guards
/// shared between desktop/browser captures and the Milestone 4 Share Extension.
public enum ProductURLCanonicalizer: Sendable {
    /// Mobile shopping-app shortlink hosts eligible for bounded `SafeFetch` redirect resolution.
    public static let retailShortlinkHosts: Set<String> = [
        "a.co",
        "amzn.to",
        "etsy.me",
        "ebay.us",
    ]

    private static let checkoutPaymentHosts: Set<String> = [
        "checkout.stripe.com",
        "pay.google.com",
        "pay.shopify.com",
        "checkout.shopify.com",
        "checkout.paypal.com",
    ]

    private static let universalTrackingQueryParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "srsltid",
    ]

    private static let universalTrackingQueryPrefixes = ["utm_", "ga_"]

    private static let retailTrackingQueryParameters: Set<String> = [
        "ref", "ref_", "ref_src", "ref_url", "referrer",
        "_pos", "_sid", "_ss", "tag", "linkcode", "camp", "creative", "creativeasin",
        "psc", "qid", "sr", "sprefix", "crid", "dib", "dib_tag",
        "mkcid", "mkrid", "campid", "toolid", "customid", "click_key", "click_sum", "content-id",
    ]

    private static let retailTrackingQueryPrefixes = ["pd_rd_", "pf_rd_", "pr_"]

    /// Whether `url` is an HTTPS/HTTP link on one of the known retail shortlink hosts.
    public static func isRetailShortlink(_ url: URL) -> Bool {
        guard let web = WebURL(url),
              url.user() == nil,
              url.password() == nil
        else { return false }
        return retailShortlinkHosts.contains(web.normalizedSite)
    }

    /// Returns `true` when `url` points to a checkout, cart, billing, or payment surface.
    public static func isCheckoutOrPaymentURL(_ url: URL) -> Bool {
        guard let web = WebURL(url) else { return false }
        let host = CaptureBarConfiguration.normalizeHost(web.host) ?? web.host
        if checkoutPaymentHosts.contains(host) { return true }
        let path = removeDotSegments(url.path(percentEncoded: false))
        if isCheckoutPath(path, onHost: host) {
            return true
        }
        if let fragmentPath = hashRoutePath(from: url),
           isCheckoutPath(removeDotSegments(fragmentPath), onHost: host)
        {
            return true
        }
        return false
    }

    private static func removeDotSegments(_ path: String) -> String {
        guard path.contains("/.") || path == "." || path == ".." else { return path }
        let hasLeadingSlash = path.hasPrefix("/")
        let trailingSlash = path.hasSuffix("/") || path.hasSuffix("/.") || path.hasSuffix("/..")
        var output: [Substring] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
            switch segment {
            case "", ".":
                continue
            case "..":
                if !output.isEmpty { output.removeLast() }
            default:
                output.append(segment)
            }
        }
        var result = (hasLeadingSlash ? "/" : "") + output.joined(separator: "/")
        if trailingSlash && !result.hasSuffix("/") {
            result.append("/")
        }
        return result
    }

    private static func hashRoutePath(from url: URL) -> String? {
        guard var fragment = url.fragment(percentEncoded: false), !fragment.isEmpty else { return nil }
        if fragment.hasPrefix("!") {
            fragment.removeFirst()
        }
        guard fragment.hasPrefix("/") else { return nil }
        if let question = fragment.firstIndex(of: "?") {
            fragment = String(fragment[..<question])
        }
        return fragment
    }

    private static func isCheckoutPath(_ path: String, onHost host: String) -> Bool {
        if (host == "paypal.com" || host == "www.paypal.com"),
           path.wholeMatch(of: /^\/(?:checkoutnow|webapps\/hermes|cgi-bin\/webscr)(?:\/.*)?$/.ignoresCase()) != nil
        {
            return true
        }
        if host.wholeMatch(of: /^(?:www\.|m\.|smile\.)?amazon\.[a-z]{2,3}(?:\.[a-z]{2})?$/) != nil,
           path.wholeMatch(of: /^\/gp\/(?:buy|cart|checkout|aw\/c)(?:\/.*)?$/.ignoresCase()) != nil
        {
            return true
        }
        if path.wholeMatch(of: /^\/\d+\/checkouts(?:\/.*)?$/.ignoresCase()) != nil {
            return true
        }
        return path.wholeMatch(
            of: /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/){0,2}(?:checkout|checkouts|cart|carts|basket|bag|payment|payments|pay|billing|order-confirmation|orders\/checkout)(?:\/.*)?$/.ignoresCase()
        ) != nil
    }

    /// Canonicalizes Amazon, Etsy, eBay, Shopify, and tracking-laden store product URLs while
    /// preserving meaningful variant query parameters (such as `?variant=` and eBay `?var=`).
    public static func canonicalize(_ url: URL, stripFragment: Bool = false) -> URL {
        guard let web = WebURL(url),
              url.user() == nil,
              url.password() == nil
        else { return url }
        let host = CaptureBarConfiguration.normalizeHost(web.host) ?? web.host
        let path = url.path(percentEncoded: false)

        if let amazonMatch = host.wholeMatch(of: /^(?:www\.|m\.|smile\.)?amazon\.([a-z]{2,3}(?:\.[a-z]{2})?)$/) {
            if let asinMatch = path.firstMatch(of: /(?:\/dp\/|\/gp\/product\/|\/gp\/aw\/d\/|\/d\/[^\/]+\/)([A-Z0-9]{10})(?:\/|$)/.ignoresCase()) {
                let asin = String(asinMatch.1).uppercased()
                if let canonical = URL(string: "https://www.amazon.\(amazonMatch.1)/dp/\(asin)"),
                   WebURL(canonical) != nil
                {
                    return canonical
                }
            }
        }

        if host == "etsy.com" || host == "www.etsy.com" || host == "m.etsy.com" {
            if let etsyMatch = path.wholeMatch(of: /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?listing\/(\d+)(?:\/.*)?$/.ignoresCase()) {
                if let canonical = URL(string: "https://www.etsy.com/listing/\(etsyMatch.1)"),
                   WebURL(canonical) != nil
                {
                    return canonical
                }
            }
        }

        if let ebayMatch = host.wholeMatch(of: /^(?:www\.|m\.)?ebay\.([a-z]{2,3}(?:\.[a-z]{2})?)$/) {
            if let itemMatch = path.wholeMatch(of: /^\/itm\/(?:[^\/]+\/)?(\d+)(?:\/.*)?$/.ignoresCase()) {
                var components = URLComponents()
                components.scheme = "https"
                components.host = "www.ebay.\(ebayMatch.1)"
                components.path = "/itm/\(itemMatch.1)"
                // Retailer-variation rule (shared with BrowserExtension/captureProduct.js):
                // case-insensitive `var` name, trim whitespace, strictly ASCII [A-Za-z0-9_-]{1,32},
                // skip invalid values, and keep the first valid value once as `?var=<value>`.
                if let variation = firstValidEbayVariation(in: url) {
                    components.queryItems = [URLQueryItem(name: "var", value: variation)]
                }
                if let canonical = components.url, WebURL(canonical) != nil {
                    return canonical
                }
            }
        }

        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let shopifyMatch = path.wholeMatch(of: /^(\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?)collections\/[^\/]+\/(products\/[^\/]+)\/?$/.ignoresCase())
        let isProductPath = shopifyMatch != nil
            || path.wholeMatch(of: /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?products\/[^\/]+\/?$/.ignoresCase()) != nil
        if let shopifyMatch {
            components.path = "\(shopifyMatch.1)\(shopifyMatch.2)"
        }
        if let items = components.queryItems {
            let filtered = items.filter { !isTrackingQueryParameter($0.name, includeRetailTracking: isProductPath) }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        if let fragment = components.percentEncodedFragment, isHashRoute(fragment) {
            components.percentEncodedFragment = canonicalizeHashRouteFragment(fragment, includeRetailTracking: isProductPath)
        } else if stripFragment || shopifyMatch != nil {
            components.percentEncodedFragment = nil
        }
        if let normalized = components.url, WebURL(normalized) != nil {
            return normalized
        }
        return url
    }

    /// Whether a fragment (without leading `#`) represents an SPA client-side route (`#/` or `#!/`).
    public static func isHashRoute(_ fragment: String) -> Bool {
        fragment.hasPrefix("/") || fragment.hasPrefix("!/")
    }

    /// Strips tracking query parameters embedded inside a percent-encoded SPA `#/...?...`
    /// or `#!/...?...` route fragment while preserving the route path, raw percent-encoding,
    /// literal `+`, bare flags, and meaningful query parameters without throwing/trapping on
    /// decoded characters.
    public static func canonicalizeHashRouteFragment(
        _ percentEncodedFragment: String,
        includeRetailTracking: Bool = false,
        sortQueryItems: Bool = false,
        extraTrackingNames: Set<String> = []
    ) -> String {
        guard isHashRoute(percentEncodedFragment), let question = percentEncodedFragment.firstIndex(of: "?") else {
            return percentEncodedFragment
        }
        let routePath = String(percentEncodedFragment[..<question])
        let rawQuery = String(percentEncodedFragment[percentEncodedFragment.index(after: question)...])
        guard !rawQuery.isEmpty else {
            return routePath
        }
        var kept: [(raw: String, sortKey: String, sortValue: String)] = []
        for pairSub in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
            let pair = String(pairSub)
            let rawName: String
            let rawValue: String?
            if let eq = pair.firstIndex(of: "=") {
                rawName = String(pair[..<eq])
                rawValue = String(pair[pair.index(after: eq)...])
            } else {
                rawName = pair
                rawValue = nil
            }
            let decodedName = rawName.removingPercentEncoding ?? rawName
            let lower = decodedName.lowercased()
            if isTrackingQueryParameter(lower, includeRetailTracking: includeRetailTracking)
                || extraTrackingNames.contains(lower)
            {
                continue
            }
            let decodedValue = rawValue.map { $0.removingPercentEncoding ?? $0 } ?? ""
            kept.append((raw: pair, sortKey: decodedName, sortValue: decodedValue))
        }
        if sortQueryItems {
            kept.sort { ($0.sortKey, $0.sortValue) < ($1.sortKey, $1.sortValue) }
        }
        guard !kept.isEmpty else {
            return routePath
        }
        return "\(routePath)?\(kept.map(\.raw).joined(separator: "&"))"
    }

    private static let ebayTrimCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))

    private static func firstValidEbayVariation(in url: URL) -> String? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        for item in items where item.name.lowercased() == "var" {
            guard let raw = item.value else { continue }
            let trimmed = raw.trimmingCharacters(in: ebayTrimCharacters)
            if isValidEbayVariationValue(trimmed) {
                return trimmed
            }
        }
        return nil
    }

    private static func isValidEbayVariationValue(_ value: String) -> Bool {
        let utf8 = value.utf8
        guard !utf8.isEmpty, utf8.count <= 32 else { return false }
        return utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) // 0-9
                || (byte >= 65 && byte <= 90) // A-Z
                || (byte >= 97 && byte <= 122) // a-z
                || byte == 95 // _
                || byte == 45 // -
        }
    }

    private static func isTrackingQueryParameter(_ name: String, includeRetailTracking: Bool) -> Bool {
        let lower = name.lowercased()
        if universalTrackingQueryParameters.contains(lower)
            || universalTrackingQueryPrefixes.contains(where: { lower.hasPrefix($0) })
        {
            return true
        }
        guard includeRetailTracking else { return false }
        return retailTrackingQueryParameters.contains(lower)
            || retailTrackingQueryPrefixes.contains(where: { lower.hasPrefix($0) })
    }
}
