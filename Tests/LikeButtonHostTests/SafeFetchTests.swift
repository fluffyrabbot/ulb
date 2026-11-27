import Foundation
import Testing
@testable import SafeFetch
import LikeButtonCore
@testable import LikeButtonHost
#if canImport(Network)
import Network
#endif

@Suite struct SafeFetchTests {
    // MARK: - SSRF / Reserved IP / Scheme Policies

    @Test func blocksMissingReservedIPv4AndIPv6RangesAlongWithPrivateNetworks() {
        let blocked = [
            // Newly added reserved ranges
            "https://192.0.2.1/page", // TEST-NET-1 192.0.2.0/24
            "https://192.0.2.254/page",
            "https://198.51.100.1/page", // TEST-NET-2 198.51.100.0/24
            "https://198.51.100.42/page",
            "https://203.0.113.1/page", // TEST-NET-3 203.0.113.0/24
            "https://203.0.113.99/page",
            "https://[fec0::1]/page", // Deprecated site-local fec0::/10
            "https://[feff::1]/page", // Upper end of fec0::/10
            "https://[100::1]/page", // Discard prefix 100::/64
            "https://[100::ffff:1]/page",
            // Embedded IPv4 in IPv6 for TEST-NETs
            "https://[::ffff:192.0.2.1]/page",
            "https://[64:ff9b::198.51.100.1]/page",
            "https://[2002:cb00:7101::1]/page", // 203.0.113.1 in 6to4
            // Existing private / metadata / loopback / local / non-HTTP
            "https://127.0.0.1/page",
            "https://[::1]/page",
            "https://localhost/page",
            "https://sub.localhost/page",
            "https://10.0.0.1/page",
            "https://172.16.0.1/page",
            "https://192.168.1.1/page",
            "https://100.64.0.1/page",
            "https://169.254.169.254/latest/meta-data/",
            "https://0.0.0.0/page",
            "https://[fc00::1]/page",
            "https://[fd00::1]/page",
            "https://[fe80::1]/page",
            "https://printer.local/page",
            "https://metadata.internal/page",
            "file:///etc/passwd",
            "ftp://example.com/file",
        ]

        for raw in blocked {
            let url = URL(string: raw)!
            #expect(!SafeAddressValidator.isAllowedAddress(url, allowLoopback: false), "\(raw)")
            #expect(!SafeAddressValidator.isAllowedWebAddress(url, allowLoopback: false), "\(raw)")
            #expect(!MediaDownloader.isAllowedAddress(url, allowLoopback: false), "\(raw)")
        }

        // Public IPv4/IPv6 outside reserved ranges remain allowed.
        #expect(SafeAddressValidator.isAllowedWebAddress(URL(string: "https://93.184.216.34/page")!))
        #expect(SafeAddressValidator.isAllowedWebAddress(URL(string: "https://192.0.3.1/page")!))
        #expect(SafeAddressValidator.isAllowedWebAddress(URL(string: "https://[100:0:0:1::1]/page")!))
        #expect(SafeAddressValidator.isAllowedWebAddress(URL(string: "https://[2606:2800:220:1:248:1893:25c8:1946]/page")!))

        // DNS resolution checks reject localhost when loopback is disabled and allow when enabled.
        #expect(!SafeAddressValidator.resolvesOnlyToAllowedAddresses(URL(string: "https://localhost/page")!, allowLoopback: false))
        #expect(SafeAddressValidator.resolvesOnlyToAllowedAddresses(URL(string: "https://localhost/page")!, allowLoopback: true))
        #expect(SafeAddressValidator.isAllowedPeerAddress("93.184.216.34", allowLoopback: false))
        #expect(!SafeAddressValidator.isAllowedPeerAddress("192.0.2.1", allowLoopback: true))
        #expect(!SafeAddressValidator.isAllowedPeerAddress("100::1", allowLoopback: true))
        #expect(!SafeAddressValidator.isAllowedPeerAddress("fec0::1", allowLoopback: true))
    }

    @Test func enforcesHTTPSInProductionAndBlocksNonLoopbackHTTPWhenAllowLoopbackTrue() async {
        let publicHTTP = URL(string: "http://example.com/article")!
        let loopbackHTTP = URL(string: "http://127.0.0.1:8080/article")!
        let fileURL = URL(string: "file:///etc/passwd")!

        let prodFetcher = SafeWebFetcher()
        #expect(!prodFetcher.allowLoopback)
        await #expect(throws: SafeFetchError.self) {
            try await prodFetcher.fetch(publicHTTP)
        }
        await #expect(throws: SafeFetchError.self) {
            try await prodFetcher.fetch(loopbackHTTP)
        }
        await #expect(throws: SafeFetchError.disallowedScheme("file")) {
            try await prodFetcher.fetch(fileURL)
        }

        // Even with allowLoopback == true, non-loopback HTTP is rejected.
        let testFetcher = SafeWebFetcher(allowLoopback: true)
        await #expect(throws: SafeFetchError.self) {
            try await testFetcher.fetch(publicHTTP)
        }
        await #expect(throws: SafeFetchError.disallowedScheme("file")) {
            try await testFetcher.fetch(fileURL)
        }
    }

    // MARK: - Redirect Downgrade & DNS Rebinding Protection

    @Test func blocksAllHTTPSToHTTPRedirectDowngradesInSafeWebFetcherAndMediaDownloader() async throws {
        let httpsStart = URL(string: "https://example.com/start")!
        let httpDowngrade = URL(string: "http://example.com/downgrade")!
        let httpsNext = URL(string: "https://cdn.example.com/next")!
        let loopbackHTTP = URL(string: "http://127.0.0.1:8080/local")!

        #expect(!SafeAddressValidator.isAllowedRedirect(
            from: httpsStart, to: httpDowngrade, allowLoopback: false, requireHTTPSForNonLoopback: true
        ))
        #expect(!SafeAddressValidator.isAllowedRedirect(
            from: httpsStart, to: loopbackHTTP, allowLoopback: true, requireHTTPSForNonLoopback: false
        ))
        #expect(!SafeAddressValidator.isAllowedRedirect(
            from: httpDowngrade, to: httpDowngrade, hadHTTPSHop: true, allowLoopback: false, requireHTTPSForNonLoopback: false
        ))

        let publicAddress = [SafeResolvedAddress(family: .ipv4, bytes: [93, 184, 216, 34])!]

        // Direct 302 https:// -> http:// in SafeWebFetcher.
        let directDowngradeFetcher = SafeWebFetcher(
            allowLoopback: true,
            resolveAddresses: { _, _ in publicAddress },
            executeHop: { hop, onHeaders, _ in
                let head: SafeHTTPResponseHead
                if hop.url == httpsStart {
                    head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", httpDowngrade.absoluteString)])
                } else {
                    Issue.record("Should not have connected to downgraded URL \(hop.url)")
                    head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "text/html")])
                }
                _ = try onHeaders(head)
                return head
            }
        )
        await #expect(throws: SafeFetchError.downgradeRedirect) {
            try await directDowngradeFetcher.fetch(httpsStart)
        }

        // Multi-hop 302 https:// -> https:// -> http:// in SafeWebFetcher.
        let multiHopDowngradeFetcher = SafeWebFetcher(
            allowLoopback: true,
            resolveAddresses: { _, _ in publicAddress },
            executeHop: { hop, onHeaders, _ in
                let head: SafeHTTPResponseHead
                if hop.url == httpsStart {
                    head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", httpsNext.absoluteString)])
                } else if hop.url == httpsNext {
                    head = SafeHTTPResponseHead(statusCode: 301, headers: [("Location", loopbackHTTP.absoluteString)])
                } else {
                    Issue.record("Should not have connected to downgraded URL \(hop.url)")
                    head = SafeHTTPResponseHead(statusCode: 200)
                }
                _ = try onHeaders(head)
                return head
            }
        )
        await #expect(throws: SafeFetchError.downgradeRedirect) {
            try await multiHopDowngradeFetcher.fetch(httpsStart)
        }

        // MediaDownloader also blocks https:// -> http:// redirect downgrade (direct and after upgrade).
        let mediaDowngrade = BrowserMediaDownload(
            media: .image,
            url: URL(string: "https://cdn.example.com/pic.png")!,
            pageURL: nil,
            pageTitle: nil
        )
        let mediaResult = await MediaDownloader.downloadLive(
            mediaDowngrade,
            allowLoopback: true,
            resolveAddresses: { _, _ in publicAddress },
            executeHop: { hop, onHeaders, onBodyChunk in
                if hop.url == mediaDowngrade.url {
                    let head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", "http://cdn.example.com/pic.png")])
                    _ = try onHeaders(head)
                    return head
                }
                Issue.record("MediaDownloader connected to downgraded HTTP target \(hop.url)")
                let head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "image/png")])
                _ = try onHeaders(head)
                try onBodyChunk(smallestPNG)
                return head
            }
        )
        #expect(mediaResult == nil)

        // Even http:// -> https:// -> http:// in MediaDownloader is blocked once an HTTPS hop occurred.
        let upgradeThenDowngrade = BrowserMediaDownload(
            media: .image,
            url: URL(string: "http://cdn.example.com/start.png")!,
            pageURL: nil,
            pageTitle: nil
        )
        let mediaUpgradeDowngradeResult = await MediaDownloader.downloadLive(
            upgradeThenDowngrade,
            allowLoopback: true,
            resolveAddresses: { _, _ in publicAddress },
            executeHop: { hop, onHeaders, onBodyChunk in
                let head: SafeHTTPResponseHead
                if hop.url == upgradeThenDowngrade.url {
                    head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", "https://cdn.example.com/mid.png")])
                } else if hop.url.absoluteString == "https://cdn.example.com/mid.png" {
                    head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", "http://cdn.example.com/final.png")])
                } else {
                    Issue.record("MediaDownloader connected to post-HTTPS downgraded target \(hop.url)")
                    head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "image/png")])
                    _ = try onHeaders(head)
                    try onBodyChunk(smallestPNG)
                    return head
                }
                _ = try onHeaders(head)
                return head
            }
        )
        #expect(mediaUpgradeDowngradeResult == nil)
    }

    @Test func rejectsMixedDNSResolutionAndRebindingRedirectBeforeConnecting() async throws {
        // Simulates DNS returning both a public IP and an internal metadata IP on the redirect hop.
        let startURL = URL(string: "https://public.example.com/start")!
        let rebindURL = URL(string: "https://rebind.example.com/secret")!
        let publicAddr = [SafeResolvedAddress(family: .ipv4, bytes: [93, 184, 216, 34])!]

        let fetcher = SafeWebFetcher(
            allowLoopback: false,
            resolveAddresses: { url, allowLoopback in
                if url == startURL {
                    return publicAddr
                }
                // Simulate rebind resolver rejecting a mixed [93.184.216.34, 169.254.169.254] answer.
                let mixed = [
                    SafeResolvedAddress(family: .ipv4, bytes: [93, 184, 216, 34])!,
                    SafeResolvedAddress(family: .ipv4, bytes: [169, 254, 169, 254])!,
                ]
                return mixed.allSatisfy { $0.isAllowed(allowLoopback: allowLoopback) } ? mixed : nil
            },
            executeHop: { hop, onHeaders, _ in
                guard hop.url == startURL else {
                    Issue.record("Connected to rebound host \(hop.url) despite disallowed DNS record")
                    throw SafeFetchError.disallowedAddress
                }
                let head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", rebindURL.absoluteString)])
                _ = try onHeaders(head)
                return head
            }
        )

        await #expect(throws: SafeFetchError.disallowedAddress) {
            try await fetcher.fetch(startURL)
        }
    }

    // MARK: - Retry-After, Accept-Encoding, Streaming Cap, and MIME Allowlist

    @Test func parsesRetryAfterSecondsAndHTTPDatesAndReturnsRetryMetadataOn403_429_5xx() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000) // Fri, 15 Jan 2027 08:00:00 GMT
        #expect(SafeWebFetcher.parseRetryAfter("45", now: now) == 45)
        #expect(SafeWebFetcher.parseRetryAfter(" 0 ", now: now) == 0)
        #expect(SafeWebFetcher.parseRetryAfter("-5", now: now) == 0)
        #expect(SafeWebFetcher.parseRetryAfter("Fri, 15 Jan 2027 08:02:00 GMT", now: now) == 120)
        #expect(SafeWebFetcher.parseRetryAfter("Fri, 15 Jan 2027 07:59:00 GMT", now: now) == 0)
        #expect(SafeWebFetcher.parseRetryAfter("invalid-date", now: now) == nil)
        #expect(SafeWebFetcher.parseRetryAfter(nil, now: now) == nil)

        let publicAddr = [SafeResolvedAddress(family: .ipv4, bytes: [93, 184, 216, 34])!]
        for (status, headerValue, expectedRetry) in [
            (403, "30", 30),
            (429, "Fri, 15 Jan 2027 08:01:30 GMT", 90),
            (503, "15", 15),
        ] {
            let target = URL(string: "https://example.com/\(status)")!
            let fetcher = SafeWebFetcher(
                allowLoopback: false,
                resolveAddresses: { _, _ in publicAddr },
                executeHop: { hop, onHeaders, _ in
                    #expect(hop.acceptEncodingIdentity)
                    let head = SafeHTTPResponseHead(
                        statusCode: status,
                        headers: [
                            ("Content-Type", "text/html; charset=utf-8"),
                            ("Retry-After", headerValue),
                        ]
                    )
                    let action = try onHeaders(head)
                    if case .stopWithoutBody = action {
                        return head
                    }
                    Issue.record("Expected stopWithoutBody for status \(status)")
                    return head
                },
                now: { now }
            )
            let response = try await fetcher.fetch(target)
            #expect(response.statusCode == status)
            #expect(response.retryAfterSeconds == expectedRetry)
            #expect(response.body.isEmpty)
            #expect(response.finalURL == target)
        }
    }

    // MARK: - SafeRedirectResolver

    @Test func redirectResolverFollowsChainWithZeroBodyAndBlocksDowngradesAndPrivateIPs() async throws {
        let publicAddr = [SafeResolvedAddress(family: .ipv4, bytes: [93, 184, 216, 34])!]
        let shortURL = URL(string: "https://a.co/d/testShort")!
        let intermediateURL = URL(string: "https://www.amazon.com/gp/redirect/item")!
        let canonicalURL = URL(string: "https://www.amazon.com/dp/B09XS7JWHH")!

        let resolver = SafeRedirectResolver(
            allowLoopback: false,
            resolveAddresses: { _, _ in publicAddr },
            executeHop: { hop, onHeaders, onBodyChunk in
                let head: SafeHTTPResponseHead
                if hop.url == shortURL {
                    head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", intermediateURL.absoluteString)])
                } else if hop.url == intermediateURL {
                    head = SafeHTTPResponseHead(statusCode: 301, headers: [("Location", canonicalURL.absoluteString)])
                } else {
                    #expect(hop.url == canonicalURL)
                    head = SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Type", "text/html")])
                    let action = try onHeaders(head)
                    guard case .stopWithoutBody = action else {
                        try onBodyChunk(Data("ignored body".utf8))
                        Issue.record("SafeRedirectResolver should stopWithoutBody on terminal 200")
                        return head
                    }
                    return head
                }
                _ = try onHeaders(head)
                return head
            }
        )
        let resolved = try await resolver.resolve(shortURL)
        #expect(resolved == canonicalURL)
        #expect(await resolver.resolveRetailShortlink(shortURL) == canonicalURL)

        let nonShortlink = URL(string: "https://example.com/item")!
        #expect(await resolver.resolveRetailShortlink(nonShortlink) == nil)

        for errorStatus in [429, 503] {
            let errorResolver = SafeRedirectResolver(
                allowLoopback: false,
                resolveAddresses: { _, _ in publicAddr },
                executeHop: { _, onHeaders, _ in
                    let head = SafeHTTPResponseHead(statusCode: errorStatus, headers: [])
                    _ = try onHeaders(head)
                    return head
                }
            )
            await #expect(throws: SafeFetchError.unexpectedStatusCode(errorStatus)) {
                try await errorResolver.resolve(shortURL)
            }
            #expect(await errorResolver.resolveRetailShortlink(shortURL) == nil)
        }

        let downgradeResolver = SafeRedirectResolver(
            allowLoopback: false,
            resolveAddresses: { _, _ in publicAddr },
            executeHop: { hop, onHeaders, _ in
                guard hop.url == shortURL else {
                    Issue.record("Should not follow downgraded HTTP redirect to \(hop.url)")
                    return SafeHTTPResponseHead(statusCode: 200)
                }
                let head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", "http://www.amazon.com/dp/B09XS7JWHH")])
                _ = try onHeaders(head)
                return head
            }
        )
        await #expect(throws: SafeFetchError.downgradeRedirect) {
            try await downgradeResolver.resolve(shortURL)
        }
        #expect(await downgradeResolver.resolveRetailShortlink(shortURL) == nil)

        let ssrfResolver = SafeRedirectResolver(
            allowLoopback: false,
            resolveAddresses: { url, _ in
                url.host == "a.co" ? publicAddr : nil
            },
            executeHop: { hop, onHeaders, _ in
                guard hop.url == shortURL else {
                    Issue.record("Should not connect to blocked redirect host \(hop.url)")
                    throw SafeFetchError.disallowedAddress
                }
                let head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", "https://169.254.169.254/latest")])
                _ = try onHeaders(head)
                return head
            }
        )
        await #expect(throws: SafeFetchError.disallowedAddress) {
            try await ssrfResolver.resolve(shortURL)
        }

        let cappedResolver = SafeRedirectResolver(
            allowLoopback: false,
            maximumRedirects: 1,
            resolveAddresses: { _, _ in publicAddr },
            executeHop: { hop, onHeaders, _ in
                let next = hop.url == shortURL ? intermediateURL : canonicalURL
                let head = SafeHTTPResponseHead(statusCode: 302, headers: [("Location", next.absoluteString)])
                _ = try onHeaders(head)
                return head
            }
        )
        await #expect(throws: SafeFetchError.tooManyRedirects) {
            try await cappedResolver.resolve(shortURL)
        }
    }

    #if canImport(Network)
    @Test func liveNWListenerEnforcesIdentityEncodingSizeCapMIMEAllowlistChunkingAndRedirects() async throws {
        let recordedAcceptEncodings = Recorder<String>()
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "SafeFetchTests.Server")

        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let requestText = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let lines = requestText.components(separatedBy: "\r\n")
                let firstLine = lines.first ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                for line in lines where line.lowercased().hasPrefix("accept-encoding:") {
                    recordedAcceptEncodings.record(line)
                }

                let response: Data
                switch path {
                case "/html":
                    let body = "<html><body><h1>Hello</h1></body></html>"
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=\"UTF-8\"\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8
                    )
                case "/markdown-chunked":
                    let part1 = "# Title\n\n"
                    let part2 = "Body text."
                    let chunked = "\(String(part1.utf8.count, radix: 16))\r\n\(part1)\r\n\(String(part2.utf8.count, radix: 16))\r\n\(part2)\r\n0\r\n\r\n"
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/markdown; charset=utf-8\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n\(chunked)".utf8
                    )
                case "/xhtml":
                    let body = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body/></html>"
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/xhtml+xml\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8
                    )
                case "/plain":
                    let body = "plain text body"
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=us-ascii\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8
                    )
                case "/pdf":
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nContent-Length: 4\r\nConnection: close\r\n\r\n%PDF".utf8
                    )
                case "/no-content-type":
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8
                    )
                case "/forbidden":
                    response = Data(
                        "HTTP/1.1 403 Forbidden\r\nContent-Type: text/html\r\nContent-Length: 9\r\nConnection: close\r\n\r\nforbidden".utf8
                    )
                case "/redirect-ok":
                    response = Data(
                        "HTTP/1.1 302 Found\r\nLocation: /html\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8
                    )
                case "/redirect-private":
                    response = Data(
                        "HTTP/1.1 302 Found\r\nLocation: http://169.254.169.254/latest\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8
                    )
                case "/oversized-header":
                    let body = String(repeating: "a", count: 4096)
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8
                    )
                case "/oversized-stream":
                    let chunk = String(repeating: "b", count: 2048)
                    let chunked = "\(String(chunk.utf8.count, radix: 16))\r\n\(chunk)\r\n0\r\n\r\n"
                    response = Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n\(chunked)".utf8
                    )
                case "/rate-limited":
                    response = Data(
                        "HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\nRetry-After: 60\r\nContent-Length: 13\r\nConnection: close\r\n\r\n{\"retry\":true}".utf8
                    )
                case "/not-found":
                    response = Data(
                        "HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8
                    )
                default:
                    response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                }
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        defer { listener.cancel() }

        let fetcher = SafeWebFetcher(allowLoopback: true, maximumBytes: 1024)

        let html = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/html")!)
        #expect(html.statusCode == 200)
        #expect(html.mimeType == "text/html")
        #expect(html.charsetEncoding == "UTF-8")
        #expect(String(data: html.body, encoding: .utf8) == "<html><body><h1>Hello</h1></body></html>")

        let md = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/markdown-chunked")!)
        #expect(md.mimeType == "text/markdown")
        #expect(md.charsetEncoding == "utf-8")
        #expect(String(data: md.body, encoding: .utf8) == "# Title\n\nBody text.")

        let xhtml = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/xhtml")!)
        #expect(xhtml.mimeType == "application/xhtml+xml")

        let plain = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/plain")!)
        #expect(plain.mimeType == "text/plain")
        #expect(plain.charsetEncoding == "us-ascii")

        let redirected = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/redirect-ok")!)
        #expect(redirected.finalURL == URL(string: "http://127.0.0.1:\(port)/html")!)

        await #expect(throws: SafeFetchError.disallowedMIMEType("application/pdf")) {
            try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/pdf")!)
        }
        await #expect(throws: SafeFetchError.disallowedMIMEType(nil)) {
            try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/no-content-type")!)
        }

        let forbidden = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/forbidden")!)
        #expect(forbidden.statusCode == 403)
        #expect(forbidden.retryAfterSeconds == nil)
        #expect(forbidden.body.isEmpty)
        await #expect(throws: SafeFetchError.disallowedAddress) {
            try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/redirect-private")!)
        }
        await #expect(throws: SafeFetchError.responseTooLarge(maximumBytes: 1024)) {
            try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/oversized-header")!)
        }
        await #expect(throws: SafeFetchError.responseTooLarge(maximumBytes: 1024)) {
            try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/oversized-stream")!)
        }

        let limited = try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/rate-limited")!)
        #expect(limited.statusCode == 429)
        #expect(limited.retryAfterSeconds == 60)
        #expect(limited.body.isEmpty)

        await #expect(throws: SafeFetchError.unexpectedStatusCode(404)) {
            try await fetcher.fetch(URL(string: "http://127.0.0.1:\(port)/not-found")!)
        }

        #expect(!recordedAcceptEncodings.values.isEmpty)
        #expect(recordedAcceptEncodings.values.allSatisfy { $0.lowercased() == "accept-encoding: identity" })
    }
    #endif

    // MARK: - HostSettings.linkIndexingEnabled

    @Test func hostSettingsDefaultsAndPersistsLinkIndexingEnabled() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "HostSettingsLinkIndexingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "settings.json")
        let store = HostSettingsStore(file: file)

        // Default is false.
        #expect(!HostSettings().linkIndexingEnabled)
        #expect(!store.read().linkIndexingEnabled)

        // Legacy settings JSON without `linkIndexingEnabled` decodes to false.
        try Data(#"{"version":3,"recordsExternalReactions":true}"#.utf8).write(to: file)
        #expect(!store.read().linkIndexingEnabled)

        // Mutation persists and roundtrips.
        try store.mutate { $0.linkIndexingEnabled = true }
        #expect(store.read().linkIndexingEnabled)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json["linkIndexingEnabled"] as? Bool == true)
    }
}
