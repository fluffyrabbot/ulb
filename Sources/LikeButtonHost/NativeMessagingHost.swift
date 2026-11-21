import Foundation
import LikeButtonCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
#if os(Windows)
import CWindowsSystem
#endif

/// Where the host reports what went wrong. Standard output carries only replies, so
/// nothing is ever written there: the system log on Apple platforms, and standard
/// error elsewhere, which a browser passes on to its own.
enum HostLog {
    #if canImport(os)
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "native-messaging")
    #endif

    static func error(_ message: String) {
        #if canImport(os)
        logger.error("\(message, privacy: .public)")
        #else
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        #endif
    }
}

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

    /// The image format of the bytes, judged from the signature they start with. A
    /// server's declared type is trusted only for SVG, which has no signature to check.
    static func imageType(of data: Data, mimeType: String?) -> String? {
        if let identifier = ImageFormat.typeIdentifier(ofFileStartingWith: data) { return identifier }
        if mimeType?.lowercased() == "image/svg+xml", data.prefix(1024).contains(UInt8(ascii: "<")) {
            return "public.svg-image"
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
/// The browser starts an executable with the extension's origin as an argument: the
/// application's own on a Mac, the host command elsewhere. In that mode nothing but
/// framed replies may be written to standard output, and no window server connection
/// is made.
package struct NativeMessagingHost: Sendable {
    /// Posted to other processes when the host stores an item.
    package static let itemsDidChangeNotification = Notification.Name("io.github.fluffyrabbot.universal-like-button.items-did-change")
    /// Posted to other processes when the host changes a setting the application keeps.
    package static let settingsDidChangeNotification = Notification.Name("io.github.fluffyrabbot.universal-like-button.settings-did-change")

    /// What the notification carries: the reaction used and the store written to, so an
    /// application showing a different store ignores it.
    package struct Announcement: Equatable, Sendable {
        package var reactionIdentifier: String
        package var storePath: String

        package var userInfo: [String: String] {
            ["reaction": reactionIdentifier, "store": storePath]
        }

        package init(reactionIdentifier: String, storePath: String) {
            self.reactionIdentifier = reactionIdentifier
            self.storePath = storePath
        }

        package init?(userInfo: [AnyHashable: Any]?) {
            guard let reaction = userInfo?["reaction"] as? String, let store = userInfo?["store"] as? String else {
                return nil
            }
            self.init(reactionIdentifier: reaction, storePath: store)
        }
    }

    /// A store directory in the form announcements compare.
    package static func storePath(of directory: URL) -> String {
        directory.standardizedFileURL.path(percentEncoded: false)
    }

    let store: ItemStore
    /// Whether reactions are drawn as emoji or icons, read for each request.
    let symbolStyle: @Sendable () -> SymbolStyle
    /// Which external reactions are recorded, as the application keeps it.
    let recording: RecordingSetting
    let downloader: MediaDownloader
    /// The browser that started the host.
    let application: SourceApplication?
    let itemsDidChange: @Sendable (Reaction) -> Void
    /// A reaction's picture, from its file, as PNG data to send to the browser; nil
    /// when there is none to send.
    let picture: @Sendable (URL) -> Data?

    init(
        store: ItemStore,
        symbolStyle: @escaping @Sendable () -> SymbolStyle,
        recording: RecordingSetting,
        downloader: MediaDownloader,
        application: SourceApplication?,
        itemsDidChange: @escaping @Sendable (Reaction) -> Void,
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) {
        self.store = store
        self.symbolStyle = symbolStyle
        self.recording = recording
        self.downloader = downloader
        self.application = application
        self.itemsDidChange = itemsDidChange
        self.picture = picture
    }

    /// Whether the process was started by a browser as a native messaging host.
    package static func isHostInvocation(arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix("chrome-extension://") }
    }

    /// The host as a browser runs it: the real store, real downloads, and word of
    /// what it stores to the running application.
    ///
    /// How reactions are drawn and which external reactions are recorded are the
    /// caller's to say, since the settings are kept by whatever application the
    /// platform has. So is the scaling of a picture, which needs the platform's image
    /// decoder; without one a picture is sent as stored.
    package static func live(
        symbolStyle: @escaping @Sendable () -> SymbolStyle,
        recording: RecordingSetting,
        picture: @escaping @Sendable (URL) -> Data? = NativeMessagingHost.storedPicture
    ) -> NativeMessagingHost {
        let storeDirectory = StoreLocation.directory()
        return NativeMessagingHost(
            store: ItemStore(rootDirectory: storeDirectory),
            symbolStyle: symbolStyle,
            recording: RecordingSetting.replaced() ?? recording,
            downloader: .live,
            application: parentApplication(),
            itemsDidChange: announcement(of: storeDirectory),
            picture: picture
        )
    }

    /// What tells a running application that the host stored an item. Only the Mac has
    /// an application to tell; elsewhere the store's folder is all there is to watch.
    static func announcement(of storeDirectory: URL) -> @Sendable (Reaction) -> Void {
        #if os(macOS)
        let storePath = storePath(of: storeDirectory)
        return { reaction in
            DistributedNotificationCenter.default().postNotificationName(
                itemsDidChangeNotification,
                object: nil,
                userInfo: Announcement(reactionIdentifier: reaction.id, storePath: storePath).userInfo,
                deliverImmediately: true
            )
        }
        #else
        return { _ in }
        #endif
    }

    /// The largest picture sent as it is stored. A browser accepts no reply over a
    /// megabyte, and a reply may carry a picture for each of nine reactions.
    static let maximumStoredPictureSize = 64 * 1024

    /// A reaction's picture as it is stored, which the application writes as a PNG file
    /// 128 pixels square; nil for a file that is not PNG or is too large to send.
    package static func storedPicture(_ file: URL) -> Data? {
        // Asked of the file itself each time: an address keeps the sizes it has been told.
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        guard let size = (attributes?[.size] as? NSNumber)?.intValue, size <= maximumStoredPictureSize,
              let data = try? Data(contentsOf: file),
              ImageFormat.typeIdentifier(ofFileStartingWith: data) == "public.png"
        else { return nil }
        return data
    }

    /// The browser that started this process, found from the parent's executable path.
    static func parentApplication() -> SourceApplication? {
        #if canImport(Darwin)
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
        #elseif os(Linux)
        // Linux names a process's executable by a link; an application there has no
        // identifier, so the executable's name is all that is recorded.
        guard let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(getppid())/exe") else { return nil }
        return application(ofExecutableAt: path)
        #elseif os(Windows)
        // As on Linux, the executable's name is all there is to record.
        var path = [UInt16](repeating: 0, count: 1024)
        let length = Int(windows_parent_executable(&path, UInt32(path.count)))
        guard length > 0, length < path.count else { return nil }
        return application(ofExecutableAt: String(decoding: path[..<length], as: UTF16.self))
        #else
        return nil
        #endif
    }

    /// The application an executable on Linux or Windows belongs to, named by the executable.
    static func application(ofExecutableAt path: String) -> SourceApplication? {
        // The link of a browser replaced while it runs ends with a note that it was deleted.
        let name = URL(fileURLWithPath: path.replacingOccurrences(of: " (deleted)", with: "")).lastPathComponent
        return name.isEmpty || name == "/" ? nil : SourceApplication(identifier: nil, name: name)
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
    package func run(input: FileHandle, output: FileHandle) async -> Int32 {
        do {
            while let message = try NativeMessageFraming.readMessage(from: input) {
                let reply = await reply(to: message)
                try output.write(contentsOf: NativeMessageFraming.frame(Self.encode(reply)))
            }
            return 0
        } catch {
            HostLog.error("Native messaging failed: \(String(describing: error))")
            return 1
        }
    }

    /// The answer to a message, with the revision of the reactions and the external
    /// reactions recorded, both as they are after it.
    func reply(to message: Data) async -> BrowserReply {
        // A browser may ask before the application ever ran, and of several hosts at
        // once: the store is made ready as the application would, by one of them.
        _ = try? store.prepareReactions()
        var reply = await answer(to: message)
        let reactions = browserReactions()
        reply.revision = Self.revision(of: reactions)
        let choice = recording.choice()
        reply.recordedExternalReactions = choice.recorded.map(\.rawValue).sorted()
        reply.recordsExternalReactions = choice.isRecording
        reply.includedExternalReactions = choice.included.map(\.rawValue).sorted()
        if reply.reactions != nil { reply.reactions = reactions }
        return reply
    }

    /// The store's reactions as the browser draws them.
    func browserReactions() -> [BrowserReaction] {
        let style = symbolStyle()
        // The browser offers the reactions of the button; an external one is given on its site.
        return store.reactions().filter { !$0.isExternal }.map { reaction in
            let picture: String?
            switch ReactionFace.of(reaction, style: style, store: store) {
            case .picture(let file):
                picture = self.picture(file).map { "data:image/png;base64,\($0.base64EncodedString())" }
            case .emoji:
                picture = nil
            case .icon(let icon):
                picture = (TablerIconSet.svg(named: icon.name, fill: icon.tint.hexadecimal)
                    ?? TablerIconSet.svg(named: "mood-smile", fill: icon.tint.hexadecimal))
                    .map { "data:image/svg+xml;base64,\(Data($0.utf8).base64EncodedString())" }
            }
            let menuTitle = style == .emoji ? reaction.emoji.map { "\($0) \(reaction.title)" } ?? reaction.title : reaction.title
            return BrowserReaction(id: reaction.id, title: reaction.title, symbol: reaction.emoji ?? "•", menuTitle: menuTitle, picture: picture)
        }
    }

    /// The side, in pixels, of a picture sent to the browser: twice the size it is drawn at.
    package static let browserPictureSide = 64

    /// A short digest of the reactions as the browser draws them: sixteen hexadecimal
    /// digits. It only tells one state of the reactions from another, so it is the
    /// 64-bit FNV-1a hash, which every platform computes alike with no library.
    static func revision(of reactions: [BrowserReaction]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(reactions)) ?? Data()
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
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
                HostLog.error("Storing a browser capture failed: \(String(describing: error))")
                return .failure(.storeFailed)
            }
        case .recordExternalReaction, .withdrawExternalReaction:
            do {
                let event = try BrowserCapturePlanner.externalReactionEvent(in: request)
                // The browser reports only what it last heard is recorded; the setting
                // may have been turned off since, and it is the application's to say.
                guard recording.choice().records(event.externalReaction) else { return .failure(.notRecorded) }
                return try request.action == .recordExternalReaction ? await record(event) : withdraw(event)
            } catch let error as BrowserRequestError {
                return .failure(error)
            } catch {
                HostLog.error("Recording an external reaction failed: \(String(describing: error))")
                return .failure(.storeFailed)
            }
        case .setExternalReactionRecorded:
            do {
                let external = try BrowserCapturePlanner.externalReaction(in: request)
                guard let recorded = request.recorded else { return .failure(.missingRecorded) }
                try recording.setIncluded(external, recorded)
                // How the setting now stands is filled in by `reply(to:)`.
                return BrowserReply(ok: true)
            } catch let error as BrowserRequestError {
                return .failure(error)
            } catch {
                HostLog.error("Keeping the setting of a record failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }
        case .setRecording:
            do {
                guard let recorded = request.recorded else { return .failure(.missingRecorded) }
                try recording.setRecording(recorded)
                return BrowserReply(ok: true)
            } catch {
                HostLog.error("Keeping the setting of the record failed: \(String(describing: error))")
                return .failure(.settingNotKept)
            }
        }
    }

    /// Records an external reaction that was given. One already on record is left as it
    /// is, and the reply then names nothing stored.
    ///
    /// The record keeps copies of what the reaction was given to: the pictures and videos
    /// the page showed of it, fetched together from the site's own hosts for them; where
    /// none can be had, the words of a post; and where there are none, a link.
    private func record(_ event: ExternalReactionEvent) async throws -> BrowserReply {
        var copies: [ExternalReaction.Copy] = []
        var downloadDirectories: [URL] = []
        defer { for directory in downloadDirectories { try? FileManager.default.removeItem(at: directory) } }
        if !event.media.isEmpty, !store.isOnRecord(event.subject, of: event.externalReaction) {
            let downloader = downloader
            let fetched = await withTaskGroup(of: (Int, DownloadedMedia?).self) { group in
                for (index, download) in event.media.enumerated() {
                    group.addTask { (index, await downloader.fetch(download)) }
                }
                var results = [DownloadedMedia?](repeating: nil, count: event.media.count)
                for await (index, result) in group { results[index] = result }
                return results
            }
            for (download, result) in zip(event.media, fetched) {
                switch result {
                case .image(let data, let typeIdentifier):
                    copies.append(.image(data, typeIdentifier: typeIdentifier, address: download.url))
                case .video(let file):
                    // The store copies the file; the downloader's directory goes when this returns.
                    downloadDirectories.append(file.deletingLastPathComponent())
                    copies.append(.video(file: file, address: download.url))
                case nil:
                    break
                }
            }
        }
        if copies.isEmpty, let words = event.words { copies = [.words(words)] }
        let items = try store.record(
            event.externalReaction, givenTo: event.subject, title: event.title,
            pageURL: event.pageURL, pageTitle: event.pageTitle, copies: copies, application: application
        )
        guard let first = items.first else { return BrowserReply(ok: true) }
        if let reaction = store.reaction(holding: event.externalReaction) { itemsDidChange(reaction) }
        return BrowserReply(ok: true, saved: Self.stored(first.payload))
    }

    /// What a reply says was stored, of an item's payload.
    private static func stored(_ payload: Item.Payload) -> String {
        switch payload {
        case .image: "image"
        case .file: "file"
        case .link: "link"
        case .text: "text"
        }
    }

    /// Withdraws the record of an external reaction that was taken back.
    private func withdraw(_ event: ExternalReactionEvent) throws -> BrowserReply {
        let removed = try store.withdraw(event.externalReaction, from: event.subject)
        if removed > 0, let reaction = store.reaction(holding: event.externalReaction) { itemsDidChange(reaction) }
        return BrowserReply(ok: true, removed: removed)
    }

    private func save(_ request: BrowserRequest) async throws -> BrowserReply {
        // Nothing is saved by hand under an external reaction: it is no one's to choose.
        let reaction = try BrowserCapturePlanner.reaction(for: request, among: store.reactions().filter { !$0.isExternal })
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
        return BrowserReply(ok: true, saved: Self.stored(item.payload))
    }

    private static func encode(_ reply: BrowserReply) -> Data {
        // Compact output: a reply over the browser's limit is discarded.
        (try? JSONEncoder().encode(reply)) ?? Data(#"{"ok":false,"error":"The reply could not be written."}"#.utf8)
    }
}
