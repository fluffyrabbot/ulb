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
    struct Changes: Equatable, Sendable {
        var shouldReload = false
        var artworkMayHaveChanged = false

        mutating func merge(_ other: Changes) {
            shouldReload = shouldReload || other.shouldReload
            artworkMayHaveChanged = artworkMayHaveChanged || other.artworkMayHaveChanged
        }
    }

    private final class CallbackBox: Sendable {
        struct State: Sendable {
            var stopped = false
            var paused = false
            var deliveryScheduled = false
            var pending = Changes()
        }

        let handler: @MainActor @Sendable (Changes) -> Void
        let rootPaths: [String]
        let state = OSAllocatedUnfairLock(initialState: State())

        init(rootPaths: [String], handler: @MainActor @escaping @Sendable (Changes) -> Void) {
            self.rootPaths = rootPaths
            self.handler = handler
        }

        func submit(_ changes: Changes) {
            guard changes.shouldReload else { return }
            let schedule = state.withLock { state in
                guard !state.stopped else { return false }
                state.pending.merge(changes)
                guard !state.paused, !state.deliveryScheduled else { return false }
                state.deliveryScheduled = true
                return true
            }
            if schedule {
                Task { @MainActor in
                    let changes = state.withLock { state -> Changes in
                        state.deliveryScheduled = false
                        guard !state.stopped, !state.paused else { return Changes() }
                        let changes = state.pending
                        state.pending = Changes()
                        return changes
                    }
                    if changes.shouldReload { handler(changes) }
                }
            }
        }
    }

    private nonisolated(unsafe) var stream: FSEventStreamRef?
    private let stopLock = NSLock()
    private let box: CallbackBox

    /// - Parameters:
    ///   - directory: the folder to watch. A folder moved, renamed or deleted is reported too.
    ///   - latency: how long changes are gathered before they are reported, in seconds.
    ///   - handler: receives a bounded summary of non-internal changes.
    init?(directory: URL, latency: TimeInterval = 0.3, handler: @MainActor @escaping @Sendable (Changes) -> Void) {
        guard StoreLocation.isSelectableDirectory(directory) else { return nil }
        let rawRoot = Self.normalizedPath(directory.standardizedFileURL.path(percentEncoded: false))
        let resolvedRoot = Self.normalizedPath(directory.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false))
        let rootPaths = rawRoot == resolvedRoot ? [rawRoot] : [rawRoot, resolvedRoot]
        let box = CallbackBox(rootPaths: rootPaths, handler: handler)
        self.box = box
        var context = Self.context(for: box)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        )
        guard let stream = FSEventStreamCreate(
            nil,
            Self.eventCallback,
            &context,
            [directory.path(percentEncoded: false)] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "store-watcher", qos: .utility))
        guard FSEventStreamStart(stream) else {
            stop()
            return nil
        }
    }

    convenience init?(directory: URL, latency: TimeInterval = 0.3, handler: @MainActor @escaping @Sendable () -> Void) {
        self.init(directory: directory, latency: latency) { _ in handler() }
    }

    func pause() {
        box.state.withLock { $0.paused = true }
    }

    func resume(flushChanges: Bool = true) {
        let pending = box.state.withLock { state -> Changes in
            state.paused = false
            let changes = state.pending
            state.pending = Changes()
            return state.stopped ? Changes() : changes
        }
        if flushChanges, pending.shouldReload { box.handler(pending) }
    }

    nonisolated func stop() {
        box.state.withLock { $0.stopped = true }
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

    // FSEvents may invoke both its event handler and context release on the stream queue.
    private nonisolated static func context(for box: CallbackBox) -> FSEventStreamContext {
        FSEventStreamContext(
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
    }

    private nonisolated static let eventCallback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
        guard let info else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
        let invalidatingFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
        if (0..<count).contains(where: { eventFlags[$0] & invalidatingFlags != 0 }) {
            box.submit(Changes(shouldReload: true, artworkMayHaveChanged: true))
        } else {
            let paths = (Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray) as? [String] ?? []
            box.submit(StoreWatcher.classify(paths, rootPaths: box.rootPaths))
        }
    }

    private nonisolated static let internalComponents: Set<Substring> = [
        ".DS_Store", ".incoming", ".store.lock", ".preparing", ".moving", ".ulb-lifecycle",
    ]

    nonisolated static func classify(_ paths: [String], rootPaths: [String]) -> Changes {
        var changes = Changes(shouldReload: paths.isEmpty, artworkMayHaveChanged: paths.isEmpty)
        for path in paths {
            guard let relative = relativePath(of: path, rootPaths: rootPaths) else {
                return Changes(shouldReload: true, artworkMayHaveChanged: true)
            }
            guard !isInternalRelativePath(relative) else { continue }
            changes.shouldReload = true
            if relative.isEmpty || relative.split(separator: "/").last == ".reaction.png" {
                changes.artworkMayHaveChanged = true
                break
            }
        }
        return changes
    }

    private nonisolated static func normalizedPath(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    nonisolated static func relativePath(of path: String, rootPaths: [String]) -> String? {
        let trimmedRoots = rootPaths.map(normalizedPath)
        func match(_ candidate: String) -> String? {
            let normalized = normalizedPath(candidate)
            for root in trimmedRoots {
                if normalized == root { return "" }
                let prefix = root == "/" ? "/" : root + "/"
                if normalized.hasPrefix(prefix) { return String(normalized.dropFirst(prefix.count)) }
            }
            return nil
        }
        if let direct = match(path) { return direct }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
        if let matched = match(standardized) { return matched }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return match(resolved)
    }

    nonisolated static func isInternalRelativePath(_ relative: String) -> Bool {
        relative.split(separator: "/").contains { component in
            internalComponents.contains(component) || component.hasPrefix(ReplicaDeliveryEngine.stagingPrefix)
        }
    }
}
