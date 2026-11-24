import CoreServices
import Foundation
import os

/// Reports changes anywhere under the store's folder, whoever makes them: this
/// application, the browser's native messaging host, or a person in the Finder.
///
/// Changes are gathered for a moment and reported once, on the main queue.
@MainActor
final class StoreWatcher {
    private final class CallbackBox: @unchecked Sendable {
        let handler: @MainActor () -> Void
        let rootPaths: [String]
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        init(rootPaths: [String], handler: @MainActor @escaping () -> Void) {
            self.rootPaths = rootPaths
            self.handler = handler
        }

        var isStopped: Bool { stopped.withLock { $0 } }
        func markStopped() { stopped.withLock { $0 = true } }
    }

    private nonisolated(unsafe) var stream: FSEventStreamRef?
    private let stopLock = NSLock()
    private let box: CallbackBox

    /// - Parameters:
    ///   - directory: the folder to watch. A folder moved, renamed or deleted is reported too.
    ///   - latency: how long changes are gathered before they are reported, in seconds.
    init?(directory: URL, latency: TimeInterval = 0.3, handler: @MainActor @escaping () -> Void) {
        let rawRoot = directory.standardizedFileURL.path(percentEncoded: false)
        let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let rootPaths = rawRoot == resolvedRoot ? [rawRoot] : [rawRoot, resolvedRoot]
        let box = CallbackBox(rootPaths: rootPaths, handler: handler)
        self.box = box
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                guard let info else { return }
                Unmanaged<CallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            guard !box.isStopped else { return }
            let paths = (Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray) as? [String] ?? []
            if numEvents > 0, !paths.isEmpty, paths.allSatisfy({ StoreWatcher.isInternalPath($0, rootPaths: box.rootPaths) }) {
                return
            }
            MainActor.assumeIsolated {
                guard !box.isStopped else { return }
                box.handler()
            }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        )
        guard let stream = FSEventStreamCreate(
            nil,
            callback,
            &context,
            [directory.path(percentEncoded: false)] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            stop()
            return nil
        }
    }

    nonisolated func stop() {
        box.markStopped()
        stopLock.lock()
        let activeStream = stream
        stream = nil
        stopLock.unlock()
        guard let activeStream else { return }
        FSEventStreamStop(activeStream)
        FSEventStreamInvalidate(activeStream)
        FSEventStreamRelease(activeStream)
    }

    deinit {
        stop()
    }

    private nonisolated static let internalComponents: Set<Substring> = [
        ".DS_Store", ".incoming", ".store.lock", ".preparing", ".moving",
    ]

    private nonisolated static func isInternalPath(_ path: String, rootPaths: [String]) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        for candidate in [standardized, resolved] {
            for root in rootPaths {
                if candidate == root { return false }
                let prefix = root.hasSuffix("/") ? root : root + "/"
                if candidate.hasPrefix(prefix) {
                    let relative = candidate.dropFirst(prefix.count)
                    return relative.split(separator: "/").contains { internalComponents.contains($0) }
                }
            }
        }
        return false
    }
}
