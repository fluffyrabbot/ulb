// SPDX-License-Identifier: GPL-3.0-only

import CoreServices
import Foundation
import LikeButtonCore
import os

/// Reports changes anywhere under the store's folder, whoever makes them: this
/// application, the browser's native messaging host, or a person in the Finder.
///
/// Changes are gathered for a moment and reported once, on the main queue.
@MainActor
final class StoreWatcher {
    private final class CallbackBox: @unchecked Sendable {
        let handler: @MainActor ([String]) -> Void
        let rootPaths: [String]
        private let stopped = OSAllocatedUnfairLock(initialState: false)
        @MainActor var isPaused = false
        @MainActor var hasPendingChange = false
        @MainActor var pendingPaths: [String] = []

        init(rootPaths: [String], handler: @MainActor @escaping ([String]) -> Void) {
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
    ///   - handler: receives non-internal changed paths relative to `directory` (`""` for the root itself).
    init?(directory: URL, latency: TimeInterval = 0.3, handler: @MainActor @escaping ([String]) -> Void) {
        guard StoreLocation.isSelectableDirectory(directory) else { return nil }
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
            var mappedAllInside = !paths.isEmpty
            var visibleRelativePaths: [String] = []
            var seen: Set<String> = []
            for path in paths {
                if let relative = StoreWatcher.relativePath(of: path, rootPaths: box.rootPaths) {
                    if StoreWatcher.isInternalRelativePath(relative) { continue }
                    if seen.insert(relative).inserted {
                        visibleRelativePaths.append(relative)
                    }
                } else {
                    mappedAllInside = false
                }
            }
            if numEvents > 0, mappedAllInside, visibleRelativePaths.isEmpty {
                return
            }
            MainActor.assumeIsolated {
                guard !box.isStopped else { return }
                if box.isPaused {
                    box.hasPendingChange = true
                    for relative in visibleRelativePaths where !box.pendingPaths.contains(relative) {
                        box.pendingPaths.append(relative)
                    }
                    return
                }
                box.handler(visibleRelativePaths)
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

    convenience init?(directory: URL, latency: TimeInterval = 0.3, handler: @MainActor @escaping () -> Void) {
        self.init(directory: directory, latency: latency) { _ in handler() }
    }

    func pause() {
        box.isPaused = true
    }

    func resume(flushChanges: Bool = true) {
        box.isPaused = false
        let hadPending = box.hasPendingChange
        let flushedPaths = box.pendingPaths
        box.hasPendingChange = false
        box.pendingPaths.removeAll()
        if flushChanges, hadPending, !box.isStopped {
            box.handler(flushedPaths)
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

    nonisolated static func relativePath(of path: String, rootPaths: [String]) -> String? {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        for candidate in [standardized, resolved] {
            for root in rootPaths {
                if candidate == root { return "" }
                let prefix = root.hasSuffix("/") ? root : root + "/"
                if candidate.hasPrefix(prefix) {
                    return String(candidate.dropFirst(prefix.count))
                }
            }
        }
        return nil
    }

    nonisolated static func isInternalRelativePath(_ relative: String) -> Bool {
        relative.split(separator: "/").contains { internalComponents.contains($0) }
    }
}
