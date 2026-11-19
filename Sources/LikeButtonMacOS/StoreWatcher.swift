import CoreServices
import Foundation

/// Reports changes anywhere under the store's folder, whoever makes them: this
/// application, the browser's native messaging host, or a person in the Finder.
///
/// Changes are gathered for a moment and reported once, on the main queue.
final class StoreWatcher {
    private var stream: FSEventStreamRef?
    private let handler: () -> Void

    /// - Parameters:
    ///   - directory: the folder to watch. A folder moved, renamed or deleted is reported too.
    ///   - latency: how long changes are gathered before they are reported, in seconds.
    init?(directory: URL, latency: TimeInterval = 0.3, handler: @escaping () -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<StoreWatcher>.fromOpaque(info).takeUnretainedValue().handler()
        }
        guard let stream = FSEventStreamCreate(
            nil,
            callback,
            &context,
            [directory.path(percentEncoded: false)] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            return nil
        }
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
