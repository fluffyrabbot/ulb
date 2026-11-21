import Foundation
import LikeButtonCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
        VideoFormat.filenameExtension(ofFileStartingWith: start)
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
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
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
