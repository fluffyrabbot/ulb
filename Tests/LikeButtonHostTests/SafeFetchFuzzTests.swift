import Foundation
import Testing
@testable import SafeFetch

/// Deterministic SplitMix64 generator for reproducible security fuzzing.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(next() % UInt64(upperBound))
    }

    mutating func nextByte() -> UInt8 {
        UInt8(truncatingIfNeeded: next())
    }

    mutating func pick<T>(_ elements: [T]) -> T {
        elements[nextInt(upperBound: elements.count)]
    }
}

private struct IPv4CIDR {
    let name: String
    let network: UInt32
    let prefixLength: Int
    let isLoopback: Bool

    var hostMask: UInt32 {
        prefixLength == 0 ? 0xFFFF_FFFF : (UInt32(1) << (32 - prefixLength)) - 1
    }

    var firstAddress: UInt32 { network }
    var lastAddress: UInt32 { network | hostMask }

    func sampleAddress(using rng: inout SeededGenerator) -> UInt32 {
        let randomHost = UInt32(truncatingIfNeeded: rng.next()) & hostMask
        return network | randomHost
    }

    static func bytes(of address: UInt32) -> [UInt8] {
        [
            UInt8((address >> 24) & 0xFF),
            UInt8((address >> 16) & 0xFF),
            UInt8((address >> 8) & 0xFF),
            UInt8(address & 0xFF),
        ]
    }
}

@Suite struct SafeFetchFuzzTests {
    private static let reservedIPv4CIDRs: [IPv4CIDR] = [
        IPv4CIDR(name: "0.0.0.0/8", network: 0x0000_0000, prefixLength: 8, isLoopback: false),
        IPv4CIDR(name: "10.0.0.0/8", network: 0x0A00_0000, prefixLength: 8, isLoopback: false),
        IPv4CIDR(name: "100.64.0.0/10", network: 0x6440_0000, prefixLength: 10, isLoopback: false),
        IPv4CIDR(name: "127.0.0.0/8", network: 0x7F00_0000, prefixLength: 8, isLoopback: true),
        IPv4CIDR(name: "169.254.0.0/16", network: 0xA9FE_0000, prefixLength: 16, isLoopback: false),
        IPv4CIDR(name: "172.16.0.0/12", network: 0xAC10_0000, prefixLength: 12, isLoopback: false),
        IPv4CIDR(name: "192.0.0.0/24", network: 0xC000_0000, prefixLength: 24, isLoopback: false),
        IPv4CIDR(name: "192.0.2.0/24", network: 0xC000_0200, prefixLength: 24, isLoopback: false),
        IPv4CIDR(name: "192.168.0.0/16", network: 0xC0A8_0000, prefixLength: 16, isLoopback: false),
        IPv4CIDR(name: "198.18.0.0/15", network: 0xC612_0000, prefixLength: 15, isLoopback: false),
        IPv4CIDR(name: "198.51.100.0/24", network: 0xC633_6400, prefixLength: 24, isLoopback: false),
        IPv4CIDR(name: "203.0.113.0/24", network: 0xCB00_7100, prefixLength: 24, isLoopback: false),
        IPv4CIDR(name: "224.0.0.0/4", network: 0xE000_0000, prefixLength: 4, isLoopback: false),
        IPv4CIDR(name: "240.0.0.0/4", network: 0xF000_0000, prefixLength: 4, isLoopback: false),
    ]

    private static func ipv4Encodings(for address: UInt32) -> [(label: String, literal: String)] {
        let b = IPv4CIDR.bytes(of: address)
        let b0 = UInt32(b[0])
        let b1 = UInt32(b[1])
        let b2 = UInt32(b[2])
        let b3 = UInt32(b[3])

        let dottedDecimal = "\(b[0]).\(b[1]).\(b[2]).\(b[3])"
        let dottedHexLower = String(format: "0x%x.0x%x.0x%x.0x%x", b[0], b[1], b[2], b[3])
        let dottedHexUpper = String(format: "0X%02X.0X%02X.0X%02X.0X%02X", b[0], b[1], b[2], b[3])
        let singleHex = String(format: "0x%08x", address)
        let dottedOctal = "0\(String(b[0], radix: 8)).0\(String(b[1], radix: 8)).0\(String(b[2], radix: 8)).0\(String(b[3], radix: 8))"
        let singleInteger = String(address)
        let twoPartDecimal = "\(b0).\((b1 << 16) | (b2 << 8) | b3)"
        let threePartDecimal = "\(b0).\(b1).\((b2 << 8) | b3)"
        let mixedTwoPartHex = String(format: "0x%02x.0x%06x", b0, (b1 << 16) | (b2 << 8) | b3)
        let mixedThreePartOctal = "0\(String(b0, radix: 8)).\(b1).0x\(String((b2 << 8) | b3, radix: 16))"

        return [
            ("dotted-decimal", dottedDecimal),
            ("dotted-hex-lower", dottedHexLower),
            ("dotted-hex-upper", dottedHexUpper),
            ("single-hex", singleHex),
            ("dotted-octal", dottedOctal),
            ("single-u32", singleInteger),
            ("shorthand-2-part", twoPartDecimal),
            ("shorthand-3-part", threePartDecimal),
            ("mixed-2-part-hex", mixedTwoPartHex),
            ("mixed-3-part-octal", mixedThreePartOctal),
        ]
    }

    // MARK: - 1. Reserved & Private IPv4 CIDR Matrix Across All Encodings

    @Test func blocksAllReservedIPv4CIDRsAcrossAllEncodingsAndAllowsAdjacentPublicAddresses() {
        var rng = SeededGenerator(seed: 0x5AFE_1B04_0000_0001)
        var evaluatedCases = 0

        for cidr in Self.reservedIPv4CIDRs {
            var addresses: [UInt32] = [cidr.firstAddress, cidr.lastAddress]
            if cidr.lastAddress > cidr.firstAddress {
                addresses.append(cidr.firstAddress + 1)
                addresses.append(cidr.lastAddress - 1)
            }
            for _ in 0..<4 {
                addresses.append(cidr.sampleAddress(using: &rng))
            }

            for address in addresses {
                let expectedBytes = IPv4CIDR.bytes(of: address)
                #expect(SafeAddressValidator.isPrivateOrReservedIPv4(expectedBytes), "\(cidr.name) bytes \(expectedBytes)")
                #expect(!SafeAddressValidator.isAllowedIPv4(expectedBytes, allowLoopback: false), "\(cidr.name)")
                #expect(
                    SafeAddressValidator.isAllowedIPv4(expectedBytes, allowLoopback: true) == cidr.isLoopback,
                    "\(cidr.name) allowLoopback mismatch"
                )

                for (encodingLabel, literal) in Self.ipv4Encodings(for: address) {
                    evaluatedCases += 1
                    #expect(
                        SafeAddressValidator.parseIPv4(literal) == expectedBytes,
                        "\(cidr.name) \(encodingLabel) \(literal)"
                    )
                    #expect(
                        !SafeAddressValidator.isAllowedPeerAddress(literal, allowLoopback: false),
                        "\(cidr.name) \(encodingLabel) \(literal)"
                    )
                    #expect(
                        SafeAddressValidator.isAllowedPeerAddress(literal, allowLoopback: true) == cidr.isLoopback,
                        "\(cidr.name) \(encodingLabel) \(literal) allowLoopback"
                    )

                    for candidate in [
                        "https://\(literal)/resource",
                        "http://\(literal):8080/resource",
                        "https://\(literal)./resource",
                    ] {
                        if let url = URL(string: candidate) {
                            #expect(
                                !SafeAddressValidator.isAllowedAddress(url, allowLoopback: false),
                                "\(cidr.name) \(encodingLabel) \(candidate)"
                            )
                            #expect(
                                !SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false),
                                "\(cidr.name) \(encodingLabel) \(candidate)"
                            )
                            if !cidr.isLoopback {
                                #expect(
                                    !SafeAddressValidator.isAllowedAddress(url, allowLoopback: true),
                                    "\(cidr.name) \(encodingLabel) \(candidate) allowLoopback"
                                )
                                #expect(
                                    !SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: true),
                                    "\(cidr.name) \(encodingLabel) \(candidate) allowLoopback"
                                )
                            }
                        }
                    }
                }
            }
        }

        #expect(evaluatedCases >= 1000)

        // Immediately adjacent public IPv4 addresses outside every reserved CIDR remain allowed.
        let publicNeighbors = [
            "1.0.0.1",
            "9.255.255.255",
            "11.0.0.1",
            "100.63.255.255",
            "100.128.0.0",
            "126.255.255.255",
            "128.0.0.1",
            "169.253.255.255",
            "169.255.0.0",
            "172.15.255.255",
            "172.32.0.0",
            "192.0.1.255",
            "192.0.3.0",
            "192.167.255.255",
            "192.169.0.0",
            "198.17.255.255",
            "198.20.0.0",
            "198.51.99.255",
            "198.51.101.0",
            "203.0.112.255",
            "203.0.114.0",
            "223.255.255.255",
        ]
        for host in publicNeighbors {
            let url = URL(string: "https://\(host)/ok")!
            #expect(SafeAddressValidator.isAllowedPeerAddress(host, allowLoopback: false), "public \(host)")
            #expect(SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "public \(host)")
            #expect(SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "public \(host)")
        }
    }

    // MARK: - 2. Reserved & Private IPv6 Ranges, Embedded IPv4, Zones, Brackets, Trailing Dots

    @Test func blocksAllReservedIPv6RangesEmbeddedIPv4ZoneIDsBracketsAndTrailingDots() {
        var rng = SeededGenerator(seed: 0x5AFE_1B06_0000_0002)

        let staticBlockedIPv6: [(literal: String, isLoopback: Bool)] = [
            ("::", false),
            ("0:0:0:0:0:0:0:0", false),
            ("::1", true),
            ("0:0:0:0:0:0:0:1", true),
            ("fc00::", false),
            ("fc00::1", false),
            ("fd00::1", false),
            ("fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false),
            ("fe80::", false),
            ("fe80::1", false),
            ("febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false),
            ("fec0::", false),
            ("fec0::1", false),
            ("feff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false),
            ("ff00::", false),
            ("ff02::1", false),
            ("ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false),
            ("100::", false),
            ("100::1", false),
            ("100::ffff:ffff:ffff:ffff", false),
            ("2001:db8::", false),
            ("2001:db8::1", false),
            ("2001:db8:ffff:ffff:ffff:ffff:ffff:ffff", false),
            ("2001::", false),
            ("2001::1", false),
            ("2001:0:4136:e378:8000:63bf:3fff:fdd2", false),
            ("64:ff9b:1::", false),
            ("64:ff9b:1::1", false),
            ("64:ff9b:1::93.184.216.34", false), // local-use NAT64 always blocked even with public IPv4
        ]

        // Build embedded IPv4-in-IPv6 cases for every reserved IPv4 CIDR.
        var embeddedCases: [(literal: String, isLoopback: Bool)] = []
        for cidr in Self.reservedIPv4CIDRs {
            let sample = cidr.sampleAddress(using: &rng)
            let b = IPv4CIDR.bytes(of: sample)
            let dotted = "\(b[0]).\(b[1]).\(b[2]).\(b[3])"
            let hi = String(format: "%02x%02x", b[0], b[1])
            let lo = String(format: "%02x%02x", b[2], b[3])

            // IPv4-mapped ::ffff:a.b.c.d (only this form carries loopback semantics for 127/8)
            embeddedCases.append(("::ffff:\(dotted)", cidr.isLoopback))
            embeddedCases.append(("::ffff:\(hi):\(lo)", cidr.isLoopback))
            // IPv4-compatible ::a.b.c.d
            embeddedCases.append(("::\(dotted)", false))
            // IPv4-translated ::ffff:0:a.b.c.d
            embeddedCases.append(("::ffff:0:\(dotted)", false))
            embeddedCases.append(("::ffff:0:\(hi):\(lo)", false))
            // Well-known NAT64 64:ff9b::/96
            embeddedCases.append(("64:ff9b::\(dotted)", false))
            embeddedCases.append(("64:ff9b::\(hi):\(lo)", false))
            // 6to4 2002::/16
            embeddedCases.append(("2002:\(hi):\(lo)::1", false))
        }

        let allCases = staticBlockedIPv6 + embeddedCases
        for (literal, isLoopback) in allCases {
            #expect(!SafeAddressValidator.isAllowedPeerAddress(literal, allowLoopback: false), "\(literal)")
            #expect(!SafeAddressValidator.isAllowedPeerAddress("[\(literal)]", allowLoopback: false), "[\(literal)]")
            #expect(!SafeAddressValidator.isAllowedPeerAddress("\(literal)%en0", allowLoopback: false), "\(literal)%en0")
            #expect(!SafeAddressValidator.isAllowedPeerAddress("[\(literal)%en0]", allowLoopback: false), "[\(literal)%en0]")
            #expect(
                SafeAddressValidator.isAllowedPeerAddress(literal, allowLoopback: true) == isLoopback,
                "\(literal) allowLoopback"
            )

            for rawURL in [
                "https://[\(literal)]/path",
                "https://[\(literal)]:443/path",
                "https://[\(literal)%25en0]/path",
                "https://[\(literal)]./path",
            ] {
                if let url = URL(string: rawURL) {
                    #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "\(rawURL)")
                    #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(rawURL)")
                    if !isLoopback {
                        #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: true), "\(rawURL) allowLoopback")
                        #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: true), "\(rawURL) allowLoopback")
                    }
                }
            }
        }

        // Trailing dots on blocked hostnames remain blocked.
        for host in ["localhost.", "localhost..", "sub.localhost.", "printer.local.", "metadata.internal..", "127.0.0.1."] {
            let url = URL(string: "https://\(host)/x")!
            #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "\(host)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(host)")
        }

        // Public IPv6 and public-IPv4-embedded NAT64/6to4/mapped remain allowed.
        for allowed in [
            "https://[2606:2800:220:1:248:1893:25c8:1946]/",
            "https://[2001:4860:4860::8888]/",
            "https://[100:0:0:1::1]/",
            "https://[64:ff9b::93.184.216.34]/",
            "https://[2002:5db8:d822::1]/",
            "https://[::ffff:93.184.216.34]/",
        ] {
            let url = URL(string: allowed)!
            #expect(SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "\(allowed)")
            #expect(SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(allowed)")
        }
    }

    // MARK: - 3. Scheme, Redirect Downgrade & Loopback Gating Matrix

    @Test func enforcesSchemeRedirectDowngradeAndLoopbackGatingMatrix() {
        let disallowedSchemes = [
            "file:///etc/passwd",
            "FILE:///etc/passwd",
            "ftp://example.com/archive.tar",
            "FTP://example.com/archive.tar",
            "data:text/html,<h1>hi</h1>",
            "DATA:text/plain;base64,SGk=",
            "javascript:alert(1)",
            "JavaScript:void(0)",
            "gopher://example.com/1",
            "ws://example.com/socket",
            "wss://example.com/socket",
            "blob:https://example.com/550e8400-e29b-41d4-a716-446655440000",
            "mailto:test@example.com",
            "about:blank",
            "tel:+15551234567",
            "universal-like-button://activate?key=ULB1.a.b",
        ]

        let httpsOrigin = URL(string: "https://example.com/start")!
        let httpOrigin = URL(string: "http://example.com/start")!

        for raw in disallowedSchemes {
            guard let url = URL(string: raw) else { continue }
            #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: true), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: true), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedRedirect(from: httpsOrigin, to: url, allowLoopback: true, requireHTTPSForNonLoopback: false), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedRedirect(from: httpOrigin, to: url, allowLoopback: true, requireHTTPSForNonLoopback: false), "\(raw)")
        }

        // HTTPS -> HTTP downgrade matrix (both direct and via hadHTTPSHop).
        let httpTargets = [
            URL(string: "http://example.com/downgrade")!,
            URL(string: "http://93.184.216.34/downgrade")!,
            URL(string: "http://127.0.0.1:8080/local")!,
            URL(string: "http://localhost:8080/local")!,
            URL(string: "http://[::1]:8080/local")!,
        ]
        for target in httpTargets {
            for allowLoopback in [false, true] {
                for requireHTTPS in [false, true] {
                    #expect(
                        !SafeAddressValidator.isAllowedRedirect(
                            from: httpsOrigin,
                            to: target,
                            hadHTTPSHop: false,
                            allowLoopback: allowLoopback,
                            requireHTTPSForNonLoopback: requireHTTPS
                        ),
                        "direct downgrade to \(target) allowLoopback=\(allowLoopback) requireHTTPS=\(requireHTTPS)"
                    )
                    #expect(
                        !SafeAddressValidator.isAllowedRedirect(
                            from: httpOrigin,
                            to: target,
                            hadHTTPSHop: true,
                            allowLoopback: allowLoopback,
                            requireHTTPSForNonLoopback: requireHTTPS
                        ),
                        "chained downgrade to \(target) allowLoopback=\(allowLoopback) requireHTTPS=\(requireHTTPS)"
                    )
                }
            }
        }

        // Loopback gating: rejected when allowLoopback == false, allowed when allowLoopback == true.
        let loopbackURLs = [
            "http://127.0.0.1:8080/a",
            "https://127.0.0.1/a",
            "http://127.255.255.254:8080/a",
            "http://[::1]:8080/a",
            "https://[::1]/a",
            "http://[::ffff:127.0.0.1]:8080/a",
            "http://localhost:8080/a",
            "https://localhost/a",
            "http://api.localhost:8080/a",
            "https://localhost./a",
        ]
        for raw in loopbackURLs {
            let url = URL(string: raw)!
            #expect(SafeAddressValidator.isLoopbackHost(url), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(raw)")
            #expect(SafeAddressValidator.isAllowedAddress(url, allowLoopback: true), "\(raw)")
            #expect(SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: true), "\(raw)")
        }

        // Non-loopback HTTP is rejected by isAllowedWebAddress even when allowLoopback == true.
        for raw in ["http://example.com/", "http://93.184.216.34/", "http://[2606:2800:220:1:248:1893:25c8:1946]/"] {
            let url = URL(string: raw)!
            #expect(!SafeAddressValidator.isLoopbackHost(url), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: true), "\(raw)")
        }
    }

    // MARK: - 4. Seeded Random Malformed URL & Host Fuzzing (600+ Cases)

    @Test func seededMalformedURLAndHostFuzzingHoldsStrictAllowlistInvariantsWithoutCrashing() {
        var rng = SeededGenerator(seed: 0x5AFE_FE7C_0000_0600)

        let schemes = ["https", "http", "HTTPS", "HTTP", "file", "ftp", "javascript", "data", "ws", "", "http+unix"]
        let hostFragments = [
            "127.0.0.1", "0x7f000001", "0177.0.0.1", "2130706433", "169.254.169.254",
            "10.0.0.1", "192.168.0.1", "172.16.0.1", "192.0.2.1", "198.51.100.1", "203.0.113.1",
            "93.184.216.34", "example.com", "localhost", "a.localhost", "box.local", "meta.internal",
            "[::1]", "[::]", "[fc00::1]", "[fe80::1%25en0]", "[fec0::1]", "[100::1]",
            "[::ffff:127.0.0.1]", "[::ffff:169.254.169.254]", "[64:ff9b::10.0.0.1]", "[2002:7f00:0001::1]",
            "[::1::2]", "[[::1]]", "[::zzzz]", "999.999.999.999", "0xGG.0.0.1", "08.0.0.1",
            "1.2.3.4.5", "...", "", "user:pass@127.0.0.1", "example.com@127.0.0.1",
            "127.0.0.1#example.com", "127.0.0.1?@example.com", "127.0.0.1\\@example.com",
        ]
        let suffixes = ["", ".", "..", ":80", ":443", ":99999", "%25en0", "/a/b", "/../etc/passwd", "?q=1#f"]
        let fuzzAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789.:/[]%@+-_?#\\ \t\r\n")

        let httpsOrigin = URL(string: "https://example.com/root")!
        var totalCases = 0

        for index in 0..<600 {
            totalCases += 1
            let candidate: String
            switch index % 4 {
            case 0:
                let scheme = rng.pick(schemes)
                let host = rng.pick(hostFragments)
                let suffix = rng.pick(suffixes)
                candidate = scheme.isEmpty ? "//\(host)\(suffix)" : "\(scheme)://\(host)\(suffix)"
            case 1:
                // Random mutated host string for parser & peer-address fuzzing
                let length = 1 + rng.nextInt(upperBound: 64)
                let rawHost = String((0..<length).map { _ in rng.pick(fuzzAlphabet) })
                _ = SafeAddressValidator.parseIPv4(rawHost)
                _ = SafeAddressValidator.parseIPv6(rawHost)
                _ = SafeAddressValidator.isAllowedPeerAddress(rawHost, allowLoopback: false)
                _ = SafeAddressValidator.isAllowedPeerAddress(rawHost, allowLoopback: true)
                candidate = "https://\(rawHost)/fuzz"
            case 2:
                // Random 4-byte IPv4 round-trip and policy consistency
                let bytes = (0..<4).map { _ in rng.nextByte() }
                let formatted = SafeAddressValidator.formatIPv4(bytes)
                #expect(SafeAddressValidator.parseIPv4(formatted) == bytes)
                let allowedNoLoop = SafeAddressValidator.isAllowedIPv4(bytes, allowLoopback: false)
                let allowedLoop = SafeAddressValidator.isAllowedIPv4(bytes, allowLoopback: true)
                #expect(SafeAddressValidator.isAllowedPeerAddress(formatted, allowLoopback: false) == allowedNoLoop)
                #expect(SafeAddressValidator.isAllowedPeerAddress(formatted, allowLoopback: true) == allowedLoop)
                if allowedNoLoop {
                    #expect(!SafeAddressValidator.isPrivateOrReservedIPv4(bytes))
                    #expect(!SafeAddressValidator.isLoopbackIPv4(bytes))
                }
                candidate = "https://\(formatted)/v4"
            default:
                // Random 16-byte IPv6 round-trip and policy consistency
                var bytes = (0..<16).map { _ in rng.nextByte() }
                // Bias half the samples toward interesting reserved prefixes
                if rng.nextInt(upperBound: 2) == 0 {
                    let prefixChoice = rng.nextInt(upperBound: 6)
                    switch prefixChoice {
                    case 0: bytes[0] = 0xFC
                    case 1: bytes[0] = 0xFE; bytes[1] = 0x80
                    case 2: bytes[0] = 0xFE; bytes[1] = 0xC0
                    case 3: bytes[0] = 0xFF
                    case 4:
                        for i in 0..<10 { bytes[i] = 0 }
                        bytes[10] = 0xFF; bytes[11] = 0xFF
                    default:
                        bytes[0] = 0x20; bytes[1] = 0x02
                    }
                }
                let formatted = SafeAddressValidator.formatIPv6(bytes)
                #expect(SafeAddressValidator.parseIPv6(formatted) == bytes)
                let allowedNoLoop = SafeAddressValidator.isAllowedIPv6(bytes, allowLoopback: false)
                let allowedLoop = SafeAddressValidator.isAllowedIPv6(bytes, allowLoopback: true)
                #expect(SafeAddressValidator.isAllowedPeerAddress(formatted, allowLoopback: false) == allowedNoLoop)
                #expect(SafeAddressValidator.isAllowedPeerAddress(formatted, allowLoopback: true) == allowedLoop)
                if allowedNoLoop {
                    #expect(!SafeAddressValidator.isPrivateOrReservedIPv6(bytes))
                    #expect(!SafeAddressValidator.isLoopbackIPv6(bytes))
                }
                candidate = "https://[\(formatted)]/v6"
            }

            guard let url = URL(string: candidate) else { continue }
            let scheme = url.scheme?.lowercased()
            let allowedAddr = SafeAddressValidator.isAllowedAddress(url, allowLoopback: false)
            let allowedWeb = SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false)
            let allowedWebLoop = SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: true)
            let isLoop = SafeAddressValidator.isLoopbackHost(url)

            // Strict allowlist invariants
            if allowedWeb {
                #expect(scheme == "https", "allowedWeb must be https: \(candidate)")
                #expect(allowedAddr, "allowedWeb implies allowedAddr: \(candidate)")
                #expect(!isLoop, "allowedWeb(allowLoopback: false) must reject loopback: \(candidate)")
            }
            if allowedWebLoop {
                #expect(scheme == "https" || (scheme == "http" && isLoop), "allowedWebLoop invariant: \(candidate)")
            }
            if allowedAddr {
                #expect(scheme == "http" || scheme == "https", "allowedAddr scheme: \(candidate)")
                let host = SafeAddressValidator.normalizedHost(of: url)
                #expect(host != nil, "allowedAddr requires non-nil host: \(candidate)")
                if let host {
                    #expect(host != "localhost" && !host.hasSuffix(".localhost"))
                    #expect(!host.hasSuffix(".local") && !host.hasSuffix(".internal"))
                    if let v4 = SafeAddressValidator.parseIPv4(host) {
                        #expect(!SafeAddressValidator.isPrivateOrReservedIPv4(v4))
                    } else if host.contains(":") {
                        let v6 = SafeAddressValidator.parseIPv6(host)
                        #expect(v6 != nil)
                        if let v6 {
                            #expect(!SafeAddressValidator.isPrivateOrReservedIPv6(v6))
                        }
                    }
                }
            }
            if scheme != "https" {
                #expect(
                    !SafeAddressValidator.isAllowedRedirect(
                        from: httpsOrigin,
                        to: url,
                        allowLoopback: true,
                        requireHTTPSForNonLoopback: false
                    ),
                    "HTTPS redirect must never accept non-HTTPS \(candidate)"
                )
            }
        }

        #expect(totalCases == 600)
    }
}
