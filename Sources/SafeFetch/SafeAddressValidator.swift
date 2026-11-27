// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import CWindowsHost
#endif

/// A validated IP address resolved for an outbound HTTP(S) connection.
public struct SafeResolvedAddress: Sendable, Equatable, Hashable {
    public enum Family: Sendable, Equatable, Hashable {
        case ipv4
        case ipv6
    }

    public let family: Family
    public let bytes: [UInt8]

    public init?(family: Family, bytes: [UInt8]) {
        switch family {
        case .ipv4:
            guard bytes.count == 4 else { return nil }
        case .ipv6:
            guard bytes.count == 16 else { return nil }
        }
        self.family = family
        self.bytes = bytes
    }

    public var addressString: String {
        switch family {
        case .ipv4: SafeAddressValidator.formatIPv4(bytes)
        case .ipv6: SafeAddressValidator.formatIPv6(bytes)
        }
    }

    public var isLoopback: Bool {
        switch family {
        case .ipv4: SafeAddressValidator.isLoopbackIPv4(bytes)
        case .ipv6: SafeAddressValidator.isLoopbackIPv6(bytes)
        }
    }

    public func isAllowed(allowLoopback: Bool) -> Bool {
        switch family {
        case .ipv4: SafeAddressValidator.isAllowedIPv4(bytes, allowLoopback: allowLoopback)
        case .ipv6: SafeAddressValidator.isAllowedIPv6(bytes, allowLoopback: allowLoopback)
        }
    }
}

/// Shared SSRF, IP range, DNS resolution, and redirect policy validator used across
/// `SafeWebFetcher` and `MediaDownloader`.
public enum SafeAddressValidator: Sendable {
    /// Whether `url` is safe to fetch for media/general requests: external reactions enforce
    /// HTTPS + their CDN allowlist; general fetches require http/https and block private,
    /// link-local, metadata, reserved, and `.local`/`.internal` hosts (and loopback unless
    /// `allowLoopback` is enabled for tests).
    public static func isAllowedAddress(
        _ url: URL,
        externalReaction: ExternalReaction? = nil,
        media: BrowserMedia = .image,
        allowLoopback: Bool = false
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = normalizedHost(of: url)
        else { return false }

        if let externalReaction, externalReaction.copy(of: media, at: url) == nil { return false }
        if let ipv4 = parseIPv4(host) {
            return isAllowedIPv4(ipv4, allowLoopback: allowLoopback)
        }
        if host.contains(":") {
            guard let ipv6 = parseIPv6(host) else { return false }
            return isAllowedIPv6(ipv6, allowLoopback: allowLoopback)
        }
        if host == "localhost" || host.hasSuffix(".localhost") {
            return allowLoopback
        }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return false
        }
        return true
    }

    /// Whether `url` is safe for web/link fetching: enforces `https://` strictly in
    /// production (`allowLoopback == false`) and permits `http://` only for loopback hosts
    /// when `allowLoopback == true` for local test servers.
    public static func isAllowedWebAddress(_ url: URL, allowLoopback: Bool = false) -> Bool {
        guard isAllowedAddress(url, allowLoopback: allowLoopback),
              let scheme = url.scheme?.lowercased()
        else { return false }
        if scheme == "https" {
            return true
        }
        guard scheme == "http", allowLoopback else {
            return false
        }
        return isLoopbackHost(url)
    }

    /// Validates a redirect hop from `previousURL` (or an earlier HTTPS hop) to `nextURL`.
    /// Blocks all `https://` -> `http://` (or non-HTTPS) downgrades in addition to address policy.
    public static func isAllowedRedirect(
        from previousURL: URL,
        to nextURL: URL,
        hadHTTPSHop: Bool = false,
        externalReaction: ExternalReaction? = nil,
        media: BrowserMedia = .image,
        allowLoopback: Bool = false,
        requireHTTPSForNonLoopback: Bool = false
    ) -> Bool {
        let wasHTTPS = hadHTTPSHop || previousURL.scheme?.lowercased() == "https"
        if wasHTTPS, nextURL.scheme?.lowercased() != "https" {
            return false
        }
        if requireHTTPSForNonLoopback, !isAllowedWebAddress(nextURL, allowLoopback: allowLoopback) { return false }
        return isAllowedAddress(nextURL, externalReaction: externalReaction, media: media, allowLoopback: allowLoopback)
    }

    /// Returns `true` when `url`'s host is an explicit loopback literal or `localhost` / `*.localhost`.
    public static func isLoopbackHost(_ url: URL) -> Bool {
        guard let host = normalizedHost(of: url) else { return false }
        if let ipv4 = parseIPv4(host) {
            return isLoopbackIPv4(ipv4)
        }
        if host.contains(":") {
            guard let ipv6 = parseIPv6(host) else { return false }
            return isLoopbackIPv6(ipv6)
        }
        return host == "localhost" || host.hasSuffix(".localhost")
    }

    public static func isAllowedIPv4(_ bytes: [UInt8], allowLoopback: Bool = false) -> Bool {
        guard bytes.count == 4 else { return false }
        if isLoopbackIPv4(bytes) { return allowLoopback }
        return !isPrivateOrReservedIPv4(bytes)
    }

    public static func isAllowedIPv6(_ bytes: [UInt8], allowLoopback: Bool = false) -> Bool {
        guard bytes.count == 16 else { return false }
        if isLoopbackIPv6(bytes) { return allowLoopback }
        return !isPrivateOrReservedIPv6(bytes)
    }

    public static func isLoopbackIPv4(_ bytes: [UInt8]) -> Bool {
        bytes.count == 4 && bytes[0] == 127
    }

    public static func isPrivateOrReservedIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return true }
        let b0 = bytes[0], b1 = bytes[1], b2 = bytes[2]
        if b0 == 0 || b0 == 10 || b0 == 127 { return true }
        if b0 == 100 && (b1 & 0xC0) == 64 { return true } // 100.64.0.0/10 CGNAT
        if b0 == 169 && b1 == 254 { return true } // 169.254.0.0/16 link-local & cloud metadata
        if b0 == 172 && (16...31).contains(b1) { return true } // 172.16.0.0/12 RFC 1918
        if b0 == 192 && b1 == 0 && b2 == 0 { return true } // 192.0.0.0/24 IETF protocol assignments
        if b0 == 192 && b1 == 0 && b2 == 2 { return true } // 192.0.2.0/24 TEST-NET-1
        if b0 == 192 && b1 == 168 { return true } // 192.168.0.0/16 RFC 1918
        if b0 == 198 && (b1 == 18 || b1 == 19) { return true } // 198.18.0.0/15 benchmarking
        if b0 == 198 && b1 == 51 && b2 == 100 { return true } // 198.51.100.0/24 TEST-NET-2
        if b0 == 203 && b1 == 0 && b2 == 113 { return true } // 203.0.113.0/24 TEST-NET-3
        if b0 >= 224 { return true } // multicast + reserved + broadcast
        return false
    }

    public static func isLoopbackIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        if isIPv4Mapped(bytes) {
            return isLoopbackIPv4(Array(bytes[12..<16]))
        }
        return false
    }

    public static func isPrivateOrReservedIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        if bytes.allSatisfy({ $0 == 0 }) { return true } // ::/128 unspecified
        if isLoopbackIPv6(bytes) { return true }
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return true } // 100::/64 discard
        if (bytes[0] & 0xFE) == 0xFC { return true } // fc00::/7 ULA
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return true } // fec0::/10 deprecated site-local
        if bytes[0] == 0xFF { return true } // ff00::/8 multicast
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return true } // 2001::/32 Teredo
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

    public static func isIPv4Mapped(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16 && bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
    }

    public static func isIPv4Compatible(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16 && bytes[0..<12].allSatisfy({ $0 == 0 })
    }

    public static func isIPv4Translated(_ bytes: [UInt8]) -> Bool {
        bytes.count == 16
            && bytes[0..<8].allSatisfy({ $0 == 0 })
            && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0
    }

    public static func normalizedHost(of url: URL) -> String? {
        guard url.user() == nil, url.password() == nil,
              let rawHost = url.host()?.lowercased(), !rawHost.isEmpty, !rawHost.contains("%"),
              url.port.map({ (1...65535).contains($0) }) ?? true
        else { return nil }
        var host = rawHost
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 95].contains($0) }) else { return nil }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host.isEmpty ? nil : host
    }

    public static func isAllowedPeerAddress(_ rawAddress: String, allowLoopback: Bool = false) -> Bool {
        guard !rawAddress.contains("%") else { return false }
        let stripped = rawAddress.hasPrefix("[") && rawAddress.hasSuffix("]")
            ? String(rawAddress.dropFirst().dropLast()) : rawAddress
        if let ipv4 = parseIPv4(stripped) {
            return isAllowedIPv4(ipv4, allowLoopback: allowLoopback)
        }
        if let ipv6 = parseIPv6(stripped) {
            return isAllowedIPv6(ipv6, allowLoopback: allowLoopback)
        }
        return false
    }

    public static func resolvesOnlyToAllowedAddresses(_ url: URL, allowLoopback: Bool = false) -> Bool {
        resolveAllowedAddresses(for: url, allowLoopback: allowLoopback) != nil
    }

    /// Resolves `url`'s host via the platform resolver (`getaddrinfo` / `windows_resolve_host_addresses`)
    /// and returns the deduplicated addresses only if at least one address resolved and EVERY
    /// returned address passes SSRF policy.
    public static func resolveAllowedAddresses(for url: URL, allowLoopback: Bool = false) -> [SafeResolvedAddress]? {
        guard isAllowedAddress(url, allowLoopback: allowLoopback), let host = normalizedHost(of: url) else { return nil }
        if let ipv4 = parseIPv4(host) {
            guard isAllowedIPv4(ipv4, allowLoopback: allowLoopback),
                  let resolved = SafeResolvedAddress(family: .ipv4, bytes: ipv4)
            else { return nil }
            return [resolved]
        }
        if host.contains(":") {
            guard let ipv6 = parseIPv6(host),
                  isAllowedIPv6(ipv6, allowLoopback: allowLoopback),
                  let resolved = SafeResolvedAddress(family: .ipv6, bytes: ipv6)
            else { return nil }
            return [resolved]
        }
        if (host == "localhost" || host.hasSuffix(".localhost")) && !allowLoopback {
            return nil
        }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return nil
        }

        var collected: [SafeResolvedAddress] = []
        var seen: Set<SafeResolvedAddress> = []

        func appendValidated(_ address: SafeResolvedAddress?) -> Bool {
            guard let address, address.isAllowed(allowLoopback: allowLoopback) else {
                return false
            }
            if seen.insert(address).inserted {
                collected.append(address)
            }
            return true
        }

        #if os(Windows)
        var packed = [UInt8](repeating: 0, count: 4096)
        let total = host.withCString(encodedAs: UTF16.self) { pointer in
            windows_resolve_host_addresses(pointer, &packed, UInt32(packed.count))
        }
        guard total > 0 else { return nil }
        var index = 0
        while index < Int(total) {
            let family = packed[index]
            index += 1
            if family == 4, index + 4 <= Int(total) {
                let ipv4 = Array(packed[index..<(index + 4)])
                index += 4
                guard appendValidated(SafeResolvedAddress(family: .ipv4, bytes: ipv4)) else { return nil }
            } else if family == 6, index + 16 <= Int(total) {
                let ipv6 = Array(packed[index..<(index + 16)])
                index += 16
                guard appendValidated(SafeResolvedAddress(family: .ipv6, bytes: ipv6)) else { return nil }
            } else {
                return nil
            }
        }
        #else
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &results) == 0, let first = results else { return nil }
        defer { freeaddrinfo(first) }

        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ai_next }
            guard let sockaddrPointer = current.pointee.ai_addr else { continue }
            if current.pointee.ai_family == AF_INET,
               current.pointee.ai_addrlen >= socklen_t(MemoryLayout<sockaddr_in>.size) {
                let ipv4 = sockaddrPointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                    withUnsafeBytes(of: pointer.pointee.sin_addr) { Array($0) }
                }
                guard appendValidated(SafeResolvedAddress(family: .ipv4, bytes: ipv4)) else { return nil }
            } else if current.pointee.ai_family == AF_INET6,
                      current.pointee.ai_addrlen >= socklen_t(MemoryLayout<sockaddr_in6>.size) {
                let ipv6 = sockaddrPointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                    withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
                }
                guard appendValidated(SafeResolvedAddress(family: .ipv6, bytes: ipv6)) else { return nil }
            }
        }
        #endif

        return collected.isEmpty ? nil : collected
    }

    public static func parseIPv4(_ host: String) -> [UInt8]? {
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

    public static func parseIPv6(_ host: String) -> [UInt8]? {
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

    public static func formatIPv4(_ bytes: [UInt8]) -> String {
        guard bytes.count == 4 else { return "" }
        return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
    }

    public static func formatIPv6(_ bytes: [UInt8]) -> String {
        guard bytes.count == 16 else { return "" }
        let groups = (0..<8).map { index in
            (UInt16(bytes[index * 2]) << 8) | UInt16(bytes[index * 2 + 1])
        }
        var bestStart = -1
        var bestLength = 0
        var currentStart = -1
        var currentLength = 0
        for (index, group) in groups.enumerated() {
            if group == 0 {
                if currentStart == -1 {
                    currentStart = index
                    currentLength = 1
                } else {
                    currentLength += 1
                }
                if currentLength > bestLength {
                    bestStart = currentStart
                    bestLength = currentLength
                }
            } else {
                currentStart = -1
                currentLength = 0
            }
        }
        if bestLength < 2 {
            return groups.map { String($0, radix: 16) }.joined(separator: ":")
        }
        let left = groups[0..<bestStart].map { String($0, radix: 16) }.joined(separator: ":")
        let right = groups[(bestStart + bestLength)..<8].map { String($0, radix: 16) }.joined(separator: ":")
        return "\(left)::\(right)"
    }
}
