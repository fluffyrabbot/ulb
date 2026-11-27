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

    private static let trackingQueryParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid",
        "ref", "ref_", "ref_src", "ref_url", "referrer", "source", "srsltid",
        "_pos", "_sid", "_ss", "tag", "linkcode", "camp", "creative", "creativeasin",
        "psc", "qid", "sr", "keywords", "sprefix", "crid", "dib", "dib_tag",
        "mkcid", "mkrid", "campid", "toolid", "customid", "click_key", "click_sum", "content-id",
    ]

    private static let trackingQueryPrefixes = ["utm_", "pd_rd_", "pf_rd_", "ga_", "pr_"]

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
        let host = web.host
        let path = url.path(percentEncoded: false)
        if checkoutPaymentHosts.contains(host) { return true }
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
    /// preserving meaningful variant query parameters (such as `?variant=`).
    public static func canonicalize(_ url: URL) -> URL {
        guard let web = WebURL(url),
              url.user() == nil,
              url.password() == nil
        else { return url }
        let host = web.host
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
                if let canonical = URL(string: "https://www.ebay.\(ebayMatch.1)/itm/\(itemMatch.1)"),
                   WebURL(canonical) != nil
                {
                    return canonical
                }
            }
        }

        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        if let shopifyMatch = path.wholeMatch(of: /^(\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?)collections\/[^\/]+\/(products\/[^\/]+)\/?$/.ignoresCase()) {
            components.path = "\(shopifyMatch.1)\(shopifyMatch.2)"
        }
        if let items = components.queryItems {
            let filtered = items.filter { !isTrackingQueryParameter($0.name) }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        components.fragment = nil
        if let normalized = components.url, WebURL(normalized) != nil {
            return normalized
        }
        return url
    }

    private static func isTrackingQueryParameter(_ name: String) -> Bool {
        let lower = name.lowercased()
        if trackingQueryParameters.contains(lower) { return true }
        return trackingQueryPrefixes.contains { lower.hasPrefix($0) }
    }
}
