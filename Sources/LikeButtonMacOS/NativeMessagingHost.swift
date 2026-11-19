import AppKit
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

/// Fetches an image the browser extension named by address.
struct ImageDownloader: Sendable {
    static let maximumSize = 50 * 1024 * 1024

    /// The image bytes and their uniform type identifier, or `nil` when the address
    /// does not yield an image of acceptable size.
    var fetch: @Sendable (BrowserImageDownload) async -> (data: Data, typeIdentifier: String)?

    /// The whole fetch must end well inside the half minute a browser keeps an idle
    /// extension worker alive, or the reply finds nobody listening.
    static let totalTimeout: TimeInterval = 20

    static let live = ImageDownloader { download in
        var request = URLRequest(url: download.url)
        if let referrer = download.referrer {
            request.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = totalTimeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        // Downloading to a file keeps an oversized response out of memory.
        guard let (file, response) = try? await session.download(for: request) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maximumSize,
              let data = try? Data(contentsOf: file),
              let typeIdentifier = imageType(of: data, mimeType: http.mimeType)
        else { return nil }
        return (data, typeIdentifier)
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
}

/// Answers the browser extension's requests over standard input and output.
///
/// The browser starts the application's executable with the extension's origin as
/// an argument. In that mode nothing but framed replies may be written to standard
/// output, and no window server connection is made.
struct NativeMessagingHost: Sendable {
    private static let logger = Logger(subsystem: StoreLocation.directoryName, category: "native-messaging")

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
    let reactions: [Reaction]
    let downloader: ImageDownloader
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
            reactions: Reaction.standard,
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

    func reply(to message: Data) async -> BrowserReply {
        guard let request = try? JSONDecoder().decode(BrowserRequest.self, from: message) else {
            return .failure(.unreadable)
        }
        guard request.version == BrowserRequest.currentVersion else {
            return .failure(.unsupportedVersion(request.version))
        }
        switch request.action {
        case .listReactions:
            return BrowserReply(ok: true, reactions: reactions)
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
        let reaction = try BrowserCapturePlanner.reaction(for: request, among: reactions)
        let capture: Capture
        switch try BrowserCapturePlanner.plan(for: request) {
        case .capture(let planned):
            capture = planned
        case .download(let download):
            if let image = await downloader.fetch(download) {
                capture = download.capture(data: image.data, typeIdentifier: image.typeIdentifier)
            } else {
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
