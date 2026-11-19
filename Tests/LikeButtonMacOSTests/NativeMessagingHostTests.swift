import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// Collects values from `@Sendable` closures.
final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    func record(_ value: Value) {
        lock.withLock { storage.append(value) }
    }

    var values: [Value] {
        lock.withLock { storage }
    }
}

@Suite struct NativeMessageFramingTests {
    private func pipe(holding data: Data) throws -> FileHandle {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: data)
        try pipe.fileHandleForWriting.close()
        return pipe.fileHandleForReading
    }

    @Test func framedMessagesAreReadBackInOrder() throws {
        let first = Data(#"{"a":1}"#.utf8)
        let second = Data(#"{"b":"é"}"#.utf8)
        let input = try pipe(holding: NativeMessageFraming.frame(first) + NativeMessageFraming.frame(second))
        #expect(try NativeMessageFraming.readMessage(from: input) == first)
        #expect(try NativeMessageFraming.readMessage(from: input) == second)
        #expect(try NativeMessageFraming.readMessage(from: input) == nil)
    }

    @Test func lengthIsThirtyTwoBitsInNativeByteOrder() {
        let framed = NativeMessageFraming.frame(Data(repeating: 0x20, count: 258))
        #expect(framed.count == 262)
        #expect(Array(framed.prefix(4)) == [0x02, 0x01, 0x00, 0x00])
    }

    @Test func truncatedAndOversizedMessagesAreErrors() throws {
        let cut = try pipe(holding: NativeMessageFraming.frame(Data("abcdef".utf8)).dropLast(2))
        #expect(throws: NativeMessageFraming.FramingError.truncated) { try NativeMessageFraming.readMessage(from: cut) }

        let header = try pipe(holding: Data([0x05, 0x00]))
        #expect(throws: NativeMessageFraming.FramingError.truncated) { try NativeMessageFraming.readMessage(from: header) }

        var length = UInt32(NativeMessageFraming.maximumMessageSize + 1)
        let large = try pipe(holding: Data(bytes: &length, count: 4))
        #expect(throws: NativeMessageFraming.FramingError.tooLarge(NativeMessageFraming.maximumMessageSize + 1)) {
            try NativeMessageFraming.readMessage(from: large)
        }
    }
}

@Suite struct NativeMessagingHostTests {
    private let browser = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")

    private func host(
        _ temporary: TemporaryStore,
        changes: Recorder<Reaction> = Recorder(),
        fetch: @escaping @Sendable (BrowserImageDownload) async -> (data: Data, typeIdentifier: String)? = { _ in nil }
    ) -> NativeMessagingHost {
        NativeMessagingHost(
            store: temporary.store,
            reactions: Reaction.standard,
            downloader: ImageDownloader(fetch: fetch),
            application: browser,
            itemsDidChange: { changes.record($0) }
        )
    }

    private func message(_ json: String) -> Data { Data(json.utf8) }

    @Test func hostModeIsRecognisedByTheExtensionOriginArgument() {
        let executable = "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
        #expect(NativeMessagingHost.isHostInvocation(arguments: [executable, "chrome-extension://abcdefghijklmnopabcdefghijklmnop/"]))
        #expect(NativeMessagingHost.isHostInvocation(arguments: [executable, "chrome-extension://abcdefghijklmnopabcdefghijklmnop"]))
        #expect(!NativeMessagingHost.isHostInvocation(arguments: [executable]))
        #expect(!NativeMessagingHost.isHostInvocation(arguments: [executable, "-StoreDirectory", "/tmp/store"]))
        #expect(!NativeMessagingHost.isHostInvocation(arguments: ["chrome-extension://only-the-executable-name"]))
    }

    @Test func browserIsTheOutermostApplicationOnTheParentsPath() {
        let main = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        let helper = URL(fileURLWithPath:
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        )
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        #expect(NativeMessagingHost.applicationBundle(containing: main)?.path(percentEncoded: false) == chrome.path(percentEncoded: false))
        #expect(NativeMessagingHost.applicationBundle(containing: helper)?.path(percentEncoded: false) == chrome.path(percentEncoded: false))
        #expect(NativeMessagingHost.applicationBundle(containing: URL(fileURLWithPath: "/usr/bin/python3")) == nil)
    }

    @Test func downloadEndsBeforeABrowserStopsListening() {
        #expect(ImageDownloader.totalTimeout < 30)
    }

    @Test func reactionsAreListed() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary).reply(to: message(#"{"version":1,"action":"list-reactions"}"#))
        #expect(reply == BrowserReply(ok: true, reactions: Reaction.standard))
    }

    @Test func selectedTextIsStoredWithBrowserProvenance() async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let reply = await host(temporary, changes: changes).reply(to: message("""
            {"version":1,"action":"save","reaction":"star","kind":"text","text":"A sentence.",
             "pageURL":"https://example.com/essay","pageTitle":"An essay"}
            """))

        #expect(reply == BrowserReply(ok: true, saved: "text"))
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .text("A sentence."))
        #expect(item.reactionIdentifier == "star")
        #expect(item.provenance == Provenance(
            method: .browserExtension, application: browser,
            pageURL: URL(string: "https://example.com/essay"), pageTitle: "An essay"
        ))
        #expect(changes.values.map(\.id) == ["star"])
    }

    @Test func imageIsFetchedAndStoredWithItsAddresses() async throws {
        let temporary = try TemporaryStore()
        let requested = Recorder<BrowserImageDownload>()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let reply = await host(temporary, fetch: { download in
            requested.record(download)
            return (bytes, "public.png")
        }).reply(to: message("""
            {"version":1,"action":"save","reaction":"heart","kind":"image",
             "url":"https://cdn.example.com/cat.png","pageURL":"https://example.com/gallery","pageTitle":"Cats"}
            """))

        #expect(reply == BrowserReply(ok: true, saved: "image"))
        #expect(requested.values.map(\.url) == [URL(string: "https://cdn.example.com/cat.png")!])
        #expect(requested.values.map(\.pageURL) == [URL(string: "https://example.com/gallery")])
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .image(fileName: "image.png"))
        #expect(item.provenance.sourceURL == URL(string: "https://cdn.example.com/cat.png"))
        #expect(item.provenance.pageURL == URL(string: "https://example.com/gallery"))
        let file = try #require(temporary.store.payloadFileURL(of: item))
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func imageThatCannotBeFetchedIsStoredAsLink() async throws {
        let temporary = try TemporaryStore()
        let reply = await host(temporary).reply(to: message("""
            {"version":1,"action":"save","reaction":"heart","kind":"image",
             "url":"https://cdn.example.com/cat.png","pageURL":"https://example.com/gallery"}
            """))
        #expect(reply == BrowserReply(ok: true, saved: "link"))
        #expect(try temporary.store.items().map(\.payload) == [.link(URL(string: "https://cdn.example.com/cat.png")!)])
    }

    @Test(arguments: [
        (#"not json"#, BrowserRequestError.unreadable),
        (#"{"version":1,"action":"format-disk"}"#, .unreadable),
        (#"{"version":7,"action":"list-reactions"}"#, .unsupportedVersion(7)),
        (#"{"version":1,"action":"save","kind":"page","pageURL":"https://example.com/"}"#, .missingReaction),
        (#"{"version":1,"action":"save","reaction":"applause","kind":"page","pageURL":"https://example.com/"}"#, .unknownReaction("applause")),
        (#"{"version":1,"action":"save","reaction":"heart","kind":"link","url":"file:///etc/passwd"}"#, .unsupportedAddress),
        (#"{"version":1,"action":"save","reaction":"heart","kind":"image","url":"file:///etc/passwd"}"#, .unsupportedAddress),
    ])
    func refusedRequestsStoreNothing(json: String, error: BrowserRequestError) async throws {
        let temporary = try TemporaryStore()
        let changes = Recorder<Reaction>()
        let reply = await host(temporary, changes: changes).reply(to: message(json))
        #expect(reply == BrowserReply.failure(error))
        #expect(try temporary.store.items().isEmpty)
        #expect(changes.values.isEmpty)
    }

    @Test func everyMessageOnTheInputGetsOneFramedReply() async throws {
        let temporary = try TemporaryStore()
        let input = Pipe()
        let output = Pipe()
        try input.fileHandleForWriting.write(contentsOf:
            NativeMessageFraming.frame(message(#"{"version":1,"action":"list-reactions"}"#))
                + NativeMessageFraming.frame(message(
                    #"{"version":1,"action":"save","reaction":"heart","kind":"page","pageURL":"https://example.com/","pageTitle":"Example"}"#
                ))
        )
        try input.fileHandleForWriting.close()

        let status = await host(temporary).run(input: input.fileHandleForReading, output: output.fileHandleForWriting)
        try output.fileHandleForWriting.close()

        #expect(status == 0)
        let first = try #require(try NativeMessageFraming.readMessage(from: output.fileHandleForReading))
        let second = try #require(try NativeMessageFraming.readMessage(from: output.fileHandleForReading))
        #expect(try NativeMessageFraming.readMessage(from: output.fileHandleForReading) == nil)
        #expect(try JSONDecoder().decode(BrowserReply.self, from: first).reactions == Reaction.standard)
        #expect(try JSONDecoder().decode(BrowserReply.self, from: second) == BrowserReply(ok: true, saved: "link"))
        #expect(try temporary.store.items().map(\.provenance.title) == ["Example"])
    }

    @Test func truncatedInputEndsWithAFailureStatus() async throws {
        let temporary = try TemporaryStore()
        let input = Pipe()
        let output = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data([0x10, 0x00, 0x00, 0x00, 0x7B]))
        try input.fileHandleForWriting.close()
        #expect(await host(temporary).run(input: input.fileHandleForReading, output: output.fileHandleForWriting) == 1)
    }

    @MainActor
    @Test func imageFormatIsJudgedFromTheBytes() {
        #expect(ImageDownloader.imageType(of: imageData(.png), mimeType: "text/html") == "public.png")
        #expect(ImageDownloader.imageType(of: imageData(.jpeg), mimeType: nil) == "public.jpeg")
        #expect(ImageDownloader.imageType(of: Data("<html>not an image</html>".utf8), mimeType: "image/png") == nil)
        #expect(ImageDownloader.imageType(of: Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), mimeType: "image/svg+xml") == "public.svg-image")
        #expect(ImageDownloader.imageType(of: Data(), mimeType: "image/png") == nil)
    }
}
