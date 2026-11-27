// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
@testable import SafeFetch
import Testing
#if canImport(Network)
import Network
#endif

@Suite struct BoundaryValidationTests {
    @Test func chunkSizesAndTrailersAreBoundedAcrossReads() throws {
        var decoder = HTTPChunkedBodyDecoder(maximumBytes: 1)
        var output = Data()
        for byte in "1;key=value\r\na\r\n0\r\nField: trailer\r\n\r\n".utf8 {
            try decoder.feed(Data([byte])) { output.append($0) }
        }
        #expect(decoder.isFinished)
        #expect(output == Data("a".utf8))
        #expect(throws: SafeFetchError.invalidResponse) { try decoder.feed(Data([0])) { _ in } }

        for line in ["2", "FFFFFFFFFFFFFFFFFFFFFFFF", "1g", "1;=value", "1;key=", String(repeating: "0", count: 4096)] {
            var invalid = HTTPChunkedBodyDecoder(maximumBytes: 1)
            #expect(throws: SafeFetchError.self) {
                try invalid.feed(Data((line + "\r\n").utf8)) { _ in Issue.record("Invalid chunk emitted data") }
            }
        }
        var cumulative = HTTPChunkedBodyDecoder(maximumBytes: .max)
        try cumulative.feed(Data("1\r\nx\r\n".utf8)) { _ in }
        #expect(throws: SafeFetchError.responseTooLarge(maximumBytes: .max)) {
            try cumulative.feed(Data("7fffffffffffffff\r\n".utf8)) { _ in }
        }
        for text in ["0\r\n\r\nextra", "0\r\nmissing-colon\r\n", "1\nx\n", "1\r\nx!"] {
            var invalid = HTTPChunkedBodyDecoder(maximumBytes: 1)
            #expect(throws: SafeFetchError.invalidResponse) { try invalid.feed(Data(text.utf8)) { _ in } }
        }
    }

    @Test func headerLimitsCountOnlyTheHeadAndRejectEmptyLengths() throws {
        let prefix = "HTTP/1.1 200 OK\r\n"
        for fields in [String(repeating: "X: y\r\n", count: 101), "X: " + String(repeating: "x", count: 65536) + "\r\n"] {
            #expect(throws: SafeFetchError.invalidResponse) {
                try SafeHTTPResponseHead.parse(from: Data((prefix + fields + "\r\n").utf8))
            }
        }
        let response = Data((prefix + "\r\n").utf8) + Data(count: 65536)
        #expect(try SafeHTTPResponseHead.parse(from: response)?.head.statusCode == 200)
        for length in ["", "+1", "2,", "1,2", "-1"] {
            #expect(SafeHTTPResponseHead(statusCode: 200, headers: [("Content-Length", length)]).contentLength == -1)
        }
    }

    #if canImport(Network)
    @Test func peerRequiresThePinnedFamilyAddressAndPort() throws {
        let address = try #require(SafeResolvedAddress(family: .ipv4, bytes: [1, 1, 1, 1]))
        let host = NWEndpoint.Host.ipv4(try #require(IPv4Address("1.1.1.1")))
        for endpoint: NWEndpoint? in [nil, .unix(path: "/tmp/socket"), .hostPort(host: host, port: 80),
                                      .hostPort(host: "example.com", port: 443), .hostPort(host: "1.1.1.2", port: 443)] {
            #expect(throws: SafeFetchError.disallowedAddress) {
                try DarwinPinnedTransport.verifyPeerEndpoint(endpoint, address: address, port: 443, allowLoopback: false)
            }
        }
        try DarwinPinnedTransport.verifyPeerEndpoint(.hostPort(host: host, port: 443), address: address, port: 443, allowLoopback: false)
    }
    #endif

    @Test func rejectsUserInformationAndScopedPublicAddresses() throws {
        for text in ["https://@example.com/", "https://name:secret@example.com/", "https://[2001:4860::1%25en0]/"] {
            let url = try #require(URL(string: text))
            #expect(!SafeAddressValidator.isAllowedWebAddress(url))
            #expect(!SafeAddressValidator.isAllowedRedirect(from: URL(string: "https://example.com")!, to: url))
        }
        #expect(!SafeAddressValidator.isAllowedPeerAddress("2001:4860::1%en0"))
        #expect(BrowserCapturePlanner.webAddress("https://name@example.com") == nil)
        #expect(!NativeMessagingHost.isHostInvocation(arguments: ["host", "chrome-extension://invalid/path"]))
    }

    @Test func svgRejectsInvalidReferencesAndDisguisedXML() {
        for ref in ["&#0;", "&#1;", "&#xD800;", "&#1114112;", "&#xFFFFFFF;", "&#12345678901234567890;", "&#x;"] {
            let bytes = Data(("<svg><text>" + ref + "</text></svg>").utf8)
            #expect(MediaDownloader.imageType(of: bytes, mimeType: "IMAGE/SVG+XML") == nil)
        }
        let markup = Data("\u{feff} <!-- comment --><SVG/>".utf8)
        #expect(MediaDownloader.imageType(of: smallestPNG + markup, mimeType: "image/png") == nil)
        #expect(MediaDownloader.imageType(of: smallestPNG, mimeType: "image/svg+xml") == nil)
        #expect(MediaDownloader.imageType(of: Data([0x1f, 0x8b, 8]), mimeType: "image/svg+xml") == nil)
    }

    @Test func downloadsRejectXMLAndRemovePartialFiles() async throws {
        let temporary = try TemporaryStore()
        let directory = temporary.directory.appending(path: "downloads")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = try #require(URL(string: "https://example.com/media.png"))
        let request = BrowserMediaDownload(media: .image, url: url, pageURL: nil, pageTitle: nil)
        let address = try #require(SafeResolvedAddress(family: .ipv4, bytes: [1, 1, 1, 1]))
        for (name, value, body) in [
            ("Content-Type", "IMAGE/SVG+XML", Data("<svg/>".utf8)),
            ("Content-Type", "image/png", smallestPNG + Data("<!--lead--><sVg/>".utf8)),
            ("Content-Encoding", "gzip", smallestPNG),
            ("Content-Length", String(MediaDownloader.maximumImageSize + 1), Data()),
            ("Content-Length", String(smallestPNG.count + 1), smallestPNG),
        ] {
            let result = await MediaDownloader.downloadLive(request, allowLoopback: false, temporaryDirectory: directory,
                resolveAddresses: { _, _ in [address] },
                executeHop: { _, headers, emit in
                    let head = SafeHTTPResponseHead(statusCode: 200, headers: [(name, value)])
                    _ = try headers(head)
                    try emit(body)
                    return head
                })
            #expect(result == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    @Test func stalledDNSCannotStartALateConnection() async throws {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let address = try #require(SafeResolvedAddress(family: .ipv4, bytes: [1, 1, 1, 1]))
        let fetcher = SafeWebFetcher(timeout: 0.02, resolveAddresses: { _, _ in
            _ = release.wait(timeout: .now() + 1)
            return [address]
        }, executeHop: { _, _, _ in
            Issue.record("Started a connection after the deadline")
            throw SafeFetchError.invalidResponse
        })
        await #expect(throws: SafeFetchError.timedOut) { try await fetcher.fetch(URL(string: "https://example.com")!) }
    }

    @Test func preservesUnknownSettingsAndContactFieldsAndRefusesLinks() throws {
        let temporary = try TemporaryStore()
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let data = Data(#"{"future":{"keys":[true,null,3]},"version":7,"captureBar":{"futureMode":"alpha"}}"#.utf8)
        try data.write(to: settings.file)
        try settings.mutate { $0.notesClipboardOrigin = true }
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: settings.file))
        #expect(fields["future"] == .object(["keys": .array([.bool(true), .null, .integer(3)])]))
        #expect(fields["version"] == .integer(7))
        let capture = try #require(fields["captureBar"])
        guard case .object(let configuration) = capture else { Issue.record("Expected capture configuration"); return }
        #expect(configuration["futureMode"] == .string("alpha"))
        try data.write(to: settings.contactsFile)
        #expect(try settings.recordBrowserContact(nil, at: Date(timeIntervalSince1970: 44)))
        let contacts = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: settings.contactsFile))
        #expect(contacts["future"] == fields["future"])
        #if !os(Windows)
        try FileManager.default.removeItem(at: settings.contactsFile)
        try FileManager.default.createSymbolicLink(at: settings.contactsFile, withDestinationURL: settings.file)
        #expect(throws: (any Error).self) { try settings.recordBrowserContact(nil) }
        #expect(settings.read().notesClipboardOrigin)
        #endif
    }

    @Test func emptyAndTruncatedNativeBodiesFailBeforeDispatch() throws {
        #expect(throws: NativeMessageFraming.FramingError.empty) { try NativeMessageFraming.frame(Data()) }
        let oversized = Data(count: NativeMessageFraming.maximumReplySize + 1)
        #expect(throws: NativeMessageFraming.FramingError.tooLarge(oversized.count)) { try NativeMessageFraming.frame(oversized) }
        for (bytes, expected) in [(Data(count: 4), NativeMessageFraming.FramingError.empty),
                                  (Data([2, 0, 0, 0]), .truncated)] {
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: bytes)
            try pipe.fileHandleForWriting.close()
            #expect(throws: expected) { try NativeMessageFraming.readMessage(from: pipe.fileHandleForReading) }
        }
    }

    @Test func storeCacheReusesDirectoryAndReadsExternalWrites() throws {
        let temporary = try TemporaryStore()
        let opens = Recorder<URL>()
        let cache = StoreCommand.StoreCache { opens.record($0); return ItemStore(rootDirectory: $0) }
        let directory = temporary.store.rootDirectory
        #expect(cache.store(at: directory).snapshot().items.isEmpty)
        _ = try temporary.store.save(Capture(content: .text("new")), reaction: Reaction.standard[0], method: .browserExtension)
        #expect(cache.store(at: directory).snapshot().items.count == 1)
        _ = cache.store(at: temporary.directory)
        #expect(opens.values == [directory, temporary.directory])
    }

    @Test func serverRepliesWhileTheClientKeepsInputOpen() throws {
        let temporary = try TemporaryStore()
        let server = ModelContextServer(store: temporary.store, version: "test")
        let input = Pipe()
        let output = Pipe()
        let response = Recorder<Data>()
        let received = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = server.run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
            try? output.fileHandleForWriting.close()
            finished.signal()
        }
        DispatchQueue.global().async {
            if let data = try? readAvailableBytes(from: output.fileHandleForReading, maximumCount: 4096) {
                response.record(data)
            }
            received.signal()
        }
        try input.fileHandleForWriting.write(contentsOf: Data("{\"jsonrpc\":\"2.0\",\"method\":\"ping\",\"id\":2}\n".utf8))
        let beforeEOF = received.wait(timeout: .now() + 2)
        try input.fileHandleForWriting.close()
        #expect(finished.wait(timeout: .now() + 2) == .success)
        #expect(beforeEOF == .success)
        let reply = try #require(response.values.first)
        #expect(reply.last == 10)
        #expect(try JSONDecoder().decode([String: JSONValue].self, from: reply)["id"] == .integer(2))
    }

    @Test func rejectsInvalidRequestIdentifiersAndToolArgumentShapes() throws {
        let temporary = try TemporaryStore()
        let server = ModelContextServer(store: temporary.store, version: "test")
        for (text, code) in [
            (#"{"jsonrpc":"2.0","id":true,"method":"ping"}"#, -32600),
            (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":[]}"#, -32602),
            (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"items","arguments":false}}"#, -32602),
            (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reactions","arguments":{"other":1}}}"#, -32602)
        ] {
            let response = try #require(server.reply(to: Data(text.utf8)))
            let object = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            #expect(object["jsonrpc"] as? String == "2.0")
            #expect((object["error"] as? [String: Any])?["code"] as? Int == code)
        }
    }
}
