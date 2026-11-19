import AppKit
import CryptoKit
import ImageIO
import LikeButtonCore
import UniformTypeIdentifiers
import os

/// The framing of native messaging: each message is UTF-8 JSON preceded by its
/// length as a 32-bit unsigned integer in native byte order.
enum NativeMessageFraming {
    enum FramingError: Error, Equatable {
        case truncated
        case tooLarge(Int)
    }

    /// The largest message a browser sends to a host.
    static let maximumMessageSize = 64 * 1024 * 1024
    /// The largest message a browser accepts from a host.
    static let maximumReplySize = 1024 * 1024

    static func frame(_ message: Data) -> Data {
        var length = UInt32(message.count)
        return Data(bytes: &length, count: MemoryLayout<UInt32>.size) + message
    }

    /// Reads one message, or returns `nil` when the input has ended.
    static func readMessage(from handle: FileHandle) throws -> Data? {
        guard let header = try read(MemoryLayout<UInt32>.size, from: handle) else { return nil }
        let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length <= maximumMessageSize else { throw FramingError.tooLarge(length) }
        guard length > 0 else { return Data() }
        guard let body = try read(length, from: handle) else { throw FramingError.truncated }
        return body
    }

    /// Reads exactly `count` bytes; `nil` if the input ended before the first byte.
    private static func read(_ count: Int, from handle: FileHandle) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
                if data.isEmpty { return nil }
                throw FramingError.truncated
            }
            data.append(chunk)
        }
        return data
    }
}

/// What a fetch produced.
enum DownloadedMedia: Sendable, Equatable {
    case image(Data, typeIdentifier: String)
    /// A video file alone in a temporary directory, which whoever receives it removes.
    case video(file: URL)
}

/// Fetches an image or video the browser extension named by address.
struct MediaDownloader: Sendable {
    static let maximumImageSize = 50 * 1024 * 1024
    static let maximumVideoSize = 250 * 1024 * 1024

    /// The fetched content, or `nil` when the address does not yield an image or video
    /// of acceptable size in time.
    var fetch: @Sendable (BrowserMediaDownload) async -> DownloadedMedia?

    /// The whole fetch must end well inside the half minute a browser keeps an idle
    /// extension worker alive. The browser kills this process outright when the worker
    /// goes, so a fetch still running then would store nothing and say nothing.
    static let totalTimeout: TimeInterval = 20

    static func maximumSize(of media: BrowserMedia) -> Int {
        switch media {
        case .image: maximumImageSize
        case .video: maximumVideoSize
        }
    }

    static let live = MediaDownloader { download in
        var request = URLRequest(url: download.url)
        if let referrer = download.referrer {
            request.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonDownload-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        var keepsDirectory = false
        defer { if !keepsDirectory { try? FileManager.default.removeItem(at: directory) } }

        let maximumSize = maximumSize(of: download.media)
        let file = directory.appending(path: "download")
        guard let response = await BoundedDownload.run(request, to: file, maximumSize: maximumSize, timeout: totalTimeout),
              (200..<300).contains(response.statusCode),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maximumSize
        else { return nil }

        switch download.media {
        case .image:
            guard let data = try? Data(contentsOf: file),
                  let typeIdentifier = imageType(of: data, mimeType: response.mimeType)
            else { return nil }
            return .image(data, typeIdentifier: typeIdentifier)
        case .video:
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            let start = (try? handle.read(upToCount: 64)) ?? Data()
            try? handle.close()
            // The stored name comes from the bytes, never from the address.
            guard let fileExtension = videoFileExtension(ofFileStartingWith: start) else { return nil }
            let video = directory.appending(path: "video.\(fileExtension)")
            guard (try? FileManager.default.moveItem(at: file, to: video)) != nil else { return nil }
            keepsDirectory = true
            return .video(file: video)
        }
    }

    /// The image format of the bytes, judged from the bytes themselves. A server's
    /// declared type is trusted only for SVG, which has no signature to check.
    static func imageType(of data: Data, mimeType: String?) -> String? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetCount(source) > 0,
           let identifier = CGImageSourceGetType(source) as String?,
           UTType(identifier)?.conforms(to: .image) == true {
            return identifier
        }
        if mimeType?.lowercased() == "image/svg+xml", data.prefix(1024).contains(UInt8(ascii: "<")) {
            return UTType.svg.identifier
        }
        return nil
    }

    /// The file name extension for a video whose file starts with these bytes, or `nil`
    /// when they are not the start of a video container this application keeps:
    /// MPEG-4 and QuickTime (a `ftyp` box first), or WebM and Matroska (an EBML header).
    static func videoFileExtension(ofFileStartingWith start: Data) -> String? {
        let bytes = [UInt8](start)
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            return Array(bytes[8..<12]) == Array("qt  ".utf8) ? "mov" : "mp4"
        }
        if bytes.count >= 4, Array(bytes[0..<4]) == [0x1A, 0x45, 0xDF, 0xA3] {
            return start.range(of: Data("matroska".utf8)) != nil ? "mkv" : "webm"
        }
        return nil
    }
}

/// Downloads one response body to a file, giving up as soon as it passes a size.
private final class BoundedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let maximumSize: Int64
    // Touched only on the session's serial delegate queue, and before the task starts.
    private var continuation: CheckedContinuation<HTTPURLResponse?, Never>?
    private var file: FileHandle?
    private var byteCount: Int64 = 0
    private var didFail = false

    private init(destination: URL, maximumSize: Int) {
        self.destination = destination
        self.maximumSize = Int64(maximumSize)
    }

    /// The response once the whole body is in `destination`, or `nil` when the fetch
    /// failed, ran past `timeout` seconds, or the body is larger than `maximumSize`.
    static func run(_ request: URLRequest, to destination: URL, maximumSize: Int, timeout: TimeInterval) async -> HTTPURLResponse? {
        let download = BoundedDownload(destination: destination, maximumSize: maximumSize)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(10, timeout)
        configuration.timeoutIntervalForResource = timeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        return await withCheckedContinuation { continuation in
            download.continuation = continuation
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        // A declared length over the limit ends the fetch before a byte of the body is kept.
        guard response.expectedContentLength <= maximumSize,
              FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: nil),
              let file = try? FileHandle(forWritingTo: destination)
        else {
            didFail = true
            completionHandler(.cancel)
            return
        }
        self.file = file
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // The running total ends a fetch whose server declared no length, or lied.
        byteCount += Int64(data.count)
        guard byteCount <= maximumSize, (try? file?.write(contentsOf: data)) != nil else {
            didFail = true
            dataTask.cancel()
            return
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? file?.close()
        file = nil
        let response = error == nil && !didFail ? task.response as? HTTPURLResponse : nil
        continuation?.resume(returning: response)
        continuation = nil
    }
}

/// Answers the browser extension's requests over standard input and output.
///
/// The browser starts the application's executable with the extension's origin as
/// an argument. In that mode nothing but framed replies may be written to standard
/// output, and no window server connection is made.
struct NativeMessagingHost: Sendable {
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "native-messaging")

    /// Posted to other processes when the host stores an item.
    static let itemsDidChangeNotification = Notification.Name("io.github.fluffyrabbot.universal-like-button.items-did-change")

    /// What the notification carries: the reaction used and the store written to, so an
    /// application showing a different store ignores it.
    struct Announcement: Equatable, Sendable {
        var reactionIdentifier: String
        var storePath: String

        var userInfo: [String: String] {
            ["reaction": reactionIdentifier, "store": storePath]
        }

        init(reactionIdentifier: String, storePath: String) {
            self.reactionIdentifier = reactionIdentifier
            self.storePath = storePath
        }

        init?(userInfo: [AnyHashable: Any]?) {
            guard let reaction = userInfo?["reaction"] as? String, let store = userInfo?["store"] as? String else {
                return nil
            }
            self.init(reactionIdentifier: reaction, storePath: store)
        }
    }

    /// A store directory in the form announcements compare.
    static func storePath(of directory: URL) -> String {
        directory.standardizedFileURL.path(percentEncoded: false)
    }

    let store: ItemStore
    /// Whether reactions are drawn as emoji or icons, read for each request.
    let symbolStyle: @Sendable () -> SymbolStyle
    let downloader: MediaDownloader
    /// The browser that started the host.
    let application: SourceApplication?
    let itemsDidChange: @Sendable (Reaction) -> Void

    /// Whether the process was started by a browser as a native messaging host.
    static func isHostInvocation(arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix("chrome-extension://") }
    }

    /// The host as a browser runs it: the real store, real downloads, and a
    /// notification to the running application.
    static func live() -> NativeMessagingHost {
        let storeDirectory = StoreLocation.directory()
        let storePath = storePath(of: storeDirectory)
        return NativeMessagingHost(
            store: ItemStore(rootDirectory: storeDirectory),
            symbolStyle: { Preferences().symbolStyle },
            downloader: .live,
            application: parentApplication(),
            itemsDidChange: { reaction in
                DistributedNotificationCenter.default().postNotificationName(
                    itemsDidChangeNotification,
                    object: nil,
                    userInfo: Announcement(reactionIdentifier: reaction.id, storePath: storePath).userInfo,
                    deliverImmediately: true
                )
            }
        )
    }

    /// The browser that started this process, found from the parent's executable path.
    static func parentApplication() -> SourceApplication? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(getppid(), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let executable = URL(fileURLWithPath: path)
        guard let bundleURL = applicationBundle(containing: executable), let bundle = Bundle(url: bundleURL) else {
            return nil
        }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? bundleURL.deletingPathExtension().lastPathComponent
        return SourceApplication(identifier: bundle.bundleIdentifier, name: name)
    }

    /// The outermost application bundle on an executable's path. A browser's helper
    /// processes live in bundles nested inside the browser's own.
    static func applicationBundle(containing executable: URL) -> URL? {
        var bundle: URL?
        var url = executable.standardizedFileURL
        while url.pathComponents.count > 1 {
            if url.pathExtension == "app" { bundle = url }
            url = url.deletingLastPathComponent()
        }
        return bundle
    }

    /// Answers every message on `input` until it ends. Returns the process exit status.
    func run(input: FileHandle, output: FileHandle) async -> Int32 {
        do {
            while let message = try NativeMessageFraming.readMessage(from: input) {
                let reply = await reply(to: message)
                try output.write(contentsOf: NativeMessageFraming.frame(Self.encode(reply)))
            }
            return 0
        } catch {
            Self.logger.error("Native messaging failed: \(String(describing: error), privacy: .public)")
            return 1
        }
    }

    /// The answer to a message, with the revision of the reactions as they are after it.
    func reply(to message: Data) async -> BrowserReply {
        // A browser may ask before the application ever ran: the store starts as it would.
        if store.reactions().isEmpty { _ = try? store.prepareReactions() }
        var reply = await answer(to: message)
        let reactions = browserReactions()
        reply.revision = Self.revision(of: reactions)
        if reply.reactions != nil { reply.reactions = reactions }
        return reply
    }

    /// The store's reactions as the browser draws them.
    func browserReactions() -> [BrowserReaction] {
        let style = symbolStyle()
        return store.reactions().map { reaction in
            let picture: String?
            switch ReactionFace.of(reaction, style: style, store: store) {
            case .picture(let file):
                picture = ReactionArtwork.pictureData(from: file, side: Self.browserPictureSide)
                    .map { "data:image/png;base64,\($0.base64EncodedString())" }
            case .emoji:
                picture = nil
            case .icon(let icon):
                picture = (TablerIcons.svg(named: icon.name, fill: icon.tint.hexadecimal)
                    ?? TablerIcons.svg(named: "mood-smile", fill: icon.tint.hexadecimal))
                    .map { "data:image/svg+xml;base64,\(Data($0.utf8).base64EncodedString())" }
            }
            let menuTitle = style == .emoji ? reaction.emoji.map { "\($0) \(reaction.title)" } ?? reaction.title : reaction.title
            return BrowserReaction(id: reaction.id, title: reaction.title, symbol: reaction.emoji ?? "•", menuTitle: menuTitle, picture: picture)
        }
    }

    /// The side, in pixels, of a picture sent to the browser: twice the size it is drawn at.
    static let browserPictureSide = 64

    /// A short digest of the reactions as the browser draws them.
    static func revision(of reactions: [BrowserReaction]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(reactions)) ?? Data()
        return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func answer(to message: Data) async -> BrowserReply {
        guard let request = try? JSONDecoder().decode(BrowserRequest.self, from: message) else {
            return .failure(.unreadable)
        }
        guard request.version == BrowserRequest.currentVersion else {
            return .failure(.unsupportedVersion(request.version))
        }
        switch request.action {
        case .listReactions:
            // The reactions themselves are filled in by `reply(to:)`.
            return BrowserReply(ok: true, reactions: [])
        case .save:
            do {
                return try await save(request)
            } catch let error as BrowserRequestError {
                return .failure(error)
            } catch {
                Self.logger.error("Storing a browser capture failed: \(String(describing: error), privacy: .public)")
                return .failure(.storeFailed)
            }
        }
    }

    private func save(_ request: BrowserRequest) async throws -> BrowserReply {
        let reaction = try BrowserCapturePlanner.reaction(for: request, among: store.reactions())
        let capture: Capture
        var downloadDirectory: URL?
        defer { if let downloadDirectory { try? FileManager.default.removeItem(at: downloadDirectory) } }
        switch try BrowserCapturePlanner.plan(for: request) {
        case .capture(let planned):
            capture = planned
        case .download(let download):
            switch await downloader.fetch(download) {
            case .image(let data, let typeIdentifier):
                capture = download.capture(data: data, typeIdentifier: typeIdentifier)
            case .video(let file):
                // The store copies the file; the downloader's directory goes when this returns.
                downloadDirectory = file.deletingLastPathComponent()
                capture = download.capture(file: file)
            case nil:
                capture = download.fallback
            }
        }
        let item = try store.save(capture, reaction: reaction, method: .browserExtension, application: application)
        itemsDidChange(reaction)
        switch item.payload {
        case .image: return BrowserReply(ok: true, saved: "image")
        case .file: return BrowserReply(ok: true, saved: "file")
        case .link: return BrowserReply(ok: true, saved: "link")
        case .text: return BrowserReply(ok: true, saved: "text")
        }
    }

    private static func encode(_ reply: BrowserReply) -> Data {
        // Compact output: a reply over the browser's limit is discarded.
        (try? JSONEncoder().encode(reply)) ?? Data(#"{"ok":false,"error":"The reply could not be written."}"#.utf8)
    }
}
